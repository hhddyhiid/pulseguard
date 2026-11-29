# Test report — PulseGuard

Generated with `forge test` on 2026-11-29: **79 passed / 0 failed** (79 tests). Regenerate with `python3 ops/test_report.py`.

| Suite | Test | Result |
| --- | --- | --- |
| PositionGuardTest | `test_cancelRule_freesThePosition()` | PASS |
| PositionGuardTest | `test_fund_recordsBalance()` | PASS |
| PositionGuardTest | `test_fund_revertsOnZero()` | PASS |
| PositionGuardTest | `test_pauseBlocksNewRules()` | PASS |
| PositionGuardTest | `test_protect_emitsRuleFailedOnSlippageAndKeepsFunds()` | PASS |
| PositionGuardTest | `test_protect_emitsRuleFailedWhenNoActiveRule()` | PASS |
| PositionGuardTest | `test_protect_rejectsCallbackForAnOlderRuleVersion()` | PASS |
| PositionGuardTest | `test_protect_revertsForNonProxyCaller()` | PASS |
| PositionGuardTest | `test_protect_revertsForUnexpectedReactiveContract()` | PASS |
| PositionGuardTest | `test_protect_revertsWhenPaused()` | PASS |
| PositionGuardTest | `test_protect_swapsAndPaysTheUser()` | PASS |
| PositionGuardTest | `test_registerRule_locksAmountAndEmits()` | PASS |
| PositionGuardTest | `test_registerRule_revertsAboveFreeBalance()` | PASS |
| PositionGuardTest | `test_registerRule_revertsOnZeroStop()` | PASS |
| PositionGuardTest | `test_registerRule_revertsWhenAlreadyActive()` | PASS |
| PositionGuardTest | `test_setPool_onlyOnce()` | PASS |
| PositionGuardTest | `test_withdraw_returnsEscrow()` | PASS |
| PositionGuardTest | `test_withdraw_revertsAboveFreeBalance()` | PASS |
| PositionGuardTest | `test_withdraw_revertsWhileRuleHoldsFunds()` | PASS |
| PulseGuardReactiveTest | `testFuzz_priceCrossNeverReverts(uint96,uint96)` | PASS |
| PulseGuardReactiveTest | `test_addVenue_rejectsDuplicatesAndCap()` | PASS |
| PulseGuardReactiveTest | `test_anomalousVenueIsIgnored()` | PASS |
| PulseGuardReactiveTest | `test_execPoolMustLiveOnTheDestinationChain()` | PASS |
| PulseGuardReactiveTest | `test_failedProtectionIsTerminal()` | PASS |
| PulseGuardReactiveTest | `test_healthySecondVenueCanTrigger()` | PASS |
| PulseGuardReactiveTest | `test_malformedLogIsDroppedNotReverted()` | PASS |
| PulseGuardReactiveTest | `test_matchingFailureEndsTheRule()` | PASS |
| PulseGuardReactiveTest | `test_maxFiresPerReactAndCursorRotation()` | PASS |
| PulseGuardReactiveTest | `test_noCallbackWhilePriceIsAboveStop()` | PASS |
| PulseGuardReactiveTest | `test_noCallbackWithoutExecPool()` | PASS |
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
| PulseGuardReactiveTest | `test_react_ignoresEmptyReserves()` | PASS |
| PulseGuardReactiveTest | `test_react_ignoresUnknownVenue()` | PASS |
| PulseGuardReactiveTest | `test_react_rejectsNonSystemCaller()` | PASS |
| PulseGuardReactiveTest | `test_react_updatesMirrorFromSync()` | PASS |
| PulseGuardReactiveTest | `test_removeVenue_dropsSubscriptionsAndExecPool()` | PASS |
| PulseGuardReactiveTest | `test_ruleArmedBelowPriceFiresImmediately()` | PASS |
| PulseGuardReactiveTest | `test_ruleCancellationRemovesRule()` | PASS |
| PulseGuardReactiveTest | `test_ruleCapIsEnforced()` | PASS |
| PulseGuardReactiveTest | `test_ruleFromOtherContractIsIgnored()` | PASS |
| PulseGuardReactiveTest | `test_ruleRegistrationIsMirrored()` | PASS |
| PulseGuardReactiveTest | `test_ruleRegistrationRejectsZeroStop()` | PASS |
| PulseGuardReactiveTest | `test_staleFailureDoesNotEndTheRearmedRule()` | PASS |
| PulseGuardReactiveTest | `test_staleOriginLogCannotRollBackTheMirror()` | PASS |
| PulseGuardReactiveTest | `test_subscriptions_coverVenuesAndGuard()` | PASS |
| PulseGuardReactiveTest | `test_uniswapV2SyncShapeIsMirrored()` | PASS |
| PulseMathTest | `testFuzz_amountOut_neverDrainsReserve(uint128,uint64,uint64)` | PASS |
| PulseMathTest | `testFuzz_sqrt_isFloor(uint96)` | PASS |
| PulseMathTest | `test_amountOut_matchesConstantProductFormula()` | PASS |
| PulseMathTest | `test_amountOut_monotonicInSize()` | PASS |
| PulseMathTest | `test_amountOut_revertsOnBadFee()` | PASS |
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
