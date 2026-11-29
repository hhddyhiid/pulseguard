# A judge's two-minute path through PulseGuard

Everything here is on public testnets and needs no wallet, no key, no setup. Every number in this file is
generated from `deployments.json` and `evidence.json` by `ops/fill_docs.py`.

## 1. Look at the loop that ran (30 s)

| Step | What to look for | Link |
| --- | --- | --- |
| Origin event | `swapExactIn` on the ALPHA pool; the venue's quote crosses the armed stop of 2,400 | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0xb896c0cefbc9de67419d08a89f468e7093b8ee21ee71d98dd786fe021b1e5e20) |
| Reactive | the Lasna transaction that consumed that log: its input embeds the origin hash, and `ProtectionRequested` is emitted in it | [Reactscan tx](https://lasna.reactscan.net/tx/0xadc5ac244919c3c8393a505fd3fa7386224ec68857a3f7f349a2b9e5a0bc3996) |
| Callback | `deliverCallback` from the proxy: the guard re-reads the venue, sells the escrowed position and pays the owner | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0x6f89b71637edef49caea0a5c8dbd0878504fb93b300acd221817413bb10c309c) |

Blocks 65149675 → Lasna 9532433 → 65149681: 6 Base
blocks at 200 ms, **1.20 s** from the trade to the payment. The node's sub-second block stamps (`timestampMs`) for the same two blocks are 1200 ms apart; the explorer
prints those blocks as 11:30:03 and 11:30:05.

The guard's own event in the callback transaction is the record: `amountIn` 2.00 mWETH,
`amountOut` 4,529.43 mUSDC, `minOut` 4,484.14 mUSDC, `triggerPrice`
2,325.97, `nonce` 3. The fill cleared the floor it was promised.

## 2. Check that it is selective, not "anything fires" (20 s)

The control run dumped 5 mWETH into the *second* venue first. That quote fell to
2,221.59 — 11.2% away from the execution venue and
**below** the 2,400 stop, so a naive "cheapest quote" implementation would have fired every armed rule.
`fires()` stayed at 8 before and 8 after the round trip, and the reactive
contract emitted `VenueAnomaly` about the manipulated venue
(0x87146c34324be258fb667182e971d6102ca40e02bbc4edd82e03070de9f65391). Both transactions are in `deployments.json`.

## 3. Confirm the mirror is real state, not a pass-through (20 s)

Read the reactive contract on Lasna (any explorer or `cast`):

```
venuesLength()          -> 2
venueAt(0).usdcReserve, .wethReserve   -> the reserves it last read from the origin logs
rulesLength()           -> 0     (the settled rule freed its slot)
currentTriggerPrice()   -> the execution venue's own mirrored quote
fires()                 -> 9   (this run's request is the last one; the counter also counts the
                                     earlier attempts this deployment made on the way here)
```


The price is arithmetic over reserves it mirrored itself, the `minOut` in the callback payload was computed
from those reserves at fire time, and the rule table is empty because the protection settled it.

## 4. Read the code in the order the work happens (40 s)

1. `src/reactive/PulseGuardReactive.sol` — `react()` dispatch, the reserve mirror (decimals, bounds,
   watermark, invalidated quotes), the anomaly report, the rule table with a rotating cursor, the floor
   `amountOut = f·in·R_out/(R_in + f·in)` with the curve re-priced between fires, the state machine.
2. `src/guard/PositionGuard.sol` — escrow, the two authentication modifiers, then the checks that make the
   paying chain the authority: rule version, decision age measured from the trigger, the venue's own spot
   price, the user's own slippage floor, atomic payout.
3. `src/amm/PulsePool.sol` — the venue; every trade emits `Swap` carrying the post-trade reserves.
4. `test/` — 105 tests, including `test/Integration.t.sol`, which runs both real contracts and lets
   their own events be the only channel between them (cancel, re-arm, a late callback, a manipulated venue).

## 5. Reproduce it (optional)

```bash
make verify      # build + 105 tests + the whole loop, including the control, on a local chain
```

`make verify` needs only Foundry. The testnet path is in the README (it needs testnet tokens, which is the
only reason it is not part of `make verify`).

## What we would tell a judge we are least sure about

* The 10% deviation band and the fee assumptions are demo choices, not research results.
* A stop is judged (and filled) at the execution venue only; with two venues a genuine single-venue crash
  and a manipulation of that same venue cannot be told apart, and defending the venue itself needs an
  independent reference we do not claim to have.
* Latency is block distance on 200 ms blocks, cross-checked with the node's sub-second block stamps
  (`timestampMs`); the reactive leg cannot be split finer than Lasna's 1 s clock.
* The mirrored rule table is a shared resource (32 rules, guard capped at 28); a griefer can fill it with
  dust. Production would charge rent per slot.
