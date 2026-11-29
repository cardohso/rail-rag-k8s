# Runbook

What each alert means and what to do. The rules are in
[`prometheusrule.yaml`](../charts/rail-rag/templates/prometheusrule.yaml). This is a local kind
cluster: nobody is paged, because Alertmanager has no receiver.

## First look

Every command needs `--context kind-rail-k8s`. These aliases keep the rest short:

```bash
alias k='kubectl --context kind-rail-k8s -n rail'
```

```bash
k get pods -o wide
```

```bash
k get events --sort-by=.lastTimestamp
```

```bash
k logs deploy/rail-rag-api --since=15m
```

`deploy/rail-rag-api` shows one pod's logs only; use `k logs <pod>` for a particular one. Logs
are one JSON object per line, with a `request_id` that is also returned in the `X-Request-ID`
header.

Firing alerts are listed in Prometheus (<http://localhost:9090/alerts>) and the graphs are on the
`rail-rag` Grafana dashboard. Run each port-forward in its own terminal:

```bash
kubectl --context kind-rail-k8s -n monitoring port-forward svc/kps-prometheus 9090:9090
```

```bash
kubectl --context kind-rail-k8s -n monitoring port-forward svc/kps-grafana 3000:80
```

"Tested" below says whether the alert has been seen to fire in a deliberate test.

---

## RailApiDown (critical)

**Means:** no api pod has been available for 1 minute. Every request fails.
**Tested:** yes, fired 82 s after the api was scaled to 0, and cleared ([one run](../results/local/alert-tests-1795961111.txt)).

1. `k get pods -l app.kubernetes.io/component=api`, then `k describe pod <pod>`.
2. `Pending`: not enough CPU or memory, or no schedulable node. Check `k get events` and
   `kubectl --context kind-rail-k8s get nodes`; uncordon a node left drained.
3. `Running` but not Ready: `k logs <pod>` and look for the `startup phase` lines.
   `waiting-for-index` means Qdrant or the index Job (`k get jobs`, `k logs job/<name>`) is the
   problem; `failed` carries the error. The startup probe allows 15 minutes.
4. `CrashLoopBackOff` or `OOMKilled`: see RailPodRestarting.
5. If it began with a deploy, find the last good revision with
   `helm --kube-context kind-rail-k8s -n rail history rail-rag`, then run
   `helm --kube-context kind-rail-k8s -n rail rollback rail-rag <revision>`.

A first install can fire this while the api waits for the index.

## RailApiScrapeDown (warning)

**Means:** Prometheus has failed to scrape one api pod for 2 minutes. The pod may still serve.
**Tested:** yes, fired 137 s after the NetworkPolicy stopped admitting `monitoring`, and cleared
([one run](../results/local/alert-tests-1795961111.txt)).

1. If the pod is not Ready, follow RailApiDown.
2. If it is Ready, check that the `monitoring` namespace is still allowed by the api's
   NetworkPolicy (`networkPolicy.apiIngressFromNamespaces`).
3. Check the target's error in Prometheus under Status, Targets.

While scrapes fail, KEDA's in-flight trigger and the latency and error alerts miss that pod.

## RailApiHighErrorRate (critical)

**Means:** more than 5% of `/ask` requests answered 5xx over 5 minutes, held for 5 minutes, with
at least some traffic.
**Tested:** yes, fired 335 s after Qdrant was scaled to 0 under light load, and cleared
([one run](../results/local/alert-tests-1795961111.txt)). A short Qdrant outage is too brief to fire it.

1. Find the source: dashboard panels "Requests per second by status" and "Errors from Qdrant and
   restarts".
2. Qdrant errors rising: follow RailQdrantDown or RailQdrantErrors.
3. With the Gemini generator, check `rail_generator_calls_total{outcome="error"}` and the logs.
   A 503 can be a quota limit or a call that passed the 20 s deadline
   (`generator.timeoutSeconds`).
4. 503 "The service is starting" means requests reach pods that are not ready: check readiness
   and recent rollouts.

## RailApiHighLatency (warning)

**Means:** p95 of `/ask` has been above 4 s for 5 minutes. With the fake generator, an unloaded
p95 reads about 2.8 s in Prometheus.
**Tested:** yes, fired 379 s after the fake generator was slowed to 2 s per call, and cleared
([one run](../results/local/alert-tests-1795961111.txt)). It has not been triggered by too much load.

1. Look at "Requests in flight, per pod" and "CPU per api pod". With the fake generator one pod
   of 0.5 CPU levels off near 14–15 requests/s, at about 30 in flight and its CPU limit
   ([results](../results/bench-45672935010.md)).
2. Saturated pods: add replicas (`api.replicas`, or `api.autoscaling.maxReplicas`).
3. Not saturated: "Where a request spends its time" shows whether the generator, Qdrant or the
   embedding is slow.

## RailApiAtMaxReplicas (warning)

**Means:** the autoscaler has run at its maximum number of pods for 5 minutes
(`observability.alerts.atMaxFor`). More load now means more latency. Only appears with
autoscaling on.
**Tested:** yes, fired in 3 of 3 KEDA bursts with the wait set to 1 minute
([results](../results/bench-46157664427.md)).

1. `k get hpa` shows current, maximum and the metric values.
2. Check latency and errors. At the maximum with normal latency, there is no user impact yet.
3. If load is expected to stay, raise `api.autoscaling.maxReplicas`, after checking the nodes have
   room (`kubectl --context kind-rail-k8s top nodes`). Each pod needs its full CPU request.
4. If the load is unexpected, find the caller in the request logs.

## RailPodRestarting (warning)

**Means:** a container in the `rail` namespace restarted more than twice in 15 minutes.
**Tested:** yes, fired 136 s after the first of three forced container kills
([one run](../results/local/alert-tests-1795961111.txt)). Clearing was not checked.

1. `k describe pod <pod>`: read "Last State" and the events.
2. `OOMKilled`: memory reached the limit (api 512Mi; 247 MiB peak measured in one test, DESIGN
   D15). Check the memory panel before raising `api.resources.limits.memory`.
3. Failed liveness probe: the process stopped answering `/livez`; read
   `k logs <pod> --previous`.
4. The wait before each restart grows (crash backoff), so recovery slows after repeated crashes.

## RailQdrantDown (critical)

**Means:** Qdrant has not been Ready for 1 minute. Every question gets 503. The api pods stay
Ready on purpose ([DESIGN D5](DESIGN.md)), so this alert is how a long outage is noticed.
**Tested:** yes, `make alert-test` saw it fire after 62 s, and after 65, 58 and 52 s in
[later reruns](../results/local/alert-qdrant-reruns-2026-11-29.txt). One other run stopped when `/ask` did not answer in time; that did not
reproduce and is unexplained. The alert does not fire for a quick restart: a deleted pod was back in
about 6 s.

1. `k get statefulset rail-rag-qdrant` and `k describe pod rail-rag-qdrant-0`.
2. Replicas set to 0: `k scale statefulset rail-rag-qdrant --replicas=1`.
3. `Pending`: its volume is tied to one node. Uncordon that node. If the node is gone for good,
   the volume is lost: delete the PVC and the pod, then rebuild the index by raising
   `index.revision` in a `helm upgrade` (this recovery has not been rehearsed).
4. `k logs rail-rag-qdrant-0 --previous` for a crash.
5. After it returns, ask one question. If the collection is empty, rebuild the index as above.

## RailQdrantErrors (warning)

**Means:** api searches against Qdrant have been failing for 2 minutes (counted over a 5-minute
window), so the alert can stay up for some minutes after Qdrant has recovered.
**Tested:** yes, fired in 3 of 3 Qdrant deletion runs
([results](../results/chaos-46157664723.md)).

1. Find the cause in the api logs: `qdrant search failed: <error type>: <message>`.
2. Qdrant not Ready or restarting: follow RailQdrantDown.
3. Qdrant healthy but timeouts: check its CPU and memory (`k top pod`). The api waits only
   `qdrant.clientTimeoutSeconds` (2 s), so a busy node can cause single failures.
4. Connection refused or blocked while Qdrant is healthy: check the NetworkPolicies
   (`make netpol-test`).
