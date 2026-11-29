# PulseGuard — a cross-chain stop-loss that verifies the price before it acts

**Reactive Omni Buildathon · track: Every Second Counts · Base Sepolia ⇄ Reactive Lasna**

A stop-loss is a promise about *time*, and every version of it today is somebody's bot: a keeper you
pay, a server that holds your key, or a network that cannot see the chain where the price is actually
formed. PulseGuard moves the promise on-chain. Two price venues on Base Sepolia publish their reserves
in their own swap logs; a reactive contract on Lasna mirrors both venues and the user's armed rules,
and when the venue the position will be sold into prints through the stop, it computes the exact exit
floor from the reserves it mirrored itself and asks a guard on Base Sepolia to sell.

The part that makes it more than a trigger is that **the chain holding the money does not trust the
chain that made the decision**:

* **Lasna decides, Base verifies.** `protect()` re-reads the venue's own reserves on Base Sepolia and
  refuses to sell unless the venue itself is at or below the user's stop *right now*, and unless the
  callback's floor is at least as tight as the user's own slippage tolerance. A wrong (or compromised)
  reactive answer can waste gas; it cannot sell a position whose stop was never crossed.
* **A late answer cannot move a newer decision, and a refusal does not take the protection away.** Every
  rule carries a version nonce, and every event that ends a rule names the version it ended, so a callback
  queued for rule v1 cannot touch the rule the user re-armed afterwards. The callback carries the time of
  the trigger it was computed from, so an old decision is discarded while an order armed this morning still
  executes on this afternoon's crash — and when the venue itself has recovered above the stop, that attempt
  is refused *without* disarming: the rule stays armed for the next crossing, and only a user's cancel, a
  successful protection, or `MAX_ATTEMPTS` consecutive market refusals end it.
* **The floor is computed, not passed in, and it is the user's.** The reactive side derives `minOut` from
  mirrored reserves; the guard re-derives the venue's live quote and *raises* the callback's floor to the
  user's own tolerance — never lowers it — so a stale (or optimistic) number off-chain can neither underpay
  the user nor disarm a protection the venue was willing to fill.
* **It does not let a second venue decide someone's sale.** A stop is judged — and filled — at the
  execution venue, because that is the price the position is actually sold at; a venue quoting more than
  10% away from it is reported as `VenueAnomaly` instead of being taken as a trigger. The recorded control
  run dumps 5 mWETH into the second venue — 11.2% away and **below** the stop — and nothing
  fires, which a "cheapest quote wins" implementation would not manage.

> In a hurry? [`docs/JUDGE_GUIDE.md`](docs/JUDGE_GUIDE.md) walks the three transactions in two minutes.

```
Base Sepolia (200 ms blocks)         Reactive Lasna (1 s, instant finality)   Base Sepolia
────────────────────────────         ─────────────────────────────────────   ─────────────────
ALPHA pool: someone sells WETH       PulseGuardReactive                     PositionGuard
  → Swap/Sync logs          ─log─▶  mirrors reserves from every venue, ──▶   protect()
  → price falls through the stop     prices the execution venue, evaluates    re-reads the venue,
BETA pool: second venue     ─log─▶  every armed rule, computes minOut,        checks the user's own
                                     requests the callback                    floor, sells, pays
```

## Status — the recorded run (2026-11-29 19:34 HKT)

| | |
| --- | --- |
| Origin event | a 3 mWETH sell into ALPHA moves it 2,500.00 → **2,325.97** USDC/WETH, under the armed stop of 2,400 |
| Reactive decision | Lasna mirrors the new reserves, computes `minOut` **4,484.14 mUSDC** and requests the callback |
| Callback | the proxy delivers `protect()`; the guard verifies the venue on Base Sepolia, sells the escrowed 2 mWETH for **4,529.43 mUSDC** and pays the owner |
| Full loop | **1.20 s** from the trade to the payment (6 Base blocks × 200 ms); the node's sub-second block stamps (`timestampMs`) read 1200 ms apart |
| Control run | 5 mWETH into the second venue: 2,221.59 vs 2,502.97 (11.2% away, below the 2,400 stop) → `fires()` unchanged, `VenueAnomaly` on Lasna |
| Tests | **105 passing** / 0 failing (`forge test`), including the adversarial ones |

The same deployment also holds the two earlier attempts, and they are part of the record rather than hidden:
an earlier rule was cancelled by the owner before it filled, and the rule before the recorded one crossed at
11:10 and paid at 11:27 (980.6 s, tx `0xa566eac3…a9251b`) only after the owner retried the callback request,
because the callback gas limit was still 300,000. The run above is the third rule; with the limit raised to
400,000 it needed no manual step. Both `RuleProtected` events are on Base Sepolia (blocks 65,148,982 and
65,149,681), so a judge can see for themselves what the headline number is and is not.

Every hash below is on a public explorer, and `ops/latency.py` re-derives the three of them from the
chain — it finds the Lasna transaction by the origin hash embedded in its payload and the callback by
the user and `minOut` in the guard's own `RuleProtected` event, so no number here depends on notes.

## 1. The problem

If the price of your collateral falls through your stop and nothing happens for ten seconds, you were
liquidated ten seconds ago. Keeping that promise today means trusting a middleman: a keeper network
(paid, and it can be down, censored or front-run), a bot on a VPS (it holds your key), or an automation
network that only sees one chain. Reactive Omni changes the shape of the problem — reactive contracts
read another chain's logs and act on it inside the same second — and PulseGuard is the natural use of
that: **the signal comes from a venue, the money sits in a vault, the brain is on another chain**.

What the decision needs, and gets, is state: mirrored reserves, mirrored rules, a per-rule state
machine, a retry cooldown, and a computed exit price. What the vault needs is a second opinion on the
chain that pays out — and that is where most "reactive stop-loss" prototypes stop.

## 2. What runs

| Contract | Chain | Job |
| --- | --- | --- |
| `PulsePool` **ALPHA** | Base Sepolia | The execution venue: a constant-product pool (x·y=k, 30 bps) that emits `Swap` with the post-trade reserves and `Sync` on every reserve change. The price feed, with no oracle to trust. |
| `PulsePool` **BETA** | Base Sepolia | A second venue for the same pair — the reference the anomaly check compares against, and the pool the control run manipulates. |
| `PositionGuard` | Base Sepolia | Holds the user's escrowed WETH and the authoritative stop rule. Executes `protect()` only after its own verification, then reports `RuleProtected` / `RuleFailed` back to the reactive side. |
| `PulseGuardReactive` | Reactive Lasna | Subscribes to 2 venues × (`Sync`, V2 `Sync`, `Swap`) + 4 guard events (10 subscriptions, 7 event signatures). Mirrors reserves and rules, prices the venue, evaluates rules on every log, computes `minOut`, requests callbacks, runs the per-rule state machine. |
| `TestAsset` | Base Sepolia | 6-decimal mUSDC and 18-decimal mWETH, so the decimal normalisation is the real thing. |

### What the reactive contract does on every log (this is the work, not glue)

1. **Routes** by `topic0` and `chainId`; logs from anyone it did not subscribe to are dropped before any work.
2. **Mirrors reserves** from `Swap` / `Sync` payloads, normalising a 6-decimal leg and an 18-decimal leg
   onto one 1e18 footing, bounding reserves (`MAX_RESERVE`) so a hostile payload cannot overflow, and
   accepting the Uniswap-V2 `Sync(uint112,uint112)` shape by decoding full words and rejecting high bits
   instead of reverting (a revert in `react()` is still billed).
3. **Advances a watermark** per venue, so a late log cannot roll the mirror back; a venue that publishes
   zero or absurd reserves **loses its quote** rather than having the last good price carried forward,
   and a quote nobody refreshed for an hour is not priced at all.
4. **Prices** the execution venue: `price = usdcReserve · 10¹² · 1e18 / wethReserve`, integer only.
5. **Reports anomalies**: another venue quoting more than 10% away is named in `VenueAnomaly`, never used
   to decide a sale.
6. **Evaluates** the mirrored rule table with a rotating cursor, so more armed rules than
   `MAX_FIRES_PER_REACT` cannot starve the tail.
7. **Computes the exit**: `amountOut = f·in·R_out/(R_in + f·in)` on the execution venue's mirrored
   reserves, `minOut = amountOut·(1 − min(keeperSlippage, userTolerance))`. When several rules fire on
   one log, each floor is priced on the reserves the previous sale left behind.
8. **Runs a state machine** per rule: `Armed → Pending(cooldown) → Done|Failed`, re-arming if the price
   recovers before the callback lands, retrying if it does not, and freeing the slot when a rule ends.

### What the guard verifies before it moves a token

| Check | Why |
| --- | --- |
| `onlyServiceProvider` + `onlyCallbackSender` | the call came through this chain's callback proxy **and** names our reactive contract |
| `rule.active`, `rule.nonce == nonce_` | the decision is about the rule that is live right now |
| `triggeredAt ≤ now + 60 s`, `now ≤ triggeredAt + 300 s` | the decision's age is measured from the trigger, never from when the order was placed; an expired attempt is discarded, the rule is not |
| `triggerPrice ≤ stopPrice` | a quote above the user's stop is not a stop-loss trigger, whoever computed it |
| `venueSpotPrice() ≤ stopPrice` | **the venue itself**, read from its reserves on this chain, is at or below the stop now |
| the fill floor is `max(minOut, quoteOut(amount)·(1 − userTolerance))` | the guard can only tighten the floor, never loosen it |
| payout outside the swap's `try` | a failed USDC transfer reverts the whole call, so no swapped token is stranded |

A market refusal (the venue recovered, the swap could not fill at the floor) is an *attempt*: the guard
emits `RuleAttemptRefused` with no version, the mirror re-arms and re-quotes, and the rule survives — a
stop-loss that gave up because the price bounced would not be one. After `MAX_ATTEMPTS` (5) consecutive
market refusals, or on a success or a cancel, the rule ends and `RuleFailed`/`RuleProtected` carries its
version, so the mirror settles exactly that version.

## 3. Deployed addresses

**Reactive Lasna** (chain 5318007, lREACT)

| Contract | Address |
| --- | --- |
| `PulseGuardReactive` | `0x9189e59810b25ec585578f44dff5f11194fb646e` |

**Base Sepolia** (chain 84532)

| Contract | Address |
| --- | --- |
| `PositionGuard` | `0xA0922158ae46b6EEa013885f4ed41Bb1F6860325` |
| `PulsePool` ALPHA (execution venue) | `0xDfB5Ae44a180b199Ac26CfE3D4646db048423889` |
| `PulsePool` BETA (second venue) | `0x4C9eb4A7c51e6B981C344cb36fc0f3A3100c117F` |
| `TestAsset` mUSDC (6 dp) | `0x1B994732791cCbD05FAfb051DA3656c41e103292` |
| `TestAsset` mWETH (18 dp) | `0x82456e4B428faC804c368cfcCCbeb558e2abf632` |

## 4. The loop that was recorded

| Leg | Transaction | What it shows |
| --- | --- | --- |
| Origin event | [`0xb896c0cefbc9de67419d08a89f468e7093b8ee21ee71d98dd786fe021b1e5e20`](https://base-sepolia.blockscout.com/tx/0xb896c0cefbc9de67419d08a89f468e7093b8ee21ee71d98dd786fe021b1e5e20) | `swapExactIn` on ALPHA: 3 mWETH sold, the venue's quote moves 2,500.00 → 2,325.97 |
| Reactive | [`0xadc5ac244919c3c8393a505fd3fa7386224ec68857a3f7f349a2b9e5a0bc3996`](https://lasna.reactscan.net/tx/0xadc5ac244919c3c8393a505fd3fa7386224ec68857a3f7f349a2b9e5a0bc3996) | the Lasna transaction that consumed that log (its payload embeds the origin hash), mirrored the reserves, computed `minOut` and requested the callback |
| Callback | [`0x6f89b71637edef49caea0a5c8dbd0878504fb93b300acd221817413bb10c309c`](https://base-sepolia.blockscout.com/tx/0x6f89b71637edef49caea0a5c8dbd0878504fb93b300acd221817413bb10c309c) | `deliverCallback` → `protect()`: the guard verifies both sides, sells 2 mWETH, pays **4,529.43 mUSDC** to the owner |

`evidence.json` holds the same record in machine-readable form: block numbers, timestamps, the
node's sub-second block stamps, gas per leg, and the guard's decoded event (`amountIn`, `amountOut`,
`triggerPrice`, `minOut`, `nonce`).

## 5. Reproduce it

```bash
make verify      # forge build + 105 tests + the whole loop on a local anvil chain
./verify.sh      # the same three steps, for a box without make
python3 ops/verify_chain.py   # re-check the three recorded transactions over plain RPC, no key needed
```

`make verify` needs only Foundry (`forge`, `cast`, `anvil`). It deploys the four contracts on a local
chain with the Reactive system contract mocked at `0x8888…8888`, arms a stop, replays the pool's real
`Swap` log into `react()` exactly as the network would, delivers the callback from the proxy address,
and asserts the outcome from the protection's **own receipt** — owner paid, floor respected, mirror slot
freed. The same run includes the control: a 5 mWETH dump into the second venue must fire nothing.

The testnet steps (they spend testnet tokens, and only need them because the chain is real):

```bash
cp .env.example .env.testnet      # a throwaway testnet key
python3 ops/deploy.py check       # balances + config sanity
python3 ops/deploy.py contracts   # deploy + wire (idempotent, cached in deployments.json)
python3 ops/deploy.py liquidity   # seed both venues at 2,500 USDC/WETH
python3 ops/deploy.py rule        # escrow 2 mWETH, arm the stop
python3 ops/deploy.py sync        # wait until Lasna has mirrored reserves and rule
python3 ops/deploy.py control     # BETA dump: must fire nothing, must emit VenueAnomaly
python3 ops/deploy.py trigger     # ALPHA dump: the origin event
python3 ops/latency.py            # find all three legs by their logs, write evidence.json
python3 ops/build_video.py        # render the demo video from deployments.json + evidence.json
```

Recording the video additionally needs `pip install -r requirements.txt` (Pillow + an ffmpeg build);
nothing else in the repository does.

## 6. What this is not (the honest limits)

* **The trigger is the execution venue's own price**, because that is where the fill happens. The
  anomaly check compares venues and reports an outlier, but with two venues a genuine single-venue crash
  and a manipulation of that same venue look identical; defending the execution venue itself needs an
  independent reference (a TWAP, or a third venue) and is not claimed here.
* **The mirrored rule table is a shared resource** (32 live rules; the guard caps itself at 28 so it
  fills first). A production version would charge rent per slot or give each user a derived slot;
  filling the table costs a griefer dust today.
* **Latency is measured by block distance** on Base Sepolia's 200 ms blocks, cross-checked against the
  node's sub-second block stamps (`timestampMs`). Explorers print whole seconds only, so the reactive leg
  is quoted at Lasna's 1 s clock and the two legs are not meant to add up to the end-to-end number.
* **Testnet assets are mintable by the deployer** and the venues are small; the point is the loop and the
  verification, not liquidity.
* `docs/run1/` and `docs/run2/` keep the earlier runs, including the bugs they exposed (a stale-callback
  race, a packed private key, a demo that trusted its own arithmetic) and what fixed them.

## 7. Layout

```
src/amm/PulsePool.sol             venue: x·y=k, emits Swap/Sync with reserves
src/guard/PositionGuard.sol       vault + the second opinion on the paying chain
src/reactive/PulseGuardReactive.sol  the brain: mirror, prices, rules, callbacks
src/library/PulseMath.sol         closed-form price and swap maths, bounded
src/reactive-lib/                 thin interfaces + AbstractReactive/AbstractCallback/Payer
test/                             105 tests (forge), including adversarial paths
ops/                              deploy, local demo, latency, video, test report
dashboard/                        static page that reads both chains over public RPC
docs/                             architecture, judge guide, submission text, earlier runs
```

MIT licensed. No server, no key, no off-chain component runs anywhere.
