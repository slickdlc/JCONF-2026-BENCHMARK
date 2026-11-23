# ==============================================================================
# Run a single scenario against a specific profile (PowerShell)
# Usage:
#   .\scripts\run-single.ps1 mvc-platform io-bound                  # Uses Docker Compose (default)
#   .\scripts\run-single.ps1 mvc-platform io-bound -K8s             # Uses local Kubernetes (k8s/local)
#   .\scripts\run-single.ps1 mvc-virtual io-bound -Target gcp       # Uses GCP / GKE (load-tests/gcp)
#   .\scripts\run-single.ps1 mvc-virtual io-bound -Gcp              # Shortcut for GCP
# ==============================================================================

param(
    [Parameter(Position=0)]
    [ValidateSet("mvc-platform", "mvc-virtual", "webflux")]
    [string]$Profile = "mvc-platform",

    [Parameter(Position=1)]
    [ValidateSet("io-bound", "cpu-bound", "db-pool", "streaming-sse")]
    [string]$Scenario = "io-bound",

    [Parameter(Position=2)]
    [ValidateSet("docker", "k8s")]
    [string]$Engine = "docker",

    [Parameter()]
    [ValidateSet("local", "gcp")]
    [string]$Target = "local",

    [Parameter()]
    [switch]$K8s,

    [Parameter()]
    [switch]$Gcp
)

if ($K8s) { $Engine = "k8s" }
if ($Gcp) { $Target = "gcp"; $Engine = "k8s" }

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir

$toolsDir = Join-Path $RootDir "tools"
if (Test-Path (Join-Path $toolsDir "k6.exe")) {
    $env:PATH = "$toolsDir;" + $env:PATH
}
$gcloudBin = "C:\Users\Intel\AppData\Local\Google\Cloud SDK\google-cloud-sdk\bin"
if (Test-Path $gcloudBin) {
    $env:PATH = "$gcloudBin;" + $env:PATH
    $env:CLOUDSDK_PYTHON = "C:\Python312\python.exe"
}

$PortMap = @{
    "mvc-platform" = 8081
    "mvc-virtual"  = 8082
    "webflux"      = 8083
}
$Port = $PortMap[$Profile]

$loadTestsDir = if ($Target -eq "gcp") { "load-tests/gcp" } else { "load-tests/local" }

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Running Single Benchmark Scenario" -ForegroundColor Cyan
Write-Host " Profile:     $Profile (Port: $Port)" -ForegroundColor Cyan
Write-Host " Scenario:    $Scenario" -ForegroundColor Cyan
Write-Host " Target Env:  $Target ($loadTestsDir)" -ForegroundColor Cyan
Write-Host " Engine:      $Engine" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Build JAR if not yet built (only needed for local execution)
if ($Target -eq "local") {
    $targetJar = "app-$Profile\target\app-$Profile-1.0.0-SNAPSHOT.jar"
    if (-not (Test-Path $targetJar)) {
        Write-Host "Building JAR for $Profile with Maven..." -ForegroundColor Yellow
        mvn package -DskipTests -pl "app-$Profile" -am -q
    }
}

$pfProcess = $null

try {
    if ($Engine -eq "k8s") {
        if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
            throw "kubectl not found. Please install kubectl to use the k8s engine."
        }

        if ($Target -eq "local") {
            # Build Docker image for the target application
            $imageName = "benchmark-$Profile:latest"
            Write-Host "Building Docker image: $imageName..." -ForegroundColor Green
            docker build -t "$imageName" "app-$Profile"

            # Check if Minikube is running and load image if applicable
            if (Get-Command minikube -ErrorAction SilentlyContinue) {
                $mkStatus = minikube status 2>&1 | Out-String
                if ($mkStatus -match "Running") {
                    Write-Host "Minikube detected. Loading $imageName into Minikube cluster..." -ForegroundColor Yellow
                    minikube image load "$imageName"
                }
            }

            # Deploy Kubernetes base infrastructure
            Write-Host "Ensuring K8s base infrastructure (PostgreSQL, WireMock, Monitoring) is deployed from k8s/local..." -ForegroundColor Yellow
            kubectl apply -f k8s/local/00-namespace.yaml
            kubectl apply -f k8s/local/01-postgres.yaml
            kubectl apply -f k8s/local/02-wiremock.yaml
            kubectl apply -f k8s/local/03-monitoring.yaml

            Write-Host "Waiting for PostgreSQL & WireMock rollout in K8s..." -ForegroundColor Yellow
            kubectl rollout status deployment/postgres -n benchmark --timeout=60s
            kubectl rollout status deployment/wiremock -n benchmark --timeout=60s

            # Deploy target app
            Write-Host "Deploying app-$Profile to Kubernetes (k8s/local)..." -ForegroundColor Green
            kubectl apply -f "k8s/local/app-$Profile.yaml"

            Write-Host "Waiting for app-$Profile deployment rollout..." -ForegroundColor Yellow
            kubectl rollout status "deployment/app-$Profile" -n benchmark --timeout=120s
        } else {
            Write-Host "Connecting to existing app-$Profile on GKE cluster..." -ForegroundColor Green
        }

        # Port-forward service to localhost
        Write-Host "Establishing port-forward from svc/app-$Profile to localhost:$Port..." -ForegroundColor Yellow
        $pfProcess = Start-Process -FilePath "kubectl" -ArgumentList "port-forward", "-n", "benchmark", "svc/app-$Profile", "${Port}:${Port}" -PassThru -WindowStyle Hidden
        Start-Sleep -Seconds 2
    }
    else {
        # Docker Compose engine
        Write-Host "Ensuring base infrastructure is running via Docker Compose..." -ForegroundColor Yellow
        docker compose up -d wiremock postgres prometheus grafana

        Write-Host "Building and starting app-$Profile via Docker Compose..." -ForegroundColor Green
        docker compose --profile $Profile up -d --build "app-$Profile"
    }

    # 2. Wait for application to report UP via /actuator/health
    Write-Host "Waiting for application to be ready (polling http://localhost:$Port/actuator/health)..." -ForegroundColor Yellow
    $maxRetries = 35
    $ready = $false
    for ($i = 1; $i -le $maxRetries; $i++) {
        try {
            $response = Invoke-RestMethod -Uri "http://localhost:$Port/actuator/health" -TimeoutSec 2 -ErrorAction Stop
            if ($response.status -eq "UP") {
                $ready = $true
                Write-Host "Application is UP and ready on port $Port!" -ForegroundColor Green
                break
            }
        } catch {
            # initializing...
        }
        Start-Sleep -Seconds 2
    }

    if (-not $ready) {
        Write-Host "Warning: Application did not report UP within $($maxRetries * 2) seconds. Proceeding anyway..." -ForegroundColor Yellow
    }

    # 3. Run benchmark with k6
    if (-not (Test-Path -Path "results")) {
        New-Item -ItemType Directory -Path "results" | Out-Null
    }

    $jsonOut = "results/${Scenario}-${Profile}.json"
    $csvOut = "results/${Scenario}-${Profile}.csv"

    Write-Host "Running k6 test: $Scenario against $Profile on port $Port..." -ForegroundColor Cyan

    if (Get-Command k6 -ErrorAction SilentlyContinue) {
        k6 run --env TARGET_URL="http://localhost:$Port" --out json="$jsonOut" --out csv="$csvOut" "${loadTestsDir}/scenario-${Scenario}.js"
    } else {
        $k6ScriptPath = "/load-tests/$($Target)/scenario-${Scenario}.js"
        if ($Engine -eq "k8s") {
            # Reach localhost from container via host.docker.internal
            docker run --rm `
                --add-host=host.docker.internal:host-gateway `
                -v "${RootDir}/load-tests:/load-tests" `
                -v "${RootDir}/results:/results" `
                grafana/k6 run `
                --env TARGET_URL="http://host.docker.internal:${Port}" `
                --out json="/results/${Scenario}-${Profile}.json" `
                --out csv="/results/${Scenario}-${Profile}.csv" `
                "$k6ScriptPath"
        } else {
            docker run --rm `
                --network 2026-11-22-slides_default `
                -v "${RootDir}/load-tests:/load-tests" `
                -v "${RootDir}/results:/results" `
                grafana/k6 run `
                --env TARGET_URL="http://app-${Profile}:${Port}" `
                --out json="/results/${Scenario}-${Profile}.json" `
                --out csv="/results/${Scenario}-${Profile}.csv" `
                "$k6ScriptPath"
        }
    }

    Write-Host "Done! Results saved in $jsonOut and $csvOut" -ForegroundColor Green
}
finally {
    if ($pfProcess -and -not $pfProcess.HasExited) {
        Write-Host "Closing kubectl port-forward process..." -ForegroundColor DarkGray
        Stop-Process -Id $pfProcess.Id -Force -ErrorAction SilentlyContinue
    }
}
