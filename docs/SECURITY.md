# Security model — what PulseGuard defends against, and what it does not

This is the page to read before trusting the badge. It lists each threat the design takes seriously, the
line of code and the test that answer it, and then the limits that remain. Nothing here is a claim of an
audit: no third party has audited this code.

## 1. Trust boundaries, stated plainly

| Party | What it can do | What it cannot do |
| --- | --- | --- |
| **The callback proxy on Base Sepolia** (an upgradeable contract operated by Reactive Network) | Deliver a `protect(...)` payload to the guard, or withhold it | Sell a position whose venue is not under the user's stop **right now**, sell below the user's absolute floor, sell twice for one decision, or touch another account's position |
| **The reactive contract on Lasna** (this repository, deployed by us) | Decide *when* to ask, compute the floor, number the attempt | Move funds itself (it holds none), choose a price the venue does not confirm, or act on a single venue's quote |
| **The execution venue** (`PulsePool` ALPHA) | Quote and fill | Return less than the floor the guard derives from its own reserves, or drain the guard's other tokens |
| **The owner** | Arm, cancel, withdraw free balance, transfer ownership | Reach WETH an active rule has claimed, or arm a rule the venue cannot fill |
| **Anyone else** | Read everything | Call any state-changing function that moves value |

The one trust assumption that cannot be removed on-chain is the proxy: nothing on Base Sepolia can *prove*
that a payload was produced on Lasna. The guard is therefore built so a malicious proxy can waste gas or
withhold a sale, but cannot choose the price or the recipient. This is the same assumption every Reactive
application makes; it is stated here rather than buried.

## 2. Attacks, and the test that stops each one

Every row is exercised by the suite (`forge test`), most of them more than once; the named test is the
clearest single witness. `M` marks a rule also covered by the mutation sweep in `script/mutants.py`.

| # | Attack | What stops it | Witness |
| --- | --- | --- | --- |
| 1 | The reactive answer is wrong or forged: it claims the stop was crossed while the venue is above it | `protect()` re-reads the venue's reserves on Base Sepolia and refuses (`VENUE_ABOVE_STOP`) — the reactive side is a hint, this chain is the fact | `test_manipulatedExecutionVenueIsSuppressed` **M4** |
| 2 | A single pool is pushed through the stop by a thin trade; no other venue agrees | The quorum: a fresh quote further than 10% away is a `VenueAnomaly` and blocks the sale; an absent quote is an absent vote | `test_anomalousVenueIsReportedNotUsed` **M20–M23, M25**, recorded control run |
| 3 | The fill would land below what the owner accepted | The effective floor is the **maximum** of the reactive floor, the live quote less the owner's tolerance, and the owner's absolute floor — the callback can only raise it | `test_fillNeverLandsBelowTheAbsoluteFloor`, `testFuzz_payoutNeverBelowSlippageFloor` **M1–M3, M6** |
| 4 | A replayed or duplicated callback sells the position twice | Attempt ids are monotonic per rule version; a redelivery changes nothing and costs no attempt | `test_duplicateDeliveryIsDiscardedAndCostsNoAttempt` **M7–M8** |
| 5 | A stale decision is delivered late (relay backlog, pause) | The decision age (`CALLBACK_TTL`, 300 s) and the price age (`MAX_QUOTE_AGE`, 1 h) are checked before the attempt is recorded | `test_expiredDecisionIsDiscardedAndCostsNoAttempt` **M14–M16** |
| 6 | An old callback arrives after the user re-armed and executes the new rule | Every callback names the rule version it was computed for; a version that no longer matches is ignored, not treated as an end | `test_lateCallbackForACancelledVersionDoesNotEndTheNewRule` **M10** |
| 7 | A callback from a stranger, or naming a different reactive contract | `onlyServiceProvider` (caller is the proxy) + `onlyCallbackSender` (the proxy-injected sender is our contract) | `testFuzz_onlyProxyCanProtect`, `testFuzz_onlyTrustedReactiveCanProtect` |
| 8 | The proxy tries to disarm someone else's protection with `abandon` | `abandon` carries the same two guards and must name the live rule version | `test_abandonIsAuthenticated`, `test_abandonForAnOlderVersionIsRefused` |
| 9 | An impossible rule makes both chains retry for ever | Five refused attempts end the rule on both sides; the mirror asks for `abandon` and keeps its copy until the guard's own end event acknowledges it | `test_fiveRefusalsEndTheRuleAndFreeTheEscrow`, `test_exhaustedAttemptsAskForAnAbandonAndWaitForItsReceipt` **M11** |
| 10 | The owner withdraws WETH an active rule has claimed | `freeBalance` is escrow minus the armed amount; withdrawal above it reverts | `testFuzz_withdrawNeverReachesArmedEscrow` **M18** |
| 11 | A position too large for the venue's depth is armed and can never fill | Arming refuses a position above half the venue's WETH reserve, or one that quotes to zero | `test_constructorBindsThePoolToThisPair` and the `UnpriceablePosition` path **M19** |
| 12 | The owner changes their mind while a callback is in flight | `cancelRule()` is a Base-side transaction; the queued callback for that version is ignored | `test_cancelRule_freesThePosition`, `test_lateCallbackForACancelledVersionDoesNotEndTheNewRule` |
| 13 | The execution venue is repointed at another pool or token pair | The venue is bound at construction and pair-checked; no owner call can repoint it | `test_execVenueCannotBeRemovedOrRepointed` |
| 14 | The guard is paused and a callback lands anyway | `protect` and arming both refuse while paused; withdrawal still works | **M17** |
| 15 | A swap reverts inside the guard and leaves the rule half-spent | The state change is rolled back and the attempt counted; the rule re-arms until its budget | `test_failedProtectionIsTerminal`, failure-path tests **M11–M13** |
| 16 | A guard keeping a cut, or paying a third party | The guard never holds USDC after a sale and pays only the rule's owner | `invariant_payoutsOnlyToTheOwner` |
| 17 | Any sequence of the above performed in a random order | Five handler-based invariants over random funding, arming, market moves, callbacks, cancels and withdrawals | `test/GuardInvariant.t.sol` |

## 3. What the tests actually promise (and the mutation evidence)

- **167 tests**: 155 directed/unit/integration, 7 fuzzed properties (256 runs each in the default profile) and
  5 handler-based invariants (`GuardInvariant.t.sol`, fuzzer-chosen action order).
- **220 mutants, 220 killed, 0 survived** (`python3 script/mutants.py`, catalogue in `docs/MUTANTS.md`).
  Each mutant is a single-point change to one decision — the absolute floor, the quorum, the anomaly veto, the
  duplicate check, the TTL, the escrow debit, the pause, the pool arithmetic, the token's own allowance — in one
  of six operators (deleted check, inverted condition, changed constant, moved boundary, changed arithmetic,
  replaced return value), applied by hand so every entry names a rule a reader can point at in the source. The
  suite must notice every one. A mutant that survives is a hole, a mutant that does not compile is reported as
  invalid, and a mutant whose needle no longer matches is reported as skipped — none of the three is ever
  counted as killed, and any of them makes the script exit non-zero.
- The invariants are the part that is hard to fake: they assert properties over *every* action order, not the
  ones we thought of. `invariant_escrowEqualsRecordedBalance` (no WETH appears or leaves except through the
  user's own paths), `invariant_onePayoutPerVersion`, `invariant_neverPaysBelowUserFloor`,
  `invariant_attemptsAndCoverage`, `invariant_payoutsOnlyToTheOwner`.

## 4. Honest limits

1. **Testnet only.** Base Sepolia and Reactive Lasna. No mainnet deployment, no real money. The pools are
   mUSDC/mWETH test assets; the numbers in `runs.json` are test-asset numbers.
2. **Both price venues live on Base Sepolia.** The cross-chain hop is Base → Lasna → Base. That is enough for
   the decision to be made on a different chain from the money (and for the destination to verify it), but it
   is not two *origin* chains. A venue on Unichain Sepolia is the natural next step; it needs a deployment,
   not a redesign (`addVenue` already takes a chain id).
3. **The proxy is trusted.** See §1. A malicious proxy operator can withhold sales; it cannot misprice them.
4. **The 10% corroboration band is a policy, not a law.** A genuine market move larger than 10% between two
   venues within one block would be refused as an anomaly until the venues converge. That is the price of not
   acting on a single venue's print; it is a parameter (`MAX_VENUE_DEVIATION_BPS`), not an accident.
5. **A callback that never arrives costs attempts.** The bounded failure path ends the rule after five attempts
   so escrow is never stuck; a user who wants a longer horizon must re-arm.
6. **No third-party audit.** The verification on Sourcify proves which bytecode is deployed; the tests and the
   mutation sweep are our own. Treat the code as unaudited.
7. **The 114-second video and the dashboard are evidence, not proof** — and the video was recorded on the
   previous deployment, so its addresses are history, not this one's. Every number in them is generated from
   `runs.json`/`evidence.json`, and `ops/verify_chain.py` re-reads the pinned receipts — but the script checks
   the record it is given, not the deployment's whole history.

## A trust boundary a reviewer raised, written down here

`abandon()` is called by the callback proxy on the reactive contract's instruction, and it does not require the
rule to have spent any attempt: a compromised or misbehaving reactive half could end a healthy rule early and
hand the position back to its owner. That is the same boundary as every other callback in this design — the
proxy is trusted to say who called — and it is bounded: `abandon` ends *that user's* rule and returns the escrow
to the owner, it cannot move funds to anyone else, and it cannot touch another account's rule. If the boundary
were to be closed further, `abandon` would require `rule.attempts == MAX_ATTEMPTS`; it does not today, because a
rule whose venue has stopped publishing still needs a way out. Recorded here because a judge found it and a
reader should not have to.
