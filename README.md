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
  answer can waste gas or withhold a sale; it cannot sell a position whose stop was never crossed, and cannot
  sell below the price the user wrote down.
* **A sale needs a corroborated price, and corroboration is a quorum.** The trigger is the execution venue's
  own quote crossing the stop, and it only counts while **at least one other venue publishes a fresh quote of
  its own inside 10%**. Corroboration is a *band, not a second crossing*: the other venue does not have to be
  under the stop too - it has to show that the execution venue's price is still a market price rather than a
  number somebody pushed alone. A venue that has gone quiet is an absent vote, not consent, so a stale, absent
  or unpriceable second quote stops the sale; a fresh quote further than 10% away is reported as
  `VenueAnomaly` and blocks it the same way. Put the two together and a single pool pushed away from the market
  produces no callback at all - the recorded control run is exactly that - while a crossing both venues still
  agree on is what fires, which is the recorded payment.
* **One decision, one attempt.** Every callback carries a rule version, a monotonically increasing attempt id
  and the time the venue published the price it was computed from. Re-delivering the same decision - by a
  retrying proxy, a replay, or a bug - changes nothing and spends none of the user's five attempts, and a
  payload whose decision or price is already too old is discarded before its attempt number is even recorded.
* **A refusal does not take the protection away; a lost callback cannot hide.** A market refusal (the venue
  recovered, the fill would be under the user's floor) leaves the rule armed for the next crossing, after a
  cooldown so a broken pool cannot burn the whole budget in one second. A callback that produces no answer at
  all is retried; when a rule has spent its five attempts the mirror asks the guard to end it (`abandon`), and
  **keeps its own record until the guard's own end-of-rule event confirms it** - asking is not the same as
  being acknowledged, and a mirror that forgets a rule Base still holds is the deadlock this design exists to
  avoid. The user's `cancelRule()` on Base does not depend on that channel at all.
* **Late events cannot resurrect, evict or re-arm.** Every end-of-rule event names its version; a version
  newer than the one the mirror tracks is adopted and frees the slot, a version it has seen end cannot come
  back, and a re-announcement of the version it is already tracking changes nothing at all.

> In a hurry? [`docs/JUDGE_GUIDE.md`](docs/JUDGE_GUIDE.md) walks the three transactions in two minutes.

```
Base Sepolia (200 ms blocks)         Reactive Lasna (1 s, instant finality)   Base Sepolia
────────────────────────────         ─────────────────────────────────────   ─────────────────
ALPHA pool: someone sells WETH       PulseGuardReactive                     PositionGuard
  → Swap/Sync logs          ─log─▶  mirrors reserves from every venue, ──▶   protect()
  → price falls through the stop     prices the execution venue,             re-reads the venue,
BETA pool: second venue     ─log─▶  requires another venue to agree,        checks the user's own
                                     computes minOut, numbers the attempt     floors, sells, pays
```

<!-- run:status:begin -->
## Status — the recorded run (2026-11-29 22:45:00 HKT)

| | |
| --- | --- |
| Deployment | 0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539 (Lasna) ⇄ 0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4 (Base Sepolia); every address is in §3 |
| Rule v1 armed | 22:43:28 HKT (Base block 65207698): 2 mWETH escrowed, stop 2,400, tolerance 150 bps, absolute floor 4,280.12 mUSDC |
| Origin event | a 3 mWETH sell into ALPHA takes its own quote to 2,322.41 USDC/WETH, under the 2,400 stop; BETA stays at the market and its fresh quote corroborates the move |
| Reactive decision | Lasna mirrors the new reserves, requires BETA's fresh quote to be inside 10%, computes `minOut` 4,477.05 mUSDC and requests the callback |
| Callback | the proxy delivers `protect()`; the guard re-reads the venue on Base Sepolia, sells the escrowed 2 mWETH for **4,522.27 mUSDC** and pays the owner |
| Full loop | **1.00 s** from the trade to the payment: Base blocks 65208154 → 65208159, 5 200 ms blocks; the node's own headers read `timestampMs` 1795963499600 → 1795963500600 |
| Control run | ALPHA pushed to 2,199.39, 13.7% of its own price away from BETA and below the 2,400 stop, while the guard's own floors would still have allowed the fill (4,285.41 ≥ 4,280.12 mUSDC) → no callback, `VenueAnomaly` on Lasna, nothing sold, rule still armed; ALPHA bought back |
| Tests | **147 passing** / 0 failing (`forge test`), including the adversarial ones |
<!-- run:status:end -->

The same loop was measured on the two earlier deployments too: six Base blocks, **1.20 s** (`docs/run4/`'s
predecessor, `docs/run3/`) and five blocks, **1.00 s** (`docs/run4/`). Three deployments, three automatic
payments, 1.20 s, 1.00 s and 1.00 s again - and the oldest one needed no owner retry once its callback gas limit
was 400,000. This run is the first one whose corroboration rule is a real quorum (see §6) and the first whose
control was built so that the guard's own floors would have allowed the fill it refused.

<!-- run:outcomes:begin -->
### Every outcome on this deployment

Judge-facing history, because a headline number is only worth what its deployment's record is worth. This
deployment armed exactly one rule; there is nothing cancelled, retried or hidden behind it.

| Rule | Armed | Crossing | Outcome |
| --- | --- | --- | --- |
| v1 | 22:43:28 HKT, stop 2,400, tolerance 150 bps, absolute floor 4,280.12 mUSDC | ALPHA dislocated to 2,199.39 at 22:44:00 HKT (rule armed throughout) | **no callback**, `VenueAnomaly` on Lasna, `fires()` 0 → 0; ALPHA restored at 22:44:17 HKT |
| v1 | — | 2,322.41, Base block 65208154 at 22:44:59 HKT | **paid automatically** at 22:45:00.600 HKT (block 65208159), 1.00 s later, 400,000 callback gas, no owner retry |

That is the whole story of this deployment: one rule, one automatic payment, one control that refused to act
although it could have paid. The previous deployment's messier history (a cancelled rule, and a rule that paid
only after five owner retries because the callback gas limit was still the 300,000 default) is kept in
`docs/run3/`, not quietly deleted - and the fact that it is *not* the run above is the point of a fresh
deployment.
<!-- run:outcomes:end -->

The history behind that table is the guard's own event log on Base Sepolia
([`PositionGuard` events](https://base-sepolia.blockscout.com/address/0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4?tab=logs))
and the reactive contract's log on Lasna
([`PulseGuardReactive` events](https://lasna.reactscan.net/address/0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539)):
`RuleRegistered` → `RuleProtected` is the whole life of the rule, and nothing else appears.

### What went wrong during this run (and is in the record)

Between the control reaction and the origin trade the reactive contract's REACT reserve ran out: its debt at the
system contract went from 0 to **0.0129 lREACT**, and the network stops calling `react()` while a contract is in
debt. The owner's `depositTo(reactive)` of 0.25 lREACT
(`0x34cd950df19b075c1962fbc2a74c2faf0dcf88d27f51c3384952a048d2ecb378`) cleared it, and the run continued. Two
consequences are visible and stated here rather than hidden:

* the ALPHA restoration log was emitted while the mirror was in debt, so the mirror never applied it. The origin
  trade's own log carries the full post-trade reserves (2,322.41), so the decision that follows is
  well-founded on that log alone - but the mirror did not see the restored 2,499.53 in between;
* the deployment was seeded with 0.10 lREACT, which the control run alone was enough to exhaust. The same loop
  needs about 0.25 more: every log the network delivers is billed, and ordinary pool activity is enough to spend
  a shared balance.

This is an operational cost of Reactive, not a hidden retry: the payment above is the first and only protection
callback in the record, and no owner transaction touches the rule after the trade. A re-run would deposit before
the control, which is what `ops/deploy.py fund` is for.

Every hash below is on a public explorer, and `ops/latency.py` re-derives the three of them from the chain: it
finds the Lasna transaction by the origin hash embedded in its payload, and the callback by the exact
`protect(...)` payload Lasna asked for (user, `minOut`, trigger price, rule nonce, attempt id, observation
time, decision time) plus the guard's own `RuleProtected` event. `ops/verify_chain.py` re-checks the recorded
numbers against the pinned receipts by hash, with no discovery window, and exits non-zero if any check in that
script disagrees. Its scope is stated at the top of the file and in §5: it audits the three transactions and
the control, not the deployment's whole history.

## 1. The problem

A price can recover between a stop trigger and its callback, and a price can be moved on purpose. Both are
measured here: the recorded run sells into a venue that is genuinely under the stop, and the control run shows
what happens when one pool is pushed down while the other still quotes the market - nothing does. Keeping that
promise today means trusting a middleman: a keeper network (paid, and it can be down, censored or
front-run), a bot on a VPS (it holds your key), or an automation network that only sees one chain. Reactive Omni
changes the shape of the problem - reactive contracts read another chain's logs and act inside the same
second - and PulseGuard is the natural use of that: **the signal comes from a venue, the money sits in a vault,
the brain is on another chain, and every side checks what it can see.**

## 2. What runs

| Contract | Chain | Job |
| --- | --- | --- |
| `PulsePool` **ALPHA** | Base Sepolia | The execution venue: a constant-product pool (x·y=k, 30 bps) that emits `Swap` with the post-trade reserves and `Sync` on every reserve change. The price feed, with no oracle to trust. |
| `PulsePool` **BETA** | Base Sepolia | A second venue for the same pair - the corroborating quote, and the venue the control run leaves alone while ALPHA is pushed away from it. |
| `PositionGuard` | Base Sepolia | Holds the user's escrowed WETH and the authoritative stop rule. Executes `protect()` only after its own verification, then reports `RuleProtected` / `RuleFailed` / `RuleAttemptRefused` / `RuleAttemptDiscarded` / `RuleCallbackIgnored` back to the reactive side. |
| `PulseGuardReactive` | Reactive Lasna | Subscribes to 2 venues × (`Sync`, V2 `Sync`, `Swap`) + 7 guard events (**13 subscriptions, 10 event signatures**). Mirrors reserves and rules, prices the venue, requires a corroborating venue, evaluates rules on every log, computes `minOut`, numbers and requests callbacks, retries, and ends exhausted rules by asking the guard and waiting for its confirmation. |
| `TestAsset` | Base Sepolia | 6-decimal mUSDC and 18-decimal mWETH, so the decimal normalisation is the real thing. |

### What the reactive contract does on every log (this is the work, not glue)

1. **Routes** by `topic0` and `chainId`; logs from anyone it did not subscribe to are dropped before any work.
2. **Mirrors reserves** from `Swap` / `Sync` payloads, normalising a 6-decimal leg and an 18-decimal leg onto
   one 1e18 footing, bounding reserves (`MAX_RESERVE`) so a hostile payload cannot overflow, accepting the
   Uniswap-V2 `Sync(uint112,uint112)` shape by decoding full words and rejecting high bits instead of
   reverting (a revert in `react()` is still billed), and bounding a venue's own timestamp before narrowing it
   to `uint64` so a wild value is dropped instead of wrapping. A venue that publishes **no** publication time
   (a plain V2 `Sync`) has its reserves mirrored but is **not priced**: a quote without a trustworthy time is
   exactly how a late delivery turns into a fresh price.
3. **Advances a watermark** per venue, so a late log cannot roll the mirror back; a venue that publishes zero
   or absurd reserves **loses its quote** rather than having the last good price carried forward; a quote
   nobody refreshed for an hour is not priced at all.
4. **Prices** the execution venue: `price = usdcReserve · 10¹² · 1e18 / wethReserve`, integer only.
5. **Requires corroboration as a quorum**: at least one *other* venue must publish a fresh quote inside 10%.
   A fresh venue outside the band is reported in `VenueAnomaly`; no fresh venue at all is reported in
   `VenueUncorroborated`. Either way **no rule is evaluated** for that log.
6. **Evaluates** the mirrored rule table with a rotating cursor, and counts every attempt it issues (not just
   the successful ones) against `MAX_FIRES_PER_REACT`, so a scheduler that refuses everything cannot make one
   reaction walk the whole table.
7. **Computes the exit**: `amountOut = f·in·R_out/(R_in + f·in)` on the execution venue's mirrored reserves,
   `minOut = amountOut·(1 − min(keeperSlippage, userTolerance))`. When several rules fire on one log, each
   floor is priced on the reserves the previous sale left behind.
8. **Numbers the attempt** (`attemptId = attempts + 1`), schedules the callback inside a `try/catch` so one
   rule's scheduling failure cannot unwind the reserve update or the other rules' callbacks, and records the
   origin chain's price-observation time separately from the decision time.
9. **Runs a bounded state machine** per rule: `Armed → Pending(cooldown) → Done | Failed`, with an
   `Abandoning` window when the attempt budget is spent. It re-arms if the price recovers before the callback
   lands, retries after the cooldown if no answer arrives, and after `MAX_DELIVERY_ATTEMPTS` (5) asks the guard
   to `abandon()` the rule - re-asking at most `MAX_ABANDON_TRIES` times and keeping the rule's record until
   the guard's own `RuleFailed` confirms it.

### What the guard verifies before it moves a token

| Check | Why |
| --- | --- |
| `onlyServiceProvider` + `onlyCallbackSender` | the call came through this chain's callback proxy **and** names our reactive contract |
| `rule.active`, `rule.nonce == nonce_` | the decision is about the rule that is live right now; a callback for a replaced rule is *ignored*, not treated as the end of the live one |
| `1 ≤ attemptId_ ≤ 5` | a decision number the mirror cannot have issued is discarded |
| `decidedAt ≤ now + 60 s`, `now ≤ decidedAt + 300 s` | the decision's age is measured from the trigger, never from when the order was placed - and all age checks run **before** the attempt is recorded, so a stale payload cannot consume a fresh one's number |
| `observedAt ≤ now + 60 s`, `now ≤ observedAt + 3600 s` | the *price* behind the decision is aged separately: a fast relay carrying an hour-old quote is still a stale quote |
| `attemptId_ > rule.lastAttempt` | one decision, one attempt: a re-delivered or replayed callback is discarded without touching the rule or spending an attempt |
| `triggerPrice ≤ stopPrice` | a quote above the user's stop is not a stop-loss trigger, whoever computed it |
| `venueSpotPrice() ≤ stopPrice` | **the venue itself**, read from its reserves on this chain, is at or below the stop now |
| `quoteOut(amount) ≥ rule.minOutAbsolute` | the user's own absolute payout floor: however the quote was produced, the guard will not fill below it |
| the fill floor is `max(minOut_, quoteOut(amount)·(1 − userTolerance), minOutAbsolute)` | the guard can only tighten the floor, never loosen it |
| payout outside the swap's `try` | a failed USDC transfer reverts the whole call, so no swapped token is stranded |

Two kinds of "no", and they are different:

* A **discarded** attempt (`RuleAttemptDiscarded`: duplicate, expired decision, stale price, out-of-range
  attempt id) costs the user nothing. The rule, its attempt budget and the escrow are exactly as they were.
* A **refused** attempt (`RuleAttemptRefused`, naming the rule version and the attempt) is a verdict about
  the world: the venue recovered, there is no liquidity, or the fill would be under the user's absolute
  floor. The rule stays armed and the mirror re-quotes from fresh reserves after a cooldown; the fifth one
  ends that version.

<!-- run:addresses:begin -->
## 3. Deployed addresses

**Reactive Lasna** (chain 5318007, lREACT)

| Contract | Address |
| --- | --- |
| `PulseGuardReactive` | `0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539` |

**Base Sepolia** (chain 84532)

| Contract | Address |
| --- | --- |
| `PositionGuard` | `0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4` |
| `PulsePool` ALPHA (execution venue) | `0xF2c6455E74F1aA0B742ff26712D794736DCb4eF7` |
| `PulsePool` BETA (corroborating venue) | `0xD36fe7b165e09842A721Ab025a9259F39F22665a` |
| `TestAsset` mUSDC (6 dp) | `0xeaA65e257b6aCB9338e01FC1c4EF10D48BD52cDd` |
| `TestAsset` mWETH (18 dp) | `0x3b74A00D7698e0437c0bfC62B763fBB9D5Ca16Ed` |
<!-- run:addresses:end -->

<!-- run:loop:begin -->
## 4. The loop that was recorded

| Leg | Transaction | What it shows |
| --- | --- | --- |
| Origin event | [`0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291`](https://base-sepolia.blockscout.com/tx/0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291) | `swapExactIn` on ALPHA: 3 mWETH sold, the venue's quote moves to 2,322.41 |
| Reactive | [`0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36`](https://lasna.reactscan.net/tx/0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36) | the Lasna transaction that consumed that log (its input embeds the origin hash), mirrored the reserves, required BETA's fresh quote to corroborate, computed `minOut` 4,477.05 and requested the callback |
| Callback | [`0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786`](https://base-sepolia.blockscout.com/tx/0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786) | `deliverCallback` → `protect()`: the guard verifies both sides, sells 2 mWETH, pays **4,522.27 mUSDC** to the owner |

The control run's dislocation and the `VenueAnomaly` it produced are in `deployments.json` (`controlRuns`) and
are checked by `ops/verify_chain.py` too: the anomaly transaction
`0xb1355c08fc10d8cf698576785d7c67b250a0fb8e824fc6948872bbe1db88aee7` embeds the control trade, contains no
`ProtectionRequested`, and the rule stayed armed through it. At that price the pool would have paid
4,285.41 mUSDC against the owner's floor of
4,280.12, so the only thing that withheld the sale was corroboration.

`evidence.json` holds the same record in machine-readable form: block numbers, the node's millisecond block
stamps, gas per leg, the requested `protect(...)` arguments, the delivered ones, and the guard's decoded event
(`amountIn`, `amountOut`, `triggerPrice`, `minOut`, `nonce`, `attemptId`).
<!-- run:loop:end -->

## 5. Reproduce it

```bash
./verify.sh                    # forge build + 147 tests + the whole loop on a local anvil chain
make verify                    # the same three steps, where make is available
python3 ops/verify_chain.py    # re-check the recorded transactions over plain RPC, no key needed
```

`./verify.sh` needs Foundry (`forge`, `cast`, `anvil`) and Python 3. `ops/verify_chain.py` needs **Python 3
alone**: it talks to the two public RPCs with `urllib`, and the event topics it filters on are pinned constants
in the file. Neither needs a wallet, a key or an account.

**What the audit covers, and what it does not.** `ops/verify_chain.py` checks the three pinned transactions,
each event bound to the contract that should have emitted it: receipt status and gas, the origin `Swap` numbers
from ALPHA, that the Lasna transaction embeds the origin hash and requested the exact payload, the eight
decision arguments, the sender substitution, every `RuleProtected` field (including the attempt id the event
now carries), the mUSDC transfer from the guard to the owner, the millisecond difference between the two Base
block headers (it fails if the record claims that measurement and the node will not publish both), the
control's anomaly receipt with its counterfactual recomputed from the swap log and the pool's own `feeBps()`,
and the restore transaction's status. It does **not** re-derive the deployment's whole history, its debt and
funding, or the proxy's upgrade authority: enumerating every rule and every historical counter is a job for the
guard's own event log, which is linked beside the outcome table rather than claimed by this script.

`./verify.sh` deploys the contracts on a local chain with the Reactive system contract mocked at `0x8888…8888`,
arms a stop, dislocates the execution venue (the same discriminating control: under the stop, out of the band,
and still above the owner's floor) and proves nothing fires, replays the pool's real `Swap` log into `react()`
exactly as the network would, delivers the callback from the proxy address, and asserts the outcome from the
protection's **own receipt** - owner paid, floor respected, mirror slot freed.

### A fresh deployment, start to finish

The published run's files are `deployments.json` and `evidence.json` in the repository root. A reviewer who
wants their own deployment starts from an empty manifest, in a separate checkout, and keeps the published
evidence untouched:

```bash
git clone https://github.com/hhddyhiid/pulseguard && cd pulseguard
cp .env.example .env.testnet       # a throwaway testnet key, funded from the Reactive faucet
./verify.sh                        # build + tests + the local loop, no testnet needed
python3 ops/deploy.py fresh        # archive deployments.json + evidence.json into docs/runN/, then clear them
python3 ops/deploy.py contracts    # deploy + wire both chains
python3 ops/deploy.py liquidity    # seed both venues at 2,500 USDC/WETH
python3 ops/deploy.py rule         # escrow 2 mWETH, arm the stop (stop 2,400, tolerance 150 bps, absolute floor 88%)
python3 ops/deploy.py sync         # wait until Lasna has priced both venues and mirrored the rule
python3 ops/deploy.py control      # dislocate ALPHA: must fire nothing, must emit VenueAnomaly
python3 ops/deploy.py trigger      # refresh BETA, then ALPHA's own quote crosses the stop: the origin event
python3 ops/latency.py             # tie the three legs together by their content, write evidence.json
python3 ops/verify_chain.py        # re-derive every number from the chain
python3 ops/fill_readme.py         # rewrite the run tables in this README from the record
cp deployments.json evidence.json dashboard/   # the dashboard reads the current manifest, not an archive
python3 ops/build_video.py         # render the demo video from deployments.json + evidence.json
python3 ops/fill_docs.py           # regenerate the judge guide and the submission copy from the record
```

`ops/deploy.py contracts` sets `callbackGasLimit = 400_000` with `setCallbackGasLimit` after deploying the
reactive contract, because **400,000 is what the recorded run used**; the contract's own default is 300,000,
and at that default a Base Sepolia delivery was observed to be dropped and had to be retried by hand (that
story is in `docs/run3/`). Each step that **returned** is cached in `deployments.json`, so a run that dies
between steps can be repeated without paying for what already landed; a step that died after it broadcast a
transaction may have landed anyway, so check that address on the explorer before retrying it.

Recording the video additionally needs `pip install -r requirements.txt` (Pillow + an ffmpeg build + edge-tts);
nothing else in the repository does.

## 6. What this is not (the honest limits)

* **Corroboration is not an oracle.** Requiring a fresh independent quote is much harder to fake than trusting
  one venue, but if both venues are pushed together the guard still only has the price it is told, plus the
  user's absolute floor. The floor is the backstop: a fill under it is refused even if every venue agrees. A
  production version would add a time-weighted reference and more venues, and the deviation band would be
  calibrated rather than chosen.
* **A single venue that has genuinely crashed while the other has not** is indistinguishable from a
  manipulation, and PulseGuard's answer is to refuse to act - and a venue that stops publishing is an absent
  vote, so it cannot carry a sale either. That is a deliberate trade, and it means a real, single-venue crash
  is handled by the user's absolute floor and by re-arming, not by an automatic sale.
* **The mirrored rule table is a shared resource** (32 live rules; the guard caps itself at 28 so it fills
  first). A production version would charge rent per slot or give each user a derived slot; filling the table
  costs a griefer dust today.
* **A rule whose abandon request never reaches Base** keeps its record on Lasna (marked
  `RuleAbandonUnacknowledged` after three tries) and its escrow on Base. The mirror stops paying REACT for it
  and stops pretending it can act, but `cancelRule()` on Base is the release that does not depend on the
  callback channel - and until the user calls it, Base still shows the rule as active, which is exactly what
  the two chains should each say.
* **Latency is what the two ledgers can prove**: block distance on Base Sepolia's 200 ms blocks, measured from
  the node's own block-header `timestampMs` fields. The individual hop durations (relay, Lasna execution,
  delivery) are not observable from either chain and are not claimed.
* **Testnet assets are mintable by the deployer** and the venues are small; the point is the loop and the
  verification, not liquidity.
* **The callback proxy is trusted to say who called**, and that proxy is an upgradeable contract operated by
  Reactive Network. That trust is bounded but real: a compromised proxy cannot choose the venue, the price or
  the floor, and cannot make the guard sell a position whose stop was not crossed on Base - but it *can remove
  protection*, by delivering an `abandon()` for a live rule or a refusal that keeps the rule armed while its
  attempts are spent. Nothing on Base Sepolia can prove by itself that a payload was produced on Lasna; that
  proof is the proxy operator's, and it is stated here rather than papered over.
* **A permissionless guard event path remains**: `syncRule()` is now rate-limited per address (once a minute)
  and silent for an address that never registered, and the mirror ignores version 0, but a user with a real
  rule can still make Lasna process a re-announcement once a minute, and ordinary pool trades still produce
  the `Swap`/`Sync` logs the mirror is subscribed to. Cost isolation between users is a production concern.
* `docs/run1/`, `docs/run2/`, `docs/run3/` and `docs/run4/` keep the earlier runs, including the bugs they exposed (a
  stale-callback race, a packed private key, a terminal event the mirror could discard, an attempt budget a
  duplicated delivery could spend, a demo that trusted its own arithmetic) and what fixed them.

## 7. Layout

```
src/amm/PulsePool.sol                venue: x·y=k, emits Swap/Sync with reserves
src/guard/PositionGuard.sol          vault + the second opinion on the paying chain
src/reactive/PulseGuardReactive.sol  the brain: mirror, prices, rules, attempts, callbacks
src/library/PulseMath.sol            closed-form price and swap maths, bounded
src/reactive-lib/                    thin interfaces + AbstractReactive/AbstractCallback/Payer
test/                                147 tests (forge), including adversarial paths
ops/                                 deploy, local demo, latency, chain audit, README fill, video, test report
dashboard/                           static page that reads both chains over public RPC
docs/                                architecture, judge guide, submission text, earlier runs
```

A read-only dashboard that queries both chains over public RPC is served at
https://check.amerb.com/pulseguard/dashboard/ and the 90-second demo at
https://check.amerb.com/pulseguard/pulseguard-demo-v5.mp4.

MIT licensed. No server, no key, no off-chain component runs anywhere.
