# Run 4 — 2026-11-29 21:16 HKT. Kept for the record.

This is the deployment the previous review round saw: a 1.00 s loop (five Base blocks, Base 65,181,563 →
65,181,568), 132 passing tests, an 87-second video, and the "will not act on a single venue's price" title on
the DoraHacks page. It is archived here rather than deleted, because the four contract blockers found in it
are the reason the current deployment exists.

What the review of this run found, and what the contracts in the repository root now do instead:

| Finding (review of run 4) | Where it was | What the current code does |
| --- | --- | --- |
| The trigger started with `corroborated = true` and skipped every venue it could not price, so with BETA expired the execution venue alone could fire the rule - the opposite of the title | `PulseGuardReactive._triggerPrice` | a sale needs at least one *other* venue's fresh quote inside 10%; an absent quote is an absent vote (`VenueUncorroborated`), a quote outside the band still blocks it (`test_staleSecondVenueBlocksTheSingleVenueTrigger`, `test_singleVenueDeploymentCannotFire`) |
| The mirror deleted its record of a rule as soon as it *asked* Base to abandon it, so a lost request left Base holding the escrow with no mirror slot, and the same version could not be re-announced | `_abandon` / `_onRuleRegistered` | an `Abandoning` state keeps the slot until the guard's own end-of-rule event (or its `RuleCallbackIgnored(NO_ACTIVE_RULE)`) confirms it; retries are bounded and independent of any price (`test_exhaustedAttemptsAskForAnAbandonAndWaitForItsReceipt`, `test_abandonRetriesWithoutAPrice`) |
| A same-version re-announcement reset the status and the cooldown and could issue a second numbered request; a newer version inherited the old attempt budget | `_onRuleRegistered` | same version = no-op; strictly newer version = attempts and attempt id reset (`test_sameVersionReAnnouncementChangesNothing`, `test_newVersionStartsWithAFreshBudget`) |
| `syncRule()` let any address with no position make the shared reactive chain pay for a subscribed event | `PositionGuard.syncRule` | nothing is emitted for an address that never registered or has withdrawn, and one re-announcement a minute per address (`test_syncRule_emitsNothingForAnAddressWithNoRule`, `test_syncRule_emitsNothingAfterThePositionIsWithdrawn`) |
| The dashboard read the absolute payout floor as the refusal count and showed `IDLE` for an executed rule | `dashboard/index.html` | the decoder follows `PositionGuard.Rule` field by field and the corroboration label comes from the contract's own `corroborationStatus()` |
| The committed dashboard JSONs were byte-identical to `docs/run3/`, so a judge serving the repository saw the *previous* deployment | `dashboard/*.json` | regenerated from the root manifest of the current run |

Two further holes were found by an adversarial review of the *fix itself* before this deployment, and are
fixed in the same code: an `Abandoning` rule whose retry depended on a price could not retry when the price was
exactly what was broken, and a rule whose scheduling kept failing at the head of the table could starve the
rules behind it (the cursor now advances for every attempt, not only for the ones that succeed).

The files in this folder are the untouched `deployments.json` and `evidence.json` from that deployment, so a
reader can check the claims above against the same records the review saw. The control run archived here pushed
ALPHA to 2,163.78: **13.44% measured against BETA, which is 15.54% of ALPHA's own price** - the contract
measures the band against ALPHA, so 15.54% is the figure to compare with its 10% limit. At that price the
guard's own absolute floor would *also* have refused the fill (the pool would have paid about 4,216 mUSDC
against a 4,280.12 floor), which is why the current run's control stops at 2,199.39 - out of the band, under
the stop, and still above the owner's floor.
