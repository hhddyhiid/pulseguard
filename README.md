# PulseGuard — a cross-chain stop-loss that will not act on a single venue's price

**Reactive Omni Buildathon · track: Every Second Counts · Base Sepolia ⇄ Reactive Lasna**

A stop-loss is a promise about *time*, and every version of it today is somebody's bot: a keeper you pay, a
server that holds your key, or a network that cannot see the chain where the price is actually formed.
PulseGuard moves the promise on-chain. Two price venues on Base Sepolia publish their reserves in their own
swap logs; a reactive contract on Lasna mirrors both venues and the user's armed rules, and when the venue the
position will be sold into prints through the stop, it computes the exact exit floor from reserves it mirrored
itself and asks a guard on Base Sepolia to sell.

The part that makes it more than a trigger is that **the chain holding the money does not trust the chain that
made the decision**, and **neither chain trusts a single venue's quote**:

* **Lasna decides, Base verifies.** `protect()` re-reads the venue's own reserves on Base Sepolia and refuses
  to sell unless the venue itself is at or below the user's stop *right now*, and unless the fill would clear
  both the user's slippage tolerance and an absolute floor the user set. A wrong (or compromised) reactive
  answer can waste gas; it cannot sell a position whose stop was never crossed, and cannot sell below the
  price the user wrote down.
* **A sale needs a corroborated price.** The trigger is the execution venue's own quote, but it only counts
  when every other venue with a fresh quote agrees within 10%. A single pool pushed down through the stop -
  the cheapest way to make a stop-loss dump a position - is reported as `VenueAnomaly` and fires nothing.
  The recorded control run does exactly that: ALPHA is pushed 13.4% down, through the stop, and the answer is
  no callback at all.
* **One decision, one attempt.** Every callback carries a rule version *and* a monotonically increasing
  attempt id. Re-delivering the same decision - by a retrying proxy, a replay, or a bug - changes nothing and
  spends none of the user's five attempts.
* **A refusal does not take the protection away; a lost callback cannot hide.** A market refusal (the venue
  recovered, the fill would be under the user's floor) leaves the rule armed for the next crossing. A
  callback that produces no answer at all is retried after a cooldown, and when a rule has spent its attempts
  the reactive contract ends it *on both chains* (`abandon()`), so a position can never stay locked behind a
  callback the network cannot deliver.
* **Late events cannot resurrect or evict.** Every end-of-rule event names its version; a version newer than
  the one the mirror tracks is adopted and frees the slot, so a finished rule neither keeps a slot a live rule
  needs nor comes back when its old registration is redelivered.

> In a hurry? [`docs/JUDGE_GUIDE.md`](docs/JUDGE_GUIDE.md) walks the three transactions in two minutes.

```
Base Sepolia (200 ms blocks)         Reactive Lasna (1 s, instant finality)   Base Sepolia
────────────────────────────         ─────────────────────────────────────   ─────────────────
ALPHA pool: someone sells WETH       PulseGuardReactive                     PositionGuard
  → Swap/Sync logs          ─log─▶  mirrors reserves from every venue, ──▶   protect()
  → price falls through the stop     prices the execution venue,             re-reads the venue,
BETA pool: second venue     ─log─▶  requires the other venues to agree,      checks the user's own
                                     computes minOut, numbers the attempt     floors, sells, pays
```

## Status — the recorded run (2026-11-29 22:36 HKT)

| | |
| --- | --- |
| Origin event | a 3 mWETH sell into ALPHA moves it **2,499.48 → 2,322.36** USDC/WETH, under the armed stop of 2,400 |
| Trigger price | the execution venue's own mirrored quote, corroborated by BETA (7.1% apart, inside the 10% band) |
| Reactive decision | Lasna mirrors the new reserves, computes `minOut` **4,476.96 mUSDC** and requests the callback |
| Callback | the proxy delivers `protect()`; the guard re-reads the venue on Base Sepolia, sells the escrowed 2 mWETH for **4,522.18 mUSDC** and pays the owner |
| Full loop | **1.00 s** from the trade to the payment: Base blocks 65,181,563 → 65,181,568, five 200 ms blocks; the node's own block headers read `timestampMs` 1,795,958,181,400 → 1,795,958,182,400 |
| Control run | ALPHA pushed to 2,163.78, **13.4%** away from BETA and below the stop → `fires()` unchanged at 0, `VenueAnomaly` on Lasna, nothing sold; ALPHA then bought back to 2,499.48 |
| Tests | **132 passing** / 0 failing (`forge test`), including the adversarial ones |

The same loop was measured on the previous deployment too: six Base blocks, **1.20 s** (`docs/run3/`). Two
deployments, two automatic payments, 1.00 s and 1.20 s - and the earlier one needed no owner retry once its
callback gas limit was 400,000.

### Every outcome on this deployment

Judge-facing history, because a headline number is only worth what its deployment's record is worth. This
deployment armed exactly one rule; there is nothing cancelled, retried or hidden behind it.

| Rule | Armed | Crossing | Outcome |
| --- | --- | --- | --- |
| control (no rule involved) | — | ALPHA dislocated 13.4% below BETA at 22:31 | **no callback**, `VenueAnomaly` on Lasna, `fires()` 0 → 0; ALPHA restored |
| v1 | 22:28, stop 2,400, tolerance 150 bps, absolute floor 4,280.12 mUSDC | 22:36:21 (Base block 65,181,563) | **paid automatically** at 22:36:22 (block 65,181,568), 1.00 s later, 400,000 callback gas, no owner retry |

That is the whole story of this deployment: one rule, one automatic payment, one control that refused to act.
The previous deployment's messier history (a cancelled rule, and a rule that paid only after five owner
retries because the callback gas limit was still the 300,000 default) is kept in `docs/run3/`, not quietly
deleted - and the fact that it is *not* the run above is the point of the fresh deployment.

Every hash below is on a public explorer, and `ops/latency.py` re-derives the three of them from the chain: it
finds the Lasna transaction by the origin hash embedded in its payload, and the callback by the exact
`protect(...)` payload Lasna asked for (user, `minOut`, trigger price, rule nonce, attempt id, observation
time, decision time) plus the guard's own `RuleProtected` event. `ops/verify_chain.py` re-checks the whole
record by hash, with no discovery window, and exits non-zero if any number disagrees.

## 1. The problem

A price can recover between a stop trigger and its callback, and a price can be moved on purpose. Both are
measured here: the recorded run sells into a venue that is genuinely under the stop, and the control run shows
what happens when one pool is pushed down while the other still quotes the market - nothing does. Keeping that
promise today means trusting a middleman: a keeper network (paid, and it can be down, censored or
front-run), a bot on a VPS (it holds your key), or an automation network that only sees one chain. Reactive Omni changes the shape of the problem - reactive contracts read another chain's
logs and act inside the same second - and PulseGuard is the natural use of that: **the signal comes from a
venue, the money sits in a vault, the brain is on another chain, and every side checks what it can see.**

## 2. What runs

| Contract | Chain | Job |
| --- | --- | --- |
| `PulsePool` **ALPHA** | Base Sepolia | The execution venue: a constant-product pool (x·y=k, 30 bps) that emits `Swap` with the post-trade reserves and `Sync` on every reserve change. The price feed, with no oracle to trust. |
| `PulsePool` **BETA** | Base Sepolia | A second venue for the same pair - the corroborating quote, and the pool the control run dislocates. |
| `PositionGuard` | Base Sepolia | Holds the user's escrowed WETH and the authoritative stop rule. Executes `protect()` only after its own verification, then reports `RuleProtected` / `RuleFailed` / `RuleAttemptRefused` / `RuleAttemptDiscarded` back to the reactive side. |
| `PulseGuardReactive` | Reactive Lasna | Subscribes to 2 venues × (`Sync`, V2 `Sync`, `Swap`) + 6 guard events (**12 subscriptions, 9 event signatures**). Mirrors reserves and rules, prices the venue, requires corroboration, evaluates rules on every log, computes `minOut`, numbers and requests callbacks, retries, and ends rules whose attempts are spent. |
| `TestAsset` | Base Sepolia | 6-decimal mUSDC and 18-decimal mWETH, so the decimal normalisation is the real thing. |

### What the reactive contract does on every log (this is the work, not glue)

1. **Routes** by `topic0` and `chainId`; logs from anyone it did not subscribe to are dropped before any work.
2. **Mirrors reserves** from `Swap` / `Sync` payloads, normalising a 6-decimal leg and an 18-decimal leg onto
   one 1e18 footing, bounding reserves (`MAX_RESERVE`) so a hostile payload cannot overflow, accepting the
   Uniswap-V2 `Sync(uint112,uint112)` shape by decoding full words and rejecting high bits instead of
   reverting (a revert in `react()` is still billed), and bounding a venue's own timestamp before narrowing it
   to `uint64` so a wild value is dropped instead of wrapping.
3. **Advances a watermark** per venue, so a late log cannot roll the mirror back; a venue that publishes zero
   or absurd reserves **loses its quote** rather than having the last good price carried forward; a quote
   nobody refreshed for an hour is not priced at all.
4. **Prices** the execution venue: `price = usdcReserve · 10¹² · 1e18 / wethReserve`, integer only.
5. **Requires corroboration**: every other venue with a fresh quote must agree within 10%, or the prices are
   reported in `VenueAnomaly` and **no rule is evaluated at all** for that log.
6. **Evaluates** the mirrored rule table with a rotating cursor, so more armed rules than
   `MAX_FIRES_PER_REACT` cannot starve the tail.
7. **Computes the exit**: `amountOut = f·in·R_out/(R_in + f·in)` on the execution venue's mirrored reserves,
   `minOut = amountOut·(1 − min(keeperSlippage, userTolerance))`. When several rules fire on one log, each
   floor is priced on the reserves the previous sale left behind.
8. **Numbers the attempt** (`attemptId = attempts + 1`), schedules the callback inside a `try/catch` so one
   rule's scheduling failure cannot unwind the reserve update or the other rules' callbacks, and records the
   origin chain's price-observation time separately from the decision time.
9. **Runs a bounded state machine** per rule: `Armed → Pending(cooldown) → Done|Failed`, re-arming if the
   price recovers before the callback lands, retrying if no answer arrives, and after
   `MAX_DELIVERY_ATTEMPTS` (5) issuing `abandon()` so the guard ends the rule and the escrow is free again.

### What the guard verifies before it moves a token

| Check | Why |
| --- | --- |
| `onlyServiceProvider` + `onlyCallbackSender` | the call came through this chain's callback proxy **and** names our reactive contract |
| `rule.active`, `rule.nonce == nonce_` | the decision is about the rule that is live right now |
| `attemptId_ > rule.lastAttempt` | one decision, one attempt: a re-delivered or replayed callback is discarded without touching the rule or spending an attempt |
| `decidedAt ≤ now + 60 s`, `now ≤ decidedAt + 300 s` | the decision's age is measured from the trigger, never from when the order was placed |
| `observedAt ≤ now + 60 s`, `now ≤ observedAt + 3600 s` | the *price* behind the decision is aged separately: a fast relay carrying an hour-old quote is still a stale quote |
| `triggerPrice ≤ stopPrice` | a quote above the user's stop is not a stop-loss trigger, whoever computed it |
| `venueSpotPrice() ≤ stopPrice` | **the venue itself**, read from its reserves on this chain, is at or below the stop now |
| `quoteOut(amount) ≥ rule.minOutAbsolute` | the user's own absolute payout floor: however the quote was produced, the guard will not fill below it |
| the fill floor is `max(minOut_, quoteOut(amount)·(1 − userTolerance), minOutAbsolute)` | the guard can only tighten the floor, never loosen it |
| payout outside the swap's `try` | a failed USDC transfer reverts the whole call, so no swapped token is stranded |

Two kinds of "no", and they are different:

* A **discarded** attempt (`RuleAttemptDiscarded`: duplicate, expired decision, stale price) costs the user
  nothing. The rule, its attempt budget and the escrow are exactly as they were.
* A **refused** attempt (`RuleAttemptRefused`, naming the rule version and the attempt) is a verdict about
  the world: the venue recovered, there is no liquidity, or the fill would be under the user's absolute
  floor. The rule stays armed and the mirror re-quotes from fresh reserves; the fifth one ends that version.

## 3. Deployed addresses

**Reactive Lasna** (chain 5318007, lREACT)

| Contract | Address |
| --- | --- |
| `PulseGuardReactive` | `0x59Dd132926877171388786c1D52dbaa5f2D9661C` |

**Base Sepolia** (chain 84532)

| Contract | Address |
| --- | --- |
| `PositionGuard` | `0x6d8B71194950dBeE26518AD5FCF754D52a3B4509` |
| `PulsePool` ALPHA (execution venue) | `0xAd112b78A9A84d3cC288e5507E5c4F97942f079a` |
| `PulsePool` BETA (corroborating venue) | `0xB9e932Ac5e847814954775F040062627127A9303` |
| `TestAsset` mUSDC (6 dp) | `0xE98CBfc3007e6C89186517c95973b72475222c71` |
| `TestAsset` mWETH (18 dp) | `0x4033C928c2D9Bd1Ffb24Add5235A9e116eeC1Cb4` |

## 4. The loop that was recorded

| Leg | Transaction | What it shows |
| --- | --- | --- |
| Origin event | [`0xcb88fbb19217e6376c669c0b866856ffef671a7acdaa46f15c45a658fdd17720`](https://base-sepolia.blockscout.com/tx/0xcb88fbb19217e6376c669c0b866856ffef671a7acdaa46f15c45a658fdd17720) | `swapExactIn` on ALPHA: 3 mWETH sold, the venue's quote moves 2,499.48 → 2,322.36 |
| Reactive | [`0x010b44517c930fd2dffb6592c374fa3e2945d1ab9bf43b2cfafbb59f09dfddfb`](https://lasna.reactscan.net/tx/0x010b44517c930fd2dffb6592c374fa3e2945d1ab9bf43b2cfafbb59f09dfddfb) | the Lasna transaction that consumed that log (its input embeds the origin hash), mirrored the reserves, computed `minOut` 4,476.96 and requested the callback |
| Callback | [`0x9628043c17de9a9e6aa87a7abbbdf277c9a7f039a0f1a86085133bf8947ff9df`](https://base-sepolia.blockscout.com/tx/0x9628043c17de9a9e6aa87a7abbbdf277c9a7f039a0f1a86085133bf8947ff9df) | `deliverCallback` → `protect()`: the guard verifies both sides, sells 2 mWETH, pays **4,522.18 mUSDC** to the owner |

The control run's dislocation and the `VenueAnomaly` it produced are in `deployments.json` (`controlRuns`)
and are checked by `ops/verify_chain.py` too: the anomaly transaction
`0x8f365c57dd27e1c99fe58684b67c120bbf7728fe9309a3b6947e4d0a9a67db59` embeds the control trade, contains no
`ProtectionRequested`, and the rule stayed armed through it.

`evidence.json` holds the same record in machine-readable form: block numbers, the node's millisecond block
stamps, gas per leg, the requested `protect(...)` arguments, the delivered ones, and the guard's decoded event
(`amountIn`, `amountOut`, `triggerPrice`, `minOut`, `nonce`, `attemptId`).

## 5. Reproduce it

```bash
make verify                    # forge build + 132 tests + the whole loop on a local anvil chain
./verify.sh                    # the same three steps, for a box without make
python3 ops/verify_chain.py    # re-check the recorded transactions over plain RPC, no key needed
```

`make verify` needs only Foundry (`forge`, `cast`, `anvil`). It deploys the four contracts on a local chain
with the Reactive system contract mocked at `0x8888…8888`, arms a stop, dislocates the execution venue and
proves nothing fires, replays the pool's real `Swap` log into `react()` exactly as the network would, delivers
the callback from the proxy address, and asserts the outcome from the protection's **own receipt** - owner
paid, floor respected, mirror slot freed.

### A fresh deployment, start to finish

The published run's files are `deployments.json` and `evidence.json` in the repository root. A reviewer who
wants their own deployment starts from an empty manifest, in a separate checkout, and keeps the published
evidence untouched:

```bash
git clone https://github.com/hhddyhiid/pulseguard && cd pulseguard
cp .env.example .env.testnet       # a throwaway testnet key, funded from the Reactive faucet
make verify                        # build + tests, no chain needed
python3 ops/deploy.py fresh        # archive deployments.json + evidence.json into docs/runN/, then clear them
python3 ops/deploy.py contracts    # deploy + wire both chains
python3 ops/deploy.py liquidity    # seed both venues at 2,500 USDC/WETH
python3 ops/deploy.py rule         # escrow 2 mWETH, arm the stop (stop 2,400, tolerance 150 bps, absolute floor 88%)
python3 ops/deploy.py sync         # wait until Lasna has mirrored the reserves and the rule
python3 ops/deploy.py control      # dislocate ALPHA: must fire nothing, must emit VenueAnomaly
python3 ops/deploy.py trigger      # ALPHA's own quote crosses the stop: the origin event
python3 ops/latency.py             # tie the three legs together by their content, write evidence.json
python3 ops/verify_chain.py        # re-derive every number from the chain
python3 ops/build_video.py         # render the demo video from deployments.json + evidence.json
```

`ops/deploy.py contracts` sets `callbackGasLimit = 400_000` with `setCallbackGasLimit` after deploying the
reactive contract, because **400,000 is what the recorded run used**; the contract's own default is 300,000,
and at that default a Base Sepolia delivery was observed to be dropped and had to be retried by hand (that
story is in `docs/run3/`). Deployment is idempotent and cached in `deployments.json`, so a run that dies half
way can be repeated without paying for what already landed.

Recording the video additionally needs `pip install -r requirements.txt` (Pillow + an ffmpeg build + edge-tts);
nothing else in the repository does.

## 6. What this is not (the honest limits)

* **Corroboration is not an oracle.** Two venues agreeing is much harder to fake than one venue, but if both
  venues are pushed together the guard still only has the price it is told, plus the user's absolute floor.
  The floor is the backstop: a fill under it is refused even if every venue agrees. A production version
  would add a time-weighted reference and more venues, and the deviation band would be calibrated rather than
  chosen.
* **A single venue that has genuinely crashed while the other has not** is indistinguishable from a
  manipulation, and PulseGuard's answer is to refuse to act. That is a deliberate trade - not selling into a
  dislocation - and it means a real, single-venue crash is handled by the user's absolute floor and by
  re-arming, not by an automatic sale.
* **The mirrored rule table is a shared resource** (32 live rules; the guard caps itself at 28 so it fills
  first). A production version would charge rent per slot or give each user a derived slot; filling the table
  costs a griefer dust today.
* **The mirror's delivery-attempt budget is per user slot, not per rule version.** If a re-arm of the same
  slot arrives while the mirror still tracks the previous version (its cancel was missed), the new version
  starts with the attempts the old one spent - it can be ended (and its escrow freed) after fewer retries than
  a fresh rule. The guard resets its own counter on every registration, and a cancel or an abandonment wipes
  the slot, so the effect is a shorter retry budget, never a stuck position.
* **Latency is what the two ledgers can prove**: block distance on Base Sepolia's 200 ms blocks, measured from
  the node's own block-header `timestampMs` fields. The individual hop durations (relay, Lasna execution,
  delivery) are not observable from either chain and are not claimed.
* **Testnet assets are mintable by the deployer** and the venues are small; the point is the loop and the
  verification, not liquidity.
* **If the callback path itself is dead** (the proxy or the network is not delivering anything), the mirror's
  `abandon` is issued through the same path and can be lost with it; from its own chain the guard cannot tell
  "a late decision" from "a network that stopped", so the user's `cancelRule()` is the way out. That is a
  property of a two-chain system, not a missing check - but it is why `cancelRule` is one call and why the
  guard never blocks a withdrawal behind a rule the user disarms.
* **The callback proxy is trusted to say who called.** `onlyCallbackSender` believes the sender the
  destination chain's proxy injects, and that proxy is an upgradeable contract run by Reactive Network.
  Nothing on Base Sepolia can prove a payload was produced on Lasna; the guard is built so a wrong payload can
  only waste gas - it cannot choose the venue, the price, or the floor.
* `docs/run1/`, `docs/run2/` and `docs/run3/` keep the earlier runs, including the bugs they exposed (a
  stale-callback race, a packed private key, a terminal event the mirror could discard, an attempt budget a
  duplicated delivery could spend, a demo that trusted its own arithmetic) and what fixed them.

## 7. Layout

```
src/amm/PulsePool.sol                venue: x·y=k, emits Swap/Sync with reserves
src/guard/PositionGuard.sol          vault + the second opinion on the paying chain
src/reactive/PulseGuardReactive.sol  the brain: mirror, prices, rules, attempts, callbacks
src/library/PulseMath.sol            closed-form price and swap maths, bounded
src/reactive-lib/                    thin interfaces + AbstractReactive/AbstractCallback/Payer
test/                                132 tests (forge), including adversarial paths
ops/                                 deploy, local demo, latency, chain audit, video, test report
dashboard/                           static page that reads both chains over public RPC
docs/                                architecture, judge guide, submission text, earlier runs
```

A read-only dashboard that queries both chains over public RPC is served at
https://check.amerb.com/pulseguard/dashboard/ and the 87-second demo at
https://check.amerb.com/pulseguard/pulseguard-demo-v4.mp4.

MIT licensed. No server, no key, no off-chain component runs anywhere.
