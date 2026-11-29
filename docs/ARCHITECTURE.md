# Architecture

## Roles

| Chain | Contract | Holds | Writes |
| --- | --- | --- | --- |
| Base Sepolia (84532) | `PulsePool` **ALPHA** | mUSDC + mWETH reserves | `Swap`, `Sync`, `LiquidityAdded/Removed` |
| Base Sepolia (84532) | `PulsePool` **BETA** | mUSDC + mWETH reserves | same events |
| Reactive Lasna (5318007) | `PulseGuardReactive` | mirror of both venues, mirror of every rule, cursor, telemetry | `ReservesUpdated`, `RuleMirrored`, `ProtectionRequested`, `VenueAnomaly`, … plus a `CallbackRequest` on the system contract |
| Base Sepolia (84532) | `PositionGuard` | user escrow, the authoritative rule | `RuleRegistered`, `RuleCancelled`, `RuleProtected`, `RuleFailed` |

Two flows run in opposite directions, which is the part that makes the loop close:

```
user → guard.registerRule ──RuleRegistered──▶ reactive mirrors the rule
price move → pool.Swap ──Swap log──▶ reactive evaluates ──callback──▶ guard.protect
                                                    ▲                        │
                                                    └──RuleProtected / RuleFailed──┘
```

## Sequence (one protection)

```
trader                ALPHA pool            Reactive Lasna            PositionGuard
  │ swapExactIn(WETH)     │                       │                        │
  ├──────────────────────▶│ emit Swap(+reserves)  │                        │
  │                       ├───── log ────────────▶│ react(log)             │
  │                       │                       │  mirror reserves       │
  │                       │                       │  price both venues     │
  │                       │                       │  rule #0 breached?     │
  │                       │                       │  minOut from mirror    │
  │                       │                       ├── requestCallbackV_1_0 │
  │                       │                       │        │               │
  │                       │            callback proxy ───────┴──────────────▶ protect(user, minOut, price)
  │                       │                       │                        │  checks rule.active
  │                       │◀────────── swapExactIn(WETH, minOut) ───────────┤  (guard holds the WETH)
  │                       ├───────────────────────┼─────── mUSDC ─────────▶│  pays the owner
  │                       │                       │◀── RuleProtected log ──┤  emit RuleProtected
  │                       │                       │  status = Done         │
```

Note that the callback's first ABI argument is an `address` placeholder: the proxy overwrites it with the
address of the reactive contract that requested the call, which is exactly what
`onlyCallbackSender` consumes.

## Rule state machine (on the reactive side)

| State | Entered by | Leaves on |
| --- | --- | --- |
| `None` | initial / `RuleCancelled` | `RuleRegistered` |
| `Armed` | `RuleRegistered`, re-arm | price ≤ stop and a callback was requested → `Pending` |
| `Pending` | `_fire()` | `RuleProtected` → `Done`; `RuleFailed` → `Failed`; cooldown elapsed and still breached → another `_fire()`; cooldown elapsed and price recovered → `Armed` |
| `Done` | `RuleProtected` | terminal (a new `RuleRegistered` starts a new cycle) |
| `Failed` | `RuleFailed` | terminal; the user checks the guard and re-arms |

`Pending` is what makes the system honest about a lost callback: without it a single dropped callback
would leave a position silently unprotected forever, and with it a stuck rule is retried every
`RETRY_COOLDOWN` (120 s) on the next log or on `poke()`.

## Numbers and bounds

| Constant | Value | Why |
| --- | --- | --- |
| `MAX_VENUES` | 4 | every venue costs two subscriptions and a price read per log |
| `MAX_RULES` | 32 | keeps the mirrored scan bounded by construction |
| `MAX_FIRES_PER_REACT` | 3 | a reactive tx is capped at 900k gas by the network |
| `RETRY_COOLDOWN` | 120 s | longer than the worst observed origin→callback time by an order of magnitude |
| `MAX_VENUE_DEVIATION_BPS` | 1 000 | a venue further than 10% from the reference is treated as manipulated |
| `slippageBps` | 100 | 1% floor passed to the guard as `minOut` |
| `callbackGasLimit` | 300 000 | the guard's worst case is one swap + two transfers |

## Failure modes and their outcomes

| What breaks | What happens |
| --- | --- |
| venue pool emits nothing new | mirror keeps the last reserves; no evaluation (nothing changed) |
| a log arrives from an unsubscribed venue / wrong chain | dropped before any work |
| mirror is stale (rule cancelled in flight) | guard emits `RuleFailed(…,"NO_ACTIVE_RULE")`, mirror settles to `Failed` |
| execution venue slipped past `minOut` | guard catches the revert, emits `RuleFailed(…,"SWAP_REVERTED")`, escrow untouched |
| callback never delivered | rule stays `Pending`, retried after the cooldown |
| reactive contract runs out of REACT | network stops delivering logs (debt check); `coverDebt()` restores service |
| guard runs out of ETH | callback proxy refuses delivery (`InDebt`); top up with `depositTo` or a transfer |
| owner pauses the reactive contract | all subscriptions removed, zero cost while paused |
