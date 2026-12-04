# Demo video — storyboard (110 seconds, v8)

`python3 ops/build_video.py` renders this from `runs.json`, `deployments.json`, `evidence.json`, `TEST_REPORT.md`
and `demo/sandbox/*.png`: every hash, address, price and number on screen comes from those files, the four sandbox
stills are screenshots of the live page taken for this cut, and the verification frame is a screenshot of the
guard's Sourcify page. The export is refused if it runs past 120 seconds.

The cut is about the thing this release added: the destination re-checks the second venue **at the moment the
money moves**. So the video spends its middle on one refusal and its recovery — a brand-new owner, refused twice
at delivery because the witness had gone quiet, then paid on the third numbered attempt — and keeps the summary
cards short around it.

| # | Card | Says |
| --- | --- | --- |
| 01 | The promise | A stop-loss is a promise about time; today it is a keeper, a server holding your key, or one thin pool anybody can push down. Footer: on this deployment, 5 paid crossings in 1.00–2.40 s and 4 refusals, 3 of them for a witness that had gone quiet. |
| 02 | Architecture | Two Base pools publish their reserves in their own logs; a Lasna contract mirrors both; a guard on Base holds the position, pays it out, and re-reads both venues when the money is about to move. |
| 03 | **The refusal** | ALPHA 2,438.76 against BETA 2,492.53 — 2.2% apart, inside the band. What failed was time: BETA had not published for 364 s against `COMPARISON_TTL = 300`. The delivered callback was refused one second after the crossing: `CORROBORATION_LOST(COMPARISON_STALE)`, nothing sold, escrow 1.60 mWETH untouched, attempt 1 of 5. Attempt 2 was refused the same way. |
| 04 | **The retry** | The witness republished a dust quote and the same rule version was paid: 1.60 mWETH → 3,810.56 mUSDC at 2,438.76, floor 3,777.06, 1.00 s after the log that re-evaluated it. The same reaction swept the rule armed since the morning: 2.50 mWETH → 5,667.91 mUSDC at 2,342.54, priced against the depth the first sale left. |
| 05 | The record | Five payments, four refusals, one deployment: 2,354.15 · 4,522.99 · 3,585.77 · 3,810.56 · 5,667.91 mUSDC; refusals listed with the reason that produced each. |
| 06 | Three transactions | The newest loop: origin swap → Lasna decision → Base payment, with blocks, gas and hashes. |
| 07 | Measured | 1.00 s, 5 Base blocks, from the nodes' own `timestampMs`; what Lasna asked for reached Base with only the sender filled by the proxy; the guard re-read the venue, the witness and the owner's floor. |
| 08 | Proof | 6 of 6 contracts verified on Sourcify (screenshot of the guard's page), 167 tests, 226 single-point mutants killed across six operators. |
| 09 | The live sandbox (4 stills) | The dashboard's §04, dragged by hand: 2,700 (nothing to protect), 2,300 (BETA corroborates within 8.7% — PROTECTS), 2,300 with the witness unchecked (NO SALE — an absent vote), 2,199 (a 13.6% dislocation only one venue prints — still no sale). |
| 10 | Reproduce | 167 tests with no network, `./verify.sh`, `python3 ops/verify_chain.py`, the four deployed addresses, and the sandbox URL. |

The hosted file is `https://check.amerb.com/pulseguard/pulseguard-demo-v8.mp4` (served as `video/mp4`, HTTP 200
and 206 verified; the same file is committed at `demo.mp4` and also served as `/pulseguard/demo.mp4`).

Earlier cuts (v3–v7), what each of them covered, and why the 209-second and 145-second assemblies were dropped,
are in `docs/run3/`, `docs/run4/` and the git history of this file: the rule is that the export is refused above
120 s, because a judge's first pass is shorter than that.
