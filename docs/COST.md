# What a protection costs

Every figure is `gasUsed` and `effectiveGasPrice` from the receipt of a transaction this deployment sent. `PositionGuard` holds the money on Base Sepolia; `PulseGuardReactive` makes the decision on Reactive Lasna and is billed in lREACT there.

| Rule | Arming the rule (Base) | The protection callback (Base) | The reactive decision (Lasna) | Position protected |
| --- | ---: | ---: | ---: | ---: |
| v1-first-rule | 197,929 gas | 194,072 gas | 312,990 gas | 4,522.27 mUSDC |
| v2-warm-market | 197,929 gas | 207,743 gas | 227,490 gas | 3,585.79 mUSDC |
| v3-deeper-crash | 197,941 gas | 207,752 gas | 227,490 gas | 5,738.15 mUSDC |
| v5-fresh-operator | 197,929 gas | 207,733 gas | 250,492 gas | 2,894.30 mUSDC |

Base Sepolia's gas price in these receipts: **0.0060 gwei**. Reactive Lasna's is the network's fixed **100 gwei**.

## The same gas, at different gas prices

| Base gas price | One arming (198k gas) | One protection callback (208k gas) | On a 2 mWETH position |
| ---: | ---: | ---: | ---: |
| 0.006 gwei | 0.00000119 ETH | 0.00000125 ETH | 0.000% |
| 1 gwei | 0.00019793 ETH | 0.00020774 ETH | 0.010% |
| 10 gwei | 0.00197929 ETH | 0.00207743 ETH | 0.104% |
| 30 gwei | 0.00593787 ETH | 0.00623229 ETH | 0.312% |

The 0.006 gwei row is what Base Sepolia charged; 1–30 gwei are *hypothetical* prices for a busy L1-style day, shown only to size the cost. The position column prices a 2 mWETH position at 1,600 mUSDC/WETH, roughly the real WETH/USDC level the replay covers.

## What it does not include

- The origin trade (a swap someone else made; the stop-loss does not pay for it).
- Reactive Lasna's per-fire cost in lREACT: about 0.0250 lREACT at 250k gas, billed against the contract's reserve.
- A keeper service, an oracle subscription or a server: there are none.
