# A judge's two-minute path through PulseGuard

Everything here is on public testnets and needs no wallet, no key, no setup. Every number in this file is
generated from `deployments.json` and `evidence.json` by `ops/fill_docs.py`, and all of it is re-checkable
with `python3 ops/verify_chain.py`, which re-derives the same numbers from the pinned receipts and exits
non-zero if any of them disagrees.

## 1. Look at the loop that ran (30 s)

| Step | What to look for | Link |
| --- | --- | --- |
| Origin event | `swapExactIn` on the ALPHA pool; the venue's quote crosses the armed stop of 2,400 | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0xcb88fbb19217e6376c669c0b866856ffef671a7acdaa46f15c45a658fdd17720) |
| Reactive | the Lasna transaction that consumed that log: its input embeds the origin hash, and `ProtectionRequested` is emitted in it | [Reactscan tx](https://lasna.reactscan.net/tx/0x010b44517c930fd2dffb6592c374fa3e2945d1ab9bf43b2cfafbb59f09dfddfb) |
| Callback | `deliverCallback` from the proxy: the guard re-reads the venue, sells the escrowed position and pays the owner | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0x9628043c17de9a9e6aa87a7abbbdf277c9a7f039a0f1a86085133bf8947ff9df) |

Blocks 65181563 -> Lasna 9538338 -> 65181568:
**5 Base blocks of 200 ms, 1.00 s** from the trade to the payment. Timing: 1000 ms, read from the two Base block headers' own `timestampMs` fields (1795958181400 -> 1795958182400).
The individual hops are not observable from the two ledgers and are not claimed.

The guard's own event in the callback transaction is the record: `amountIn` 2.00 mWETH,
`amountOut` 4,522.18 mUSDC, `minOut` 4,476.96 mUSDC,
`triggerPrice` 2,322.36, `nonce` 1, `attemptId` 1.
The delivered `protect(...)` payload is identical to the one Lasna asked for, field by field, with the proxy
filling in the sender.

## 2. Check that it is selective, not "anything fires" (20 s)

The control run pushed the *execution* venue - the pool the position would be sold into - to
2,163.78, 13.4% away from the second venue and **below** the
2,400 stop. That is what a manipulated pool looks like, and the answer was no callback at all: `fires()`
stayed at 0 before and 0 after the round trip, and the reactive contract emitted
`VenueAnomaly` - the event names the venue whose quote was compared, with that quote and the execution
venue's price - in the Lasna transaction that consumed the dislocation
(0x8f365c57dd27e1c99fe58684b67c120bbf7728fe9309a3b6947e4d0a9a67db59). The rule stayed armed throughout and nothing was sold.
`ops/verify_chain.py` also checks that the anomaly transaction contains no `ProtectionRequested`.

## 3. Confirm the mirror is real state, not a pass-through (20 s)

Read the reactive contract on Lasna (any explorer or `cast`):

```
venuesLength()          -> 2
venueAt(0).usdcReserve, .wethReserve   -> the reserves it last read from the origin logs
rulesLength()           -> 0     (the settled rule freed its slot)
currentTriggerPrice()   -> the execution venue's own mirrored quote, or 0 when it is stale
fires()                 -> 1
```

The price the rule was judged on is arithmetic over reserves the mirror read itself; the `minOut` in the
callback payload was computed from those reserves at fire time; the rule table is empty because the
protection settled it. The dashboard renders a zero quote as "quote unavailable or expired" rather than as a
price of 0.00.

## 4. Read the code in the order the work happens (40 s)

1. `src/reactive/PulseGuardReactive.sol` - `react()` dispatch, the reserve mirror (decimals, bounds,
   watermark, invalidated quotes, bounded timestamps), the corroboration rule, the rule table with a rotating
   cursor, the floor `amountOut = f·in·R_out/(R_in + f·in)` with the curve re-priced between fires, the
   numbered attempts, the isolated scheduler call and the bounded `abandon`.
2. `src/guard/PositionGuard.sol` - escrow, the two authentication modifiers, then the checks that make the
   paying chain the authority: rule version, attempt id, decision age *and* price age, the venue's own spot
   price, the user's slippage tolerance and absolute floor, atomic payout.
3. `src/amm/PulsePool.sol` - the venue; every trade emits `Swap` carrying the post-trade reserves.
4. `test/` - 132 tests, including `test/Integration.t.sol`, which runs both real contracts and lets
   their own events be the only channel between them (cancel, re-arm, a late callback, a dislocated venue).

The user's absolute floor on this deployment was **4,280.12 mUSDC** for the whole position: below it the
guard refuses the fill however the quote was produced (`RuleAttemptRefused(..., "BELOW_USER_FLOOR")`).

## 5. Reproduce it (optional)

```bash
make verify                    # build + 132 tests + the whole loop, including the control
python3 ops/verify_chain.py    # re-derive the recorded numbers from the chain, no key needed
```

A live dashboard that reads both chains over public RPC: https://check.amerb.com/pulseguard/dashboard/

`make verify` needs only Foundry. The testnet path is in the README (it needs testnet tokens, which is the
only reason it is not part of `make verify`).

## What we are least sure about (stated, not hidden)

* The 10% corroboration band and the venue fee are demo choices, not research results. Two venues agreeing is
  much harder to fake than one, but it is not an oracle; the user's absolute floor is the backstop, and a
  production version would add a time-weighted reference and more venues.
* A genuine single-venue crash looks like a manipulation to this design, and the answer is to refuse to act.
  That is deliberate, and it is why the absolute floor exists.
* Latency is block distance on 200 ms blocks, measured from the node's own header stamps. The split between
  relay, Lasna execution and delivery is not observable from either chain and is not claimed.
* The mirrored rule table is a shared resource (32 rules, guard capped at 28); a griefer can fill it with
  dust. Production would charge rent per slot.
* The callback proxy is trusted to say who called, and that proxy is upgradeable and operated by Reactive
  Network. The guard is built so a wrong payload can waste gas but cannot choose the venue, the price or the
  floor.
