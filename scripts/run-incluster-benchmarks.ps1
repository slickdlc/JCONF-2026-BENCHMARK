# ==============================================================================
# In-Cluster Automated Benchmark Runner (GKE Standard)
# Eliminates WAN latency and port-forward bottlenecks by running k6 directly
# inside the GKE cluster network, with strict pod isolation (noisy neighbor free).
# ==============================================================================

param(
    [Parameter()]
    [string[]]$SelectedProfiles = @("mvc-platform", "mvc-virtual", "webflux"),

    [Parameter()]
    [string[]]$SelectedScenarios = @("io-bound", "cpu-bound", "db-pool", "streaming-sse")
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

$gcloudBin = "C:\Users\Intel\AppData\Local\Google\Cloud SDK\google-cloud-sdk\bin"
if (Test-Path $gcloudBin) {
    $env:PATH = "$gcloudBin;" + $env:PATH
    $env:CLOUDSDK_PYTHON = "C:\Python312\python.exe"
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " In-Cluster GKE Benchmark Runner (Zero-WAN, Fully Isolated)" -ForegroundColor Cyan
Write-Host " Profiles:  $($SelectedProfiles -join ', ')" -ForegroundColor Cyan
Write-Host " Scenarios: $($SelectedScenarios -join ', ')" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Ensure k6-scripts configmap and k6-runner deployment exist
Write-Host "Updating k6-scripts ConfigMap from load-tests/gcp/..." -ForegroundColor Yellow
kubectl create configmap k6-scripts --from-file=load-tests/gcp/ -n benchmark --dry-run=client -o yaml | kubectl apply -f - | Out-Null

Write-Host "Ensuring k6-runner is deployed in GKE..." -ForegroundColor Yellow
kubectl apply -f k8s/gcp/04-k6-runner.yaml | Out-Null
kubectl rollout status deployment/k6-runner -n benchmark --timeout=90s | Out-Null

$k6Pod = (kubectl get pods -n benchmark -l app=k6-runner -o jsonpath='{.items[0].metadata.name}').Trim()
if (-not $k6Pod) {
    throw "k6-runner pod not found in namespace benchmark."
}
Write-Host "k6-runner pod is ready: $k6Pod" -ForegroundColor Green

# Ensure /results directory exists and clean old in-cluster results
kubectl exec -n benchmark $k6Pod -- sh -c "mkdir -p /results && rm -f /results/*.csv /results/*.json" | Out-Null

# Backup previous local results if present
if (Test-Path "results") {
    $hasFiles = Get-ChildItem results -Filter "*.csv" -ErrorAction SilentlyContinue
    if ($hasFiles) {
        $backupDir = "results/backup-wan-portforward"
        if (-not (Test-Path $backupDir)) {
            New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
            Copy-Item "results/*.csv" $backupDir -Force -ErrorAction SilentlyContinue
            Copy-Item "results/*.json" $backupDir -Force -ErrorAction SilentlyContinue
            if (Test-Path "results/charts") {
                Copy-Item "results/charts" "$backupDir/charts" -Recurse -Force -ErrorAction SilentlyContinue
            }
            Write-Host "Backed up previous WAN/port-forward results to $backupDir" -ForegroundColor DarkGray
        }
    }
} else {
    New-Item -ItemType Directory -Path "results" | Out-Null
}

$AllProfiles = @(
    @{ Name = "mvc-platform"; Port = 8081 },
    @{ Name = "mvc-virtual";  Port = 8082 },
    @{ Name = "webflux";      Port = 8083 }
)

# 2. Iterate each profile with strict isolation
foreach ($p in $AllProfiles) {
    $profile = $p.Name
    if ($SelectedProfiles -notcontains $profile) {
        continue
    }
    $port = $p.Port

    Write-Host ""
    Write-Host "==========================================================" -ForegroundColor Green
    Write-Host " [ISOLATED BENCHMARK]: $profile (Cluster Internal)" -ForegroundColor Green
    Write-Host "==========================================================" -ForegroundColor Green

    # Scale DOWN all other profiles to 0 replicas to eliminate noisy neighbor
    $others = $AllProfiles | Where-Object { $_.Name -ne $profile }
    foreach ($other in $others) {
        Write-Host "  -> Isolating: Scaling down app-$($other.Name) to 0..." -ForegroundColor Yellow
        kubectl scale deployment "app-$($other.Name)" --replicas=0 -n benchmark | Out-Null
    }

    # Scale UP active profile to 1 replica
    Write-Host "  -> Scaling up active target app-$profile to 1..." -ForegroundColor Yellow
    kubectl scale deployment "app-$profile" --replicas=1 -n benchmark | Out-Null
    kubectl rollout status "deployment/app-$profile" -n benchmark --timeout=120s | Out-Null

    # Wait for Actuator health check directly from k6-runner
    Write-Host "  -> Verifying health on http://app-${profile}:${port}/actuator/health..." -ForegroundColor Yellow
    $healthy = $false
    for ($i = 1; $i -le 30; $i++) {
        $healthOut = kubectl exec -n benchmark $k6Pod -- wget -qO- --timeout=2 "http://app-${profile}:${port}/actuator/health" 2>&1 | Out-String
        if ($healthOut -match '"status":"UP"') {
            $healthy = $true
            Write-Host "  -> app-$profile is UP and healthy!" -ForegroundColor Green
            break
        }
        Start-Sleep -Seconds 2
    }

    if (-not $healthy) {
        Write-Host "  -> WARNING: app-$profile did not report UP in time, continuing anyway..." -ForegroundColor Yellow
    }

    # Warmup JIT inside cluster (10 VUs, 10s)
    Write-Host "  -> Warming up JIT compiler inside GKE (10 VUs, 10s)..." -ForegroundColor Yellow
    kubectl exec -n benchmark $k6Pod -- k6 run --vus 10 --duration 10s --env TARGET_URL="http://app-${profile}:${port}" /load-tests/scenario-io-bound.js *>$null

    # Run each scenario
    foreach ($scenario in $SelectedScenarios) {
        Write-Host ""
        Write-Host "  >> Running scenario: $scenario against $profile inside cluster..." -ForegroundColor Cyan
        
        $csvPath = "/results/${scenario}-${profile}.csv"
        $jsonPath = "/results/${scenario}-${profile}.json"

        # Execute k6 inside the cluster pod
        kubectl exec -n benchmark $k6Pod -- k6 run `
            --env TARGET_URL="http://app-${profile}:${port}" `
            --out csv="$csvPath" `
            --out json="$jsonPath" `
            "/load-tests/scenario-${scenario}.js"

        Write-Host "  >> Completed scenario: $scenario for $profile. Cooldown 10s..." -ForegroundColor DarkGray
        Start-Sleep -Seconds 10
    }

    # Scale down active profile to 0 before moving to next
    Write-Host "  -> Finished testing $profile. Scaling down to 0..." -ForegroundColor Yellow
    kubectl scale deployment "app-$profile" --replicas=0 -n benchmark | Out-Null
    Start-Sleep -Seconds 5
}

# 3. Restore all deployments to 1 replica
Write-Host ""
Write-Host "Restoring all application deployments to 1 replica..." -ForegroundColor Yellow
kubectl scale deployment app-mvc-platform app-mvc-virtual app-webflux --replicas=1 -n benchmark | Out-Null

# 4. Copy results from k6-runner pod to local results/
Write-Host "Copying benchmark results from k6-runner pod to ./results..." -ForegroundColor Green
kubectl cp "benchmark/${k6Pod}:/results" "./results"

Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " In-cluster benchmarks complete! Generating charts..." -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green

try {
    python scripts/plot_results.py
    Write-Host "Charts generated in ./results/charts" -ForegroundColor Green
} catch {
    Write-Host "Could not generate charts: $_" -ForegroundColor Yellow
}

try {
    python scripts/summarize_results.py
} catch {
    Write-Host "Could not generate summary table: $_" -ForegroundColor Yellow
}

Write-Host "Done!" -ForegroundColor Green

