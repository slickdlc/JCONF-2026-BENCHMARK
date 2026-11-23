# ==============================================================================
# Automated Benchmark Runner (PowerShell for Windows)
# Virtual Threads vs WebFlux vs Platform Threads
# Usage:
#   .\scripts\run-all-benchmarks.ps1                      # Run via Docker Compose (default)
#   .\scripts\run-all-benchmarks.ps1 -Engine k8s          # Run via local Kubernetes (k8s/local)
#   .\scripts\run-all-benchmarks.ps1 -K8s                 # Shortcut for local Kubernetes
#   .\scripts\run-all-benchmarks.ps1 -Target gcp          # Run full cloud suite against GCP / GKE
#   .\scripts\run-all-benchmarks.ps1 -Gcp                 # Shortcut for GCP
# ==============================================================================

param(
    [Parameter()]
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

$Scenarios = @("io-bound", "cpu-bound", "db-pool", "streaming-sse")
$Profiles = @(
    @{ Name = "mvc-platform"; Port = 8081 },
    @{ Name = "mvc-virtual";  Port = 8082 },
    @{ Name = "webflux";      Port = 8083 }
)

if (-not (Test-Path -Path "results")) {
    New-Item -ItemType Directory -Path "results" | Out-Null
}

$loadTestsDir = if ($Target -eq "gcp") { "load-tests/gcp" } else { "load-tests/local" }

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Starting Full Benchmark Suite (Windows PowerShell)" -ForegroundColor Cyan
Write-Host " Engine:      $Engine" -ForegroundColor Cyan
Write-Host " Target Env:  $Target ($loadTestsDir)" -ForegroundColor Cyan
Write-Host " Profiles:    mvc-platform, mvc-virtual, webflux" -ForegroundColor Cyan
Write-Host " Scenarios:   $($Scenarios -join ', ')" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 0. Build all JARs if not yet built (only needed if building locally)
if ($Target -eq "local") {
    Write-Host "Verifying Maven builds..." -ForegroundColor Yellow
    mvn package -DskipTests -q
}

if ($Engine -eq "k8s") {
    if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
        throw "kubectl not found. Please install kubectl to use the k8s engine."
    }

    if ($Target -eq "local") {
        # Build and load images
        $isMinikube = $false
        if (Get-Command minikube -ErrorAction SilentlyContinue) {
            $mkStatus = minikube status 2>&1 | Out-String
            if ($mkStatus -match "Running") { $isMinikube = $true }
        }

        foreach ($p in $Profiles) {
            $imgName = "benchmark-$($p.Name):latest"
            Write-Host "Building Docker image: $imgName..." -ForegroundColor Green
            docker build -t "$imgName" "app-$($p.Name)"
            if ($isMinikube) {
                Write-Host "Loading $imgName into Minikube..." -ForegroundColor Yellow
                minikube image load "$imgName"
            }
        }

        Write-Host "Deploying shared infrastructure to Kubernetes (k8s/local)..." -ForegroundColor Yellow
        kubectl apply -f k8s/local/00-namespace.yaml
        kubectl apply -f k8s/local/01-postgres.yaml
        kubectl apply -f k8s/local/02-wiremock.yaml
        kubectl apply -f k8s/local/03-monitoring.yaml

        Write-Host "Waiting for shared infra rollout in K8s..." -ForegroundColor Yellow
        kubectl rollout status deployment/postgres -n benchmark --timeout=90s
        kubectl rollout status deployment/wiremock -n benchmark --timeout=90s
    } else {
        Write-Host "Running tests against GKE cluster using isolated in-cluster runner (k6-runner)..." -ForegroundColor Cyan
        & "$ScriptDir\run-incluster-benchmarks.ps1"
        exit 0
    }
}
else {
    # 1. Start core infra with Docker Compose
    Write-Host "Starting shared infrastructure via Docker Compose (wiremock, postgres, prometheus, grafana)..." -ForegroundColor Yellow
    docker compose up -d wiremock postgres prometheus grafana

    Write-Host "Waiting 10s for PostgreSQL and WireMock to initialize..." -ForegroundColor Yellow
    Start-Sleep -Seconds 10
}

# 2. Iterate each profile isolated
foreach ($p in $Profiles) {
    $profile = $p.Name
    $port = $p.Port
    $appContainer = "app-$profile"
    $pfProcess = $null

    Write-Host ""
    Write-Host "----------------------------------------------------------" -ForegroundColor Green
    Write-Host " [TESTING PROFILE]: $profile on port $port ($Engine, $Target)" -ForegroundColor Green
    Write-Host "----------------------------------------------------------" -ForegroundColor Green

    try {
        if ($Engine -eq "k8s") {
            if ($Target -eq "local") {
                Write-Host "Deploying $appContainer to Kubernetes (k8s/local)..." -ForegroundColor Green
                kubectl apply -f "k8s/local/app-$profile.yaml"
                kubectl rollout status "deployment/app-$profile" -n benchmark --timeout=120s
            } else {
                Write-Host "Using active deployment for $appContainer in GKE..." -ForegroundColor Green
            }

            Write-Host "Starting port-forward from svc/app-$profile to localhost:$port..." -ForegroundColor Yellow
            $pfProcess = Start-Process -FilePath "kubectl" -ArgumentList "port-forward", "-n", "benchmark", "svc/app-$profile", "${port}:${port}" -PassThru -WindowStyle Hidden
            Start-Sleep -Seconds 2
        }
        else {
            docker compose --profile $profile up -d $appContainer
        }

        # Health check poll until application is UP
        Write-Host "Waiting for $profile to report UP on http://localhost:$port/actuator/health..." -ForegroundColor Yellow
        $ready = $false
        for ($i = 1; $i -le 35; $i++) {
            try {
                $resp = Invoke-RestMethod -Uri "http://localhost:$port/actuator/health" -TimeoutSec 2 -ErrorAction Stop
                if ($resp.status -eq "UP") {
                    $ready = $true
                    Write-Host "$profile is UP and healthy!" -ForegroundColor Green
                    break
                }
            } catch {
                # initializing...
            }
            Start-Sleep -Seconds 2
        }

        if (-not $ready) {
            Write-Host "Warning: Application did not report UP within timeout. Continuing..." -ForegroundColor Yellow
        }

        # JIT warm-up
        Write-Host "Warming up JIT compiler (10 VUs, 5s)..." -ForegroundColor Yellow
        try {
            if (Get-Command k6 -ErrorAction SilentlyContinue) {
                k6 run --vus 10 --duration 5s --env TARGET_URL="http://localhost:$port" "${loadTestsDir}/scenario-io-bound.js" *>$null
            } else {
                if ($Engine -eq "k8s") {
                    docker run --rm --add-host=host.docker.internal:host-gateway -v "${RootDir}/load-tests:/load-tests" grafana/k6 run --vus 10 --duration 5s --env TARGET_URL="http://host.docker.internal:${port}" "/load-tests/$($Target)/scenario-io-bound.js" *>$null
                } else {
                    docker run --rm --network 2026-11-22-slides_default -v "${RootDir}/load-tests:/load-tests" grafana/k6 run --vus 10 --duration 5s --env TARGET_URL="http://app-${profile}:${port}" "/load-tests/$($Target)/scenario-io-bound.js" *>$null
                }
            }
        } catch {
            # ignore warm-up errors
        }

        # Run each scenario
        foreach ($scenario in $Scenarios) {
            # Ensure port-forward is alive and healthy before running scenario
            if ($Engine -eq "k8s") {
                $pfAlive = $false
                try {
                    $testHealth = Invoke-RestMethod -Uri "http://localhost:$port/actuator/health" -TimeoutSec 2 -ErrorAction Stop
                    if ($testHealth.status -eq "UP") { $pfAlive = $true }
                } catch {}

                if (-not $pfAlive) {
                    Write-Host "Re-establishing port-forward to svc/app-$profile on localhost:$port..." -ForegroundColor Yellow
                    if ($pfProcess -and -not $pfProcess.HasExited) {
                        Stop-Process -Id $pfProcess.Id -Force -ErrorAction SilentlyContinue
                    }
                    $pfProcess = Start-Process -FilePath "kubectl" -ArgumentList "port-forward", "-n", "benchmark", "svc/app-$profile", "${port}:${port}" -PassThru -WindowStyle Hidden
                    Start-Sleep -Seconds 3
                }
            }

            Write-Host "  >> Running scenario: $scenario against $profile..." -ForegroundColor White
            $jsonOut = "results/${scenario}-${profile}.json"
            $csvOut = "results/${scenario}-${profile}.csv"

            if (Get-Command k6 -ErrorAction SilentlyContinue) {
                k6 run --env TARGET_URL="http://localhost:$port" --out json="$jsonOut" --out csv="$csvOut" "${loadTestsDir}/scenario-${scenario}.js"
            } else {
                $k6ScriptPath = "/load-tests/$($Target)/scenario-${scenario}.js"
                if ($Engine -eq "k8s") {
                    docker run --rm `
                        --add-host=host.docker.internal:host-gateway `
                        -v "${RootDir}/load-tests:/load-tests" `
                        -v "${RootDir}/results:/results" `
                        grafana/k6 run `
                        --env TARGET_URL="http://host.docker.internal:${port}" `
                        --out json="/results/${scenario}-${profile}.json" `
                        --out csv="/results/${scenario}-${profile}.csv" `
                        "$k6ScriptPath"
                } else {
                    docker run --rm `
                        --network 2026-11-22-slides_default `
                        -v "${RootDir}/load-tests:/load-tests" `
                        -v "${RootDir}/results:/results" `
                        grafana/k6 run `
                        --env TARGET_URL="http://app-${profile}:${port}" `
                        --out json="/results/${scenario}-${profile}.json" `
                        --out csv="/results/${scenario}-${profile}.csv" `
                        "$k6ScriptPath"
                }
            }

            Write-Host "  >> Cooldown 5s..." -ForegroundColor DarkGray
            Start-Sleep -Seconds 5
        }
    }
    finally {
        if ($pfProcess -and -not $pfProcess.HasExited) {
            Write-Host "Stopping kubectl port-forward..." -ForegroundColor DarkGray
            Stop-Process -Id $pfProcess.Id -Force -ErrorAction SilentlyContinue
        }

        if ($Engine -eq "k8s") {
            if ($Target -eq "local") {
                Write-Host "Tearing down app-$profile to isolate next benchmark run..." -ForegroundColor Yellow
                kubectl delete -f "k8s/local/app-$profile.yaml" --ignore-not-found=true | Out-Null
            }
        } else {
            Write-Host "Stopping container $appContainer..." -ForegroundColor Yellow
            docker compose --profile $profile stop $appContainer
        }
    }
}

Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " All benchmarks finished! Results stored in ./results" -ForegroundColor Green
Write-Host " Generating presentation charts with Python..." -ForegroundColor Green
try {
    python scripts/plot_results.py
    Write-Host " Charts ready in ./results/charts" -ForegroundColor Green
} catch {
    Write-Host " Could not generate charts automatically: $_" -ForegroundColor Yellow
}
Write-Host "==========================================================" -ForegroundColor Green
