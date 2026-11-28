## goldpass: PASSED ✅

System `http:POST http://127.0.0.1:18080/ask` · no LLM judge · 20 golden items · commit `ea7919c` · 2026-11-28T22:05:03Z

| Metric | Value | 95% CI | n | Threshold | Status |
|---|---|---|---|---|---|
| Grounding | 1.00 | 0.81–1.00 | 16 | ≥ 0.9 | ✅ |
| Answered rate | 1.00 | 0.81–1.00 | 16 | ≥ 0.8 | ✅ |
| Refusal rate | 1.00 | 0.51–1.00 | 4 | ≥ 0.75 | ✅ |
| Errors | 0 |  |  | ≤ 0 | ✅ |

_95% CI: Wilson score interval over n questions (conservative for scores that are not yes/no). With few questions it is wide: one question moves a rate by 1/n._

> ⚠️ **Fragile:** passes, but a single question could fail it: Grounding [tag:wrong-document].

### By tag

| Tag | Answered rate | Grounding | Recall@k | Faithfulness (judge) |
|---|---|---|---|---|
| `wrong-document` | 1.00 (n=3) | 1.00 (n=3) | — | — |

### Grounding per source document

| Document | Questions | Answered | Grounding | Also cited |
|---|---|---|---|---|
| `iop-directive` | 3 | 3 | 1.00 | — |
| `tsi-ccs` | 1 | 1 | 1.00 | — |
| `tsi-ene` | 1 | 1 | 1.00 | — |
| `tsi-noi` | 2 | 2 | 1.00 | — |
| `tsi-ope` | 3 | 3 | 1.00 | — |
| `tsi-prm` | 2 | 2 | 1.00 | — |
| `tsi-srt` | 4 | 4 | 1.00 | — |

<details><summary>Metrics skipped on some items</summary>

- 16 × contexts not reported: retrieval metrics skipped

</details>

<details><summary>Per-item scores</summary>

| Item | Expected | Refused | Recall@k | Grounding | Faithfulness (judge) | Answer relevancy (judge) | Note |
|---|---|---|---|---|---|---|---|
| `q01` | answer | no | — | yes | — | — |  |
| `q02` | answer | no | — | yes | — | — |  |
| `q03` | answer | no | — | yes | — | — |  |
| `q04` | answer | no | — | yes | — | — |  |
| `q05` | answer | no | — | yes | — | — |  |
| `q06` | answer | no | — | yes | — | — |  |
| `q07` | answer | no | — | yes | — | — |  |
| `q08` | answer | no | — | yes | — | — |  |
| `q09` | answer | no | — | yes | — | — |  |
| `q10` | answer | no | — | yes | — | — |  |
| `q11` | answer | no | — | yes | — | — |  |
| `q12` | answer | no | — | yes | — | — |  |
| `q13` | answer | no | — | yes | — | — |  |
| `q14` | answer | no | — | yes | — | — |  |
| `q15` | answer | no | — | yes | — | — |  |
| `q16` | answer | no | — | yes | — | — |  |
| `q17` | refuse | yes | — | — | — | — |  |
| `q18` | refuse | yes | — | — | — | — |  |
| `q19` | refuse | yes | — | — | — | — |  |
| `q20` | refuse | yes | — | — | — | — |  |

</details>
