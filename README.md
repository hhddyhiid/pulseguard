# PulseGuard — a stop-loss that refuses a manipulated price

**Reactive Omni Buildathon · track: Every Second Counts · Base Sepolia ⇄ Reactive Lasna**

Most on-chain stop-losses trust one price. This one asks a harder question first: *is the price lying?*
A trade on one Base Sepolia venue moves its quote; seconds later a position held in a guard is exited
into stablecoins, with a slippage floor the reactive contract computed itself from reserves it mirrored
log by log — **and only if the quote it acted on survived a cross-venue credibility check**. No keeper
bot, no backend, no oracle service: event logs, a contract that does real arithmetic on another chain,
and a callback.

The three things that make it more than a trigger:

* **It can refuse.** Every venue is priced against the execution venue; a pool quoting more than 10%
  away is treated as manipulated and ignored (`VenueAnomaly`). During the recorded run a 5 mWETH dump
  into the second venue moved it 11.4% away and fired **nothing**; the control transaction is in
  `deployments.json` next to the one that did fire.
* **The number it acts on is computed, not passed in.** `minOut` comes from the mirrored reserves of the
  execution venue at fire time, so the exit cannot be sandwiched into nothing.
* **A late callback cannot move a newer decision.** Each rule carries a version nonce; a callback queued
  for rule v1 cannot sell a position the user re-armed as rule v3 — the guard answers `STALE_RULE` and
  the funds stay put.

> **In a hurry? [`docs/JUDGE_GUIDE.md`](docs/JUDGE_GUIDE.md) walks the three on-chain transactions in two minutes.**

```
Base Sepolia (200ms blocks)          Reactive Lasna (1s, instant finality)   Base Sepolia
───────────────────                  ────────────────────────────────────    ────────────
ALPHA pool: someone sells WETH       PulseGuardReactive                      PositionGuard
  → Swap / Sync logs        ──log──▶ mirrors reserves from every venue, ──▶  protect(user, minOut)
  → price 2,500 → 2,067              prices them, evaluates every armed       swaps the escrowed
BETA pool: second quote     ─log──▶  rule, computes the exact minOut floor    mWETH into mUSDC
                                     and asks for the callback                 and pays the owner
```


> **Status (2026-11-29 16:55 HKT).** Live on testnet, end to end, with a clean recorded loop. One
> 1 mWETH sell into ALPHA left the venue quoting **2,066.70 USDC/WETH**, below the armed stop of 2,100 →
> the Lasna contract mirrored the new reserves, computed a `minOut` of **3,989.39 mUSDC** from them and
> requested the callback → the proxy delivered `protect()` on Base Sepolia, the guard sold the escrowed
> 2 mWETH for **4,029.69 mUSDC** and paid the owner, **1.6 s (eight 200 ms Base blocks) after the
> trade** — the relay's batching, not the reactive hop, is what dominates that number (an earlier loop
> measured 1.6 s). Before it, a control run dumped 5 mWETH into the second venue, which put that quote
> 11.4% away from the execution venue: `fires()` stayed unchanged. Tests: **79/79 pass**. `docs/run1/`
> keeps the first, messier run and what it taught us. Every hash below is on a public explorer, and
> `ops/latency.py` re-derives them from the chain instead of trusting notes.

## 1. The problem it solves

A stop-loss is a promise about *time*. If the price of your collateral falls through your stop and
nothing happens for ten seconds, you were liquidated ten seconds ago. Every existing way to keep
that promise is a trusted middleman: a keeper network (which you must pay, and which can be down,
censored, or front-run), a bot on a VPS (which holds your key), or a chain-specific automation
network that cannot see the other chain where price discovery actually happens.

Reactive Omni changes the shape of the problem: reactive contracts read event logs on Base Sepolia —
which prints a block every 200ms — and act on another chain inside the same second (~1s blocks,
instant finality on Lasna). That is the first time a stop-loss can be *on-chain logic* instead of an
off-chain promise.

PulseGuard leans into exactly the part that Reactive is uniquely good at:

* **the signal comes from a venue, the money sits in a vault, the brain is on another chain** — price
  discovery on two Base Sepolia pools, the protected position in a guard, the decision on Lasna;
* **the decision needs state** — mirrored reserves, mirrored rules, a retry cooldown, per-rule
  status — not a one-line `if`;
* **the action needs a computed number** — a `minOut` derived from live mirrored reserves, so the
  exit cannot be sandwiched into nothing;
* **the loop must close** — the guard reports back through its own events, and the reactive
  contract settles the rule it fired.

---

## 2. What actually runs (the four pieces)

| Contract | Chain | Job |
| --- | --- | --- |
| `PulsePool` | Base Sepolia — **ALPHA** and **BETA** | Two small constant-product venues (x·y=k, 30 bps) trading the same pair on the same chain, like two DEXes. Every trade emits `Swap` **carrying the post-trade reserves**, every reserve change emits `Sync`. They are the price feed — no oracle to trust. |
| `PositionGuard` | Base Sepolia | Escrows the user's mWETH, holds the user's stop rule (source of truth for the money), and executes `protect()` on a callback: sells the position into the ALPHA pool with the `minOut` the reactive side supplied. |
| `PulseGuardReactive` | Reactive Lasna | Subscribes to 2 venues × (`Sync`,`Swap`) + 4 guard events. Mirrors reserves and rules, prices every venue, evaluates rules on every log, computes `minOut`, requests the callback, tracks rule status and retries. |
| `TestAsset` | Base Sepolia | 6-decimal mUSDC and 18-decimal mWETH so the price maths is the real thing, not 1:1 play money. |

### Why the reactive contract is not "bolted on"

`PulseGuardReactive.react()` does all of the following per log, on-chain, with no external input:

1. **Routing** by `topic0` and `chainId`; drops logs from venues or contracts it did not subscribe to.
2. **Reserve mirroring** from `Swap`/`Sync` payloads, with a normalisation step (`usdcIsToken0`,
   `usdcScale`) so a 6-decimal and an 18-decimal leg are compared on one 1e18 footing, and a
   sanity bound (`MAX_RESERVE`) that rejects absurd payloads.
3. **Price computation** `price = usdcReserve · 10¹² · 1e18 / wethReserve` — closed form, integer only.
4. **Manipulation filter**: the lowest credible quote across venues wins, but a venue quoting more
   than 10% away from the execution venue is treated as an anomaly and ignored (a stop-loss must not
   be triggerable by dumping into a thin pool).
5. **Rule evaluation** over the mirrored rule table, with a rotating cursor so more rules than
   `MAX_FIRES_PER_REACT` do not starve the tail.
6. **Slippage floor**: `amountOut = f·in·R_out/(R_in + f·in)` against the execution venue's mirrored
   reserves, then `minOut = amountOut · (1 − slippageBps)`.
7. **Callback request** through `SYSTEM.requestCallbackV_1_0`, with the placeholder address the
   proxy overwrites so the guard can authenticate the sender.
8. **State machine** per rule: `Armed → Pending(cooldown) → Done|Failed`, with an automatic re-arm if
   the price recovers before the callback lands, and a retry if it does not.

The guard, in turn, trusts nothing that arrives: `onlyServiceProvider` (the call came from the
callback proxy) **and** `onlyCallbackSender` (the injected sender is *our* reactive contract), then
re-checks its own rule state before spending a token, and reports `RuleProtected` or `RuleFailed`
back to the reactive side. A failed swap does not silently eat the position: the escrow stays, the
rule is disarmed, and the reactive side learns about it through the same event loop.

---

## 3. Deployed addresses

**Reactive Lasna (chain 5318007, lREACT)**

| Contract | Address |
| --- | --- |
| `PulseGuardReactive` | `0x64e11badE4132fF383539Ea3472c0AfC6e2531aB` |

**Base Sepolia (chain 84532, ETH)**

| Contract | Address |
| --- | --- |
| `TestAsset` mUSDC (6) | `0x9d614AfdD75434E29bfF6cc18DFa84757416F521` |
| `TestAsset` mWETH (18) | `0xBBbE0902f207B5DAE0580c43578F4a8b55682F6D` |
| `PulsePool` ALPHA (fee 30 bps) | `0x0B9D73549DCfBa123ff7F13C360687Fb5f79b8D8` |
| `PulsePool` BETA (fee 30 bps) | `0x0aC07B3A2ebeBc6D8FA6429eDE6D3ceDC5D5c3a4` |
| `PositionGuard` (callback proxy `0x476F44b11F5C942c58f4c8E3d0300E5710743585`) | `0x8361Fa3043472Eb0539cEe07cf4a4f577eA94a54` |

Deployer / demo user (throwaway testnet key, `.env.testnet`): `0x9727D5C6F0c31F3d6e1f9DeB4aA370612D8141f3`

## 4. The loop, with real transactions

| # | Chain | What | Transaction |
| --- | --- | --- | --- |
| 1 | Base Sepolia | A trader sells 1 mWETH into ALPHA; the venue's quote is left at **2,066.70** USDC/WETH, below the armed 2,100 stop | [`0xdb180701918f7acd2190cf7d4dc966c62e017ff41d79341e2c79e72410081d75`](https://base-sepolia.blockscout.com/tx/0xdb180701918f7acd2190cf7d4dc966c62e017ff41d79341e2c79e72410081d75) |
| 2 | Reactive Lasna | `react()` mirrors the new reserves, prices both venues, sees the rule breached, computes `minOut` = **3,989.39 mUSDC**, requests the callback carrying the rule's nonce | [`0x3d07cb22e4014fdb08263bc8734d99b6eb9ba6dc113a56afd753dd10b175021f`](https://lasna.reactscan.net/tx/0x3d07cb22e4014fdb08263bc8734d99b6eb9ba6dc113a56afd753dd10b175021f) |
| 3 | Base Sepolia | The callback proxy delivers `protect()`; the guard sells the escrowed 2 mWETH for **4,029.69 mUSDC** and pays the owner | [`0x39593f5f1e59f99181d98b23841e9e7b9702490d62c0a285207492566b73fa20`](https://base-sepolia.blockscout.com/tx/0x39593f5f1e59f99181d98b23841e9e7b9702490d62c0a285207492566b73fa20) |

**Measured latency** — `ops/latency.py` recomputes it from the chain, and the two chains' clocks are
only second-granular, so the end-to-end number is the Base Sepolia block distance:

| Segment | Latency |
| --- | --- |
| origin event → reactive transaction | **same second** (the Lasna block arrived inside the origin's second) |
| reactive transaction → callback transaction | **≈1.6 s** |
| origin event → position protected (end to end) | **1.6 s** — origin block 65,103,220 → callback block 65,103,228, eight Base blocks at 200 ms |

Recorded on 2026-11-29 16:55 HKT. Raw record: [`evidence.json`](evidence.json) (it also keeps the raw
timestamps and the measured clock skew between the two testnets).

> Why this needs Omni: the same loop on the previous Reactive (≈7s blocks) added a fixed ~7s to
> every hop, and a keeper bot adds a polling interval plus a signature. Here the only steps between
> the price move and the exit are two block times.

---

## 5. Repo layout

```
src/
  reactive/PulseGuardReactive.sol   the brain (subscriptions, mirror, pricing, rules, callbacks)
  guard/PositionGuard.sol           escrow + rule + protect() callback entry point
  amm/PulsePool.sol                 constant-product venue that publishes its reserves
  token/TestAsset.sol               minimal ERC-20 (no external dependencies at all)
  library/PulseMath.sol             price / swap-output / slippage / sqrt, all closed-form
  interfaces/                       the two interfaces the system depends on
  reactive-lib/                     vendored reactive-lib-omni (AbstractReactive, AbstractCallback, ...)
test/                               79 tests: unit, boundary, auth, failure-rollback, fuzz
ops/deploy.py                       idempotent deployment + wiring + demo driver
ops/local_demo.py                   the whole loop on a bare anvil chain, no funds needed
ops/latency.py                      finds the three txs of a loop and records the latency
dashboard/index.html                zero-dependency dashboard (reads RPC directly)
docs/DEMO_SCRIPT.md                 the 3-minute demo script, shot by shot
docs/JUDGE_GUIDE.md                 a two-minute path through the evidence, for a judge
demo.mp4                            the demo video
```

## 6. Run it

> The Foundry binaries used here are in `/workspace/bin` (not on the default `PATH`):
> `export PATH=/workspace/bin:$PATH` before `forge`/`cast`, or install Foundry normally.

```bash
# 0. the whole loop on a local EVM, no testnet funds at all
python3 ops/local_demo.py

# 1. tests (no network needed)
forge test -vv

# 2. see what the deployment would need
python3 ops/deploy.py check

# 3. deploy + wire everything (idempotent; safe to re-run)
python3 ops/deploy.py contracts
python3 ops/deploy.py liquidity     # seed both venues AFTER the subscriptions exist
python3 ops/deploy.py rule          # fund the guard and arm a 2,100 stop on 2 mWETH

# 4. arm, then trigger: one trade on ALPHA, then measure the loop
python3 ops/deploy.py sync        # wait until the mirror has reserves + the armed rule
python3 ops/deploy.py control     # dump BETA first, prove fires() does not move, then restore BETA
python3 ops/deploy.py trigger
python3 ops/latency.py

# 5. read the whole system back
python3 ops/deploy.py status

# 6. dashboard: serve only the dashboard folder (it holds its own copy of the data,
#    so the throwaway key in .env.testnet is never on a served path)
python3 -m http.server 8080 --directory dashboard
#   -> http://localhost:8080/index.html
```

`ops/deploy.py` caches every address in `deployments.json`, so a half-finished run can simply be
repeated. Nothing in this repo touches a mainnet key: `.env.testnet` holds a freshly generated
throwaway key created for this build.

## 7. Design decisions and trade-offs

**Why a hand-written AMM instead of a real DEX.** The point of the demo is the reactive loop, not the
venue. A 120-line pool with honest reserves, fees and slippage keeps the whole system auditable and
lets the price move be *ours*, so the trigger happens on demand and is reproducible by a judge. The
reactive contract subscribes to **both** reserve shapes: our `Sync(uint256,uint256,uint256)` and the
Uniswap-V2 `Sync(uint112,uint112)`, so an existing V2 pair can be watched by adding it with
`addVenue` (unit-tested in `test_uniswapV2SyncShapeIsMirrored`). Base Sepolia has no canonical V2
deployment, which is why the demo uses our own pair.

**Why two venues on one chain instead of one venue on two chains.** The track asks for a prototype on
Base Sepolia, and the real version of this problem is exactly that: two pools of the same pair on one
chain, quoting different prices because somebody just traded on one of them. The contract is not
limited to it — a venue is a `(chainId, pool)` subscription, so pointing a third venue at Unichain
Sepolia is one `addVenue` call, no code change.

**Why the guard is the source of truth, and the reactive contract only mirrors.** Reactive state and
destination state can drift (a user cancels while a callback is in flight). Money must follow the
authority that cannot be stale, so the guard re-checks its own rule and refuses to spend on a stale
mirror; the reactive side mirrors only to *decide*. Both sides report failures, so drift is visible
instead of silent. Each rule carries a **version nonce**: the callback carries the nonce the mirror
decided on, and a callback queued for rule v1 cannot sell a position the user re-armed as rule v3 —
the guard answers `STALE_RULE` and the funds stay put (`test_protect_rejectsCallbackForAnOlderRuleVersion`).
Settled rules free their mirror slot, so the 32-rule cap counts live rules rather than history.

**Why one rule per user.** It makes the mirrored table cheap to reason about, keeps `react()`'s gas
bounded, and removes the hard question of "which rule fires first" from the hot path. The cap
(`MAX_RULES = 32`, `MAX_FIRES_PER_REACT = 3` with a rotating cursor) is deliberate: a reactive
transaction has a 900k gas ceiling, so the work per log must be bounded by construction.

**The manipulation filter.** Taking the *lowest* quote across venues is the right semantics for a
stop-loss (you exit at the worst credible price), but it is also an attack surface: dumping into a
thin pool would trigger everyone's stops. Venues quoting more than 10% away from the execution venue
are ignored and emit `VenueAnomaly`. It is a heuristic, not a proof — see limitations.

**Retries need a wake-up.** A callback that never lands is detected by the `Pending` cooldown, but the
reactive contract only runs when a log arrives. `poke()` (owner-only) re-evaluates on demand; in a
production deployment the same function is what a `Cron100` subscription would call. The alternative —
subscribing to cron ticks permanently — costs REACT on every tick whether or not anything is pending,
which is the wrong trade for a demo.

## 8. Limitations, stated honestly

* **Liquidity, not bridges.** `minOut` protects the exit price; it cannot conjure depth. If the
  execution venue is thin, the protection swap reverts on slippage and reports `RuleFailed` instead of
  filling at a bad price. That is the intended failure mode, and the escrow stays with the user.
* **The mirrored price is as fresh as the last log.** A venue that moves without emitting `Sync`
  (an implementation that mutates reserves silently) would be mispriced. `PulsePool` always emits.
* **The 10% deviation band is a heuristic**, chosen for the demo's two venues. A production version
  would use a TWAP of each venue's own logs as the reference.
* **Reactive gas is real money.** `react()` is billed in REACT per log; the demo subscribes to two
  venues, which is cheap but not free. `pause()` unsubscribes everything, so an idle deployment costs
  nothing.
* **Testnet only.** Both tokens are mintable play money; the venue fee and the pool depth are
  chosen for a readable demo, not for realism.
* **Paying for execution is stateful, and getting it wrong is silent.** The system contract charges
  the reactive contract per notification; a contract that runs out of reserves accrues *debt*, and
  **any outstanding debt stops `react()` being called at all** — the contract goes quiet rather than
  failing loudly. On Lasna the base fee is a flat 100 gwei, so a deploy costs ~0.32 lREACT and each
  `react()` ~0.01–0.03 lREACT. Fund it with `depositTo(address)` on the system contract
  (`0x8888…8888`), which clears debt before it credits reserves; a plain transfer to the contract
  only raises its balance, and a balance alone does not clear debt. We hit this exact trap during the
  recorded run (the rule event was dropped while the contract was in debt) and documented the fix in
  `docs/SUBMISSION.md`; `ops/deploy.py` now checks the contract's balance before every stage.

## 9. Test report

`forge test` — 79 passing, 0 failing (see [`TEST_REPORT.md`](TEST_REPORT.md) for the full list).
Coverage highlights:

* `PulseMath` — price/quote formulas against hand-computed expectations, revert paths, fuzz checks
  that a swap can never drain a reserve and that `sqrt` is a true floor.
* `PulsePool` — LP accounting (including the locked minimum), proportional add/remove, slippage and
  deadline reverts, event payload equality, fuzz that `k` never decreases.
* `PositionGuard` — escrow accounting, free-vs-locked balance, rule lifecycle, both authentication
  guards, slippage failure leaving the position intact, pause behaviour.
* `PulseGuardReactive` — subscriptions, mirror updates, unknown-venue and chain-mismatch rejection,
  rule mirroring and cap, trigger firing with the exact computed `minOut`, cooldown, retry, re-arm,
  settlement on `RuleProtected`, terminal `RuleFailed`, anomaly filtering, cursor rotation, pause, and
  a fuzz pass over random reserves.

## 10. What is not done yet

Registration and submission on DoraHacks are intentionally **not** done: they require the entrant's
own account and consent. Everything else a submission needs — a public repository (MIT, open source),
seven deployed addresses, the three transaction hashes, the latency record, the control run and the
video — is in this folder and reproducible with `make deploy seed arm control trigger latency video`.
