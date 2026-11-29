# rail-rag-k8s

[![ci](https://github.com/cardohso/rail-rag-k8s/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/cardohso/rail-rag-k8s/actions/workflows/ci.yml)

Runs a RAG assistant over EU railway law
([rail-regulation-rag](https://github.com/cardohso/rail-regulation-rag)) as an ML service on a
local 3-node Kubernetes cluster (kind), then loads it and breaks it to see what holds.

## 30-second summary

- **Built:** a Helm chart (three probes, PodDisruptionBudget, NetworkPolicies, non-root pods),
  Qdrant with an index Job, autoscaling on CPU and requests in flight (KEDA), Prometheus with
  8 alerts, a Grafana dashboard, and CI that runs the chart end to end on kind.
- **Scales:** in a 40-user burst, KEDA went from 1 to 4 pods and p95 stayed at 2.23–2.26 s. The
  CPU-only HPA stopped at 2 pods, with p95 2.47–2.70 s. No requests failed (3 runs each).
- **Planned disruption:** rolling restart, pod deletion and node drain under load: **0 failed
  requests** (3 runs each, drain 6).
- **Unplanned failure loses requests:** a SIGKILL of one api container lost 7–13 of about 2,740
  requests (0.26–0.47%). Deleting the single Qdrant pod lost 20–26 (0.73–0.95%), all clean 503s.

These numbers use a **fake generator** with a fixed delay, on **one machine**. See
[Limitations](#limitations).

## Architecture

```mermaid
flowchart LR
  client["k6 / client"] --> svc["Service rail-rag-api"]
  subgraph ns["namespace rail (NetworkPolicies)"]
    svc --> api["api pods: FastAPI + embeddings<br/>1 to N replicas"]
    api --> qdrant[("Qdrant StatefulSet<br/>1 replica, PVC")]
    job["index Job"] --> qdrant
  end
  api -. "generator: fake (default)<br/>or Gemini over HTTPS" .-> llm["generator"]
  subgraph mon["namespace monitoring"]
    prom["Prometheus"] --> am["Alertmanager"]
    graf["Grafana"] --> prom
  end
  prom -- "scrapes /metrics" --> api
  keda["KEDA"] -- "queries in-flight requests" --> prom
  keda -- "HPA: CPU and in-flight" --> api
```

The api is the upstream project at one pinned commit plus a small wrapper
([`wrapper/`](wrapper/rail_k8s)) that adds probes, `/metrics`, JSON logs, a remote Qdrant and the
fake generator. The upstream repository is not changed. Why each choice was made, and what it
costs: [docs/DESIGN.md](docs/DESIGN.md).

## Setup and teardown

Needs Docker running (8 CPUs and at least 7.5 GiB for its VM, and not much else using them),
plus kind, kubectl and Helm 4:

```bash
brew install kind kubectl helm
```

One command creates the cluster, builds the image (running its tests), installs Prometheus,
Grafana, metrics-server and KEDA, deploys the app and runs a smoke test. Allow 20 minutes or
more the first time; indexing is slow on a busy machine.

```bash
make all
```

One command removes everything:

```bash
make down
```

`make all` deploys 2 api pods with autoscaling off. To turn on KEDA:

```bash
helm upgrade rail-rag charts/rail-rag --kube-context kind-rail-k8s -n rail --reuse-values --set api.autoscaling.enabled=true --set api.autoscaling.mode=keda --force-conflicts
```

Grafana (user `admin`, password `admin`, local only), then open the `rail-rag` dashboard at
<http://localhost:3000>:

```bash
kubectl --context kind-rail-k8s -n monitoring port-forward svc/kps-grafana 3000:80
```

`make help` lists the other targets. `make lint` also needs shellcheck, gitleaks, kubeconform
and chart-testing.

## Results

The load and failure tests run on a GitHub Actions `ubuntu-24.04-arm` runner (Neoverse-N2,
4 vCPUs, 15 GiB, kind 0.33, Kubernetes 1.36.4) through
[`bench.yml`](.github/workflows/bench.yml). Api pods are fixed at 500m CPU. Each table links to
the generated report, which records the machine; the raw data is next to it in `results/`.

### Capacity of one pod

3 runs ([report](results/bench-45672935010.md)). Each user sends its next request when the last
one is answered.

| concurrent users | requests/s | p95 (Prometheus) | pod CPU (of 0.5) |
|---|---|---|---|
| 8 | 4.23–4.30 | 2.82 s | 0.13–0.14 |
| 16 | 8.38–8.47 | 2.84–2.86 s | 0.26–0.28 |
| 32 | 14.11–14.51 | 2.93–2.95 s | 0.46–0.47 |
| 48 | 14.24–14.71 | 4.85–4.88 s | 0.46–0.48 |

One pod levels off at about 14–15 requests/s, at its CPU limit (0.46–0.48 of 0.5 cores). CPU is
the likely limit but was not isolated: the server's thread pool for the synchronous `/ask` could
also bind there. One request of 4,145 failed in one run; the other two runs had none.

### Autoscaling: a 40-user burst

3 runs each ([report](results/bench-45672935010.md)). Latency is k6's, over the whole run, so it
reads lower than the Prometheus p95 above, which interpolates inside a histogram bucket.

| autoscaler | failed | p95 | p99 | max | pods in burst | seconds to 2 pods |
|---|---|---|---|---|---|---|
| HPA on CPU | 0 | 2.47–2.70 s | 3.10–3.28 s | 3.8–8.3 s | 2 | 36–56 |
| KEDA, CPU and in-flight | 0 | 2.23–2.26 s | 2.31–2.78 s | 3.5–4.7 s | 4 | 22–42 |

The HPA stops at 2 pods because they peak at 68–69% CPU, just under its 70% target: a pod waiting on
the generator uses little CPU. A second KEDA series ([report](results/bench-46157664427.md))
again had 0 failures, with p95 2.24–2.26 s, p99 2.53–3.07 s and max 4.8–7.1 s, and the
`RailApiAtMaxReplicas` alert fired in 3 of 3 runs.

### Failure tests under load

3 api pods, 16 users (about 8.4 requests/s) for 5 minutes, one fault 90 s in, about 2,740
requests per run, 3 runs per row. Reports: [first series](results/chaos-45812596011.md) (delete,
rollout, drain, crash) and [second series](results/chaos-46157664723.md) (drain, Qdrant). p95 over
each run was 2.22 s in every row.

| fault | failed requests per run | all pods ready again | verdict |
|---|---|---|---|
| delete one api pod | 0, 0, 0 | 7–8 s | no loss |
| rolling restart | 0, 0, 0 | 26 s | no loss |
| drain a node | 0, 0, 0 and 0, 0, 0 | 20–27 s (second series only) | no loss |
| SIGKILL one api container | 7, 13, 12 | 11–30 s | **loses requests** |
| delete the Qdrant pod | 26, 26, 20 (all 503) | 6 s | **loses requests** |

- **Crash:** requests already running on the killed container cannot be completed, and a few new
  connections reach it before it leaves the Service. All failures came within about half a second
  of each other. `/ask` only reads, so a client can safely retry once on a connection error. That
  retry is not implemented or tested here.
- **Qdrant:** there is one replica, so every search fails until it is back. The api answers 503,
  its pods stay Ready, and failures spanned 3.2–4.7 s. `RailQdrantErrors` fired in 3 of 3 runs.

The target was zero failed requests for rolling updates and single-pod deletion: **met** for
planned removal, **not met** for a crash.

### Health, latency and alerts

![Grafana dashboard during a 40-user burst](docs/images/dashboard.png)

This screenshot is from one run on the laptop ([data](results/local/screens-1795902279)), taken by
[`scripts/screenshot.py`](scripts/screenshot.py): 1 to 4 pods and back, 5,719 requests, and
**1 failed** (a 503 from one failed Qdrant search; the laptop's load average was 35 when the run
started, and the cause was not logged at the time). It illustrates the dashboard and is not one of the benchmark
results above. The run also showed that the first error was invisible to Prometheus; that is
fixed: in a later check on a fresh deploy, a single failed search fired `RailQdrantErrors`
([`tests/alert-first-error-test.sh`](tests/alert-first-error-test.sh), one run, laptop).

There are 8 alerts; what each means and what to do is in [docs/RUNBOOK.md](docs/RUNBOOK.md). Each
has been made to fire by causing a fault on purpose:

| alert | fault and result |
|---|---|
| `RailApiDown` | api scaled to 0 pods: fired after 82 s, cleared ¹ |
| `RailApiScrapeDown` | NetworkPolicy blocking Prometheus: fired after 137 s, cleared ¹ |
| `RailApiHighErrorRate` | Qdrant at 0 replicas under light load: fired after 335 s, cleared ¹ |
| `RailApiHighLatency` | fake generator slowed to 2 s per call: fired after 379 s, cleared ¹ |
| `RailPodRestarting` | one api container killed three times: fired 136 s after the first kill ¹ |
| `RailQdrantErrors` | fired in 3 of 3 Qdrant deletion runs |
| `RailApiAtMaxReplicas` | fired in 3 of 3 KEDA bursts, with the wait lowered from 5 min to 1 min |
| `RailQdrantDown` | Qdrant at 0 replicas (`make alert-test`): fired after 62 s, and after 65, 58 and 52 s in [later reruns](results/local/alert-qdrant-reruns-2026-11-29.txt) |

¹ [`tests/alert-rules-test.sh`](tests/alert-rules-test.sh), [one run each on the laptop](results/local/alert-tests-1795961111.txt), with
the chart's own thresholds. The times include each rule's waiting period. Clearing was not checked
for `RailPodRestarting`, whose 15-minute window outlasts the test. "Fired" means firing in
Prometheus; no notification is delivered anywhere.

**One failure did not reproduce:** one run of `make alert-test` got no answer from `/ask` within
10 s just after Qdrant was scaled to 0, where the test expects a 503 within 5 s. Three
[later runs](results/local/alert-qdrant-reruns-2026-11-29.txt) passed, one of them in the same order (right after the first-error test), each with
a 503 in 3 s. The cause is not known: the logs of the failed run were lost with its cluster.

### Does Kubernetes change the answers?

[goldpass](https://github.com/cardohso/goldpass) asked 20 golden questions through the in-cluster
api with the real Gemini generator ([report](results/quality-gate.md)). The gate passed: 16 of 16
answered, grounding 1.00, 4 of 4 refused correctly, 0 errors. This is **one run** with no LLM
judge, and the sample is small: the 95% interval is 0.81–1.00 for grounding and 0.51–1.00 for
refusals. It shows the deployment meets the quality bar, not that its answers are identical to
those outside Kubernetes. Retrieval metrics are not scored, because `/ask` does not return the
retrieved passages.

## CI

[`ci.yml`](.github/workflows/ci.yml) runs shell lint, chart validation and a secret scan, then on
an arm64 runner: creates a kind cluster, builds the image with its tests, installs the chart, runs
a smoke test, the NetworkPolicy test and a short load test that allows no failed request. It uses
the fake generator and needs no secrets.

## Secrets

The repo contains no API key, and the default generator is fake and needs none. To use Gemini,
create the Secret yourself from your own `.env`, copying only the key line (see `.env.example`):

```bash
grep '^GEMINI_API_KEY=' .env > /tmp/gemini.env
```

```bash
kubectl --context kind-rail-k8s -n rail create secret generic rail-rag-secrets --from-env-file=/tmp/gemini.env
```

```bash
rm /tmp/gemini.env
```

Then `make quality-gate` switches to Gemini, runs the 20 questions on your own quota and switches
back.

## Limitations

- **One machine.** All three "nodes" are containers on one host. There is no real node failure,
  network partition or multi-zone setup.
- **kind is not production.** No cloud load balancer, no managed storage, no TLS or
  authentication on the api, and Grafana has a local-only password.
- **Fake generator under load.** Each of the three calls per question sleeps a seeded 300–900 ms.
  Latency and capacity numbers describe the service around the model, not Gemini, and real
  quotas would limit throughput long before these numbers.
- **Shared CI runners.** Benchmarks run on a 4-vCPU GitHub runner that also hosts the load
  generator and Prometheus. Three runs show some spread, not the full variance.
- **One load shape.** The failure tests run at about 8.4 requests/s, well below what the remaining
  pods can carry. Faults near capacity were not tested.
- **Qdrant is a single point of failure.** One replica, with a volume tied to one node, so
  draining that node would leave it Pending. The drain test drains the other worker.
- **A crash loses requests in flight**, as measured above.
- **Alerts are not delivered.** Alertmanager has no receiver. Most alert tests are single runs with a
  staged fault, so they show that each rule can fire, not how reliably or quickly it will.
- **Memory footprint is from single readings** on the laptop, made before autoscaling was added:
  empty cluster 929 MiB, with the app 2,790 MiB, with monitoring 4,519 MiB
  (`scripts/measure-baseline.sh`, files `results/baseline-*.json`).

## Licence

MIT
