# ==============================================================================
# Build & Push Benchmark Images to Google Artifact Registry (GKE)
# Usage:
#   .\scripts\push-images-gke.ps1 -ProjectId "my-gcp-project-id"
#   .\scripts\push-images-gke.ps1 -ProjectId "my-gcp-project-id" -UseCloudBuild   # no local Docker needed
# ==============================================================================

param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectId,

    [Parameter()]
    [string]$Region = "us-central1",

    [Parameter()]
    [string]$Repo = "benchmark-images",

    # Build the images in Google Cloud Build instead of local Docker Desktop.
    [switch]$UseCloudBuild
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

# Native commands do NOT throw in PowerShell 5: check every exit code explicitly.
function Invoke-Checked([string]$what, [scriptblock]$cmd) {
    # docker/gcloud write progress to stderr; under 'Stop' PS 5.1 would treat that
    # as a terminating error. Relax it locally and rely on the real exit code.
    $prev = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    try { & $cmd } finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0) { throw "FAILED ($LASTEXITCODE): $what" }
}

function Test-DockerRunning {
    $prev = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    try { & docker info --format '{{.ServerVersion}}' *> $null } catch { } finally { $ErrorActionPreference = $prev }
    return ($LASTEXITCODE -eq 0)
}

$RegistryUrl = "${Region}-docker.pkg.dev/${ProjectId}/${Repo}"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Building & Pushing Images to Google Artifact Registry" -ForegroundColor Cyan
Write-Host " Target Registry: $RegistryUrl" -ForegroundColor Cyan
Write-Host " Builder:         $(if ($UseCloudBuild) { 'Google Cloud Build' } else { 'local Docker' })" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 0. Pre-flight: fail BEFORE doing any work if the builder is not available.
if (-not $UseCloudBuild) {
    if (-not (Test-DockerRunning)) {
        throw "Docker daemon is not running. Start Docker Desktop and wait until it says 'Engine running', or re-run with -UseCloudBuild."
    }
    Invoke-Checked "gcloud auth configure-docker" { gcloud auth configure-docker "${Region}-docker.pkg.dev" --quiet }
} else {
    Invoke-Checked "enable Cloud Build API" { gcloud services enable cloudbuild.googleapis.com --project $ProjectId }
}

$Variants = @("mvc-platform", "mvc-virtual", "webflux")

# Immutable tag = git short SHA (+ "-dirty" if the tree has uncommitted changes),
# so every benchmark result can be traced back to the exact code that produced it.
$sha = ((& git rev-parse --short HEAD) | Out-String).Trim()
if (((& git status --porcelain) | Out-String).Trim()) { $sha = "$sha-dirty" }
Write-Host "Image tag: $sha" -ForegroundColor Cyan

$sw = [Diagnostics.Stopwatch]::StartNew()
if ($UseCloudBuild) {
    # Compile + build + push entirely inside GCP (see cloudbuild.yaml). Only the
    # source (~75 KB, filtered by .gcloudignore) leaves this machine.
    Write-Host "Submitting to Cloud Build (compile + 3 images in parallel)..." -ForegroundColor Green
    Invoke-Checked "cloud build" {
        gcloud builds submit . --config cloudbuild.yaml --project $ProjectId --region $Region `
            --substitutions "_REGISTRY=$RegistryUrl,_TAG=$sha" --quiet
    }
} else {
    # 1. Compile all JARs with the project's Maven wrapper (Maven 3.9.16) and JDK 25.
    $jdk25 = Join-Path $RootDir "tools\jdk25.home"
    if (Test-Path $jdk25) {
        $env:JAVA_HOME = (Get-Content $jdk25).Trim()
        $env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
    }
    Write-Host "Building JARs (mvnw, JDK: $env:JAVA_HOME)..." -ForegroundColor Yellow
    Invoke-Checked "maven package" { & "$RootDir\mvnw.cmd" -q -B clean package -DskipTests }

    foreach ($v in $Variants) {
        $remoteTag = "${RegistryUrl}/benchmark-${v}:${sha}"
        $remoteLatest = "${RegistryUrl}/benchmark-${v}:latest"
        Write-Host ""
        Write-Host "Building + pushing $remoteTag ..." -ForegroundColor Green
        Invoke-Checked "docker build $v" { docker build -t $remoteTag -t $remoteLatest "app-$v" }
        Invoke-Checked "docker push $v"  { docker push $remoteTag }
        Invoke-Checked "docker push $v latest" { docker push $remoteLatest }
    }
}
Write-Host ("Build + push took {0:mm\:ss}" -f $sw.Elapsed) -ForegroundColor Cyan

# 2. Verify the tags really exist in Artifact Registry (do not trust the build output).
Write-Host ""
Write-Host "Verifying images in Artifact Registry..." -ForegroundColor Yellow
foreach ($v in $Variants) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    try {
        $digest = ((& gcloud artifacts docker images describe "${RegistryUrl}/benchmark-${v}:${sha}" --format='value(image_summary.digest)' 2>$null) | Out-String).Trim()
    } finally { $ErrorActionPreference = $prev }
    if (-not $digest) { throw "Image benchmark-${v}:${sha} NOT found in Artifact Registry." }
    Write-Host ("  OK  benchmark-{0}:{1}  {2}" -f $v, $sha, $digest) -ForegroundColor Green
}

Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " All 3 images verified in Artifact Registry (tag $sha)" -ForegroundColor Green
Write-Host " Next: .\scripts\deploy-gke.ps1 -ProjectId $ProjectId -Tag $sha" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green

