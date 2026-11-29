# Test report — PulseGuard

Generated with `forge test` (Foundry 1.5.1, solc 0.8.30) on 2026-11-28.

| Suite | Test | Result | Gas |
| --- | --- | --- | --- |
| PositionGuardTest | `test_cancelRule_freesThePosition()` | PASS | 152273 |
| PositionGuardTest | `test_fund_recordsBalance()` | PASS | 81353 |
| PositionGuardTest | `test_fund_revertsOnZero()` | PASS | 16049 |
| PositionGuardTest | `test_pauseBlocksNewRules()` | PASS | 83232 |
| PositionGuardTest | `test_protect_emitsRuleFailedOnSlippageAndKeepsFunds()` | PASS | 178485 |
| PositionGuardTest | `test_protect_emitsRuleFailedWhenNoActiveRule()` | PASS | 90634 |
| PositionGuardTest | `test_protect_revertsForNonProxyCaller()` | PASS | 151212 |
| PositionGuardTest | `test_protect_revertsForUnexpectedReactiveContract()` | PASS | 153878 |
| PositionGuardTest | `test_protect_revertsWhenPaused()` | PASS | 161411 |
| PositionGuardTest | `test_protect_swapsAndPaysTheUser()` | PASS | 215451 |
| PositionGuardTest | `test_registerRule_locksAmountAndEmits()` | PASS | 153580 |
| PositionGuardTest | `test_registerRule_revertsAboveFreeBalance()` | PASS | 78840 |
| PositionGuardTest | `test_registerRule_revertsOnZeroStop()` | PASS | 76207 |
| PositionGuardTest | `test_registerRule_revertsWhenAlreadyActive()` | PASS | 146452 |
| PositionGuardTest | `test_setPool_onlyOnce()` | PASS | 12942 |
| PositionGuardTest | `test_withdraw_returnsEscrow()` | PASS | 87589 |
| PositionGuardTest | `test_withdraw_revertsAboveFreeBalance()` | PASS | 79588 |
| PositionGuardTest | `test_withdraw_revertsWhileRuleHoldsFunds()` | PASS | 130789 |
| PulseGuardReactiveTest | `testFuzz_priceCrossNeverReverts(uint96,uint96)` | PASS |  |
| PulseGuardReactiveTest | `test_addVenue_rejectsDuplicatesAndCap()` | PASS | 923647 |
| PulseGuardReactiveTest | `test_anomalousVenueIsIgnored()` | PASS | 221736 |
| PulseGuardReactiveTest | `test_failedProtectionIsTerminal()` | PASS | 640017 |
| PulseGuardReactiveTest | `test_healthySecondVenueCanTrigger()` | PASS | 631507 |
| PulseGuardReactiveTest | `test_maxFiresPerReactAndCursorRotation()` | PASS | 1938969 |
| PulseGuardReactiveTest | `test_noCallbackWhilePriceIsAboveStop()` | PASS | 214891 |
| PulseGuardReactiveTest | `test_noCallbackWithoutExecPool()` | PASS | 299761 |
| PulseGuardReactiveTest | `test_onlyOwnerCanPoke()` | PASS | 13082 |
| PulseGuardReactiveTest | `test_pause_unsubscribesEverything()` | PASS | 1482444 |
| PulseGuardReactiveTest | `test_pausedContractDoesNothing()` | PASS | 380889 |
| PulseGuardReactiveTest | `test_pendingRuleIsNotFiredTwiceWithinCooldown()` | PASS | 648080 |
| PulseGuardReactiveTest | `test_pendingRuleIsRetriedAfterCooldown()` | PASS | 872989 |
| PulseGuardReactiveTest | `test_pendingRuleRearmsWhenPriceRecovers()` | PASS | 654822 |
| PulseGuardReactiveTest | `test_pokeReevaluatesWithoutNewLog()` | PASS | 867778 |
| PulseGuardReactiveTest | `test_priceCross_firesOneCallbackWithComputedMinOut()` | PASS | 682877 |
| PulseGuardReactiveTest | `test_protectedEventSettlesTheRule()` | PASS | 661147 |
| PulseGuardReactiveTest | `test_react_ignoresChainMismatch()` | PASS | 42801 |
| PulseGuardReactiveTest | `test_react_ignoresEmptyReserves()` | PASS | 43370 |
| PulseGuardReactiveTest | `test_react_ignoresUnknownVenue()` | PASS | 25447 |
| PulseGuardReactiveTest | `test_react_rejectsNonSystemCaller()` | PASS | 15417 |
| PulseGuardReactiveTest | `test_react_updatesMirrorFromSync()` | PASS | 62341 |
| PulseGuardReactiveTest | `test_removeVenue_dropsSubscriptionsAndExecPool()` | PASS | 135171 |
| PulseGuardReactiveTest | `test_ruleArmedBelowPriceFiresImmediately()` | PASS | 609188 |
| PulseGuardReactiveTest | `test_ruleCancellationRemovesRule()` | PASS | 148986 |
| PulseGuardReactiveTest | `test_ruleCapIsEnforced()` | PASS | 4532388 |
| PulseGuardReactiveTest | `test_ruleFromOtherContractIsIgnored()` | PASS | 24012 |
| PulseGuardReactiveTest | `test_ruleRegistrationIsMirrored()` | PASS | 188394 |
| PulseGuardReactiveTest | `test_ruleRegistrationRejectsZeroStop()` | PASS | 27147 |
| PulseGuardReactiveTest | `test_subscriptions_coverVenuesAndGuard()` | PASS | 10580 |
| PulseMathTest | `testFuzz_amountOut_neverDrainsReserve(uint128,uint64,uint64)` | PASS |  |
| PulseMathTest | `testFuzz_sqrt_isFloor(uint96)` | PASS |  |
| PulseMathTest | `test_amountOut_matchesConstantProductFormula()` | PASS | 4825 |
| PulseMathTest | `test_amountOut_monotonicInSize()` | PASS | 4973 |
| PulseMathTest | `test_amountOut_revertsOnBadFee()` | PASS | 3900 |
| PulseMathTest | `test_applySlippage()` | PASS | 4120 |
| PulseMathTest | `test_priceWethInUsdc_matchesReserves()` | PASS | 3552 |
| PulseMathTest | `test_priceWethInUsdc_revertsOnEmptyReserve()` | PASS | 3874 |
| PulseMathTest | `test_priceWethInUsdc_revertsWhenReserveTooLarge()` | PASS | 3971 |
| PulseMathTest | `test_sqrt()` | PASS | 13721 |
| PulsePoolTest | `testFuzz_swap_neverDecreasesK(uint96)` | PASS |  |
| PulsePoolTest | `testFuzz_swap_neverRemovesMoreThanReserve(uint96)` | PASS |  |
| PulsePoolTest | `test_addLiquidity_proportionalShares()` | PASS | 82564 |
| PulsePoolTest | `test_addLiquidity_revertsBelowMinShares()` | PASS | 25360 |
| PulsePoolTest | `test_firstLiquidity_locksMinimum()` | PASS | 21244 |
| PulsePoolTest | `test_removeLiquidity_returnsProportional()` | PASS | 84437 |
| PulsePoolTest | `test_removeLiquidity_revertsAboveBalance()` | PASS | 22755 |
| PulsePoolTest | `test_removeLiquidity_revertsOnSlippage()` | PASS | 26495 |
| PulsePoolTest | `test_swap_emitsSyncAndSwapWithPostTradeReserves()` | PASS | 82845 |
| PulsePoolTest | `test_swap_movesPrice()` | PASS | 71444 |
| PulsePoolTest | `test_swap_revertsOnExpiredDeadline()` | PASS | 19027 |
| PulsePoolTest | `test_swap_revertsOnSlippage()` | PASS | 23929 |
| PulsePoolTest | `test_swap_revertsOnUnknownToken()` | PASS | 16896 |
| PulsePoolTest | `test_swap_revertsOnZeroAmount()` | PASS | 18781 |

**72 tests, 72 passed, 0 failed.** Fuzz suites run 256 cases each.
