# Every deployment, in order — and how each interval is measured

The repository keeps every deployment it has made, because a record is only worth what the rest of the history
says about it. Each row below is a separate deployment with its own addresses; the archived `deployments.json`
and `evidence.json` in `docs/runN/` are the untouched files from that run. The live record is the one at the
repository root; `docs/run1/` … `docs/run4/` are kept for reading, not as evidence of the current run.

| Run | Recorded (HKT) | Reactive · Guard | Loop that closed | Paid | What it established / what it got wrong |
| --- | --- | --- | --- | --- | --- |
| 1 | 2026-11-29 15:33 | `0x8722…EC4E` · `0x566a…e85` | 2.00 s | — | The first live loop. It fired on a *second venue's* quote that became credible again, and exposed three contract gaps (re-armed rule callbacks, settled rules holding mirror slots, only our own `Sync` shape understood). |
| 2 | 2026-11-29 16:55 | `0x64e1…1aB` · `0x8361…a54` | 1.60 s (8 Base blocks) | — | A clean trigger on an independent deployment; still no attempt identity on the callback and no cross-venue agreement. |
| 3 | 2026-11-29 19:34 | `0x9189…46e` · `0xA092…325` | 1.20 s (6 blocks) | 4,529.43 mUSDC | First quorum-shaped trigger and attempt ids; its review found the stale-callback race and the terminal-event loss that run 4 fixes. |
| 4 | 2026-11-29 21:16 | `0x59Dd…61C` · `0x6d8B…409` | 1.00 s (5 blocks, `timestampMs`) | 4,522.18 mUSDC | The deployment the previous review round saw; its four contract blockers are documented in `docs/run4/`. |
| 5 | 2026-11-30 (four rules) | `0xC5f7…B539` · `0x2841…5CA4` | 1.00 s · 1.20 s · 0.80 s, plus two refusals | 13,846.21 mUSDC | The current deployment: corroboration as a quorum, an `Abandoning` state that waits for Base, idempotent re-registration, a rate-limited `syncRule`, and four rules with five crossings on one pair of contracts. |

## How each interval is measured

- **Run 5 (current).** The origin block and the payment block on Base Sepolia each carry a `timestampMs` field in
  the block header; the interval is `payment.timestampMs − origin.timestampMs` (1,000 / 1,200 / 800 ms), read
  from the node, not from an explorer page. The block distance (5 / 6 / 4 blocks at 200 ms) is recorded beside
  it. `ops/latency.py` re-derives every leg by content — the Lasna transaction must embed the origin hash, and
  the Base transaction must carry the exact `protect(...)` payload — and `ops/verify_chain.py` re-checks the
  numbers against the pinned receipts.
- **Run 4.** Same method (`measured: 1000`, 5 blocks). Run 3 published block distance only
  (`originToCallback: 1200`); run 1 and run 2 predate the millisecond stamps and are given as block distance.
- **What is not claimed.** The split between relay, Lasna execution and delivery is not observable from either
  ledger. Every figure above is the two Base block headers' own difference, and nothing else.

## Why the older runs stay in the tree

Run 1's trigger was a second-venue quote that had become credible again; run 2's callback had no attempt
identity; run 3's mirror could discard a terminal event for a newer rule version and its callback could race a
re-armed rule; run 4's `_triggerPrice()` started with `corroborated = true` and could fire on one venue. Each is
described in its own folder with the fix that followed, because a reviewer who finds one of those bugs in the
history should also find what was done about it. The current contracts are tested against all of them
(`test/Integration.t.sol`, `test/PulseGuardReactive.t.sol`, `test/PositionGuard.t.sol`).
