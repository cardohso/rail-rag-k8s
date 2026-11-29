#!/usr/bin/env bash
# Causes the real fault behind each of five alerts and waits for Prometheus to fire it. The rules
# and their thresholds are the chart's own; only the fault is staged.
#   down       api scaled to 0 pods                         -> RailApiDown
#   scrape     NetworkPolicy stops admitting monitoring     -> RailApiScrapeDown
#   errors     Qdrant scaled to 0 under light load          -> RailApiHighErrorRate
#   latency    fake generator slowed to 2 s a call          -> RailApiHighLatency
#   restarts   one api container SIGKILLed three times      -> RailPodRestarting
# Needs a running release from `make all` (fake generator, autoscaling off) with monitoring.
# Usage: tests/alert-rules-test.sh [scenario ...]    default: all five, about 30 minutes.
# Writes results/local/alert-tests-<unix>.txt. `restarts` runs last: its 15-minute window means
# that alert stays up after the test.
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib.sh"
need kubectl helm curl python3 docker jq
NS=rail
CHART="$REPO_ROOT/charts/rail-rag"
SCENARIOS=("$@")
[ "${#SCENARIOS[@]}" -gt 0 ] || SCENARIOS=(down scrape errors latency restarts)
OUT="$REPO_ROOT/results/local/alert-tests-$(date +%s).txt"
mkdir -p "$(dirname "$OUT")"
pids=()
load_pid=""
failed=0

record() { log "$1"; echo "$1" >>"$OUT"; }
helm_set() { # change the release in place, keeping its other values
  helm upgrade rail-rag "$CHART" --kube-context "$KUBE_CONTEXT" -n "$NS" --reuse-values \
    --force-conflicts --wait --timeout 10m "$@" >/dev/null
}
alert_state() { # alert_state <name>: firing, pending or none
  curl -s localhost:19091/api/v1/alerts | python3 -c "
import sys, json
s = {a['state'] for a in json.load(sys.stdin)['data']['alerts'] if a['labels']['alertname'] == '$1'}
print('firing' if 'firing' in s else 'pending' if s else 'none')"
}
wait_state() { # wait_state <name> <state> <limit s>
  local end=$((SECONDS + $3))
  until [ "$(alert_state "$1")" = "$2" ]; do
    ((SECONDS < end)) || return 1
    sleep 5
  done
}
start_load() { # 2 users from inside the cluster until stop_load
  PROMETHEUS=0 "$REPO_ROOT/scripts/k6-run.sh" "alert-$1" \
    '[{"duration":"20s","target":2},{"duration":"20m","target":2}]' >/dev/null 2>&1 &
  load_pid=$!
  load_name="k6-alert-$1"
}
stop_load() {
  [ -n "$load_pid" ] || return 0
  kill "$load_pid" 2>/dev/null || true
  load_pid=""
  kc -n "$NS" delete pod "$load_name" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}
cleanup() {
  stop_load
  kc -n "$NS" scale statefulset rail-rag-qdrant --replicas=1 >/dev/null 2>&1 || true
  [ "${#pids[@]}" -eq 0 ] || kill "${pids[@]}" 2>/dev/null || true
}
trap cleanup EXIT

expect_fire() { # expect_fire <alert> <limit s> <start>: record how long after the fault it fired
  if wait_state "$1" firing "$2"; then
    record "PASS $1 fired $((SECONDS - $3)) s after the fault"
  else
    record "FAIL $1 did not fire within $2 s (state: $(alert_state "$1"))"
    failed=1
  fi
}
expect_clear() { # expect_clear <alert> <limit s>
  if wait_state "$1" none "$2"; then
    record "PASS $1 cleared after the fault was removed"
  else
    record "FAIL $1 still $(alert_state "$1") $2 s after the fault was removed"
    failed=1
  fi
}
quiet() { # the alert must not be up before its fault, or "it fired" means nothing
  wait_state "$1" none 600 || die "$1 is already $(alert_state "$1") before the test"
}

run_down() {
  quiet RailApiDown
  local t=$SECONDS
  helm_set --set api.replicas=0
  expect_fire RailApiDown 300 "$t"
  helm_set --set api.replicas=2
  expect_clear RailApiDown 300
}
run_scrape() {
  quiet RailApiScrapeDown
  local t=$SECONDS
  helm_set --set-json 'networkPolicy.apiIngressFromNamespaces=[]'
  expect_fire RailApiScrapeDown 420 "$t"
  helm_set --set-json 'networkPolicy.apiIngressFromNamespaces=["monitoring"]'
  expect_clear RailApiScrapeDown 300
}
run_errors() {
  quiet RailApiHighErrorRate
  start_load errors
  sleep 90 # healthy traffic first, so the error share starts from zero
  local t=$SECONDS
  kc -n "$NS" scale statefulset rail-rag-qdrant --replicas=0 >/dev/null
  expect_fire RailApiHighErrorRate 720 "$t"
  kc -n "$NS" scale statefulset rail-rag-qdrant --replicas=1 >/dev/null
  kc -n "$NS" rollout status statefulset/rail-rag-qdrant --timeout=180s >/dev/null
  expect_clear RailApiHighErrorRate 600
  stop_load
}
run_latency() {
  quiet RailApiHighLatency
  helm_set --set generator.fake.minLatencyMs=2000 --set generator.fake.maxLatencyMs=2000
  local t=$SECONDS
  start_load latency
  expect_fire RailApiHighLatency 780 "$t"
  helm_set --set generator.fake.minLatencyMs=300 --set generator.fake.maxLatencyMs=900
  expect_clear RailApiHighLatency 600
  stop_load
}
run_restarts() {
  quiet RailPodRestarting
  local pod node cid i before t=$SECONDS
  pod="$(kc -n "$NS" get pod -l app.kubernetes.io/component=api -o jsonpath='{.items[0].metadata.name}')"
  node="$(kc -n "$NS" get pod "$pod" -o jsonpath='{.spec.nodeName}')"
  for i in 1 2 3; do
    kc -n "$NS" wait --for=condition=Ready "pod/$pod" --timeout=600s >/dev/null
    sleep 30 # at least one scrape between restarts
    before="$(kc -n "$NS" get pod "$pod" -o jsonpath='{.status.containerStatuses[0].restartCount}')"
    cid="$(kc -n "$NS" get pod "$pod" -o jsonpath='{.status.containerStatuses[0].containerID}')"
    docker exec "$node" crictl stop --timeout 0 "${cid#containerd://}" >/dev/null
    until [ "$(kc -n "$NS" get pod "$pod" -o jsonpath='{.status.containerStatuses[0].restartCount}')" -gt "$before" ]; do
      sleep 3
    done
    log "restart ${i} of 3 done"
  done
  expect_fire RailPodRestarting 420 "$t"
}

kc -n monitoring port-forward svc/kps-prometheus 19091:9090 >/dev/null 2>&1 &
pids+=($!)
for _ in $(seq 1 30); do curl -sf localhost:19091/-/ready >/dev/null && break; sleep 1; done
curl -sf localhost:19091/-/ready >/dev/null || die "cannot reach Prometheus"
echo "# Alert tests $(date -u +%FT%TZ), tests/alert-rules-test.sh" >"$OUT"
echo "# Machine: $("$REPO_ROOT/scripts/machine-info.sh" |
  jq -r '"\(.cpu), \(.cpu_cores) cores, \(.ram_gib) GiB, \(.node_image)"')" >>"$OUT"

for s in "${SCENARIOS[@]}"; do
  case "$s" in
    down | scrape | errors | latency | restarts) log "scenario: $s"; "run_$s" ;;
    *) die "unknown scenario: $s" ;;
  esac
done
[ "$failed" -eq 0 ] || die "some alert tests failed: see $OUT"
log "all alert tests passed: $OUT"
