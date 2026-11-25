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

    # Deploy the EXACT images (by @sha256 digest) recorded in a run set's manifest.json.
    # Preferred for incremental runs: tags can be missing/moved, digests cannot.
    [Parameter()]
    [string]$ImagesFromRunSet = "",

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

$Targets = if ($Profile -eq "all") { @("mvc-platform", "mvc-virtual", "webflux") } else { @($Profile) }

# Image reference per target: registry/benchmark-<t>:<tag>, or the exact
# registry/benchmark-<t>@sha256:... recorded by a previous run set.
$ImageRefs = @{}
if ($ImagesFromRunSet) {
    $mf = Join-Path $ImagesFromRunSet "manifest.json"
    if (-not (Test-Path $mf)) { throw "Run set manifest not found: $mf" }
    $recorded = (Get-Content $mf -Raw | ConvertFrom-Json).images
    foreach ($t in $Targets) {
        $ref = $recorded.$t
        if (-not $ref -or $ref -notmatch '@sha256:[0-9a-f]{64}$') {
            throw "manifest.json of $ImagesFromRunSet has no digest for '$t' (got '$ref')."
        }
        $ImageRefs[$t] = $ref
    }
} else {
    foreach ($t in $Targets) { $ImageRefs[$t] = "${RegistryUrl}/benchmark-${t}:${Tag}" }
}

# Refuse to deploy images that are not in the registry (otherwise pods sit in ImagePullBackOff).
foreach ($t in $Targets) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    try {
        $digest = ((& gcloud artifacts docker images describe $ImageRefs[$t] --format='value(image_summary.digest)' 2>$null) | Out-String).Trim()
    } finally { $ErrorActionPreference = $prev }
    if (-not $digest) {
        throw "Image $($ImageRefs[$t]) not found. Run .\scripts\push-images-gke.ps1 first (or check the tag: gcloud artifacts docker images list $RegistryUrl --include-tags)."
    }
    Write-Host "Image OK: $($ImageRefs[$t]) ($digest)" -ForegroundColor Green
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
    # Immutable tag (git SHA) or digest -> the image that ran is traceable.
    $remoteImage = $ImageRefs[$t]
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

