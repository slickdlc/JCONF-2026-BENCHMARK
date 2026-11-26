# ==============================================================================
# Unattended overnight run: executes EVERYTHING still missing on top of a baseline
# that already has valid, real data, and leaves a summary for the morning.
#
#   * Missing = steps invalidated by pod restarts + missing executions (gaps)
#               + higher steps for profiles that showed no knee yet (extension).
#     Valid baseline steps are NEVER re-run. -GapsOnly skips the extension.
#   * Loop: plan -> run -> the new run set becomes the baseline -> plan again.
#     Stops when nothing is left, when an attempt makes no progress, or after
#     -MaxAttempts. A failing attempt (cluster hiccup, pod not healthy...) does not
#     kill the night: the next attempt resumes from the last saved execution.
#   * Keeps Windows awake, logs everything, scales the apps down at the end and
#     writes results/overnight-<timestamp>.md with the final numbers.
#
# Usage:
#   .\run-overnight.ps1 -ProjectId <id> -PlanOnly     # check the plan (no cluster needed)
#   .\run-overnight.ps1 -ProjectId <id>               # go to sleep
# ==============================================================================

param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectId,

    [Parameter()]
    [string]$Baseline = "results/runs/20261124-090229",

    # Optional image TAG. Empty (default) = deploy the exact images (@sha256 digests)
    # recorded in the ROOT run set of the baseline chain - always the measured ones.
    [Parameter()]
    [string]$Tag = "",

    [Parameter()]
    [string]$Region = "us-central1",

    [Parameter()]
    [ValidateRange(1, 20)]
    [int]$Runs = 3,

    [Parameter()]
    [ValidateRange(1, 10)]
    [int]$MaxAttempts = 3,

    [switch]$GapsOnly,               # only gaps, no higher steps
    [switch]$SkipDeploy,             # manifests already applied with the right images
    [switch]$PlanOnly,               # print the plan and exit (no cluster access)
    [switch]$TerraformDestroyAtEnd   # destroy GCP infra if everything completed
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

$Stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$LogFile = Join-Path $RootDir "results/overnight-$Stamp.log"
$SummaryFile = Join-Path $RootDir "results/overnight-$Stamp.md"
$Deployments = @("app-mvc-platform", "app-mvc-virtual", "app-webflux")

function Step([string]$msg) { Write-Host "`n>>> [$(Get-Date -Format HH:mm:ss)] $msg" -ForegroundColor Cyan }

function Get-Manifest([string]$runDir) {
    $p = Join-Path $runDir "manifest.json"
    if (Test-Path $p) { return Get-Content $p -Raw | ConvertFrom-Json }
    return $null
}

function Get-RootRunSet([string]$runDir) {
    # Follow baseline_dir up to the root run set: it holds the measured image digests.
    $seen = @{}
    $dir = $runDir
    $m = Get-Manifest $dir
    while ($m -and $m.baseline_dir -and -not $seen.ContainsKey($m.baseline_dir)) {
        $seen[$m.baseline_dir] = $true
        $next = Get-Manifest $m.baseline_dir
        if (-not $next) { break }
        $dir = $m.baseline_dir
        $m = $next
    }
    return $dir
}

function Get-Plan([string]$base) {
    $f = Join-Path ([System.IO.Path]::GetTempPath()) "overnight-plan-$PID.json"
    $a = @("scripts/analyze_results.py", "--make-plan", $base, "--runs", "$Runs", "--plan-out", $f)
    if ($GapsOnly) { $a += "--gaps-only" }
    & python @a | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "analyze_results.py --make-plan failed for $base" }
    return Get-Content $f -Raw | ConvertFrom-Json
}

function Get-PlanSignature($plan) {
    return (@($plan.items) | ForEach-Object { "$($_.scenario)/$($_.profile)/$($_.run)/$(@($_.steps) -join ',')" }) -join ";"
}

# Keep the machine awake while this script runs (ES_CONTINUOUS | ES_SYSTEM_REQUIRED).
Add-Type -Namespace Bench -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);'

# ==============================================================================
# 0. Plan only (no cluster, no transcript)
# ==============================================================================
if (-not (Test-Path (Join-Path $Baseline "manifest.json"))) { throw "Baseline run set not found: $Baseline" }
$RootRunSet = Get-RootRunSet $Baseline
$ImagesLabel = if ($Tag) { ":$Tag" } else { "digests of $RootRunSet" }

if ($PlanOnly) {
    Step "Plan against $Baseline (images: $ImagesLabel)"
    $plan = Get-Plan $Baseline
    Write-Host "Nothing was executed." -ForegroundColor Yellow
    exit 0
}

New-Item -ItemType Directory -Path (Split-Path $LogFile) -Force | Out-Null
Start-Transcript -Path $LogFile -Append | Out-Null
[void][Bench.Power]::SetThreadExecutionState([uint32]"0x80000001")
$clock = [System.Diagnostics.Stopwatch]::StartNew()
$attempts = @()
$current = $Baseline
$finalStatus = "UNKNOWN"

try {
    # ==========================================================================
    # 1. Pre-flight
    # ==========================================================================
    Step "Pre-flight"
    $tools = @("kubectl", "python", "git") + $(if ($SkipDeploy) { @() } else { @("gcloud") })
    foreach ($tool in $tools) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool not found in PATH." }
    }
    $ctx = ((& kubectl config current-context 2>$null) | Out-String).Trim()
    if (-not $ctx) { throw "No kubectl context. Run: gcloud container clusters get-credentials <cluster> --region $Region --project $ProjectId" }
    Write-Host "kubectl context: $ctx   images: $ImagesLabel   baseline: $Baseline"
    & kubectl get nodes -L bench-role,node.kubernetes.io/instance-type
    if ($LASTEXITCODE -ne 0) { throw "Cannot reach the cluster (expired credentials?)." }
    if ((git status --porcelain --untracked-files=no | Out-String).Trim()) {
        Write-Host "WARNING: uncommitted changes -> run sets will be marked DIRTY." -ForegroundColor Yellow
    }

    if (-not $SkipDeploy) {
        Step "Deploying k8s/gcp manifests with the baseline images ($ImagesLabel)"
        if ($Tag) {
            & "$ScriptDir\deploy-gke.ps1" -ProjectId $ProjectId -Region $Region -Tag $Tag
        } else {
            & "$ScriptDir\deploy-gke.ps1" -ProjectId $ProjectId -Region $Region -ImagesFromRunSet $RootRunSet
        }
        if (-not $?) { throw "deploy-gke.ps1 failed." }
    }

    # ==========================================================================
    # 2. Attempt loop: plan -> run -> new run set becomes the baseline
    # ==========================================================================
    $lastSignature = $null
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        Step "Attempt $attempt/$MaxAttempts - planning against $current"
        $plan = Get-Plan $current
        $items = @($plan.items)
        if ($items.Count -eq 0) { $finalStatus = "COMPLETE"; break }
        $signature = Get-PlanSignature $plan
        if ($signature -eq $lastSignature) {
            $finalStatus = "STUCK (the same steps keep failing - see the log)"
            break
        }
        $lastSignature = $signature

        $before = @(Get-ChildItem "results/runs" -Directory | Select-Object -ExpandProperty Name)
        $err = $null
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $runnerArgs = @{ Baseline = $current; Runs = $Runs }
            if ($GapsOnly) { $runnerArgs.GapsOnly = $true }
            & "$ScriptDir\run-incluster-benchmarks.ps1" @runnerArgs
        } catch {
            $err = $_.Exception.Message
            Write-Host "Attempt $attempt failed: $err" -ForegroundColor Red
            # Leave the SUT node clean for the next attempt.
            foreach ($d in $Deployments) { & kubectl scale deployment $d --replicas=0 -n benchmark 2>$null | Out-Null }
            Start-Sleep -Seconds 60
        }
        $sw.Stop()

        $newRun = Get-ChildItem "results/runs" -Directory | Where-Object { $before -notcontains $_.Name } |
            Sort-Object Name | Select-Object -Last 1
        $m = if ($newRun) { Get-Manifest $newRun.FullName } else { $null }
        $execs = if ($m) { @($m.executions) } else { @() }
        $attempts += [pscustomobject]@{
            attempt = $attempt; run_set = $(if ($newRun) { $newRun.Name } else { "-" })
            planned = $items.Count; executed = $execs.Count
            restarts = @($execs | Where-Object { "$($_.restarts)" -ne "0" }).Count
            duration = $sw.Elapsed.ToString("hh\:mm\:ss"); error = $(if ($err) { $err } else { "" })
        }
        # Only a run set with at least one saved execution can serve as the next
        # baseline (it records baseline_dir -> the chain keeps all previous data).
        if ($newRun -and $execs.Count -gt 0) { $current = "results/runs/$($newRun.Name)" }
        # Nothing executed because the WireMock validation trimmed every planned step:
        # retrying cannot help (it is the downstream, not the SUT) -> stop with a clear reason.
        if ($newRun -and $execs.Count -eq 0 -and $m -and $null -ne $m.downstream_max_clean_rps -and
            -not $err -and @($items | Where-Object { $_.scenario -ne "io-bound" }).Count -eq 0) {
            $finalStatus = "BLOCKED BY DOWNSTREAM: WireMock clean only up to $($m.downstream_max_clean_rps) rps, " +
                "so io-bound steps above $([math]::Floor($m.downstream_max_clean_rps / 3)) rps were not run " +
                "(they would measure WireMock, not Spring)"
            Remove-Item -Recurse -Force $newRun.FullName   # empty run set, no data
            break
        }
        if ($attempt -eq $MaxAttempts) {
            $left = @((Get-Plan $current).items).Count
            $finalStatus = if ($left -eq 0) { "COMPLETE" } else { "INCOMPLETE ($left executions still pending)" }
        }
    }
} catch {
    $finalStatus = "ABORTED: $($_.Exception.Message)"
    Write-Host $finalStatus -ForegroundColor Red
} finally {
    # Apps back to 0 replicas (the SUT node costs money but runs nothing).
    foreach ($d in $Deployments) { & kubectl scale deployment $d --replicas=0 -n benchmark 2>$null | Out-Null }
    $clock.Stop()
}


# ==============================================================================
# 3. Morning summary
# ==============================================================================
$finalReport = "results/runs/$(Split-Path $current -Leaf)/report.md"
if ($current -ne $Baseline -and (Test-Path (Join-Path $current "manifest.json"))) {
    # Re-analyse the final run set: report.md = whole chain (baseline + every attempt).
    & python scripts/analyze_results.py $current | Out-Host
}
$lines = @(
    "# Overnight benchmark - $Stamp", "",
    "- **Status: $finalStatus**",
    "- Started from baseline: ``$Baseline``  (images: $ImagesLabel)",
    "- Final run set: ``$current``",
    "- Total time: $($clock.Elapsed.ToString('hh\:mm\:ss'))",
    "- Full report (merged chain): ``$finalReport``  - charts in the same folder under ``charts/``",
    "- Log: ``results/overnight-$Stamp.log``", "",
    "| attempt | run set | planned | executed | with restarts | duration | error |",
    "|--:|:--|--:|--:|--:|--:|:--|"
)
foreach ($a in $attempts) {
    $lines += "| $($a.attempt) | $($a.run_set) | $($a.planned) | $($a.executed) | $($a.restarts) | $($a.duration) | $($a.error) |"
}
if (Test-Path $finalReport) {
    $lines += @("", "## Max sustainable throughput (merged)", "")
    # Copy, per scenario, only the "Max sustainable" table (header line until blank line)
    # plus the list of excluded steps, if any.
    $inTable = $false
    $excluded = @()
    foreach ($l in Get-Content $finalReport -Encoding UTF8) {
        if ($l -match '^## ') { $lines += "", $l, ""; $inTable = $false; continue }
        if ($l -match '^\| Model \| Max sustainable') { $inTable = $true }
        if ($inTable) {
            if ($l.Trim() -eq "") { $inTable = $false } else { $lines += $l }
        }
        if ($l -match '^> - ') { $excluded += $l }
    }
    if ($excluded.Count -gt 0) { $lines += @("", "## Excluded steps (still invalid)", "") + $excluded }
}
$lines | Set-Content $SummaryFile -Encoding UTF8
Write-Host "`n$($lines -join "`n")"
Write-Host "`nMorning summary: $SummaryFile" -ForegroundColor Green

if ($TerraformDestroyAtEnd -and $finalStatus -eq "COMPLETE") {
    Step "Destroying GCP infrastructure (terraform destroy)"
    & "$ScriptDir\deploy-gke.ps1" -ProjectId $ProjectId -Delete
    Push-Location terraform
    try { & terraform destroy -auto-approve } finally { Pop-Location }
}

[void][Bench.Power]::SetThreadExecutionState([uint32]"0x80000000")
Stop-Transcript | Out-Null

