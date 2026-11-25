# ==============================================================================
# Incremental benchmark phases on GKE (PowerShell, end to end).
#
#   -Phase gaps    (default) ONLY the gaps of the baseline: steps invalidated by pod
#                  restarts + missing executions. ~13 executions, ~65 min.
#   -Phase extend  higher steps for the profiles that showed no knee
#                  (cpu-bound up to 3000 rps, io-bound up to 1200, SSE up to 200).
#                  Use the run set produced by "gaps" as -Baseline. ~21 executions.
#
# What it does: checks the kube context + node labels, deploys the manifests with
# the SAME images the baseline measured (-Tag), shows the plan (dry run), asks for
# confirmation, runs it, verifies there were no pod restarts and prints where the
# merged report is.
#
# Usage:
#   .\scripts\run-gaps.ps1 -ProjectId <id>                       # gaps on 20261124-090229
#   .\scripts\run-gaps.ps1 -ProjectId <id> -PlanOnly             # only show the plan
#   .\scripts\run-gaps.ps1 -ProjectId <id> -Phase extend -Baseline results/runs/<GAPS_RUNSET>
#   .\scripts\run-gaps.ps1 -ProjectId <id> -SkipDeploy -Yes      # already deployed, no prompt
# ==============================================================================

param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectId,

    [Parameter()]
    [ValidateSet("gaps", "extend")]
    [string]$Phase = "gaps",

    # Run set whose valid steps are reused (its whole baseline chain is merged too).
    [Parameter()]
    [string]$Baseline = "results/runs/20261124-090229",

    # Image tag measured by the baseline. Empty = read it from the baseline manifest.
    [Parameter()]
    [string]$Tag = "",

    [Parameter()]
    [string]$Region = "us-central1",

    [Parameter()]
    [ValidateRange(1, 20)]
    [int]$Runs = 3,

    [switch]$SkipDeploy,   # manifests already applied with the right images
    [switch]$PlanOnly,     # show the plan and exit
    [switch]$Yes           # do not ask for confirmation
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

function Step([string]$msg) { Write-Host "`n>>> $msg" -ForegroundColor Cyan }

# ------------------------------------------------------------------------------
# 0. Baseline + image tag
# ------------------------------------------------------------------------------
$manifestPath = Join-Path $Baseline "manifest.json"
if (-not (Test-Path $manifestPath)) { throw "Baseline run set not found: $Baseline" }
$baseManifest = Get-Content $manifestPath -Raw | ConvertFrom-Json
if (-not $Tag) {
    # Images are tagged with the git short SHA (push-images-gke.ps1); for a chained
    # baseline (gaps run set) the original SHA is in baseline_git_sha.
    $Tag = if ($baseManifest.baseline_git_sha) { $baseManifest.baseline_git_sha } else { $baseManifest.git_sha }
}
if (-not $Tag) { throw "Cannot determine the image tag from $manifestPath. Pass -Tag <git-sha>." }

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Incremental benchmark - phase: $Phase" -ForegroundColor Cyan
Write-Host " Baseline:  $Baseline" -ForegroundColor Cyan
Write-Host " Image tag: $Tag   Runs: $Runs" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# ------------------------------------------------------------------------------
# 1. Pre-flight: tools, kube context, node labels
# ------------------------------------------------------------------------------
Step "Pre-flight checks"
foreach ($tool in "kubectl", "python", "git") {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool not found in PATH." }
}
$ctx = ((& kubectl config current-context 2>$null) | Out-String).Trim()
if (-not $ctx) { throw "No kubectl context. Run: gcloud container clusters get-credentials <cluster> --region $Region --project $ProjectId" }
Write-Host "kubectl context: $ctx"
if ($ctx -notmatch [regex]::Escape($ProjectId)) {
    Write-Host "WARNING: the context does not mention project '$ProjectId'." -ForegroundColor Yellow
}
& kubectl get nodes -L bench-role,node.kubernetes.io/instance-type
if ($LASTEXITCODE -ne 0) { throw "Cannot reach the cluster." }
if ((git status --porcelain --untracked-files=no | Out-String).Trim()) {
    Write-Host "WARNING: uncommitted changes -> manifest will be marked DIRTY. Commit first for traceability." -ForegroundColor Yellow
}

# ------------------------------------------------------------------------------
# 2. Deploy manifests (probes on :8090, new Prometheus targets) with baseline images
# ------------------------------------------------------------------------------
if (-not $SkipDeploy) {
    # Deploy by DIGEST (exact measured images) from the baseline manifest; the git
    # tag may not exist in the registry (images are re-tagged on every push).
    $root = if ($baseManifest.baseline_dir) { $baseManifest.baseline_dir } else { $Baseline }
    Step "Deploying k8s/gcp manifests with the image digests recorded in $root"
    & "$ScriptDir\deploy-gke.ps1" -ProjectId $ProjectId -Region $Region -ImagesFromRunSet $root
    if (-not $?) { throw "deploy-gke.ps1 failed." }
} else {
    Write-Host "Skipping deploy (-SkipDeploy)." -ForegroundColor DarkGray
}

# ------------------------------------------------------------------------------
# 3. Plan (dry run)
# ------------------------------------------------------------------------------
$runnerArgs = @{ Baseline = $Baseline; Runs = $Runs }
if ($Phase -eq "gaps") { $runnerArgs.GapsOnly = $true }

Step "Plan"
& "$ScriptDir\run-incluster-benchmarks.ps1" @runnerArgs -DryRun
if ($PlanOnly) { exit 0 }
if (-not $Yes) {
    $answer = Read-Host "Run this plan now? [y/N]"
    if ($answer -notmatch '^(y|yes|s|si)$') { Write-Host "Cancelled." -ForegroundColor Yellow; exit 0 }
}

# ------------------------------------------------------------------------------
# 4. Run
# ------------------------------------------------------------------------------
$before = @(Get-ChildItem "results/runs" -Directory | Select-Object -ExpandProperty Name)
$sw = [System.Diagnostics.Stopwatch]::StartNew()
Step "Running (phase $Phase)"
& "$ScriptDir\run-incluster-benchmarks.ps1" @runnerArgs
$sw.Stop()

$newRun = Get-ChildItem "results/runs" -Directory | Where-Object { $before -notcontains $_.Name } |
    Sort-Object Name | Select-Object -Last 1
if (-not $newRun) { Write-Host "No new run set was created (nothing to run?)." -ForegroundColor Yellow; exit 0 }

# ------------------------------------------------------------------------------
# 5. Verification
# ------------------------------------------------------------------------------
Step "Verification"
$m = Get-Content (Join-Path $newRun.FullName "manifest.json") -Raw | ConvertFrom-Json
$execs = @($m.executions)
$restarted = @($execs | Where-Object { "$($_.restarts)" -ne "0" })
$failed = @($execs | Where-Object { "$($_.k6_exit)" -notin @("0", "99") })
Write-Host ("Executions: {0}   with restarts: {1}   k6 failures: {2}   duration: {3:hh\:mm\:ss}" -f `
    $execs.Count, $restarted.Count, $failed.Count, $sw.Elapsed)
foreach ($e in $restarted) { Write-Host "  RESTART  $($e.scenario)/$($e.profile)/run$($e.run) ($($e.restarts))" -ForegroundColor Yellow }
foreach ($e in $failed) { Write-Host "  K6 EXIT  $($e.scenario)/$($e.profile)/run$($e.run) = $($e.k6_exit)" -ForegroundColor Yellow }
if ($restarted.Count -eq 0) {
    Write-Host "OK: no pod restarts -> the probe fix works; every new step is valid." -ForegroundColor Green
} else {
    Write-Host "Some executions restarted again: those steps are excluded. Run this phase again with -Baseline results/runs/$($newRun.Name)" -ForegroundColor Yellow
}

$rel = "results/runs/$($newRun.Name)"
Write-Host "`nMerged report (baseline chain + this run): $rel/report.md" -ForegroundColor Green
Write-Host "Charts:                                     $rel/charts/" -ForegroundColor Green
if ($Phase -eq "gaps") {
    Write-Host "`nNext phase (higher steps):" -ForegroundColor Cyan
    Write-Host "  .\scripts\run-gaps.ps1 -ProjectId $ProjectId -Phase extend -Baseline $rel -SkipDeploy"
}

