# Demo video — storyboard (103 seconds)

`python3 ops/build_video.py` renders this from `runs.json`, `deployments.json` and `evidence.json`: every hash,
address and price on screen comes from those files, the test count on the closing card comes from
`TEST_REPORT.md`, and the narration is data-filled from the same record. The export is refused if it runs past
105 seconds.

The cut front-loads the four things a judge scores: the record itself (three payments and two refusals on one
deployment), the control that proves the trigger is selective, the three real transactions of the fastest loop,
and what the guard re-checked before it paid.

| # | Card | Seconds | Says |
| --- | --- | --- | --- |
| 01 | The promise | ~12 | A stop-loss is a promise about time; today it is a keeper, a server holding your key, or one thin pool anybody can push down. Footer: on this one deployment, 3 paid crossings in 1.00 / 1.20 / 0.80 s and 2 refusals; a venue pushed 13.7% off the other, through the stop: zero requests. |
| 02 | Architecture | ~10 | Two Base Sepolia pools publish reserves in their own swap logs; a reactive contract on Lasna mirrors both; a guard on Base holds the position. |
| 03 | The control | ~16 | One venue is pushed 13.7% below the other, through the stop, and still above the owner's floor: Lasna reports the dislocation, requests no callback, nothing is sold, the rule stays armed. |
| 04 | The record | ~22 | All four rules and five crossings on one deployment: three paid (4,522.27 / 3,585.79 / 5,738.15 mUSDC, 1.00 / 1.20 / 0.80 s) and two refused — the single-venue push with no callback, and the fill the guard rejected `BELOW_USER_FLOOR`. 13,846.21 mUSDC paid in total. |
| 05 | Three transactions | ~10 | The fastest loop: origin swap (1.485 mWETH into ALPHA) → Lasna decision → callback payment, with block numbers and gas. |
| 06 | Measured | ~15 | 0.80 s from trade to payment, 4 Base blocks, from the nodes' own `timestampMs`; what Lasna asked for reached Base with only the sender filled by the proxy; the fill against the floor. |
| 07 | Reproduce | ~12 | 147 tests with no network (the count is read from `TEST_REPORT.md`), two commands to re-derive every hash, the four deployed addresses. |

The hosted file is `https://check.amerb.com/pulseguard/pulseguard-demo-v6.mp4` (served as `video/mp4`; the
same file is committed at `demo.mp4`). The 209-second cut, its 87-second successor, and why the earlier cuts
missed what a judge scores first are in `docs/run3/` and `docs/run4/`.
