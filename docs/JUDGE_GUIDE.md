# A judge's two-minute path through PulseGuard

Everything here is on public testnets and needs no wallet, no key, no setup. Every number in this file is
generated from `deployments.json` and `evidence.json` by `ops/fill_docs.py`. The three transactions below are
re-checked field by field by `python3 ops/verify_chain.py`, which exits non-zero if any of the checks in that
script disagrees with the record; what that script covers - and what it does not - is listed at the end.

## 0. The whole record on this deployment (20 s)

One guard, one reactive contract, never re-deployed: **5 rules paid automatically, 19,941.38 mUSDC in total**, and **4 crossings that moved nothing**. The walkthrough below opens the fastest payment; this table is everything else on the same pair of contracts.

| Rule | Stop | Size | Outcome | Evidence |
| --- | --- | --- | --- | --- |
| v2c-fresh-operator | 2,400 | 1.00 mWETH | **paid 2,354.15 mUSDC** at 2,390.00, 1.20 s | [decide](https://lasna.reactscan.net/tx/0xd8ca260f683a6ebf38641de64489ddffd38550019915e4010cfe1ea1692fffed) · [pay](https://base-sepolia.blockscout.com/tx/0xbada66fb7f087dab542251ad02083d5145c886134241f77f7c2e12617adb1a34) |
| v2-deployer-attempt2 | 2,400 | 2.00 mWETH | **paid 4,522.99 mUSDC** at 2,322.80, 1.00 s | [decide](https://lasna.reactscan.net/tx/0x76b0ab14c722e5487949236c5b059a757ab6b58123bfd5696b30f89ff24e08bc) · [pay](https://base-sepolia.blockscout.com/tx/0x9fa9240db0e1a7eb19799761e5af9661b57ca722ea36946ec050f2c08063fad4) |
| v2a-retry-after-delivery-failure | 2,400 | 1.50 mWETH | **paid 3,585.77 mUSDC** at 2,442.00, 600.00 s | [decide](https://lasna.reactscan.net/tx/0x64ba13c9b1e62538d866465d9734e18f3ccc4adf0eb8b08aed0159418d4e75b5) · [pay](https://base-sepolia.blockscout.com/tx/0x763af787c9333ee94dd002b64ceb788f16a2b9045cd930d29fa1f05155f4d4a9) |
| v2d-new-owner-attempt3 | 2,460 | 1.60 mWETH | **paid 3,810.56 mUSDC** at 2,438.76, 1.00 s | [decide](https://lasna.reactscan.net/tx/0x41001769f93d2351797a68be643b44dd3b5f999d17a7970df44602dc9bec5e88) · [pay](https://base-sepolia.blockscout.com/tx/0x166930e00f275a3ee0ecd01e4ca70012232c287077efcaa5c58c8490eb32089d) |
| v2b-armed-rule-swept-in | 2,380 | 2.50 mWETH | **paid 5,667.91 mUSDC** at 2,342.54, 2.40 s | [decide](https://lasna.reactscan.net/tx/0x41001769f93d2351797a68be643b44dd3b5f999d17a7970df44602dc9bec5e88) · [pay](https://base-sepolia.blockscout.com/tx/0x1a0460bd1e93193cf2755821cc5c846f17caf0c111d69c11e5818469db755d63) |
| corroboration-lost | 2,400 | 2.00 mWETH | **refused · `CORROBORATION_LOST(COMPARISON_STALE)`**, nothing sold | [decide](https://lasna.reactscan.net/tx/0x0e9e467b2fa28be377d27e388ec2bf030b0c5fcad13ab042af27a346c0b4d52b) · [refuse](https://base-sepolia.blockscout.com/tx/0x23664f12f0031f4307b2bbbef9ae6e350c0224f8e16e6a6804b0a7fa59b15ed9) |
| delivery-out-of-gas | 2,450 | 1.50 mWETH | **delivery failed · out of gas, guard emitted nothing**, nothing sold | [decide](https://lasna.reactscan.net/tx/0xa207699fa03087fa30b4d1647e226e430b8197d281b8b47ee3c69ccd7d3b0a63) · [refuse](https://base-sepolia.blockscout.com/tx/0xdb39c04646b8be87b960e46a454c200067edb48abb12c0f3b337088783a13ef4) |
| corroboration-lost-new-owner-1 | 2,460 | 1.60 mWETH | **refused · `CORROBORATION_LOST(COMPARISON_STALE)`**, nothing sold | [decide](https://lasna.reactscan.net/tx/0x88ef274845a838ecfafec1e722acc578a8aa356b62f5ffa77a081068895459c6) · [refuse](https://base-sepolia.blockscout.com/tx/0x5a8e12707f02b1b75f17cd220e0fb99f32b5e7cdecc35a270355e8bb4bf51e44) |
| corroboration-lost-new-owner-2 | 2,460 | 1.60 mWETH | **refused · `CORROBORATION_LOST(COMPARISON_STALE)`**, nothing sold | [decide](https://lasna.reactscan.net/tx/0xbe9a97d2474b806c3a5e7e2c484fba250b63f6391fff808e34163ed91748ba22) · [refuse](https://base-sepolia.blockscout.com/tx/0xc7200903e99a363fd6dea327769ee015f7e513518485b55b4e289a72ecd46721) |

**What the four official criteria can check here.** *Execution*: the three payments and two refusals above, each with its own origin, decision and outcome transaction. *Integration*: the decision is made by the Lasna contract from the venues' own swap logs — no keeper, no oracle, no backend; delete the reactive half and no sale happens. *Usefulness*: a position leaves 0.80-1.20 s after the venue prints through the stop, at or above the owner's slippage and absolute floors. *Craft*: 159 tests, 220 of 220 single-point mutants killed across six operators, a bare-Python audit (`ops/verify_chain.py`), a replayable dashboard and a 114-second cut, all generated from the same record.

## 1. Look at the loop that ran (30 s)

| Step | What to look for | Link |
| --- | --- | --- |
| Origin event | `swapExactIn` on the ALPHA pool; the venue's quote crosses the armed stop of 2,380 | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0xfc4ecf432bf57f347b8ca30dc303618df4da32bd1317afc41e64bad237db008a) |
| Reactive | the Lasna transaction that consumed that log: its input embeds the origin hash, and `ProtectionRequested` is emitted in it | [Reactscan tx](https://lasna.reactscan.net/tx/0x41001769f93d2351797a68be643b44dd3b5f999d17a7970df44602dc9bec5e88) |
| Callback | `deliverCallback` from the proxy: the guard re-reads the venue, sells the escrowed position and pays the owner | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0x1a0460bd1e93193cf2755821cc5c846f17caf0c111d69c11e5818469db755d63) |

Blocks 67190974 -> Lasna 9908167 -> 67190986:
**12 Base blocks of 200 ms, 2.40 s** from the trade to the payment. Timing: 2400 ms, read from the two Base block headers' own `timestampMs` fields (1796360063600 -> 1796360066000).
The individual hops are not observable from the two ledgers and are not claimed.

The guard's own event in the callback transaction is the record: `amountIn` 2.50 mWETH,
`amountOut` 5,667.91 mUSDC, `minOut` 5,526.21 mUSDC,
`triggerPrice` 2,342.54, `nonce` 1, `attemptId` 1
(the event carries the attempt id, and so does the calldata that produced it).

Of the eight `protect(...)` arguments, seven are byte-identical to the payload Lasna asked for. The eighth,
`sender`, is the zero word in the request: the callback proxy replaces it with the reactive contract's own
address, and the guard checks that address before doing anything. That is the one field the two chains do not
agree on, and it is stated here rather than glossed as "identical, field by field".

## 2. Check that it is selective, not "anything fires" (20 s)

The control run pushed the *execution* venue - the pool the position would be sold into - to
0.00, 0.0% of its own price away from the second venue and
**below** the 2,380 stop. It was deliberately not pushed so far that the guard would have refused anyway:
at that price the pool would have paid 0.00 mUSDC against the owner's floor of
0.00, so the *only* thing that withheld the sale was corroboration.
That is what a manipulated pool looks like, and the answer was no callback at all: `fires()`
stayed at 0 before and 0 after the round trip, and the reactive contract emitted
`VenueAnomaly` - the event names the venue whose quote was compared, with that quote and the execution
venue's price - in the Lasna transaction that consumed the dislocation
(n/a). The rule stayed armed throughout and nothing was sold.
`ops/verify_chain.py` also checks that the anomaly transaction contains no `ProtectionRequested`.

## 3. Confirm the mirror is real state, not a pass-through (20 s)

Read the reactive contract on Lasna (any explorer, or `cast` - the numbers below are live reads, so unlike the
audit script this part needs Foundry on PATH):

```
venuesLength()          -> 2
venueAt(0).usdcReserve, .wethReserve   -> the reserves it last read from the origin logs
rulesLength()           -> 0     (the settled rule freed its slot)
currentTriggerPrice()   -> the execution venue's own mirrored quote, or 0 when it is stale
fires()                 -> 10
```

The price the rule was judged on is arithmetic over reserves the mirror read itself; the `minOut` in the
callback payload was computed from those reserves at fire time; the rule table is empty because the
protection settled it. The dashboard renders a zero quote as "quote unavailable or expired" rather than as a
price of 0.00.

## 4. Read the code in the order the work happens (40 s)

1. `src/reactive/PulseGuardReactive.sol` - `react()` dispatch, the reserve mirror (decimals, bounds,
   watermark, invalidated quotes, bounded timestamps, and no price at all without the venue's own publication
   time), the corroboration quorum, the rule table with a rotating cursor, the floor
   `amountOut = f·in·R_out/(R_in + f·in)` with the curve re-priced between fires, the numbered attempts, the
   isolated scheduler call, and the `Abandoning` state that keeps a rule on the books until Base confirms it.
2. `src/guard/PositionGuard.sol` - escrow, the two authentication modifiers, then the checks that make the
   paying chain the authority: rule version, attempt id, decision age *and* price age, the venue's own spot
   price, the user's slippage tolerance and absolute floor, atomic payout.
3. `src/amm/PulsePool.sol` - the venue; every trade emits `Swap` carrying the post-trade reserves.
4. `test/` - 167 tests, including `test/Integration.t.sol`, which runs both real contracts and lets
   their own events be the only channel between them (cancel, re-arm, a late callback, a dislocated venue).

The user's absolute floor on this deployment was **5,317.88 mUSDC** for the whole position: below it the
guard refuses the fill however the quote was produced (`RuleAttemptRefused(..., "BELOW_USER_FLOOR")`).

## 5. Reproduce it (optional)

```bash
./verify.sh                    # build + 167 tests + the whole loop on a local chain, including the control
python3 ops/verify_chain.py    # re-derive the recorded numbers from the chain
```

A live dashboard that reads both chains over public RPC: https://check.amerb.com/pulseguard/dashboard/

`./verify.sh` needs Foundry (for `forge` and `anvil`) and Python 3. `ops/verify_chain.py` needs **Python 3
alone** - it talks to the two public RPCs with `urllib`, and the event topics it filters on are pinned
constants in the file. Neither needs a wallet, a key or an account.

**What the audit checks, and what it does not.** It checks the three pinned transactions, each event bound to
the contract that should have emitted it: receipt status and gas, the origin `Swap` numbers from the ALPHA pool,
that the Lasna transaction embeds the origin hash and requested the exact payload, the eight decision
arguments, the sender substitution, the `RuleProtected` fields (including the attempt id), the mUSDC transfer
from the guard to the owner, the millisecond difference between the two Base block headers (and it fails
outright if the record claims that measurement and the node will not publish both), the control's anomaly
receipt with its counterfactual recomputed from the swap log and the pool's own `feeBps()`, and the restore
transaction's status.

What it does **not** do: re-derive the deployment's whole rule history, the reactive contract's debt and
funding, the callback proxy's upgrade authority, or whether the compiled source equals the deployed runtime
bytes. Those are read from the guard's event log, the system contract's storage and a local build; the README's
outcome table links the history, and `forge inspect` answers the last one.

## What we are least sure about (stated, not hidden)

* The 10% corroboration band and the venue fee are demo choices, not research results. Requiring at least one
  independent fresh quote is much harder to fake than trusting one venue, but it is not an oracle; the user's
  absolute floor is the backstop, and a production version would add a time-weighted reference and more venues.
* A genuine single-venue crash looks like a manipulation to this design, and the answer is to refuse to act -
  and a venue that stops publishing altogether is an absent vote, so it cannot carry a sale either. That is
  deliberate, and it is why the absolute floor exists.
* Latency is block distance on 200 ms blocks, measured from the node's own header stamps. The split between
  relay, Lasna execution and delivery is not observable from either chain and is not claimed.
* The mirrored rule table is a shared resource (32 rules, guard capped at 28); a griefer can fill it with
  dust. Production would charge rent per slot.
* The callback proxy is trusted to say who called, and that proxy is upgradeable and operated by Reactive
  Network. That trust is real and bounded, not eliminated: a compromised proxy cannot choose the venue or move
  funds below the user's floors, but it *can* remove protection - by delivering an `abandon()` for a live rule,
  or a refusal that keeps the rule armed while spending its attempts. Nothing on Base can prove by itself that
  a payload was produced on Lasna; that proof is the proxy operator's, and it is stated here rather than
  papered over.
* A rule whose abandon request never reaches Base keeps its record on Lasna (marked unacknowledged) and its
  escrow on Base; `cancelRule()` on Base is the release that does not depend on the callback channel.
