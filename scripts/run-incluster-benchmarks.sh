#!/usr/bin/env bash
# ==============================================================================
# In-Cluster Automated Benchmark Runner (GKE Standard)
# Eliminates WAN latency and port-forward bottlenecks by running k6 directly
# inside the GKE cluster network, with strict pod isolation (noisy neighbor free).
# ==============================================================================
#
# v3 methodology (same as run-incluster-benchmarks.ps1, which is the reference):
#   node isolation, downstream validation (sized to the planned io-bound steps),
#   N randomised runs, SUT restart per scenario, per-step summaries, cgroup CPU,
#   image digest, restart count + restart timestamps.
#   INCREMENTAL MODE: BASELINE=results/runs/<RUNSET> reuses every VALID step of a
#   previous run set and runs ONLY the missing ones (plan from
#   `analyze_results.py --make-plan`). DRY_RUN=1 prints the plan and exits.
#
# Env overrides:
#   RUNS=3  PROFILES="mvc-platform mvc-virtual mvc-virtual-bulkhead webflux"
#   SCENARIOS="io-bound cpu-bound db-pool streaming-sse"  BULKHEAD_PERMITS=50
#   SKIP_DOWNSTREAM_VALIDATION=1  NO_RAW_CSV=1
#   BASELINE=results/runs/20261124-090229  DRY_RUN=1  ALLOW_IMAGE_CHANGE=1
#   GAPS_ONLY=1   (with BASELINE: only invalidated/missing steps, no new higher steps)
# Then: python3 scripts/analyze_results.py results/runs/<RUNSET>
#       (the baseline is merged automatically: it is recorded in manifest-meta.json)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

NS=benchmark
RUNS="${RUNS:-3}"
read -r -a PROFILES <<< "${PROFILES:-mvc-platform mvc-virtual mvc-virtual-bulkhead webflux}"
read -r -a SCENARIOS <<< "${SCENARIOS:-io-bound cpu-bound db-pool streaming-sse}"
BULKHEAD_PERMITS="${BULKHEAD_PERMITS:-50}"
BASELINE="${BASELINE:-}"
PY="$(command -v python3 || command -v python)"

# Work list: one line per execution "run profile scenario steps warmup"
# (steps/warmup "-" = script defaults from load-tests/gcp/steps.json).
WORK="$(mktemp)"; PLAN_JSON=""
trap 'rm -f "$WORK"' EXIT
if [[ -n "$BASELINE" ]]; then
  [[ -f "${BASELINE}/manifest.json" ]] || { echo "Baseline run set not found: $BASELINE" >&2; exit 1; }
  PLAN_JSON="$(mktemp)"
  "$PY" scripts/analyze_results.py --make-plan "$BASELINE" --runs "$RUNS" \
    --scenarios "$(IFS=,; echo "${SCENARIOS[*]}")" --profiles "$(IFS=,; echo "${PROFILES[*]}")" \
    --plan-out "$PLAN_JSON" ${GAPS_ONLY:+--gaps-only}
  "$PY" - "$PLAN_JSON" > "$WORK" <<'EOF'
import json, sys
for it in json.load(open(sys.argv[1]))["items"]:
    print(it["run"], it["profile"], it["scenario"], ",".join(map(str, it["steps"])), it.get("warmup_rate") or "-")
EOF
else
  for R in $(seq 1 "$RUNS"); do for P in "${PROFILES[@]}"; do for S in "${SCENARIOS[@]}"; do
    [[ "$P" == "mvc-virtual-bulkhead" && "$S" != "io-bound" ]] && continue
    echo "$R $P $S - -" >> "$WORK"
  done; done; done
fi
if [[ -n "${DRY_RUN:-}" ]]; then
  [[ -z "$BASELINE" ]] && cat "$WORK"
  echo "Dry run: $(wc -l < "$WORK") executions planned. Nothing was executed."; exit 0
fi
if [[ ! -s "$WORK" ]]; then echo "Nothing to run: the baseline already covers every planned step."; exit 0; fi

RUNSET="$(date +%Y%m%d-%H%M%S)"
LOCAL_DIR="results/runs/${RUNSET}"
REMOTE_DIR="/results/${RUNSET}"
GIT_SHA="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
mkdir -p "${LOCAL_DIR}"
[[ -n "$PLAN_JSON" ]] && cp "$PLAN_JSON" "${LOCAL_DIR}/plan.json"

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

K6_RC=0
k6_run() { # script remote_base KEY=VALUE...   (exit code in $K6_RC)
  local script="$1" base="$2"; shift 2
  local args=(exec -n "$NS" "$K6_POD" -- k6 run --quiet --no-color)
  for kv in "$@"; do args+=(--env "$kv"); done
  if [[ -z "${NO_RAW_CSV:-}" ]]; then args+=(--out "csv=${base}.csv.gz"); fi
  K6_RC=0; kubectl "${args[@]}" "/load-tests/${script}" || K6_RC=$?
}

steps_of() { # scenario steps_or_dash -> space separated steps
  if [[ "$2" != "-" ]]; then echo "${2//,/ }"; return; fi
  "$PY" -c "import json,sys; print(' '.join(map(str, json.load(open('load-tests/gcp/steps.json'))[sys.argv[1]]['steps'])))" "$1"
}

restart_epochs() { # pod since_epoch -> JSON array of kill/terminate epochs
  "$PY" - "$1" "$2" "$NS" <<'EOF'
import json, subprocess, sys
from datetime import datetime
pod, since, ns = sys.argv[1], int(sys.argv[2]), sys.argv[3]
def ep(ts):
    return int(datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp())
out = []
try:
    p = json.loads(subprocess.run(["kubectl", "get", "pod", pod, "-n", ns, "-o", "json"],
                                  capture_output=True, text=True).stdout)
    fin = p["status"]["containerStatuses"][0].get("lastState", {}).get("terminated", {}).get("finishedAt")
    if fin: out.append(ep(fin))
    ev = json.loads(subprocess.run(["kubectl", "get", "events", "-n", ns, "--field-selector",
                                    f"involvedObject.name={pod},reason=Killing", "-o", "json"],
                                   capture_output=True, text=True).stdout)
    out += [ep(e.get("eventTime") or e.get("firstTimestamp")) for e in ev.get("items", [])
            if e.get("eventTime") or e.get("firstTimestamp")]
except Exception:
    pass
print(json.dumps(sorted({e for e in out if e >= since})))
EOF
}

# 1. Downstream validation: up to 3x the highest io-bound step that will run;
#    io-bound steps above the highest clean WireMock rate are dropped.
MAX_IO=0
while read -r R P S ST W; do
  [[ "$S" == "io-bound" ]] || continue
  for x in $(steps_of "$S" "$ST"); do (( x > MAX_IO )) && MAX_IO=$x; done
done < "$WORK"
DS_MAX_CLEAN=""
if [[ -z "${SKIP_DOWNSTREAM_VALIDATION:-}" && "$MAX_IO" -gt 0 ]]; then
  DS_STEPS=""
  for x in $(steps_of downstream-validation -); do (( x <= 3 * MAX_IO )) && DS_STEPS+="${DS_STEPS:+,}$x"; done
  [[ ",$DS_STEPS," == *",$((3 * MAX_IO)),"* ]] || DS_STEPS+="${DS_STEPS:+,}$((3 * MAX_IO))"
  echo "[0] Validating WireMock capacity up to $((3 * MAX_IO)) rps..."
  kubectl scale deployment app-mvc-platform app-mvc-virtual app-webflux --replicas=0 -n "$NS" >/dev/null
  base="${REMOTE_DIR}/downstream-validation"
  k6_run scenario-downstream-validation.js "$base" TARGET_URL=http://wiremock:8080 PROFILE=wiremock \
    SUMMARY_PATH="${base}-summary.json" STEP_DURATION=30s STEPS="$DS_STEPS"
  kubectl cp "${NS}/${K6_POD}:${base}-summary.json" "${LOCAL_DIR}/downstream-validation-summary.json" >/dev/null
  "$PY" scripts/analyze_results.py --validate-downstream "${LOCAL_DIR}/downstream-validation-summary.json" \
    --max-clean-out "${LOCAL_DIR}/downstream-max-clean.txt" || true
  DS_MAX_CLEAN="$(cat "${LOCAL_DIR}/downstream-max-clean.txt" 2>/dev/null || echo 0)"
  IO_LIMIT=$(( DS_MAX_CLEAN / 3 ))
  if (( IO_LIMIT < 150 )); then
    echo "Downstream validation FAILED: WireMock clean only up to ${DS_MAX_CLEAN} rps - fix WireMock." >&2; exit 1
  fi
  if (( IO_LIMIT < MAX_IO )); then
    echo "WireMock clean up to ${DS_MAX_CLEAN} rps -> io-bound steps above ${IO_LIMIT} rps are dropped."
    TMP="$(mktemp)"
    while read -r R P S ST W; do
      if [[ "$S" == "io-bound" ]]; then
        KEEP=""; for x in $(steps_of "$S" "$ST"); do (( x <= IO_LIMIT )) && KEEP+="${KEEP:+,}$x"; done
        [[ -n "$KEEP" ]] && echo "$R $P $S $KEEP $W"
      else echo "$R $P $S $ST $W"; fi
    done < "$WORK" > "$TMP"; mv "$TMP" "$WORK"
  fi
fi

# Manifest metadata (executions go to executions.jsonl, one JSON object per line).
"$PY" - "${LOCAL_DIR}/manifest-meta.json" "$GIT_SHA" "$RUNS" "${PLAN_JSON:-}" "${DS_MAX_CLEAN:-}" <<'EOF'
import json, sys
out, sha, runs, plan, ds = sys.argv[1:6]
meta = {"git_sha": sha, "runs": int(runs), "seed": None}
if plan:
    p = json.load(open(plan))
    meta.update(baseline=p["baseline"], baseline_dir=p["baseline_dir"], baseline_git_sha=p.get("baseline_git_sha"))
if ds:
    meta["downstream_max_clean_rps"] = int(ds)
json.dump(meta, open(out, "w"), indent=1)
EOF



PG_POD="$(pod_of postgres)"; WM_POD="$(pod_of wiremock)"
TOTAL="$(wc -l < "$WORK")"; DONE=0

# 2. Benchmark loop: runs x shuffled profiles x shuffled planned executions, fresh JVM each time.
for RUN in $(seq 1 "$RUNS"); do
  for P in $(printf '%s\n' "${PROFILES[@]}" | shuf); do
    DEP="$(deployment_of "$P")"; PORT="$(port_of "$P")"
    while read -r _R _P S STEPS WARM; do
      DONE=$((DONE + 1))
      echo ""; echo "=== [${DONE}/${TOTAL}] run ${RUN}/${RUNS} | ${P} | ${S} | steps ${STEPS/-/default} ==="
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
      # Readiness group on the dedicated management port (see k8s/gcp/app-*.yaml).
      for _ in $(seq 1 60); do
        kubectl exec -n "$NS" "$K6_POD" -- wget -qO- --timeout=2 "http://${DEP}:8090/actuator/health/readiness" 2>/dev/null | grep -q '"status":"UP"' && break
        sleep 2
      done

      SUT_POD="$(pod_of "$DEP")"
      TAG="${S}-${P}-run${RUN}"; BASE="${REMOTE_DIR}/${TAG}"; LB="${LOCAL_DIR}/${TAG}"
      IMAGE="$(kubectl get pod "$SUT_POD" -n "$NS" -o jsonpath='{.status.containerStatuses[0].imageID}')"
      if [[ -n "$PLAN_JSON" && -z "${ALLOW_IMAGE_CHANGE:-}" ]]; then
        BASE_IMG="$("$PY" -c "import json,sys; print(json.load(open(sys.argv[1])).get('baseline_images',{}).get(sys.argv[2],''))" "$PLAN_JSON" "$P")"
        if [[ -n "$BASE_IMG" && "$BASE_IMG" != "$IMAGE" ]]; then
          echo "Image of $P differs from the baseline ($BASE_IMG vs $IMAGE). Redeploy the baseline images or set ALLOW_IMAGE_CHANGE=1." >&2; exit 1
        fi
      fi
      kubectl logs "$SUT_POD" -n "$NS" 2>/dev/null | grep -E '^-XX:' > "${LB}-jvmflags.txt" || true
      { echo "before sut: $(cpu_stat "$SUT_POD")"; echo "before postgres: $(cpu_stat "$PG_POD")"
        echo "before wiremock: $(cpu_stat "$WM_POD")"; } > "${LB}-cpu.txt"
      K6_ENV=(TARGET_URL="$URL" PROFILE="$P" RUN_ID="$RUN" SUMMARY_PATH="${BASE}-summary.json" GIT_SHA="$GIT_SHA" IMAGE="$IMAGE")
      [[ "$STEPS" != "-" ]] && K6_ENV+=(STEPS="$STEPS")
      [[ "$WARM" != "-" ]] && K6_ENV+=(WARMUP_RATE="$WARM" WARMUP_DURATION=45s)
      T0=$(date +%s)
      k6_run "scenario-${S}.js" "$BASE" "${K6_ENV[@]}"
      T1=$(date +%s)
      RESTARTS="$(kubectl get pod "$SUT_POD" -n "$NS" -o jsonpath='{.status.containerStatuses[0].restartCount}' 2>/dev/null || echo 0)"
      EPOCHS="[]"; [[ "${RESTARTS:-0}" != "0" ]] && EPOCHS="$(restart_epochs "$SUT_POD" "$T0")"
      { echo "after sut: $(cpu_stat "$SUT_POD")"; echo "after postgres: $(cpu_stat "$PG_POD")"
        echo "after wiremock: $(cpu_stat "$WM_POD")"; echo "seconds: $((T1 - T0))"; } >> "${LB}-cpu.txt"
      kubectl logs "$SUT_POD" -n "$NS" --tail=2000 > "${LB}-app.log" 2>/dev/null || true
      kubectl cp "${NS}/${K6_POD}:${BASE}-summary.json" "${LB}-summary.json" >/dev/null
      if [[ -z "${NO_RAW_CSV:-}" ]]; then
        kubectl cp "${NS}/${K6_POD}:${BASE}.csv.gz" "${LB}.csv.gz" >/dev/null || true
        kubectl exec -n "$NS" "$K6_POD" -- rm -f "${BASE}.csv.gz"
      fi
      echo "${RUN},${P},${S},${SUT_POD},${IMAGE},${T0},${T1}" >> "${LOCAL_DIR}/executions.csv"
      # Machine-readable execution record (read by analyze_results.py load_manifest).
      printf '{"run":%s,"profile":"%s","scenario":"%s","pod":"%s","image":"%s","k6_exit":%s,"restarts":"%s","restart_epochs":%s,"steps":"%s","warmup_rate":"%s","start":%s,"end":%s}\n' \
        "$RUN" "$P" "$S" "$SUT_POD" "$IMAGE" "$K6_RC" "${RESTARTS:-0}" "$EPOCHS" "${STEPS/-/}" "${WARM/-/}" "$T0" "$T1" \
        >> "${LOCAL_DIR}/executions.jsonl"
      echo "  -> done (k6 exit=${K6_RC}, restarts=${RESTARTS:-0})"
    done < <(awk -v r="$RUN" -v p="$P" '$1 == r && $2 == p' "$WORK" | shuf)
  done
done

# 3. Restore + analyse
kubectl set env deployment/app-mvc-virtual -n "$NS" VT_BULKHEAD_MAX_CONCURRENT=0 >/dev/null
kubectl scale deployment app-mvc-platform app-mvc-virtual app-webflux --replicas=0 -n "$NS" >/dev/null

echo "Analysing ${LOCAL_DIR} ..."
# The baseline recorded in manifest-meta.json is merged automatically by the analyzer.
"$PY" scripts/analyze_results.py "${LOCAL_DIR}"
echo "Report: ${LOCAL_DIR}/report.md | Charts: ${LOCAL_DIR}/charts/"

