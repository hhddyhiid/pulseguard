# Run 3 — 2026-11-29 19:34 HKT. Kept for the record.

This is the deployment that produced the previous submission cut: a 1.20 s loop (six Base blocks) and a
209-second video whose first 90 seconds never reached the transactions. It is archived here rather than
deleted, because its failures are the reason the current deployment exists.

What two independent reviews found in it, and what the current contracts do instead:

| Finding | Where it was | What the current code does |
| --- | --- | --- |
| A terminal event naming a **newer** rule version was discarded, so a dead rule kept its mirror slot and a late registration could revive it | `PulseGuardReactive._settle` | the newer version is adopted, its slot freed, and its version remembered (`test_newerTerminalEventIsAdoptedAndFreesTheSlot`, `test_capacityReclaimsDeadSlotsBeforeRejectingALiveRule`) |
| The five-attempt limit only counted refusals the guard recorded, so an unpriceable or undeliverable rule kept escrow locked for ever | `PulseGuardReactive._fire` | every issued callback is numbered and retries are bounded; after five attempts the mirror asks the guard to end the rule and keeps its own record until the guard confirms (`test_exhaustedAttemptsAskForAnAbandonAndWaitForItsReceipt`, `test_unpriceableRuleRunsOutOfBudget`) |
| A re-delivered decision counted as a second market refusal, so one decision could spend the whole budget | `PositionGuard.protect` | attempts carry a monotonic id and only a new id is an attempt (`test_duplicateDeliveryIsDiscardedAndCostsNoAttempt`) |
| A delayed refusal could clear a newer attempt's pending state | `_onAttemptRefused` | refusals name the rule version *and* the attempt, and only the attempt in flight re-arms the rule (`test_delayedAnswerCannotClearANewerAttempt`) |
| A retry re-stamped the current time onto an old quote | callback payload | the origin chain's observation time travels with the decision and is aged separately on Base (`test_stalePriceObservationIsDiscarded`) |
| One rule's scheduling failure unwound the whole reaction | `SYSTEM.requestCallbackV_1_0` | the request is isolated in `try/catch`; the reserve update and the other rules survive (`test_schedulerFailureIsIsolatedToItsOwnRule`) |
| A single venue's dislocated price could force a sale | `_triggerPrice` | a sale needs the other fresh venues to agree within 10%; a dislocation is reported and no rule is evaluated (`test_manipulatedExecutionVenueIsSuppressed`) |
| The one-shot setters could bind a venue on the wrong chain permanently | `setDestination` / `setExecPool` | the destination chain must be fixed and non-zero before a venue can be chosen (`test_oneShotConfigRequiresTheDestinationFirst`) |
| A venue's wild timestamp could overflow the freshness arithmetic | `_onReserves` | the stamp is bounded before narrowing and dropped if it cannot be one (`test_wildOriginTimestampIsDroppedNotInvented`) |
| `ops/deploy.py` never set `callbackGasLimit`, so following the instructions did not reproduce the run | `ops/deploy.py` | 400 000 is set explicitly and asserted after deploy |
| `ops/verify_chain.py` could say "all checks match" without checking the payout, the floor or the payload | `ops/verify_chain.py` | it now audits the pinned receipts: payload on both sides, `RuleProtected`, the mUSDC transfer, the control anomaly, and the `timestampMs` difference |

The video in this folder's run is the 209-second cut; the current one is 87 seconds and opens on the control
and the three transactions. The files in this folder are the untouched `deployments.json` and `evidence.json`
from that deployment, so a reader can check the claims above against the same records the review saw.

The three explorer screenshots of that deployment are in `shots/` here, not in `demo/shots/`: the path now says
which deployment they belong to, which is what a judge needs in order to read them.
