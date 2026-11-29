# Demo script — PulseGuard (target 2:40, hard limit 3:00)

English narration, 1080p, no talking head. Every number that appears on screen comes from
`deployments.json` and `evidence.json`; every hash links to the explorer of the chain it lives on.

| # | Time | On screen | Narration |
| --- | --- | --- | --- |
| 1 | 0:00–0:10 | Title card: **PulseGuard** — a stop-loss that refuses a manipulated price. Base Sepolia ⇄ Reactive Lasna. | A stop-loss is a promise about time. This one is kept by chain logic, not by a keeper. |
| 2 | 0:10–0:30 | Problem card: three bullets — keepers are a middleman, an oracle is a middleman, and a bot holding your key is a middleman. | Today every stop-loss is somebody's bot. You trust a keeper network, or an oracle that never went down, or your own server that holds the key. If it is ten seconds late, you were liquidated ten seconds ago. |
| 3 | 0:30–1:00 | Architecture diagram: ALPHA and BETA pools (both Base Sepolia) → `PulseGuardReactive` on Lasna → `PositionGuard` on Base Sepolia. | PulseGuard moves the promise on-chain. Two venues publish their reserves in their swap logs. A reactive contract on Lasna mirrors both, prices them, and holds the user's stop rule. When a venue prints through the stop, it computes the exit and calls the guard on Base Sepolia. |
| 4 | 1:00–1:25 | Card: what `react()` does — route, mirror, price, filter anomalies, evaluate rules, compute minOut, request callback, track state. | And this is real work, not glue. It decodes and normalises reserves from venues with different decimals, in both the Uniswap-V2 and the uint256 log shapes. It throws out venues quoting more than ten percent away, so a dump into a thin pool cannot trigger everyone. It computes the exact minimum output from its own mirrored reserves, fires at most three callbacks per log with a rotating cursor, and keeps a per-rule state machine with a retry cooldown. |
| 5 | 1:25–1:40 | Card: trust boundaries — `onlyServiceProvider` + `onlyCallbackSender`, guard re-checks its own rule, `RuleProtected` / `RuleFailed` close the loop. | The guard trusts nothing on arrival: the call must come from the callback proxy, the injected sender must be our reactive contract, and the guard re-checks its own rule — and its version nonce — before it moves a token. Then it reports back through its own events, so a failed swap is visible instead of silent. |
| 6 | 1:40–1:55 | Terminal panel: the real deployment and the armed rule (`fund`, `registerRule`) with hashes. | Here it is running. Two venues, two tokens, the guard, and the reactive contract subscribed to ten log types. A user escrows two mWETH and arms a stop at two thousand one hundred. |
| 7 | 1:55–2:20 | Three explorer screenshots side by side: origin swap on Blockscout, the reactive transaction on Reactscan, the callback on Blockscout. | Then one trade: somebody sells one mWETH into the ALPHA pool and the quote falls to two thousand and sixty-seven. That is transaction one. Reactive Network picks up the log and runs `react()`, transaction two. It prices both venues, sees the rule breached, computes the floor, and requests a callback. Transaction three: the guard sells the position and pays the owner. |
| 8 | 2:20–2:35 | Latency card with the measured numbers and the dashboard snapshot. | From the price move to the protected position: {{LAT_3}} end to end — {{LAT_1}} to the reactive transaction, {{LAT_2}} to the callback. On the old seven-second Reactive that same loop could not fit in a block. |
| 9 | 2:35–2:45 | Test card: 79 tests, 0 failing — unit, boundary, auth, failure-rollback and fuzz. | Seventy-nine tests, no network needed: pool maths, LP accounting, both authentication guards, slippage failure leaving the escrow intact, cooldown, retry, re-arm, and a fuzz pass that a swap can never drain a reserve. |
| 10 | 2:45–2:55 | Closing card: addresses on both chains (Lasna and Base Sepolia), repo, `ops/deploy.py`, dashboard. | Everything is reproducible from the repo: deploy, arm, trigger, measure. PulseGuard: a stop-loss that fires in under a second, and refuses a price that lies. |

## Recording notes

* Each card is rendered from live data by `ops/build_video.py` (Pillow + edge-tts + ffmpeg).
* The three explorer screenshots are real captures of the submitted transactions.
* Narration is synthesised at 1.0 speed; if a scene overruns, trim the narration text in
  `ops/build_video.py` rather than speeding the audio up.
