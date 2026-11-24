# ==============================================================================
# In-Cluster Automated Benchmark Runner (GKE Standard) â€” v2 methodology
#
#  * k6 runs INSIDE the cluster, on the infra node (bench-role=infra).
#  * The SUT runs ALONE on the sut node (bench-role=sut), Guaranteed QoS.
#  * Step 0: validates that WireMock is NOT the bottleneck (aborts otherwise).
#  * N repetitions (-Runs); profile AND scenario order randomised per run.
#  * The SUT pod is restarted before EVERY scenario (no order/JIT carry-over);
#    each k6 scenario has its own warm-up stage, excluded from analysis.
#  * Per scenario it records: k6 summary (per step), raw samples (csv.gz),
#    effective JVM flags, image digest, cgroup cpu.stat (CPU + throttling) of
#    SUT/Postgres/WireMock, and a Prometheus export of server-side metrics.
#
# Usage:
#   .\scripts\run-incluster-benchmarks.ps1                       # full suite, 3 runs
#   .\scripts\run-incluster-benchmarks.ps1 -Runs 1 -SelectedScenarios io-bound
#   .\scripts\run-incluster-benchmarks.ps1 -SelectedProfiles mvc-virtual,mvc-virtual-bulkhead
# Then:  python scripts/analyze_results.py results/runs/<RUNSET>
# ==============================================================================

param(
    [Parameter()]
    [ValidateSet("mvc-platform", "mvc-virtual", "mvc-virtual-bulkhead", "webflux")]
    [string[]]$SelectedProfiles = @("mvc-platform", "mvc-virtual", "mvc-virtual-bulkhead", "webflux"),

    [Parameter()]
    [ValidateSet("io-bound", "cpu-bound", "db-pool", "streaming-sse")]
    [string[]]$SelectedScenarios = @("io-bound", "cpu-bound", "db-pool", "streaming-sse"),

    [Parameter()]
    [ValidateRange(1, 20)]
    [int]$Runs = 3,

    # Bulkhead size for the mvc-virtual-bulkhead profile (Semaphore permits).
    [Parameter()]
    [int]$BulkheadPermits = 50,

    [switch]$SkipDownstreamValidation,

    # Do not write raw per-request samples (only per-step summaries).
    [switch]$NoRawCsv,

    # Random seed for run ordering (logged in the manifest for reproducibility).
    [Parameter()]
    [int]$Seed = (Get-Random -Maximum 1000000)
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
Set-Location $RootDir
$Namespace = "benchmark"


$gcloudBin = "C:\Users\Intel\AppData\Local\Google\Cloud SDK\google-cloud-sdk\bin"
if (Test-Path $gcloudBin) {
    $env:PATH = "$gcloudBin;" + $env:PATH
    $env:CLOUDSDK_PYTHON = "C:\Python312\python.exe"
}

# Profile -> (deployment, port, extra env). mvc-virtual-bulkhead reuses the
# mvc-virtual deployment with the Semaphore bulkhead switched on.
$ProfileDefs = @{
    "mvc-platform"         = @{ Deployment = "app-mvc-platform"; Port = 8081; Env = @{} }
    "mvc-virtual"          = @{ Deployment = "app-mvc-virtual";  Port = 8082; Env = @{ VT_BULKHEAD_MAX_CONCURRENT = "0" } }
    "mvc-virtual-bulkhead" = @{ Deployment = "app-mvc-virtual";  Port = 8082; Env = @{ VT_BULKHEAD_MAX_CONCURRENT = "$BulkheadPermits" } }
    "webflux"              = @{ Deployment = "app-webflux";      Port = 8083; Env = @{} }
}
$AllDeployments = @("app-mvc-platform", "app-mvc-virtual", "app-webflux")
# The bulkhead only exists on /api/aggregate: running it on other scenarios is noise.
$BulkheadScenarios = @("io-bound")

function Invoke-Kubectl {
    # Runs kubectl and throws on non-zero exit (PowerShell does not for native commands).
    $out = & kubectl @args 2>&1
    if ($LASTEXITCODE -ne 0) { throw "kubectl $($args -join ' ') failed: $out" }
    return $out
}

function Get-PodName([string]$selector) {
    return ((& kubectl get pods -n $Namespace -l $selector --field-selector=status.phase=Running `
        -o jsonpath='{.items[0].metadata.name}') | Out-String).Trim()
}

function Get-CpuStat([string]$pod) {
    # cgroup v2 cpu.stat (usage_usec, nr_throttled, throttled_usec). Falls back to v1.
    $raw = & kubectl exec -n $Namespace $pod -- sh -c "cat /sys/fs/cgroup/cpu.stat 2>/dev/null || cat /sys/fs/cgroup/cpu,cpuacct/cpu.stat /sys/fs/cgroup/cpu,cpuacct/cpuacct.usage 2>/dev/null" 2>$null
    $stat = @{}
    foreach ($line in ($raw -split "`n")) {
        $parts = $line.Trim() -split '\s+'
        if ($parts.Count -eq 2) { $stat[$parts[0]] = [double]$parts[1] }
        elseif ($parts.Count -eq 1 -and $parts[0] -match '^\d+$') { $stat["usage_usec"] = [double]$parts[0] / 1000 }
    }
    return $stat
}

function Get-CpuDelta($before, $after, [double]$seconds) {
    $d = @{}
    foreach ($k in @("usage_usec", "nr_throttled", "throttled_usec", "nr_periods")) {
        if ($before.ContainsKey($k) -and $after.ContainsKey($k)) { $d[$k] = $after[$k] - $before[$k] }
    }
    if ($d.ContainsKey("usage_usec") -and $seconds -gt 0) {
        $d["avg_cores"] = [math]::Round($d["usage_usec"] / 1e6 / $seconds, 3)
    }
    if ($d.ContainsKey("throttled_usec")) { $d["throttled_s"] = [math]::Round($d["throttled_usec"] / 1e6, 3) }
    return $d
}


function Export-Prometheus([string]$k6Pod, [double]$startEpoch, [double]$endEpoch, [string]$app, [string]$outFile) {
    # Server-side metrics over the scenario window (5 s resolution), fetched from inside the cluster.
    $queries = [ordered]@{
        "process_cpu_usage"     = "process_cpu_usage{application=`"$app`"}"
        "jvm_threads_live"      = "jvm_threads_live_threads{application=`"$app`"}"
        "jvm_heap_used_bytes"   = "sum(jvm_memory_used_bytes{application=`"$app`",area=`"heap`"})"
        "gc_pause_seconds_rate" = "sum(rate(jvm_gc_pause_seconds_sum{application=`"$app`"}[15s]))"
        "hikari_active"         = "hikaricp_connections_active{application=`"$app`"}"
        "hikari_pending"        = "hikaricp_connections_pending{application=`"$app`"}"
        "r2dbc_acquired"        = "r2dbc_pool_acquired_connections{application=`"$app`"}"
        "r2dbc_pending"         = "r2dbc_pool_pending_connections{application=`"$app`"}"
        "tomcat_threads_busy"   = "tomcat_threads_busy_threads{application=`"$app`"}"
        # Loom observability (micrometer-java21, present in ALL variants)
        "vt_pinned_rate"        = "sum(rate(jvm_threads_virtual_pinned_seconds_count{application=`"$app`"}[15s]))"
        "vt_pinned_seconds"     = "sum(rate(jvm_threads_virtual_pinned_seconds_sum{application=`"$app`"}[15s]))"
        "vt_live"               = "sum(jvm_threads_virtual_live_threads{application=`"$app`"}) by (scheduling_status)"
        "vt_carriers"           = "jvm_threads_virtual_pool_size_threads{application=`"$app`"}"
        "http_server_rps"       = "sum(rate(http_server_requests_seconds_count{application=`"$app`",uri=~`"/api/.*`"}[15s])) by (status)"
    }
    $result = [ordered]@{}
    foreach ($name in $queries.Keys) {
        $q = [uri]::EscapeDataString($queries[$name])
        $url = "http://prometheus:9090/api/v1/query_range?query=$q&start=$([int64]$startEpoch)&end=$([int64]$endEpoch)&step=5"
        $json = & kubectl exec -n $Namespace $k6Pod -- wget -qO- --timeout=10 "$url" 2>$null
        if ($LASTEXITCODE -eq 0 -and $json) {
            try { $result[$name] = ($json | Out-String | ConvertFrom-Json).data.result } catch { $result[$name] = $null }
        }
    }
    $result | ConvertTo-Json -Depth 8 -Compress | Set-Content -Path $outFile -Encoding UTF8
}

function Set-SutProfile([string]$benchProfile) {
    $def = $ProfileDefs[$benchProfile]
    foreach ($d in $AllDeployments | Where-Object { $_ -ne $def.Deployment }) {
        Invoke-Kubectl scale deployment $d --replicas=0 -n $Namespace | Out-Null
        # kubectl wait --for=delete does not work for Pending pods (never scheduled).
        # Poll until no pods of that deployment exist in any phase.
        for ($w = 0; $w -lt 60; $w++) {
            $remaining = @((& kubectl get pods -n $Namespace -l "app=$d" -o name 2>$null) | Where-Object { $_ })
            if ($remaining.Count -eq 0) { break }
            Start-Sleep -Seconds 2
        }
    }
    $envArgs = @()
    foreach ($k in $def.Env.Keys) { $envArgs += "$k=$($def.Env[$k])" }
    if ($envArgs.Count -gt 0) {
        Invoke-Kubectl set env "deployment/$($def.Deployment)" -n $Namespace @envArgs | Out-Null
    }
    Invoke-Kubectl scale deployment $def.Deployment --replicas=1 -n $Namespace | Out-Null
    Invoke-Kubectl rollout restart "deployment/$($def.Deployment)" -n $Namespace | Out-Null
    Invoke-Kubectl rollout status "deployment/$($def.Deployment)" -n $Namespace --timeout=300s | Out-Null
    # Wait until one Running pod AND an EndpointSlice IP exists (readiness probe passed).
    # EndpointSlices replaced v1 Endpoints in GKE 1.33+ (v1 Endpoints still works but logs a warning
    # that PowerShell 5 ErrorActionPreference=Stop interprets as a terminating error).
    for ($i = 0; $i -lt 90; $i++) {
        $pods = @((& kubectl get pods -n $Namespace -l "app=$($def.Deployment)" --field-selector=status.phase=Running -o name 2>$null) | Where-Object { $_ })
        $ep   = (& kubectl get endpointslices -n $Namespace -l "kubernetes.io/service-name=$($def.Deployment)" -o jsonpath="{.items[0].endpoints[0].addresses[0]}" 2>$null | Out-String).Trim()
        if ($pods.Count -eq 1 -and $ep) { break }
        Start-Sleep -Seconds 2
    }
}

function Wait-Healthy([string]$k6Pod, [string]$appName) {
    # kubectl wait writes nothing to stderr on success/timeout -> no PS5 NativeCommandError.
    # containerStatuses[0].ready = "true" once readinessProbe passes.
    for ($i = 0; $i -lt 90; $i++) {
        $pod = (& kubectl get pods -n $Namespace -l "app=$appName" --field-selector=status.phase=Running -o jsonpath="{.items[0].metadata.name}" 2>$null | Out-String).Trim()
        if ($pod) {
            $ready = (& kubectl get pod $pod -n $Namespace -o jsonpath="{.status.containerStatuses[0].ready}" 2>$null | Out-String).Trim()
            if ($ready -eq "true") { return $true }
        }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Invoke-K6([string]$k6Pod, [string]$script, [string]$remoteBase, [hashtable]$envVars) {
    $k6Args = @("exec", "-n", $Namespace, $k6Pod, "--", "k6", "run", "--quiet", "--no-color")
    foreach ($k in $envVars.Keys) { $k6Args += @("--env", "$k=$($envVars[$k])") }
    if (-not $NoRawCsv) { $k6Args += @("--out", "csv=$remoteBase.csv.gz") }
    $k6Args += "/load-tests/$script"
    & kubectl @k6Args
    # k6 exit code 99 = thresholds crossed; our thresholds are dummies, so only real errors matter.
    return $LASTEXITCODE
}


# ==============================================================================
# 0. Pre-flight
# ==============================================================================
$RunSet = Get-Date -Format "yyyyMMdd-HHmmss"
$LocalRunDir = Join-Path "results/runs" $RunSet
New-Item -ItemType Directory -Path $LocalRunDir -Force | Out-Null
$RemoteDir = "/results/$RunSet"

$gitSha = ((& git rev-parse --short HEAD 2>$null) | Out-String).Trim()
$gitDirty = [bool]((& git status --porcelain 2>$null) | Out-String).Trim()

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " In-Cluster GKE Benchmark Runner v2" -ForegroundColor Cyan
Write-Host " RunSet:    $RunSet   (git $gitSha$(if ($gitDirty) { ' DIRTY' }))" -ForegroundColor Cyan
Write-Host " Profiles:  $($SelectedProfiles -join ', ')" -ForegroundColor Cyan
Write-Host " Scenarios: $($SelectedScenarios -join ', ')" -ForegroundColor Cyan
Write-Host " Runs:      $Runs   Seed: $Seed" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
if ($gitDirty) {
    Write-Host "WARNING: working tree has uncommitted changes. Results will not map to a commit." -ForegroundColor Yellow
}

# Node isolation is a hard requirement (see scripts/deploy-gke.*).
$sutNodes = (& kubectl get nodes -l bench-role=sut -o name | Measure-Object).Count
$infraNodes = (& kubectl get nodes -l bench-role=infra -o name | Measure-Object).Count
if ($sutNodes -lt 1 -or $infraNodes -lt 1) {
    throw "Nodes are not labelled. Run scripts/deploy-gke.ps1 first (labels bench-role=sut / bench-role=infra)."
}

Write-Host "Updating k6-scripts ConfigMap from load-tests/gcp/..." -ForegroundColor Yellow
& kubectl create configmap k6-scripts --from-file=load-tests/gcp/ -n $Namespace --dry-run=client -o yaml | kubectl apply -f - | Out-Null
Invoke-Kubectl apply -f k8s/gcp/04-k6-runner.yaml | Out-Null
# Restart so the pod mounts the fresh ConfigMap immediately (no kubelet sync delay).
# (strategy: Recreate — the infra node has no room for a surge pod.)
Invoke-Kubectl rollout restart deployment/k6-runner -n $Namespace | Out-Null
Invoke-Kubectl rollout status deployment/k6-runner -n $Namespace --timeout=300s | Out-Null
# Wait until exactly ONE k6 pod remains (old one fully terminated) and it is Running.
for ($i = 0; $i -lt 60; $i++) {
    $k6Pods = @((& kubectl get pods -n $Namespace -l app=k6-runner -o name) | Where-Object { $_ })
    $k6Pod = Get-PodName "app=k6-runner"
    if ($k6Pods.Count -eq 1 -and $k6Pod) { break }
    Start-Sleep -Seconds 2
}
if (-not $k6Pod) { throw "k6-runner pod not found in namespace $Namespace." }
& kubectl exec -n $Namespace $k6Pod -- mkdir -p $RemoteDir | Out-Null
Write-Host "k6-runner pod: $k6Pod" -ForegroundColor Green

$manifest = [ordered]@{
    runset = $RunSet; git_sha = $gitSha; git_dirty = $gitDirty; seed = $Seed; runs = $Runs
    profiles = $SelectedProfiles; scenarios = $SelectedScenarios; bulkhead_permits = $BulkheadPermits
    started_at = (Get-Date).ToString("o")
    nodes = ((& kubectl get nodes -L bench-role,node.kubernetes.io/instance-type -o wide) | Out-String)
    # Control plane / kubelet versions: must be identical across all executions.
    k8s_versions = ((& kubectl version -o json 2>$null) | Out-String)
    k6_version = ((& kubectl exec -n $Namespace $k6Pod -- k6 version 2>$null) | Out-String).Trim()
    images = [ordered]@{}
    executions = @()
}

# ==============================================================================
# 1. Downstream validation (WireMock must NOT be the bottleneck)
# ==============================================================================
if (-not $SkipDownstreamValidation -and ($SelectedScenarios -contains "io-bound")) {
    Write-Host "`n[0] Validating downstream capacity (WireMock) ..." -ForegroundColor Cyan
    foreach ($d in $AllDeployments) { Invoke-Kubectl scale deployment $d --replicas=0 -n $Namespace | Out-Null }
    $base = "$RemoteDir/downstream-validation"
    $rc = Invoke-K6 $k6Pod "scenario-downstream-validation.js" $base @{
        TARGET_URL = "http://wiremock:8080"; PROFILE = "wiremock"; RUN_ID = "0"
        SUMMARY_PATH = "$base-summary.json"; STEP_DURATION = "30s"
    }
    & kubectl cp "${Namespace}/${k6Pod}:$base-summary.json" (Join-Path $LocalRunDir "downstream-validation-summary.json") | Out-Null
    & python scripts/analyze_results.py --validate-downstream (Join-Path $LocalRunDir "downstream-validation-summary.json")
    if ($LASTEXITCODE -ne 0) {
        throw "Downstream validation FAILED: WireMock adds queueing at the required load. Fix 02-wiremock.yaml (CPU/threads) before benchmarking. Use -SkipDownstreamValidation only for debugging."
    }
}


# ==============================================================================
# 2. Benchmark loop: runs x (randomised profiles) x (randomised scenarios)
# ==============================================================================
$rng = New-Object System.Random($Seed)
function Shuffle([object[]]$items) { return $items | Sort-Object { $rng.Next() } }

$pgPod = Get-PodName "app=postgres"
$wmPod = Get-PodName "app=wiremock"

for ($run = 1; $run -le $Runs; $run++) {
    foreach ($benchProfile in (Shuffle $SelectedProfiles)) {
        $def = $ProfileDefs[$benchProfile]
        $scenarios = $SelectedScenarios
        if ($benchProfile -eq "mvc-virtual-bulkhead") {
            $scenarios = $SelectedScenarios | Where-Object { $BulkheadScenarios -contains $_ }
        }
        foreach ($scenario in (Shuffle $scenarios)) {
            Write-Host "`n=== run $run/$Runs | $benchProfile | $scenario ===" -ForegroundColor Green
            Set-SutProfile $benchProfile
            $url = "http://$($def.Deployment):$($def.Port)"
            if (-not (Wait-Healthy $k6Pod $def.Deployment)) { throw "$benchProfile did not become healthy." }

            $sutPod = Get-PodName "app=$($def.Deployment)"
            $tag = "$scenario-$benchProfile-run$run"
            $base = "$RemoteDir/$tag"
            $localBase = Join-Path $LocalRunDir $tag

            # Provenance: exact image digest + effective JVM flags of THIS pod.
            $imageId = ((& kubectl get pod $sutPod -n $Namespace -o jsonpath='{.status.containerStatuses[0].imageID}') | Out-String).Trim()
            $manifest.images[$benchProfile] = $imageId
            # -XX:+PrintCommandLineFlags (set in the manifests) prints the EFFECTIVE
            # ergonomic flags of the running JVM (GC, MaxHeapSize, ActiveProcessorCount).
            & kubectl logs $sutPod -n $Namespace 2>$null | Select-String -Pattern '^-XX:' |
                ForEach-Object { $_.Line } | Set-Content "$localBase-jvmflags.txt" -Encoding UTF8

            $cpuBefore = @{ sut = Get-CpuStat $sutPod; postgres = Get-CpuStat $pgPod; wiremock = Get-CpuStat $wmPod }
            $t0 = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

            $rc = Invoke-K6 $k6Pod "scenario-$scenario.js" $base @{
                TARGET_URL = $url; PROFILE = $benchProfile; RUN_ID = "$run"
                SUMMARY_PATH = "$base-summary.json"; GIT_SHA = $gitSha; IMAGE = $imageId
            }

            $t1 = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            $cpuAfter = @{ sut = Get-CpuStat $sutPod; postgres = Get-CpuStat $pgPod; wiremock = Get-CpuStat $wmPod }
            $cpu = [ordered]@{}
            foreach ($k in $cpuBefore.Keys) { $cpu[$k] = Get-CpuDelta $cpuBefore[$k] $cpuAfter[$k] ($t1 - $t0) }
            $cpu | ConvertTo-Json -Depth 4 | Set-Content "$localBase-cpu.json" -Encoding UTF8

            # Restarts / OOMKills during the scenario invalidate it.
            $restarts = ((& kubectl get pod $sutPod -n $Namespace -o jsonpath='{.status.containerStatuses[0].restartCount}') | Out-String).Trim()

            Start-Sleep -Seconds 10  # let Prometheus scrape the tail
            Export-Prometheus $k6Pod $t0 ($t1 + 10) "benchmark-$($benchProfile -replace '-bulkhead','')" "$localBase-prometheus.json"
            & kubectl logs $sutPod -n $Namespace --tail=2000 2>$null | Set-Content "$localBase-app.log" -Encoding UTF8

            & kubectl cp "${Namespace}/${k6Pod}:$base-summary.json" "$localBase-summary.json" | Out-Null
            if (-not $NoRawCsv) {
                & kubectl cp "${Namespace}/${k6Pod}:$base.csv.gz" "$localBase.csv.gz" | Out-Null
                & kubectl exec -n $Namespace $k6Pod -- rm -f "$base.csv.gz" | Out-Null  # keep emptyDir small
            }

            $manifest.executions += [ordered]@{
                run = $run; profile = $benchProfile; scenario = $scenario; pod = $sutPod; image = $imageId
                k6_exit = $rc; restarts = $restarts; start = $t0; end = $t1
            }
            $manifest | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $LocalRunDir "manifest.json") -Encoding UTF8
            Write-Host "  -> done (k6 exit=$rc, restarts=$restarts, sut cpu=$($cpu.sut.avg_cores) cores, throttled=$($cpu.sut.throttled_s)s, pg cpu=$($cpu.postgres.avg_cores))" -ForegroundColor DarkGray
        }
    }
}

# ==============================================================================
# 3. Restore + analyse
# ==============================================================================
Invoke-Kubectl set env deployment/app-mvc-virtual -n $Namespace VT_BULKHEAD_MAX_CONCURRENT=0 | Out-Null
foreach ($d in $AllDeployments) { Invoke-Kubectl scale deployment $d --replicas=0 -n $Namespace | Out-Null }
$manifest.finished_at = (Get-Date).ToString("o")
$manifest | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $LocalRunDir "manifest.json") -Encoding UTF8

Write-Host "`nAll runs finished. Analysing $LocalRunDir ..." -ForegroundColor Green
& python scripts/analyze_results.py $LocalRunDir
Write-Host "Report: $LocalRunDir/report.md  |  Charts: $LocalRunDir/charts/" -ForegroundColor Green

