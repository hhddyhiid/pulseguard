# Architecture

## Roles

| Chain | Contract | Holds | Writes |
| --- | --- | --- | --- |
| Base Sepolia (84532) | `PulsePool` **ALPHA** | mUSDC + mWETH reserves | `Swap`, `Sync(uint256,uint256,uint256)` (+ the Uniswap-V2 `Sync(uint112,uint112)` shape on any added V2 pair) |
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
| `Done` | `RuleProtected` | terminal, and the mirror slot is freed (a later `RuleRegistered` starts a new cycle) |
| `Failed` | `RuleFailed` | terminal, slot freed; the user checks the guard and re-arms |

Each mirrored rule also carries the guard's **version nonce**. It is copied from `RuleRegistered` and sent
back inside the callback payload, so the guard can tell "this decision is about the rule that is armed
now" from "this decision is about a rule the user has since replaced": the second case ends in
`RuleFailed(…,"STALE_RULE")` with the money untouched.

The mirror also refuses to move backwards: a redelivered `RuleRegistered` whose nonce is not newer than
the rule it already holds is ignored with `RuleVersionMismatch`, so an out-of-order log cannot resurrect a
rule the user has cancelled.

## What the guard verifies on its own chain

The reactive contract is a hint; the chain that holds the money is the authority. Every check below runs
inside `protect()` before a token moves, and any failure ends the rule on both sides at once
(`RuleFailed` carries the same nonce the callback carried, so the mirror settles exactly that version):

| Check | Why it exists |
| --- | --- |
| `onlyServiceProvider` + `onlyCallbackSender` | the call came through this chain's callback proxy *and* names our reactive contract |
| `rule.active` and `rule.nonce == nonce_` | the decision is about the rule that is live right now |
| `block.timestamp ≤ triggeredAt + CALLBACK_TTL` (300 s) | a decision five minutes old is not a stop-loss signal (the *order* may be any age) |
| `triggerPrice_ ≤ rule.stopPrice` | a quote above the user's stop is not a trigger, whoever computed it |
| `venueSpotPrice() ≤ rule.stopPrice` | **the venue itself** must be at or below the stop right now, read from its reserves on this chain |
| `effectiveMinOut = max(minOut_, quoteOut(amount) · (1 − rule.maxSlippageBps))` | the guard can tighten the floor, never loosen it: a better price cannot disarm, a worse one cannot underpay |
| payout outside the try/catch | a failed USDC transfer reverts the whole call, so no swapped token can be stranded |

The user's tolerance (`maxSlippageBps`, capped at 2 000 bps) is stored with the rule. The keeper's
`slippageBps` on Lasna (100 bps) must be at least as tight as the user's, or the guard refuses: the
effective floor is always the user's own.

`Pending` is what makes the system honest about a lost callback: without it a single dropped callback
would leave a position silently unprotected forever, and with it a stuck rule is retried every
`RETRY_COOLDOWN` (120 s) on the next log or on `poke()`.

## Numbers and bounds

| Constant | Value | Why |
| --- | --- | --- |
| `MAX_VENUES` | 4 | every venue costs three subscriptions and a price read per log |
| `MAX_RULES` | 32 live rules | settled/failed rules free their slot, so history cannot starve the cap |
| `MAX_ACTIVE_RULES` (guard) | 28 | deliberately below the mirror's 32, so the guard that holds the funds fills first |
| `MAX_FIRES_PER_REACT` | 3 | a reactive tx is capped at 900k gas by the network |
| `MAX_QUOTE_AGE` | 3 600 s | a venue nobody refreshed is not priced; the last good quote is not carried forward |
| `RETRY_COOLDOWN` | 120 s | longer than the worst observed origin→callback time by an order of magnitude |
| `MAX_VENUE_DEVIATION_BPS` | 1 000 | a venue further than 10% from the reference is treated as manipulated |
| `slippageBps` | 100 | 1% floor passed to the guard as `minOut` |
| `callbackGasLimit` | 300 000 (default) | the guard's worst case is one swap + two transfers; the recorded deployment raised it to 400 000 with `setCallbackGasLimit` because delivery at 300 000 was not landing on Base Sepolia |

## Failure modes and their outcomes

| What breaks | What happens |
| --- | --- |
| venue pool emits nothing new | mirror keeps the last reserves; no evaluation (nothing changed) |
| a venue publishes zero / oversized reserves | its quote is invalidated (`VenueAnomaly`), not carried forward; the log watermark still advances |
| the last usable quote is older than `MAX_QUOTE_AGE` | the venue is unpriced, so no rule can fire on it |
| a log arrives from an unsubscribed venue / wrong chain | dropped before any work |
| a subscribed topic arrives with an undecodable payload | dropped with `MalformedLog`, never a revert (a revert is still billed) |
| an older origin log arrives late | dropped: each venue keeps its newest `(block, logIndex)` |
| mirror is stale (rule cancelled in flight) | guard emits `RuleFailed(…,"NO_ACTIVE_RULE")`, mirror settles to `Failed` |
| a callback for a replaced rule lands | guard emits `RuleFailed(…,"STALE_RULE")`; the armed rule and the funds are untouched |
| execution venue slipped past `minOut` | guard catches the revert, emits `RuleFailed(…,"SWAP_REVERTED")`, escrow untouched |
| the callback arrives after `CALLBACK_TTL` | `RuleAttemptRefused(…,"CALLBACK_EXPIRED")`: the attempt is discarded, the rule stays armed |
| the venue is still above the stop when the callback lands | `RuleAttemptRefused(…,"VENUE_ABOVE_STOP")`: nothing is sold and the rule stays armed for the next crossing |
| the callback's `minOut` is looser than the user's tolerance | it is raised to the guard's own floor and the sale proceeds at that floor or better |
| five attempts in a row were refused for a market reason | `RuleFailed` with the rule's version: both sides end it, and the user is told |
| several rules fire on one log | each `minOut` is priced on the reserves the previous sale left behind, not on a stale curve |
| callback never delivered | rule stays `Pending`, retried after the cooldown |
| reactive contract runs out of REACT | network stops delivering logs (debt check); `coverDebt()` restores service |
| guard runs out of ETH | callback proxy refuses delivery (`InDebt`); top up with `depositTo` or a transfer |
| owner pauses the reactive contract | all subscriptions removed, zero cost while paused |
