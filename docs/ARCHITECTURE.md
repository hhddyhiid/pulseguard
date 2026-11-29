# Architecture

## Roles

| Chain | Contract | Holds | Writes |
| --- | --- | --- | --- |
| Base Sepolia (84532) | `PulsePool` **ALPHA** | mUSDC + mWETH reserves | `Swap`, `Sync(uint256,uint256,uint256)` (+ the Uniswap-V2 `Sync(uint112,uint112)` shape on any added V2 pair) |
| Base Sepolia (84532) | `PulsePool` **BETA** | mUSDC + mWETH reserves | same events |
| Reactive Lasna (5318007) | `PulseGuardReactive` | mirror of both venues, mirror of every rule, attempt counters, cursor, telemetry | `ReservesUpdated`, `RuleMirrored`, `ProtectionRequested`, `VenueAnomaly`, `VenueUncorroborated`, `RuleAbandonRequested`, `RuleAbandonUnacknowledged`, `CallbackRejected`, … plus a `CallbackRequest` on the system contract |
| Base Sepolia (84532) | `PositionGuard` | user escrow, the authoritative rule | `RuleRegistered`, `RuleCancelled`, `RuleProtected`, `RuleFailed`, `RuleAttemptRefused`, `RuleAttemptDiscarded` |

Two flows run in opposite directions, which is the part that makes the loop close:

```
user → guard.registerRule ──RuleRegistered──▶ reactive mirrors the rule
price move → pool.Swap ──Swap log──▶ reactive corroborates + evaluates ──callback──▶ guard.protect
                                                    ▲                                     │
                                                    └──RuleProtected / RuleFailed / ───────┘
                                                       RuleAttemptRefused / Discarded
```

## Sequence (one protection)

```
trader                ALPHA pool            Reactive Lasna            PositionGuard
  │ swapExactIn(WETH)     │                       │                        │
  ├──────────────────────▶│ emit Swap(+reserves)  │                        │
  │                       ├───── log ────────────▶│ react(log)             │
  │                       │                       │  mirror reserves       │
  │                       │                       │  price ALPHA           │
  │                       │                       │  BETA fresh & inside 10%?  ── no ─▶ VenueAnomaly /
                    │                       │                             VenueUncorroborated, stop here
  │                       │                       │  rule #0 breached?     │
  │                       │                       │  minOut from mirror    │
  │                       │                       │  attemptId = n+1       │
  │                       │                       ├── requestCallbackV_1_0 │
  │                       │                       │        │               │
  │                       │            callback proxy ───────┴──────────────▶ protect(...)
  │                       │                       │                        │  rule + attempt id
  │                       │                       │                        │  decision & price age
  │                       │◀────────── swapExactIn(WETH, minOut) ───────────┤  venue spot ≤ stop
  │                       ├───────────────────────┼─────── mUSDC ─────────▶│  floors (user's own)
  │                       │                       │◀── RuleProtected log ──┤  emit RuleProtected
  │                       │                       │  status = Done, slot free
```

Note that the callback's first ABI argument is an `address` placeholder: the proxy overwrites it with the
address of the reactive contract that requested the call, which is exactly what `onlyCallbackSender` consumes.
The payload is `protect(sender, user, minOut, triggerPrice, nonce, attemptId, observedAt, decidedAt)`.

## Rule state machine (on the reactive side)

| State | Entered by | Leaves on |
| --- | --- | --- |
| `None` | initial: this mirror has never seen a version for this user | `RuleRegistered` (a version it never saw) |
| `Armed` | `RuleRegistered`, re-arm, an answered attempt | price ≤ stop, corroborated, cooldown elapsed → `_attempt()` → `Pending` |
| `Pending` | `_fire()` | `RuleProtected` → `Done`; `RuleFailed` → `Failed`; `RuleAttemptRefused`/`Discarded` about *this* attempt id → `Armed` (with a cooldown); cooldown elapsed and still breached → another attempt; cooldown elapsed and price recovered → `Armed` |
| `Abandoning` | the attempt budget is spent → `abandon(reactive, user, nonce)` is *requested* | `RuleFailed(…,"ATTEMPTS_EXHAUSTED")` for that version → `Failed`, slot freed. The slot is held until then; the request is re-sent after each cooldown, at most `MAX_ABANDON_TRIES` times |
| `Done` | `RuleProtected` | terminal, and the mirror slot is freed |
| `Failed` | `RuleFailed` (the guard's own end of the rule) | terminal, slot freed; the user arms a new version |
| `Cancelled` | `RuleCancelled` | terminal, slot freed; a re-announcement of the same version is refused |

Each mirrored rule carries the guard's **version nonce** and the **attempt id** of the decision in flight.
The nonce tells the guard "this decision is about the rule that is armed now" from "this is about a rule the
user has since replaced" (the second case is answered with the non-terminal `RuleCallbackIgnored(…,"STALE_RULE")`,
and the money is untouched). The
attempt id tells it "this is a new decision" from "this is the same decision again", so a duplicate delivery
cannot spend the user's attempt budget.

The mirror refuses to move backwards in several ways:

* a redelivered `RuleRegistered` for the version it is already tracking changes **nothing**: not the status,
  not the retry cooldown, not the attempt number. It is the same rule, so a duplicate (or a `syncRule()`
  refresh) cannot restart an in-flight decision or hand out a second attempt budget;
* a registration for an *older* version, or for a version this mirror has already seen end, is refused with
  `RuleVersionMismatch`; a version it has never seen is adopted (that is how a rule lost during a pause is
  restored). A *strictly newer* version starts at zero attempts and attempt id zero;
* a terminal event naming a **newer** version than the one it tracks is adopted (`_settle` advances the stored
  version, frees the slot and remembers the version), so a finished rule can neither keep a slot a live rule
  needs nor come back when its old registration is redelivered. Before capacity is refused, `_reclaimDeadSlots`
  frees any slot a rule that is no longer live still holds.

## What the guard verifies on its own chain

The reactive contract is a hint; the chain that holds the money is the authority. Every check below runs
inside `protect()` before a token moves:

| Check | Why it exists |
| --- | --- |
| `onlyServiceProvider` + `onlyCallbackSender` | the call came through this chain's callback proxy *and* names our reactive contract |
| `rule.active` and `rule.nonce == nonce_` | the decision is about the rule that is live right now |
| `attemptId_ > rule.lastAttempt` | one decision, one attempt: a duplicate or replayed delivery is discarded and spends nothing |
| `block.timestamp ≤ decidedAt + CALLBACK_TTL` (300 s) | a decision five minutes old is not a stop-loss signal (the *order* may be any age) |
| `now ≤ observedAt + MAX_QUOTE_AGE` (3 600 s) | the price behind the decision is aged separately from the decision |
| `triggerPrice_ ≤ rule.stopPrice` | a quote above the user's stop is not a trigger, whoever computed it |
| `venueSpotPrice() ≤ rule.stopPrice` | **the venue itself** must be at or below the stop right now, read from its reserves on this chain |
| `quoteOut(amount) ≥ rule.minOutAbsolute` | the user's own absolute payout floor, set when the rule was armed |
| `effectiveMinOut = max(minOut_, quoteOut(amount)·(1 − rule.maxSlippageBps), rule.minOutAbsolute)` | the guard can tighten the floor, never loosen it |
| payout outside the try/catch | a failed USDC transfer reverts the whole call, so no swapped token can be stranded |

Two kinds of "no", and the difference matters:

| Answer | Event | Effect |
| --- | --- | --- |
| duplicate / expired decision / stale price | `RuleAttemptDiscarded(reason, nonce, attemptId)` | nothing changes: no attempt spent, rule untouched, escrow untouched |
| the venue is above the stop, no liquidity, below the user's absolute floor, swap reverted | `RuleAttemptRefused(reason, nonce, attemptId, attemptsSoFar)` | an attempt is spent; the rule stays armed; the fifth ends that version |
| the mirror gave up on this version | `abandon(reactive, user, nonce)` → `RuleFailed(…,"ATTEMPTS_EXHAUSTED")` | the rule ends and the escrow becomes withdrawable again. Until that event arrives the mirror keeps its record (`Abandoning`) and re-sends the request; after `MAX_ABANDON_TRIES` it stops paying REACT and says so (`RuleAbandonUnacknowledged`), and `cancelRule()` on Base remains the release |

The attempt budget belongs to the rule version, not to the slot: a strictly newer version starts at zero, and
a re-announcement of the same version leaves the budget exactly where it was. A settlement wipes the slot. The
escrow is freed by the guard's own end of the rule (`abandon` acknowledged, `RuleProtected`, `RuleFailed`) or
by the user's `cancelRule()`, which never depends on the callback channel.

`Pending` is what makes the system honest about a lost callback: without it a single dropped callback would
leave a position silently unprotected forever, and with it a stuck rule is retried every `RETRY_COOLDOWN`
(120 s) on the next log or on `poke()`. After five issued attempts the mirror stops trying and asks the guard to
end the rule (`Abandoning`), re-asking at most three times; it keeps its own record - and the slot - until the
guard's own end-of-rule event, a terminal event for that version, or the guard's `RuleCallbackIgnored
("NO_ACTIVE_RULE")` says the rule is gone.

## Numbers and bounds

| Constant | Value | Why |
| --- | --- | --- |
| `MAX_VENUES` | 4 | every venue costs three subscriptions and a price read (and a corroboration check) per log |
| `MAX_RULES` | 32 live rules | settled/failed rules free their slot, and dead slots are reclaimed before capacity is refused |
| `MAX_ACTIVE_RULES` (guard) | 28 | deliberately below the mirror's 32, so the guard that holds the funds fills first |
| `MAX_FIRES_PER_REACT` | 3 | a reactive tx is capped by the network's gas ceiling; the cursor rotates so no rule starves |
| `MAX_QUOTE_AGE` | 3 600 s | a venue nobody refreshed is not priced; the last good quote is not carried forward |
| `RETRY_COOLDOWN` | 120 s | longer than the worst observed origin→callback time by an order of magnitude |
| `MAX_VENUE_DEVIATION_BPS` | 1 000 | a venue further than 10% from the execution venue is treated as a dislocation: reported, and no decision is taken |
| `MAX_ABANDON_TRIES` | 3 | how often the mirror re-sends an abandon request before it stops paying REACT for one the channel will not deliver |
| `SYNC_COOLDOWN` (guard) | 60 s | a user can re-announce a rule state at most once a minute; an address with no rule emits nothing at all |
| `MAX_DELIVERY_ATTEMPTS` (mirror) / `MAX_ATTEMPTS` (guard) | 5 / 5 | equal, so neither side can outlast the other |
| `slippageBps` | 100 | 1% floor passed to the guard as `minOut` |
| `callbackGasLimit` | **400 000** in the recorded run | the contract's own default is 300 000; the deployment sets 400 000 explicitly because a 300 000 delivery was observed to be dropped (see `docs/run3/`). `ops/deploy.py` asserts the value after deploy |

## Failure modes and their outcomes

| What breaks | What happens |
| --- | --- |
| venue pool emits nothing new | mirror keeps the last reserves; no evaluation (nothing changed) |
| a venue publishes zero / oversized reserves | its quote is invalidated (`VenueAnomaly`), not carried forward; the log watermark still advances |
| a venue publishes a wild timestamp | the stamp is dropped (`MalformedLog`) and the venue is **not priced**, because a quote with no trustworthy publication time is how a late delivery becomes a fresh price. Nothing wraps, nothing reverts |
| a venue's log carries no timestamp at all (a plain Uniswap-V2 `Sync`) | its reserves are mirrored, the log is not reported as malformed, and the venue is **not priced** until it publishes a timestamped log - it can then be followed but not used as a price source |
| the last usable quote is older than `MAX_QUOTE_AGE` | the venue is unpriced, so no rule can fire on it |
| one venue dislocates from the others by more than 10% | `VenueAnomaly` for that comparison, and **no rule is evaluated**: a sale is never made into a dislocation |
| every other venue has no fresh quote | `VenueUncorroborated`, and **no rule is evaluated**: a quiet venue is an absent vote, not consent |
| a log arrives from an unsubscribed venue / wrong chain | dropped before any work |
| a subscribed topic arrives with an undecodable payload | dropped with `MalformedLog`, never a revert (a revert is still billed) |
| an older origin log arrives late | dropped: each venue keeps its newest `(block, logIndex)` |
| the scheduler refuses one callback | `CallbackRejected`; the reserve update and the other rules' callbacks in the same reaction are unaffected, and this rule spends one attempt |
| mirror is stale (rule cancelled in flight) | guard emits `RuleCallbackIgnored(…,"NO_ACTIVE_RULE")` — deliberately not terminal, so the mirror cannot read "ignored" as "ended" |
| a callback for a replaced rule lands | guard emits `RuleCallbackIgnored(…,"STALE_RULE")`; the armed rule and the funds are untouched |
| the same decision is delivered twice | `RuleAttemptDiscarded(…,"DUPLICATE_ATTEMPT")`; no attempt is spent |
| the callback arrives after `CALLBACK_TTL`, or carries a stale quote | `RuleAttemptDiscarded`: the rule stays armed and a fresh decision can still protect it |
| the venue is still above the stop when the callback lands | `RuleAttemptRefused(…,"VENUE_ABOVE_STOP")`: nothing is sold, one attempt spent, the rule stays armed |
| the fill would be below the user's absolute floor | `RuleAttemptRefused(…,"BELOW_USER_FLOOR")`: the guard refuses rather than fills |
| five attempts in a row were refused or unanswered | `RuleFailed` with the rule's version: the guard ends it, the mirror adopts the end and frees the slot, and the user is told |
| several rules fire on one log | each `minOut` is priced on the reserves the previous sale left behind, not on a stale curve |
| callback never delivered | an attempt is spent per retry; after five the mirror asks the guard to abandon the rule and keeps its own record until the guard confirms. `cancelRule()` on Base does not depend on that channel |
| reactive contract runs out of REACT | network stops delivering logs (debt check); `coverDebt()` restores service |
| guard runs out of ETH | callback proxy refuses delivery (`InDebt`); top up with `depositTo` or a transfer |
| owner pauses the reactive contract | all subscriptions removed, zero cost while paused |
