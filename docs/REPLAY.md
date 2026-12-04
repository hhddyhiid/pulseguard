# Real-market replay — 7 days of Base mainnet WETH/USDC through the same rule

Window: **2026-11-26 23:21 UTC → 2026-12-03 23:21 UTC** (blocks 62,724,593–65,748,593). No test assets, no synthetic prices, no external feed.

| | Venue | Swaps read |
| --- | --- | ---: |
| Execution | `0xd0b53D9277642d899DF5C87A3966A349A798F224` · Uniswap v3 WETH/USDC 0.05% | 173,693 |
| Comparison | `0x6c561B446416E1A00e8e93E221854d6eA4171372` · Uniswap v3 WETH/USDC 0.30% | 46,198 |

The rule is the deployed one: its corroboration band, quote age and cooldown are read from the contracts (1000 bps band, 3600 s quote age, 120 s cooldown). Every price is a pool's own `sqrtPriceX96` after a real swap; the fill applies the pool's 30 bps fee and the owner's tolerance.

## A stop armed at the window's open

| Stop | Stop price | Crossings | Paid | Refused | Exit price | Lowest after the exit | Market over the window | Stop vs holding |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2.0% | 1,651.30 | 1 | 1 | 0 | 1,651.00 | -14.30% | 1,415.00 – 1,751.00 | +1.78 pts |
| 3.0% | 1,634.45 | 1 | 1 | 0 | 1,634.00 | -13.41% | 1,415.00 – 1,751.00 | +0.77 pts |
| 5.0% | 1,600.75 | 1 | 1 | 0 | 1,599.00 | -11.51% | 1,415.00 – 1,751.00 | -1.31 pts |
| 10.0% | 1,516.50 | 1 | 1 | 0 | 1,514.00 | -6.54% | 1,415.00 – 1,751.00 | -6.35 pts |

`Stop vs holding` is the difference between exiting at the stop and holding to the end of the window, in percentage points; the market itself moved -3.80% over the window. A rule is armed once and answers one crossing, which is what the contract does.

## Every decision at a 5% stop

| Block | Price | Second venue | Deviation | Decision |
| ---: | ---: | ---: | ---: | --- |
| 65,433,216 | 1,599.00 | 1,604.00 | 0.31% | paid 3,188.41 mUSDC (min 3,140.58) |


At the 5% crossing the sale would have filled **1.0 s later** (5 Base blocks, the measured delivery time) at 1,598.00 — -0.07% from the trigger price — and the pool charges its own **5 bps** fee, which the fill above already includes. The delivery delay itself is therefore not the risk; the position's own size against the depth is, and the next section prices exactly that.

## What the sale itself costs, at the depth the pool actually had

A stop-loss is only worth its trigger if the fill survives its own size. Uniswap v3 keeps its state as `(sqrtPriceX96, L)`; the reserves local to the current range are a constant-product curve of depth `L`, so the *same* sale can be priced against the pool as it stood at the crossing, with no assumed depth and no external feed. Below is the 5% stop's crossing (block 65,433,216, mid 1,599.00 USDC/WETH, L = 363,061,467,628,341,922):

| Sale | Notional | USDC out | Average price | Impact vs mid | Impact cost |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0.50 WETH | 800 USDC | 799.87 | 1,599.74 | 0.000% | 0.00 USDC |
| 1.00 WETH | 1,599 USDC | 1,599.66 | 1,599.66 | 0.010% | 0.16 USDC |
| 2.00 WETH | 3,198 USDC | 3,198.96 | 1,599.48 | 0.020% | 0.64 USDC |
| 5.00 WETH | 7,995 USDC | 7,994.76 | 1,598.95 | 0.050% | 4.00 USDC |
| 10.00 WETH | 15,990 USDC | 15,980.72 | 1,598.07 | 0.110% | 17.59 USDC |
| 25.00 WETH | 39,975 USDC | 39,885.96 | 1,595.44 | 0.270% | 107.93 USDC |

Impact is paid to the pool, not to a keeper, and it is measured against the pool's own mid price: the same curve a sandwich would lean on. The venue's own fee (5 bps on the input for this pool) is on top of it and is already inside the recorded fill.

### Slippage sensitivity: how big a position the owner's tolerance can carry

| Owner's tolerance | Largest sale whose impact still clears it |
| ---: | ---: |
| 0.50% | 46.53 WETH |
| 1.00% | 92.61 WETH |
| 1.50% | 139.16 WETH |
| 2.00% | 186.19 WETH |

This is the number that decides whether a rule is protection or fiction: a tolerance far below the impact of the position size makes the guard refuse every crossing it was armed for, and the position is never sold. The recorded run's 2 mWETH is two orders of magnitude inside the ceiling, which is why the fill lands within a few bps of the trigger price.

## The sandwich boundary

A sandwich has to move the pool to take anything, and it pays the venue's fee on both legs. The victim here is priced at 25 WETH (39,996 USDC of notional) - a position where moving the market is worth a searcher's capital - and the best front-run is searched at each owner tolerance, at the depth this crossing had.

| Owner's tolerance | Best front-run | Attacker profit | Owner's loss at that fill | What the tolerance allows | Owner's fill clears the floor? |
| ---: | ---: | ---: | ---: | ---: | --- |
| 0.50% | 15,998 USDC | 80.07 USDC | 195.98 USDC | 199.98 USDC | yes — the sale happens |
| 1.00% | 31,997 USDC | 159.86 USDC | 283.97 USDC | 399.96 USDC | yes — the sale happens |
| 1.50% | 63,993 USDC | 318.63 USDC | 455.95 USDC | 599.94 USDC | yes — the sale happens |
| 2.00% | 127,987 USDC | 632.95 USDC | 799.92 USDC | 799.92 USDC | yes — the sale happens |

Read the table as a bound, not a forecast: at every tolerance the best sandwich stops just short of the number in the "what the tolerance allows" column, because a fill past it is refused outright and the searcher is left holding the front-run. That is the whole of what the owner's slippage setting buys - a cap on how much a sandwich can cost them - and a tighter tolerance caps it lower at the price of refusing fills the owner might have wanted. The attacker's profit is not separately bounded by it: it scales with the front-run, which is why the cap has to exist.

A front-run of about **710,000 USDC** is what it takes to move the execution venue 10% away from the second venue at this depth - and that is exactly the move the delivery-time corroboration refuses before any money moves. So the attack has three walls, in order: the owner's tolerance caps what a successful sandwich can take, the second venue vetoes the dislocated case outright, and the position is never larger than the depth it is sold into.

At the size the recorded run actually sold (2.00 mWETH), the most a sandwich can take while still clearing the owner's floor is a front-run of 0.50 WETH (800 USDC), which returns the attacker **-0.05 USDC** and costs the owner 0.96 USDC - against a notional of 3,200 USDC. The position is a rounding error against this pool, which is the honest reason a small position is not sandwich bait; the table above is what protects it once it is no longer small.

What this analysis does *not* claim: it prices a sandwich on one venue. A searcher who also trades the second venue would move both and keep the corroboration alive - which is why the guard's floor, not the band, is the wall that actually protects the user.

## How far apart the two real venues were

At every one of the 173,693 swaps, the comparison venue's latest quote was compared with the execution venue's price. Wide swaps (outside the 10% band): **0** in **0** episodes, widest **3.29%**; swaps with no fresh second quote: **0**. On two deep mainnet pools the quorum never had to veto a real crossing, which is what a band should do on a deep market. Its value is the thin case: the recorded control run pushed one venue 13.66% away from the other and the guard asked for nothing.

## What this does and does not show

- It is the deployed rule over real prices with the contracts' own constants. It does not claim the deployment is on mainnet: the deployment is on Base Sepolia and Reactive Lasna.
- The window is short by design and can be re-run by anyone: `python3 ops/replay_market.py fetch --days N` then `run --days N`.
- It prices a sell at the venue's own post-trade price; it does not model a position's entry, funding, or a user who re-arms after an exit.

## What this replay models, and what it does not

The replay runs the *reactive* side's decision: the one-hour quote window the mirror uses to notice a crossing,
the 10% band, the slippage and absolute floors, one second of delivery. It does **not** model the guard's
delivery-time check (`COMPARISON_TTL = 300 s`), which is exercised on chain instead (`docs/RUN-V2.md`) and in
the test suite. On a deep market the two differ only when a witness goes quiet for minutes, which the replay's
data cannot show: 173,693 swaps over seven days is a continuous market, and that is the case the recorded
refusal is about.
