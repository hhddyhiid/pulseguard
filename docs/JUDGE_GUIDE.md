# A judge's two-minute path through PulseGuard

Everything here is on public testnets and needs no wallet, no key and no setup.

## 1. Look at the loop that ran (30 s)

| Step | What to look for | Link |
| --- | --- | --- |
| Origin | `swapExactIn` on the ALPHA pool: 1 mWETH sold, ALPHA's quote moves 2,500 → 2,268 USDC/WETH | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0xd16ff96420c7e2df79a419ba4cf08d2a2d89183935756139c0471ec32327e895) |
| Reactive | `trigger(contract_, log_)` on Lasna: the input carries the origin log, the call tree shows `requestCallback` to the guard, and the callback lifecycle goes Requested → Relayed → Sent → Included → Confirmed → Posted | [Reactscan tx](https://lasna.reactscan.net/tx/0x6e828f8f9b1d6287c324ac70def5d4af482cecf506363c5333d2a54ceeeca213) |
| Callback | `deliverCallback` from the callback proxy: the guard sells 2 mWETH, receives 4,417.33 mUSDC, pays the owner | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0xe073d562395fa9f959dd68f251687bc05e3d025c9b78ccab9db3d796c5b9b372) |

The three blocks are 65,078,622 → Lasna 9,519,305 → 65,078,631: three Base blocks at 200 ms, ≈1.8 s
from trade to protection. `evidence.json` holds the same record in machine-readable form.

## 2. Check that it is selective, not "anything fires" (20 s)

The control run dumped 5 mWETH into the *second* venue (BETA) first. BETA then quoted more than 10%
away from the execution venue, the reactive contract classified it as an anomaly, kept quoting ALPHA,
and `fires()` stayed at 0 while the rule stayed armed. The trigger was then sent to ALPHA and produced
exactly one fire. Both transactions are in `deployments.json` (`controls`, `triggers`).

## 3. Confirm the mirror is real state, not a pass-through (20 s)

Read the reactive contract on Lasna (any block explorer or `cast`):

```
venuesLength()        -> 2
venueAt(0).usdcReserve, .wethReserve   -> the reserves it last read from the origin logs
rulesLength()         -> 1
ruleAt(0)             -> {user, 2 mWETH, stop 2,400, status 3 (Done)}
currentTriggerPrice() -> 2,214.9 USDC/WETH   (after the protection swap moved ALPHA)
fires()               -> 1
```

The price is arithmetic over reserves it mirrored itself; the `minOut` in the callback payload
(`0x104c0f3fb` = 4,373.16 mUSDC) was computed from those reserves at fire time, which is why the
actual fill (4,417.33) cleared it.

## 4. Read the code in the order the work happens (40 s)

1. `src/reactive/PulseGuardReactive.sol` — `react()` dispatch on `topic0`, the reserve mirror with the
   6-vs-18 decimal normalisation, the rule table with a rotating cursor, the slippage floor
   `amountOut = f·in·R_out/(R_in + f·in)`, the per-rule state machine (`Armed → Pending → Done/Failed`)
   with cooldown and retry.
2. `src/guard/PositionGuard.sol` — escrow, the two authentication modifiers
   (`onlyServiceProvider` + `onlyCallbackSender`), and the failure path that keeps the position when
   the swap would breach slippage.
3. `src/amm/PulsePool.sol` — the venue; every trade emits `Swap` carrying post-trade reserves.
4. `test/` — 77 tests, including the adversarial ones: forged callback sender, stale rule, cooldown,
   dead callback retry, anomaly filter, fuzz over random reserves.

## 5. Reproduce it (optional)

```
export PATH=/workspace/bin:$PATH     # forge/cast live outside the default PATH in our box
make build test          # 77 tests
make local               # anvil: the whole loop without any testnet
python3 ops/deploy.py check && make deploy seed arm && python3 ops/deploy.py sync
make control             # BETA dump: fires() must not move
make trigger latency     # ALPHA dump: the real loop + the evidence file
```

`ops/deploy.py` is idempotent: it caches every address and hash in `deployments.json` and skips what
already landed, so a half-finished run can be resumed instead of duplicated.

## What we would tell a judge we are least sure about

* The 10% deviation band and the fee assumptions are demo choices, not research results.
* `minOut` protects the price of the exit, not the depth of the venue: a thin pool fails the
  protection rather than filling badly, which is the intended behaviour but not a solution to
  liquidity.
* The latency is measured from block timestamps, which are second-granular here; the honest statement
  is "same second to Reactive, ≈1.8 s end to end" rather than sub-second precision we cannot prove.
