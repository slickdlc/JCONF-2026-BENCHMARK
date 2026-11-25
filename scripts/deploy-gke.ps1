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

    # Image tag pushed by push-images-gke.ps1 (defaults to current git short SHA).
    # For an incremental run (-Baseline) pass the BASELINE tag (e.g. ce2a108) so the
    # exact same images are measured: only K8s manifests changed, not the code.
    [Parameter()]
    [string]$Tag = "",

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
if (-not $Tag) { $Tag = ((& git rev-parse --short HEAD) | Out-String).Trim() }

# Refuse to deploy images that were never pushed (otherwise pods sit in ImagePullBackOff).
$Targets = if ($Profile -eq "all") { @("mvc-platform", "mvc-virtual", "webflux") } else { @($Profile) }
foreach ($t in $Targets) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    try {
        $digest = ((& gcloud artifacts docker images describe "${RegistryUrl}/benchmark-${t}:${Tag}" --format='value(image_summary.digest)' 2>$null) | Out-String).Trim()
    } finally { $ErrorActionPreference = $prev }
    if (-not $digest) {
        throw "Image benchmark-${t}:${Tag} not found in $RegistryUrl. Run .\scripts\push-images-gke.ps1 first."
    }
    Write-Host "Image OK: benchmark-${t}:${Tag} ($digest)" -ForegroundColor Green
}

# 0. Node isolation: one node for the System Under Test, the rest for infra
#    (k6, WireMock, Postgres, monitoring). Manifests use nodeSelector bench-role.
$nodes = @((& kubectl get nodes -o jsonpath='{.items[*].metadata.name}') -split ' ' | Where-Object { $_ })
if ($nodes.Count -lt 2) {
    throw "Need at least 2 nodes (1 SUT + 1 infra) for isolated benchmarks. Found $($nodes.Count)."
}
$sutNode = $nodes[0]
Write-Host "Labelling $sutNode as bench-role=sut; others as bench-role=infra" -ForegroundColor Yellow
kubectl label node $sutNode bench-role=sut --overwrite | Out-Null
foreach ($n in $nodes[1..($nodes.Count - 1)]) { kubectl label node $n bench-role=infra --overwrite | Out-Null }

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
# Prometheus reads prometheus.yml (ConfigMap subPath) only at start-up: restart it
# so scrape-target changes (e.g. management port 8090) take effect.
kubectl rollout restart deployment/prometheus -n benchmark | Out-Null
kubectl rollout status deployment/prometheus -n benchmark --timeout=120s

# 2. Deploy target applications with remote image registry prefix

foreach ($t in $Targets) {
    Write-Host ""
    Write-Host "Deploying app-$t to GKE with image from Artifact Registry (k8s/gcp)..." -ForegroundColor Green
    $yamlContent = Get-Content "k8s/gcp/app-${t}.yaml" -Raw
    # Immutable tag (git SHA) -> the image that ran is traceable to a commit.
    $remoteImage = "${RegistryUrl}/benchmark-${t}:${Tag}"
    $replacedYaml = $yamlContent -replace "image: benchmark-${t}:latest", "image: ${remoteImage}"

    $replacedYaml | kubectl apply -f -
    # The SUT node fits ONE app (each requests 2 CPU, Guaranteed QoS). Apps are
    # parked at 0 replicas; run-incluster-benchmarks scales up one at a time.
    kubectl scale "deployment/app-${t}" --replicas=0 -n benchmark | Out-Null
}
Write-Host "Apps deployed at 0 replicas (the benchmark runner starts them one by one)." -ForegroundColor Cyan

Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " All benchmark services are running and healthy on GKE!" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green

