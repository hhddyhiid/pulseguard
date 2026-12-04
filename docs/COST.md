# What a protection costs

Every figure is `gasUsed` and `effectiveGasPrice` from the receipt of a transaction this deployment sent. `PositionGuard` holds the money on Base Sepolia; `PulseGuardReactive` makes the decision on Reactive Lasna and is billed in lREACT there.

| Rule | Arming the rule (Base) | The protection callback (Base) | The reactive decision (Lasna) | Position protected |
| --- | ---: | ---: | ---: | ---: |
| v2c-fresh-operator | 197,907 gas | 225,517 gas | 237,535 gas | 2,354.15 mUSDC |
| v2-deployer (attempt 2) | 197,907 gas | 197,064 gas | 184,714 gas | 4,522.99 mUSDC |
| v2a after a failed delivery (attempt 2) | 197,907 gas | 225,517 gas | 185,025 gas | 3,585.77 mUSDC |

The callback is dearer than the previous deployment's (225,517 against ~208,000) because it now reads two
venues, two publication times and two quotes before it sells; the arming transaction is unchanged at 197,907.
The refusal path is cheaper still — it stops before the swap.

Base Sepolia's gas price in these receipts: **0.0060 gwei**. Reactive Lasna's is the network's fixed **100 gwei**.

## The same gas, at different gas prices

| Base gas price | One arming (198k gas) | One protection callback (226k gas) | On a 2 mWETH position |
| ---: | ---: | ---: | ---: |
| 0.006 gwei | 0.00000119 ETH | 0.00000136 ETH | 0.000% |
| 1 gwei | 0.00019793 ETH | 0.00022552 ETH | 0.011% |
| 10 gwei | 0.00197929 ETH | 0.00225517 ETH | 0.113% |
| 30 gwei | 0.00593787 ETH | 0.00676551 ETH | 0.338% |

The 0.006 gwei row is what Base Sepolia charged; 1–30 gwei are *hypothetical* prices for a busy L1-style day, shown only to size the cost. The position column prices a 2 mWETH position at 1,600 mUSDC/WETH, roughly the real WETH/USDC level the replay covers.

## What it does not include

- The origin trade (a swap someone else made; the stop-loss does not pay for it).
- Reactive Lasna's per-fire cost in lREACT: about 0.0250 lREACT at 250k gas, billed against the contract's reserve.
- A keeper service, an oracle subscription or a server: there are none.
