#!/usr/bin/env bash
# Checks that ONE failed Qdrant search is enough to fire RailQdrantErrors. A counter that first
# appears at 1 shows no increase to rate(), so the api creates it at 0 (docs/DESIGN.md, D16).
# Needs a release with no Qdrant error yet (a fresh deploy, or restarted api pods) and monitoring.
# Usage: tests/alert-first-error-test.sh [release] [namespace]      Takes about 4 minutes.
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib.sh"
need kubectl curl python3
REL="${1:-rail-rag}"
NS="${2:-rail}"
pids=()

cleanup() {
  kc -n "$NS" scale statefulset "${REL}-qdrant" --replicas=1 >/dev/null 2>&1 || true
  [ "${#pids[@]}" -eq 0 ] || kill "${pids[@]}" 2>/dev/null || true
}
trap cleanup EXIT

wait_for() { # wait_for <seconds> <command...>
  local limit="$1" end=$((SECONDS + $1)); shift
  while ((SECONDS < end)); do "$@" && return 0; sleep 3; done
  log "timed out after ${limit} s"; return 1
}
prom() { # prom <promql>: the first value of an instant query, or "none"
  curl -s --get --data-urlencode "query=$1" localhost:19091/api/v1/query | python3 -c "
import sys, json
r = json.load(sys.stdin)['data']['result']
print(r[0]['value'][1] if r else 'none')"
}
errors_total() { prom "sum(rail_backend_errors_total{namespace=\"${NS}\",backend=\"qdrant\"})"; }
errors_are() { [ "$(errors_total)" = "$1" ]; }
firing() { [ "$(prom 'count(ALERTS{alertname="RailQdrantErrors",alertstate="firing"})')" != none ]; }
qdrant_pod_gone() { ! kc -n "$NS" get pod "${REL}-qdrant-0" >/dev/null 2>&1; }

kc -n "$NS" port-forward "svc/${REL}-api" 18090:80 >/dev/null 2>&1 & pids+=($!)
kc -n monitoring port-forward svc/kps-prometheus 19091:9090 >/dev/null 2>&1 & pids+=($!)
wait_for 30 curl -sf localhost:18090/livez >/dev/null || die "cannot reach the api"
wait_for 30 curl -sf localhost:19091/-/ready >/dev/null || die "cannot reach Prometheus"
wait_for 90 errors_are 0 || die "need the error counter scraped at 0, got $(errors_total): restart the api pods"
firing && die "RailQdrantErrors is already firing"
log "Prometheus sees the counter at 0"
sleep 30 # two scrapes of the zero, so rate() has a point before the error

log "taking Qdrant down for one question"
kc -n "$NS" scale statefulset "${REL}-qdrant" --replicas=0 >/dev/null
wait_for 60 qdrant_pod_gone || die "Qdrant pod did not go away"
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -H 'content-type: application/json' \
  -d '{"question":"What are the requirements for wheelchair spaces?"}' localhost:18090/ask)"
sent=$SECONDS
kc -n "$NS" scale statefulset "${REL}-qdrant" --replicas=1 >/dev/null
[ "$code" = 503 ] || die "expected 503 from the one question, got ${code}"

wait_for 60 errors_are 1 || die "expected exactly 1 Qdrant error, got $(errors_total)"
log "exactly 1 Qdrant error counted; waiting for RailQdrantErrors (rule has for: 2m)"
wait_for 330 firing || die "FAIL: RailQdrantErrors did not fire after one error"
log "PASS: RailQdrantErrors fired $((SECONDS - sent)) s after the single error (total errors: $(errors_total))"
