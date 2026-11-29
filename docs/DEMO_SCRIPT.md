# Demo video — storyboard (90 seconds)

`python3 ops/build_video.py` renders this from `deployments.json` and `evidence.json`: every hash, address and
price on screen comes from those two files, the test count on the closing card comes from `TEST_REPORT.md`, and
the narration is data-filled from the same record. The export is refused if it runs past 90 seconds.

The cut is deliberately short and it front-loads the four things a judge scores: the sample and the measured
loop, the control that proves the trigger is selective, the three real transactions, and what the guard
re-checked before it paid.

| # | Card | Seconds | Says |
| --- | --- | --- | --- |
| 01 | The promise | ~12 | A stop-loss is a promise about time; today it is a keeper, a server holding your key, or one thin pool anybody can push down. Footer: one paid crossing, 1.00 s inclusion to inclusion; one venue pushed 13.7% off the other, through the stop: zero requests. |
| 02 | Architecture | ~12 | Two Base Sepolia pools publish reserves in their own swap logs; a reactive contract on Lasna mirrors both; a guard on Base holds the position, swaps on ALPHA and pays the owner. |
| 03 | The control | ~15 | One venue is pushed 13.7% below the other, through the stop, and still above the owner's floor: Lasna reports the dislocation, requests no callback, nothing is sold, the rule stays armed. |
| 04 | Three transactions | ~15 | Origin swap → Lasna decision → callback payment, with block numbers and gas. |
| 05 | Measured | ~18 | 1.00 s from trade to payment, 5 Base blocks, from the nodes' own `timestampMs`; what Lasna asked for reached Base with only the sender filled by the proxy; the fill against the floor. |
| 06 | Reproduce | ~13 | 147 tests with no network (the count is read from TEST_REPORT.md), two commands to re-derive every hash, the four deployed addresses. |

The hosted file is `https://check.amerb.com/pulseguard/pulseguard-demo-v5.mp4` (served as `video/mp4`; the
same file is committed at `demo.mp4`). The 209-second cut, its 87-second successor, and why the earlier cuts
missed what a judge scores first are in `docs/run3/` and `docs/run4/`.
