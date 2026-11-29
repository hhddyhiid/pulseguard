# Demo video — storyboard

`python3 ops/build_video.py` renders this from `deployments.json` and `evidence.json`: every hash,
address, price and test count on screen comes from those two files, and the narration is data-filled from
the same record. Length is under three minutes by construction (one card per narration line).

| # | Card | Says |
| --- | --- | --- |
| 01 | Title | PulseGuard — a cross-chain stop-loss that actually fires. |
| 02 | The problem | A stop-loss is a promise about time; every version of it today is a middleman. |
| 03 | Architecture | Two venues publish reserves; Lasna mirrors and decides; the guard on Base executes. |
| 04 | What `react()` does | Route, mirror, refuse unusable quotes, price, report anomalies, evaluate, size, call back, settle. |
| 05 | Lasna decides, Base verifies | Who is calling, whether the venue is really under the stop *here*, the decision's age measured from the trigger, the user's own floor, a refusal that ends the rule on both chains. |
| 06 | The deployment, on chain | The deploy, the arm and the trigger as commands with their hashes. |
| 07 | The control | 5 mWETH into the second venue: away from the execution venue and under the stop — and nothing fires. |
| 08 | Three transactions | Explorer captures of the origin swap, the Lasna transaction and the callback. |
| 09 | The loop, in seconds | Origin → react, react → callback, price move → protected, with the measurement method stated. |
| 10 | Tests | The suite count and what it covers, including the cross-contract tests. |
| 11 | Reproduce it | `make verify`, the testnet steps, and the deployed addresses. |

Captions 08 use `demo/shots/*.png` (explorer and dashboard captures taken during the recorded run). If a
capture is missing the card says so rather than substituting a mock-up.
