# ==============================================================================
# Deploy shared infrastructure (PostgreSQL, WireMock, Prometheus, Grafana) on K8s
# Usage:
#   .\scripts\deploy-k8s-infra.ps1              # Deploy
#   .\scripts\deploy-k8s-infra.ps1 -Delete      # Tear down
# ==============================================================================

param(
    [switch]$Delete
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

if ($Delete) {
    Write-Host "Tearing down benchmark namespace and resources from Kubernetes..." -ForegroundColor Yellow
    kubectl delete namespace benchmark --ignore-not-found=true
    Write-Host "Teardown complete." -ForegroundColor Green
    exit 0
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Deploying Benchmark Infrastructure to Kubernetes" -ForegroundColor Cyan
Write-Host " Namespace: benchmark" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

kubectl apply -f k8s/local/00-namespace.yaml
kubectl apply -f k8s/local/01-postgres.yaml
kubectl apply -f k8s/local/02-wiremock.yaml
kubectl apply -f k8s/local/03-monitoring.yaml

Write-Host "Waiting for PostgreSQL to be ready..." -ForegroundColor Yellow
kubectl rollout status deployment/postgres -n benchmark --timeout=90s

Write-Host "Waiting for WireMock to be ready..." -ForegroundColor Yellow
kubectl rollout status deployment/wiremock -n benchmark --timeout=90s

Write-Host "Waiting for Prometheus and Grafana..." -ForegroundColor Yellow
kubectl rollout status deployment/prometheus -n benchmark --timeout=90s
kubectl rollout status deployment/grafana -n benchmark --timeout=90s

Write-Host "Kubernetes shared infrastructure is ready!" -ForegroundColor Green

