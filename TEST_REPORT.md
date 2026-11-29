# Test report — PulseGuard

Generated with `forge test` on 2026-11-29: **147 passed / 0 failed** (147 tests). Regenerate with `python3 ops/test_report.py`.

| Suite | Test | Result |
| --- | --- | --- |
| IntegrationTest | `test_cancelEventFromTheGuardClearsTheMirror()` | PASS |
| IntegrationTest | `test_lateCallbackForACancelledVersionDoesNotEndTheNewRule()` | PASS |
| IntegrationTest | `test_recoveredPriceDoesNotTakeTheProtectionAway()` | PASS |
| IntegrationTest | `test_secondVenueSignalDoesNotFireOrEndTheRule()` | PASS |
| IntegrationTest | `test_userReAnnouncesALostRule()` | PASS |
| IntegrationTest | `test_wholeLoop_usingOnlyTheEventsTheContractsEmit()` | PASS |
| PositionGuardTest | `test_abandonEndsTheRuleAndFreesTheEscrow()` | PASS |
| PositionGuardTest | `test_abandonForAnOlderVersionIsRefused()` | PASS |
| PositionGuardTest | `test_abandonIsAuthenticated()` | PASS |
| PositionGuardTest | `test_absoluteFloorRefusesASaleBelowIt()` | PASS |
| PositionGuardTest | `test_attemptIdOutOfRangeIsDiscarded()` | PASS |
| PositionGuardTest | `test_betterPriceThanTheCallbackAssumedStillExecutes()` | PASS |
| PositionGuardTest | `test_cancelRule_freesThePosition()` | PASS |
| PositionGuardTest | `test_cancelRule_namesTheVersionItCancels()` | PASS |
| PositionGuardTest | `test_constructorBindsThePoolToThisPair()` | PASS |
| PositionGuardTest | `test_duplicateDeliveryIsDiscardedAndCostsNoAttempt()` | PASS |
| PositionGuardTest | `test_expiredDecisionIsDiscardedAndCostsNoAttempt()` | PASS |
| PositionGuardTest | `test_fillNeverLandsBelowTheAbsoluteFloor()` | PASS |
| PositionGuardTest | `test_fiveRefusalsEndTheRuleAndFreeTheEscrow()` | PASS |
| PositionGuardTest | `test_fund_recordsBalance()` | PASS |
| PositionGuardTest | `test_fund_revertsOnZero()` | PASS |
| PositionGuardTest | `test_futureStampsAreDiscarded()` | PASS |
| PositionGuardTest | `test_minOutBelowTheUsersFloorIsRaisedNotRefused()` | PASS |
| PositionGuardTest | `test_newAttemptIdIsANewAttempt()` | PASS |
| PositionGuardTest | `test_newVersionRestartsTheAttemptBudget()` | PASS |
| PositionGuardTest | `test_olderAttemptIdCannotUndoANewerOne()` | PASS |
| PositionGuardTest | `test_pauseBlocksNewRules()` | PASS |
| PositionGuardTest | `test_previewFloor_matchesTheTolerance()` | PASS |
| PositionGuardTest | `test_protect_acceptsExactlyTheUsersFloor()` | PASS |
| PositionGuardTest | `test_protect_emitsRuleCallbackIgnoredWhenNoActiveRule()` | PASS |
| PositionGuardTest | `test_protect_refusesWhenTheVenueIsStillAboveTheStop()` | PASS |
| PositionGuardTest | `test_protect_rejectsCallbackForAnOlderRuleVersion()` | PASS |
| PositionGuardTest | `test_protect_revertsForNonProxyCaller()` | PASS |
| PositionGuardTest | `test_protect_revertsForUnexpectedReactiveContract()` | PASS |
| PositionGuardTest | `test_protect_revertsWhenPaused()` | PASS |
| PositionGuardTest | `test_protect_swapsAndPaysTheUser()` | PASS |
| PositionGuardTest | `test_registerRule_carriesTheAbsoluteFloor()` | PASS |
| PositionGuardTest | `test_registerRule_locksAmountAndEmits()` | PASS |
| PositionGuardTest | `test_registerRule_rejectsAPositionTheVenueCannotPrice()` | PASS |
| PositionGuardTest | `test_registerRule_rejectsAnAbsoluteFloorTheVenueCannotPay()` | PASS |
| PositionGuardTest | `test_registerRule_rejectsUnusableSlippage()` | PASS |
| PositionGuardTest | `test_registerRule_revertsAboveFreeBalance()` | PASS |
| PositionGuardTest | `test_registerRule_revertsOnZeroStop()` | PASS |
| PositionGuardTest | `test_registerRule_revertsWhenAlreadyActive()` | PASS |
| PositionGuardTest | `test_ruleCapIsEnforcedOnThisSide()` | PASS |
| PositionGuardTest | `test_stalePayloadDoesNotConsumeTheAttemptNumber()` | PASS |
| PositionGuardTest | `test_stalePriceObservationIsDiscarded()` | PASS |
| PositionGuardTest | `test_swapFailureKeepsTheRuleAndTheEscrow()` | PASS |
| PositionGuardTest | `test_syncRule_emitsNothingAfterThePositionIsWithdrawn()` | PASS |
| PositionGuardTest | `test_syncRule_emitsNothingForAnAddressWithNoRule()` | PASS |
| PositionGuardTest | `test_syncRule_isRateLimitedPerAddress()` | PASS |
| PositionGuardTest | `test_syncRule_stillReportsACancellationOnce()` | PASS |
| PositionGuardTest | `test_venueSpotPrice_matchesReserves()` | PASS |
| PositionGuardTest | `test_withdraw_returnsEscrow()` | PASS |
| PositionGuardTest | `test_withdraw_revertsAboveFreeBalance()` | PASS |
| PositionGuardTest | `test_withdraw_revertsWhileRuleHoldsFunds()` | PASS |
| PulseGuardReactiveTest | `testFuzz_priceCrossNeverReverts(uint96,uint96)` | PASS |
| PulseGuardReactiveTest | `test_abandonRetriesWithoutAPrice()` | PASS |
| PulseGuardReactiveTest | `test_addVenue_rejectsDuplicatesAndCap()` | PASS |
| PulseGuardReactiveTest | `test_anomalousVenueIsReportedNotUsed()` | PASS |
| PulseGuardReactiveTest | `test_answerForAnotherVersionIsIgnored()` | PASS |
| PulseGuardReactiveTest | `test_cancellationCannotOverwriteAPaidOutcome()` | PASS |
| PulseGuardReactiveTest | `test_capacityReclaimsDeadSlotsBeforeRejectingALiveRule()` | PASS |
| PulseGuardReactiveTest | `test_corroborationStatusReportsVotes()` | PASS |
| PulseGuardReactiveTest | `test_cursorAdvancesPastFailingRules()` | PASS |
| PulseGuardReactiveTest | `test_delayedAnswerCannotClearANewerAttempt()` | PASS |
| PulseGuardReactiveTest | `test_discardedAttemptIsAcknowledged()` | PASS |
| PulseGuardReactiveTest | `test_execPoolMustLiveOnTheDestinationChain()` | PASS |
| PulseGuardReactiveTest | `test_execVenueCannotBeRemovedOrRepointed()` | PASS |
| PulseGuardReactiveTest | `test_exhaustedAttemptsAskForAnAbandonAndWaitForItsReceipt()` | PASS |
| PulseGuardReactiveTest | `test_failedProtectionIsTerminal()` | PASS |
| PulseGuardReactiveTest | `test_ignoredCallbackSettlesAnAbandoningRule()` | PASS |
| PulseGuardReactiveTest | `test_malformedLogIsDroppedNotReverted()` | PASS |
| PulseGuardReactiveTest | `test_manipulatedExecutionVenueIsSuppressed()` | PASS |
| PulseGuardReactiveTest | `test_matchingFailureEndsTheRule()` | PASS |
| PulseGuardReactiveTest | `test_maxFiresPerReactAndCursorRotation()` | PASS |
| PulseGuardReactiveTest | `test_newVersionStartsWithAFreshBudget()` | PASS |
| PulseGuardReactiveTest | `test_newerTerminalEventIsAdoptedAndFreesTheSlot()` | PASS |
| PulseGuardReactiveTest | `test_noCallbackWhilePriceIsAboveStop()` | PASS |
| PulseGuardReactiveTest | `test_noCallbackWithoutExecPool()` | PASS |
| PulseGuardReactiveTest | `test_olderRegistrationCannotReplaceANewerRule()` | PASS |
| PulseGuardReactiveTest | `test_oneShotConfigRequiresTheDestinationFirst()` | PASS |
| PulseGuardReactiveTest | `test_onlyOwnerCanPoke()` | PASS |
| PulseGuardReactiveTest | `test_pause_unsubscribesEverything()` | PASS |
| PulseGuardReactiveTest | `test_pausedContractDoesNothing()` | PASS |
| PulseGuardReactiveTest | `test_pendingRuleIsNotFiredTwiceWithinCooldown()` | PASS |
| PulseGuardReactiveTest | `test_pendingRuleIsRetriedAfterCooldown()` | PASS |
| PulseGuardReactiveTest | `test_pendingRuleRearmsWhenPriceRecovers()` | PASS |
| PulseGuardReactiveTest | `test_pokeReevaluatesWithoutNewLog()` | PASS |
| PulseGuardReactiveTest | `test_priceCross_firesOneCallbackWithComputedMinOut()` | PASS |
| PulseGuardReactiveTest | `test_protectedEventSettlesTheRule()` | PASS |
| PulseGuardReactiveTest | `test_react_ignoresChainMismatch()` | PASS |
| PulseGuardReactiveTest | `test_react_ignoresUnknownVenue()` | PASS |
| PulseGuardReactiveTest | `test_react_rejectsNonSystemCaller()` | PASS |
| PulseGuardReactiveTest | `test_react_updatesMirrorFromSync()` | PASS |
| PulseGuardReactiveTest | `test_removeVenue_dropsSubscriptions()` | PASS |
| PulseGuardReactiveTest | `test_ruleArmedBelowPriceFiresImmediately()` | PASS |
| PulseGuardReactiveTest | `test_ruleCancellationRemovesRule()` | PASS |
| PulseGuardReactiveTest | `test_ruleCapIsEnforced()` | PASS |
| PulseGuardReactiveTest | `test_ruleFromOtherContractIsIgnored()` | PASS |
| PulseGuardReactiveTest | `test_ruleRegistrationIsMirrored()` | PASS |
| PulseGuardReactiveTest | `test_ruleRegistrationRejectsZeroStop()` | PASS |
| PulseGuardReactiveTest | `test_rulesFiredTogetherArePricedSequentially()` | PASS |
| PulseGuardReactiveTest | `test_sameReservesWithANewTimestampRefreshTheQuote()` | PASS |
| PulseGuardReactiveTest | `test_sameVersionReAnnouncementChangesNothing()` | PASS |
| PulseGuardReactiveTest | `test_schedulerFailureIsIsolatedToItsOwnRule()` | PASS |
| PulseGuardReactiveTest | `test_secondVenueAloneCannotFireTheRule()` | PASS |
| PulseGuardReactiveTest | `test_settledVersionCannotBeResurrected()` | PASS |
| PulseGuardReactiveTest | `test_singleVenueDeploymentCannotFire()` | PASS |
| PulseGuardReactiveTest | `test_staleFailureDoesNotEndTheRearmedRule()` | PASS |
| PulseGuardReactiveTest | `test_staleOriginLogCannotRollBackTheMirror()` | PASS |
| PulseGuardReactiveTest | `test_staleQuoteIsNotUsed()` | PASS |
| PulseGuardReactiveTest | `test_staleSecondVenueBlocksTheSingleVenueTrigger()` | PASS |
| PulseGuardReactiveTest | `test_subscriptions_coverVenuesAndGuard()` | PASS |
| PulseGuardReactiveTest | `test_truncatedFailurePayloadIsDroppedNotReverted()` | PASS |
| PulseGuardReactiveTest | `test_unacknowledgedAbandonKeepsTheRecordAndStopsRetrying()` | PASS |
| PulseGuardReactiveTest | `test_uniswapV2SyncShapeIsMirroredButNotPriced()` | PASS |
| PulseGuardReactiveTest | `test_unpriceableRuleRunsOutOfBudget()` | PASS |
| PulseGuardReactiveTest | `test_v2PayloadWithHighBitsIsDropped()` | PASS |
| PulseGuardReactiveTest | `test_wildOriginTimestampIsDroppedNotInvented()` | PASS |
| PulseGuardReactiveTest | `test_wildToleranceIsRejectedNotReverted()` | PASS |
| PulseGuardReactiveTest | `test_zeroReserveLogInvalidatesTheQuote()` | PASS |
| PulseMathTest | `testFuzz_amountOut_neverDrainsReserve(uint96,uint64,uint64)` | PASS |
| PulseMathTest | `testFuzz_sqrt_isFloor(uint96)` | PASS |
| PulseMathTest | `test_amountOut_matchesConstantProductFormula()` | PASS |
| PulseMathTest | `test_amountOut_monotonicInSize()` | PASS |
| PulseMathTest | `test_amountOut_revertsOnBadFee()` | PASS |
| PulseMathTest | `test_amountOut_revertsOnInputAboveTheReserveCeiling()` | PASS |
| PulseMathTest | `test_applySlippage()` | PASS |
| PulseMathTest | `test_priceWethInUsdc_matchesReserves()` | PASS |
| PulseMathTest | `test_priceWethInUsdc_revertsOnEmptyReserve()` | PASS |
| PulseMathTest | `test_priceWethInUsdc_revertsWhenReserveTooLarge()` | PASS |
| PulseMathTest | `test_sqrt()` | PASS |
| PulsePoolTest | `testFuzz_swap_neverDecreasesK(uint96)` | PASS |
| PulsePoolTest | `testFuzz_swap_neverRemovesMoreThanReserve(uint96)` | PASS |
| PulsePoolTest | `test_addLiquidity_proportionalShares()` | PASS |
| PulsePoolTest | `test_addLiquidity_revertsBelowMinShares()` | PASS |
| PulsePoolTest | `test_firstLiquidity_locksMinimum()` | PASS |
| PulsePoolTest | `test_removeLiquidity_returnsProportional()` | PASS |
| PulsePoolTest | `test_removeLiquidity_revertsAboveBalance()` | PASS |
| PulsePoolTest | `test_removeLiquidity_revertsOnSlippage()` | PASS |
| PulsePoolTest | `test_swap_emitsSyncAndSwapWithPostTradeReserves()` | PASS |
| PulsePoolTest | `test_swap_movesPrice()` | PASS |
| PulsePoolTest | `test_swap_revertsOnExpiredDeadline()` | PASS |
| PulsePoolTest | `test_swap_revertsOnSlippage()` | PASS |
| PulsePoolTest | `test_swap_revertsOnUnknownToken()` | PASS |
| PulsePoolTest | `test_swap_revertsOnZeroAmount()` | PASS |

## What the notable ones protect

* `test_protect_rejectsCallbackForAnOlderRuleVersion` — a callback queued for rule v1 cannot sell the
  position the user armed as rule v3; the guard answers `STALE_RULE` and the funds stay put.
* `test_uniswapV2SyncShapeIsMirrored` — the mirror accepts a real Uniswap-V2 `Sync(uint112,uint112)`,
  so a venue does not have to be our own pool to be watched.
* `test_maxFiresPerReactAndCursorRotation` — more armed rules than one reaction may serve rotate
  instead of starving the tail.
* `test_failedProtectionIsTerminal` / `test_protectedEventSettlesTheRule` — a settled rule frees its
  mirror slot, so history cannot fill the rule cap.
* `testFuzz_priceCrossNeverReverts` — random reserve pairs cannot make a price read revert.
