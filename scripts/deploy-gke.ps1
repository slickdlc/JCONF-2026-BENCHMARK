# ==============================================================================
# Deploy Benchmark Infrastructure & Apps to GKE
# Usage:
#   .\scripts\deploy-gke.ps1 -ProjectId "my-gcp-project-id"
#   .\scripts\deploy-gke.ps1 -ProjectId "my-gcp-project-id" -Delete
# ==============================================================================

param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectId,

    [Parameter()]
    [string]$Region = "us-central1",

    [Parameter()]
    [string]$Repo = "benchmark-images",

    [Parameter()]
    [ValidateSet("all", "mvc-platform", "mvc-virtual", "webflux")]
    [string]$Profile = "all",

    [switch]$Delete
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

if ($Delete) {
    Write-Host "Tearing down benchmark namespace from GKE..." -ForegroundColor Yellow
    kubectl delete namespace benchmark --ignore-not-found=true
    Write-Host "Teardown complete." -ForegroundColor Green
    exit 0
}

$RegistryUrl = "${Region}-docker.pkg.dev/${ProjectId}/${Repo}"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Deploying Benchmark Infrastructure to GKE" -ForegroundColor Cyan
Write-Host " Image Registry: $RegistryUrl" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Base shared infrastructure
Write-Host "Applying shared base infra (PostgreSQL, WireMock, Monitoring) from k8s/gcp..." -ForegroundColor Yellow
kubectl apply -f k8s/gcp/00-namespace.yaml
kubectl apply -f k8s/gcp/01-postgres.yaml
kubectl apply -f k8s/gcp/02-wiremock.yaml
kubectl apply -f k8s/gcp/03-monitoring.yaml

Write-Host "Waiting for PostgreSQL & WireMock rollout in GKE..." -ForegroundColor Yellow
kubectl rollout status deployment/postgres -n benchmark --timeout=120s
kubectl rollout status deployment/wiremock -n benchmark --timeout=120s

# 2. Deploy target applications with remote image registry prefix
$Targets = if ($Profile -eq "all") { @("mvc-platform", "mvc-virtual", "webflux") } else { @($Profile) }

foreach ($t in $Targets) {
    Write-Host ""
    Write-Host "Deploying app-$t to GKE with image from Artifact Registry (k8s/gcp)..." -ForegroundColor Green
    $yamlContent = Get-Content "k8s/gcp/app-${t}.yaml" -Raw
    $remoteImage = "${RegistryUrl}/benchmark-${t}:latest"
    $replacedYaml = $yamlContent -replace "image: benchmark-${t}:latest", "image: ${remoteImage}"

    $replacedYaml | kubectl apply -f -
    kubectl rollout status "deployment/app-${t}" -n benchmark --timeout=120s
}

Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " All benchmark services are running and healthy on GKE!" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green

