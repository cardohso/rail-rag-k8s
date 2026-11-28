| scenario | run | requests | failed | kinds | failures span | p95 | p99 | max | ready again, from the fault | alerts fired |
|---|---|---|---|---|---|---|---|---|---|---|
| drain | 1 | 2746 | 0 | - | - | 2.22 s | 2.26 s | 2.7 s | 27 s | RailQdrantErrors |
| drain | 2 | 2744 | 0 | - | - | 2.22 s | 2.25 s | 2.9 s | 21 s | none |
| drain | 3 | 2737 | 0 | - | - | 2.22 s | 2.26 s | 3.8 s | 20 s | none |
| qdrant | 1 | 2747 | 26 | HTTP 503 x26 | 3.7 s | 2.22 s | 2.36 s | 2.9 s | 6 s | RailQdrantErrors, RailApiDown |
| qdrant | 2 | 2727 | 26 | HTTP 503 x26 | 3.2 s | 2.22 s | 2.36 s | 3.3 s | 6 s | RailQdrantErrors |
| qdrant | 3 | 2732 | 20 | HTTP 503 x20 | 4.7 s | 2.22 s | 2.35 s | 3.3 s | 6 s | RailQdrantErrors |
