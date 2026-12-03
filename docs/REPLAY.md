# Real-market replay — 7 days of Base mainnet WETH/USDC through the same rule

Window: **2026-11-26 14:53 UTC → 2026-12-03 14:53 UTC** (blocks 62,572,065–65,596,065). No test assets, no synthetic prices, no external feed.

| | Venue | Swaps read |
| --- | --- | ---: |
| Execution | `0xd0b53D9277642d899DF5C87A3966A349A798F224` · Uniswap v3 WETH/USDC 0.05% | 162,553 |
| Comparison | `0x6c561B446416E1A00e8e93E221854d6eA4171372` · Uniswap v3 WETH/USDC 0.30% | 44,725 |

The rule is the deployed one: its corroboration band, quote age and cooldown are read from the contracts (1000 bps band, 3600 s quote age, 120 s cooldown). Every price is a pool's own `sqrtPriceX96` after a real swap; the fill applies the pool's 30 bps fee and the owner's tolerance.

## A stop armed at the window's open

| Stop | Stop price | Crossings | Paid | Refused | Exit price | Lowest after the exit | Market over the window | Stop vs holding |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2.0% | 1,664.04 | 1 | 1 | 0 | 1,664.00 | -14.97% | 1,415.00 – 1,751.00 | +5.95 pts |
| 3.0% | 1,647.06 | 1 | 1 | 0 | 1,646.00 | -14.04% | 1,415.00 – 1,751.00 | +4.89 pts |
| 5.0% | 1,613.10 | 1 | 1 | 0 | 1,612.00 | -12.23% | 1,415.00 – 1,751.00 | +2.89 pts |
| 10.0% | 1,528.20 | 1 | 1 | 0 | 1,527.00 | -7.34% | 1,415.00 – 1,751.00 | -2.12 pts |

`Stop vs holding` is the difference between exiting at the stop and holding to the end of the window, in percentage points; the market itself moved -7.96% over the window. A rule is armed once and answers one crossing, which is what the contract does.

## Every decision at a 5% stop

| Block | Price | Second venue | Deviation | Decision |
| ---: | ---: | ---: | ---: | --- |
| 63,750,923 | 1,612.00 | 1,620.00 | 0.49% | paid 3,214.33 mUSDC (min 3,166.11) |


At the 5% crossing the sale would have filled **1.0 s later** (5 Base blocks, the measured delivery time) at 1,613.00 — +0.06% from the trigger price — and the pool charges its own **5 bps** fee, which the fill above already includes. A 2 mWETH sale is a rounding error against this pool's depth, so no price-impact model is claimed beyond the fee.

## How far apart the two real venues were

At every one of the 162,553 swaps, the comparison venue's latest quote was compared with the execution venue's price. Wide swaps (outside the 10% band): **0** in **0** episodes, widest **3.29%**; swaps with no fresh second quote: **36**. On two deep mainnet pools the quorum never had to veto a real crossing, which is what a band should do on a deep market. Its value is the thin case: the recorded control run pushed one venue 13.66% away from the other and the guard asked for nothing.

## What this does and does not show

- It is the deployed rule over real prices with the contracts' own constants. It does not claim the deployment is on mainnet: the deployment is on Base Sepolia and Reactive Lasna.
- The window is short by design and can be re-run by anyone: `python3 ops/replay_market.py fetch --days N` then `run --days N`.
- It prices a sell at the venue's own post-trade price; it does not model a position's entry, funding, or a user who re-arms after an exit.
