#!/usr/bin/env bash
# ==============================================================================
# In-Cluster Automated Benchmark Runner (GKE Standard)
# Eliminates WAN latency and port-forward bottlenecks by running k6 directly
# inside the GKE cluster network, with strict pod isolation (noisy neighbor free).
# ==============================================================================
#
# v2 methodology (same as run-incluster-benchmarks.ps1, which is the reference):
#   node isolation, downstream validation, N randomised runs, SUT restart per
#   scenario, per-step summaries, cgroup CPU/throttling capture, image digest.
#
# Env overrides:
#   RUNS=3  PROFILES="mvc-platform mvc-virtual mvc-virtual-bulkhead webflux"
#   SCENARIOS="io-bound cpu-bound db-pool streaming-sse"  BULKHEAD_PERMITS=50
#   SKIP_DOWNSTREAM_VALIDATION=1  NO_RAW_CSV=1
# Then: python3 scripts/analyze_results.py results/runs/<RUNSET>

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

NS=benchmark
RUNS="${RUNS:-3}"
read -r -a PROFILES <<< "${PROFILES:-mvc-platform mvc-virtual mvc-virtual-bulkhead webflux}"
read -r -a SCENARIOS <<< "${SCENARIOS:-io-bound cpu-bound db-pool streaming-sse}"
BULKHEAD_PERMITS="${BULKHEAD_PERMITS:-50}"
RUNSET="$(date +%Y%m%d-%H%M%S)"
LOCAL_DIR="results/runs/${RUNSET}"
REMOTE_DIR="/results/${RUNSET}"
GIT_SHA="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
mkdir -p "${LOCAL_DIR}"

deployment_of() { case "$1" in mvc-platform) echo app-mvc-platform;; mvc-virtual*) echo app-mvc-virtual;; webflux) echo app-webflux;; esac; }
port_of()       { case "$1" in mvc-platform) echo 8081;; mvc-virtual*) echo 8082;; webflux) echo 8083;; esac; }
pod_of()        { kubectl get pods -n "$NS" -l "app=$1" --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}'; }
cpu_stat()      { kubectl exec -n "$NS" "$1" -- sh -c 'cat /sys/fs/cgroup/cpu.stat 2>/dev/null' 2>/dev/null | tr '\n' ' ' || true; }

echo "=========================================================="
echo " In-Cluster GKE Benchmark Runner v2 | runset ${RUNSET} | git ${GIT_SHA}"
echo " profiles: ${PROFILES[*]} | scenarios: ${SCENARIOS[*]} | runs: ${RUNS}"
echo "=========================================================="

if [[ -z "$(kubectl get nodes -l bench-role=sut -o name)" || -z "$(kubectl get nodes -l bench-role=infra -o name)" ]]; then
  echo "Nodes not labelled bench-role=sut/infra. Run scripts/deploy-gke.sh first." >&2; exit 1
fi

kubectl create configmap k6-scripts --from-file=load-tests/gcp/ -n "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl apply -f k8s/gcp/04-k6-runner.yaml >/dev/null
# (strategy: Recreate — the infra node has no room for a surge pod.)
kubectl rollout restart deployment/k6-runner -n "$NS" >/dev/null
kubectl rollout status deployment/k6-runner -n "$NS" --timeout=300s >/dev/null
for _ in $(seq 1 60); do
  [[ "$(kubectl get pods -n "$NS" -l app=k6-runner -o name | wc -l)" -eq 1 ]] && break; sleep 2
done
K6_POD="$(pod_of k6-runner)"
kubectl exec -n "$NS" "$K6_POD" -- mkdir -p "$REMOTE_DIR"

k6_run() { # script remote_base KEY=VALUE...
  local script="$1" base="$2"; shift 2
  local args=(exec -n "$NS" "$K6_POD" -- k6 run --quiet --no-color)
  for kv in "$@"; do args+=(--env "$kv"); done
  if [[ -z "${NO_RAW_CSV:-}" ]]; then args+=(--out "csv=${base}.csv.gz"); fi
  kubectl "${args[@]}" "/load-tests/${script}" || true
}

# 1. Downstream validation: WireMock must not be the bottleneck.
if [[ -z "${SKIP_DOWNSTREAM_VALIDATION:-}" && " ${SCENARIOS[*]} " == *" io-bound "* ]]; then
  echo "[0] Validating WireMock capacity..."
  kubectl scale deployment app-mvc-platform app-mvc-virtual app-webflux --replicas=0 -n "$NS" >/dev/null
  base="${REMOTE_DIR}/downstream-validation"
  k6_run scenario-downstream-validation.js "$base" TARGET_URL=http://wiremock:8080 PROFILE=wiremock \
    SUMMARY_PATH="${base}-summary.json" STEP_DURATION=30s
  kubectl cp "${NS}/${K6_POD}:${base}-summary.json" "${LOCAL_DIR}/downstream-validation-summary.json" >/dev/null
  python3 scripts/analyze_results.py --validate-downstream "${LOCAL_DIR}/downstream-validation-summary.json" \
    || { echo "Downstream validation FAILED - fix WireMock before benchmarking." >&2; exit 1; }
fi



PG_POD="$(pod_of postgres)"; WM_POD="$(pod_of wiremock)"

# 2. Benchmark loop: runs x shuffled profiles x shuffled scenarios, fresh JVM each time.
for RUN in $(seq 1 "$RUNS"); do
  for P in $(printf '%s\n' "${PROFILES[@]}" | shuf); do
    DEP="$(deployment_of "$P")"; PORT="$(port_of "$P")"
    for S in $(printf '%s\n' "${SCENARIOS[@]}" | shuf); do
      if [[ "$P" == "mvc-virtual-bulkhead" && "$S" != "io-bound" ]]; then continue; fi
      echo ""; echo "=== run ${RUN}/${RUNS} | ${P} | ${S} ==="
      for D in app-mvc-platform app-mvc-virtual app-webflux; do
        [[ "$D" == "$DEP" ]] && continue
        kubectl scale deployment "$D" --replicas=0 -n "$NS" >/dev/null
        kubectl wait --for=delete pod -l "app=$D" -n "$NS" --timeout=90s >/dev/null 2>&1 || true
      done
      if [[ "$DEP" == "app-mvc-virtual" ]]; then
        BH=0; if [[ "$P" == "mvc-virtual-bulkhead" ]]; then BH="$BULKHEAD_PERMITS"; fi
        kubectl set env deployment/app-mvc-virtual -n "$NS" VT_BULKHEAD_MAX_CONCURRENT="$BH" >/dev/null
      fi
      kubectl scale deployment "$DEP" --replicas=1 -n "$NS" >/dev/null
      kubectl rollout restart "deployment/$DEP" -n "$NS" >/dev/null
      kubectl rollout status "deployment/$DEP" -n "$NS" --timeout=180s >/dev/null
      for _ in $(seq 1 45); do
        [[ "$(kubectl get pods -n "$NS" -l "app=$DEP" -o name | wc -l)" -eq 1 ]] && break; sleep 2
      done
      URL="http://${DEP}:${PORT}"
      for _ in $(seq 1 60); do
        kubectl exec -n "$NS" "$K6_POD" -- wget -qO- --timeout=2 "${URL}/actuator/health" 2>/dev/null | grep -q '"status":"UP"' && break
        sleep 2
      done

      SUT_POD="$(pod_of "$DEP")"
      TAG="${S}-${P}-run${RUN}"; BASE="${REMOTE_DIR}/${TAG}"; LB="${LOCAL_DIR}/${TAG}"
      IMAGE="$(kubectl get pod "$SUT_POD" -n "$NS" -o jsonpath='{.status.containerStatuses[0].imageID}')"
      kubectl logs "$SUT_POD" -n "$NS" 2>/dev/null | grep -E '^-XX:' > "${LB}-jvmflags.txt" || true
      { echo "before sut: $(cpu_stat "$SUT_POD")"; echo "before postgres: $(cpu_stat "$PG_POD")"
        echo "before wiremock: $(cpu_stat "$WM_POD")"; } > "${LB}-cpu.txt"
      T0=$(date +%s)
      k6_run "scenario-${S}.js" "$BASE" TARGET_URL="$URL" PROFILE="$P" RUN_ID="$RUN" \
        SUMMARY_PATH="${BASE}-summary.json" GIT_SHA="$GIT_SHA" IMAGE="$IMAGE"
      T1=$(date +%s)
      { echo "after sut: $(cpu_stat "$SUT_POD")"; echo "after postgres: $(cpu_stat "$PG_POD")"
        echo "after wiremock: $(cpu_stat "$WM_POD")"; echo "seconds: $((T1 - T0))"; } >> "${LB}-cpu.txt"
      kubectl logs "$SUT_POD" -n "$NS" --tail=2000 > "${LB}-app.log" 2>/dev/null || true
      kubectl cp "${NS}/${K6_POD}:${BASE}-summary.json" "${LB}-summary.json" >/dev/null
      if [[ -z "${NO_RAW_CSV:-}" ]]; then
        kubectl cp "${NS}/${K6_POD}:${BASE}.csv.gz" "${LB}.csv.gz" >/dev/null || true
        kubectl exec -n "$NS" "$K6_POD" -- rm -f "${BASE}.csv.gz"
      fi
      echo "${RUN},${P},${S},${SUT_POD},${IMAGE},${T0},${T1}" >> "${LOCAL_DIR}/executions.csv"
    done
  done
done

# 3. Restore + analyse
kubectl set env deployment/app-mvc-virtual -n "$NS" VT_BULKHEAD_MAX_CONCURRENT=0 >/dev/null
kubectl scale deployment app-mvc-platform app-mvc-virtual app-webflux --replicas=0 -n "$NS" >/dev/null

echo "Analysing ${LOCAL_DIR} ..."
python3 scripts/analyze_results.py "${LOCAL_DIR}"
echo "Report: ${LOCAL_DIR}/report.md | Charts: ${LOCAL_DIR}/charts/"

