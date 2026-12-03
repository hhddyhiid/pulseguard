# Demo video — storyboard (114 seconds)

`python3 ops/build_video.py` renders this from `runs.json`, `deployments.json`, `evidence.json` and
`demo/sandbox/*.png`: every hash, address and price on screen comes from those files, the test count on the
closing card comes from `TEST_REPORT.md`, the four sandbox stills are screenshots of the live page, and the
narration is data-filled from the same record. The export is refused if it runs past 120 seconds.

The cut front-loads the five things a judge scores: the record itself (three payments and two refusals on one
deployment), the control that proves the trigger is selective, the three real transactions of the fastest loop,
what the guard re-checked before it paid, and the two things a judge can verify without trusting this
repository — the verified source and the mutation sweep — followed by the rule itself, dragged by hand on the
live page.

| # | Card | Seconds | Says |
| --- | --- | --- | --- |
| 01 | The promise | 11.5 | A stop-loss is a promise about time; today it is a keeper, a server holding your key, or one thin pool anybody can push down. Footer: on this one deployment, 3 paid crossings in 1.00 / 1.20 / 0.80 s and 2 refusals; a venue pushed 13.7% off the other, through the stop: zero requests. |
| 02 | Architecture | 11.0 | Two Base Sepolia pools publish reserves in their own swap logs; a reactive contract on Lasna mirrors both; a guard on Base holds the position and pays it out. |
| 03 | The control | 14.6 | One venue is pushed 13.7% below the other, through the stop, and still above the owner's floor: Lasna reports the dislocation, requests no callback, nothing is sold, the rule stays armed. |
| 04 | The record | 14.6 | One deployment, four rules, five crossings: three paid (4,522.27 / 3,585.79 / 5,738.15 mUSDC in 1.00 / 1.20 / 0.80 s, 13,846.21 in total) and two refused — the single-venue push with no callback, and the fill the guard rejected `BELOW_USER_FLOOR`. |
| 05 | Three transactions | 8.1 | The fastest loop: origin swap → Lasna decision → callback payment, with block numbers, gas and hashes. |
| 06 | Measured | 7.8 | 0.80 s from trade to payment, 4 Base blocks, from the nodes' own `timestampMs`; what Lasna asked for reached Base with only the sender filled by the proxy; the fill against the floor. |
| 07 | Proof — Sourcify, tests, 220 mutants | 16.8 | 5 of 5 deployed contracts verified on Sourcify; 159 tests; 220 single-point mutants across six operators, 220 killed, 0 survived, 0 invalid; the six operators named, and the fact that a survivor makes the script exit non-zero. |
| 08 | The live sandbox (4 stills) | 15.3 | The dashboard's §04, dragged by hand: 2,700 (above the stop — nothing to protect), 2,300 (under the stop, BETA corroborates within 8.7% — PROTECTS), 2,199 (the recorded control, 13.7% off BETA — NO SALE while a single-venue stop-loss fires) and 1,700 (a 47% dislocation only one venue prints — still no sale). Nothing is sent; the rule is computed in the browser from the recorded prices. |
| 09 | Reproduce | 7.6 | 159 tests with no network, `./verify.sh`, `python3 ops/verify_chain.py`, the four deployed addresses, the mutation and Sourcify totals, and the sandbox URL. |

The hosted file is `https://check.amerb.com/pulseguard/pulseguard-demo-v7.mp4` (served as `video/mp4`; the
same file is committed at `demo.mp4`). The 209-second cut, its 87-second successor, the 103-second four-rule
cut it replaced, and why the earlier cuts missed what a judge scores first, are in `docs/run3/` and
`docs/run4/`.
