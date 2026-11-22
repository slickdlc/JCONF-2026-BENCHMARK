# ==============================================================================
# Build & Push Benchmark Images to Google Artifact Registry (GKE)
# Usage:
#   .\scripts\push-images-gke.ps1 -ProjectId "my-gcp-project-id"
#   .\scripts\push-images-gke.ps1 -ProjectId "my-gcp-project-id" -Region "us-central1"
# ==============================================================================

param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectId,

    [Parameter()]
    [string]$Region = "us-central1",

    [Parameter()]
    [string]$Repo = "benchmark-images"
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

$RegistryUrl = "${Region}-docker.pkg.dev/${ProjectId}/${Repo}"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Building & Pushing Images to Google Artifact Registry" -ForegroundColor Cyan
Write-Host " Target Registry: $RegistryUrl" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Configure Docker auth for Google Artifact Registry
Write-Host "Configuring Docker authentication for ${Region}-docker.pkg.dev..." -ForegroundColor Yellow
gcloud auth configure-docker "${Region}-docker.pkg.dev" --quiet

# 2. Compile all JARs
Write-Host "Verifying Maven builds..." -ForegroundColor Yellow
mvn package -DskipTests -q

$Variants = @("mvc-platform", "mvc-virtual", "webflux")

foreach ($v in $Variants) {
    $localTag = "benchmark-${v}:latest"
    $remoteTag = "${RegistryUrl}/benchmark-${v}:latest"

    Write-Host ""
    Write-Host "Building Docker image for $v..." -ForegroundColor Green
    docker build -t "$localTag" "app-$v"

    Write-Host "Tagging as $remoteTag..." -ForegroundColor Green
    docker tag "$localTag" "$remoteTag"

    Write-Host "Pushing $remoteTag to Artifact Registry..." -ForegroundColor Green
    docker push "$remoteTag"
}

Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " All images successfully pushed to Google Artifact Registry!" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green

