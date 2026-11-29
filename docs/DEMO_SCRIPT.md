# Demo video — storyboard (90 seconds)

`python3 ops/build_video.py` renders this from `deployments.json` and `evidence.json`: every hash, address,
price and test count on screen comes from those two files, and the narration is data-filled from the same
record. The export is refused if it runs past 90 seconds.

The cut is deliberately short and it front-loads the four things a judge scores: the pain, the control that
proves the trigger is selective, the three real transactions, and the measurement.

| # | Card | Seconds | Says |
| --- | --- | --- | --- |
| 01 | The promise | ~11 | A stop-loss is a promise about time; today it is a keeper, a server holding your key, or one thin pool anybody can push down. |
| 02 | Architecture | ~12 | Two Base Sepolia pools publish reserves in their own swap logs; a reactive contract on Lasna mirrors both; a guard on Base holds the position. |
| 03 | The control | ~13 | One venue is pushed 13% down, through the stop: Lasna reports the dislocation, requests no callback, nothing is sold, the rule stays armed. |
| 04 | Three transactions | ~15 | Origin swap → Lasna decision → callback payment, with block numbers and gas. |
| 05 | Measured | ~14 | 1.00 s from trade to payment, 5 Base blocks, from the nodes' own `timestampMs`; the guard's fill against the floor it derived itself. |
| 06 | Reproduce | ~13 | 132 tests with no network, one command to re-derive every hash, the four deployed addresses. |

The hosted file is `https://check.amerb.com/pulseguard/pulseguard-demo-v4.mp4` (served as `video/mp4`; the
same file is committed at `demo.mp4`). The 209-second earlier cut, and why it was too long for a judge to
reach the transactions in the first 90 seconds, are in `docs/run3/`.
