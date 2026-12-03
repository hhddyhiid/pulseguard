// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {IReactive} from "../src/reactive-lib/interfaces/IReactive.sol";
import {PulseGuardReactive} from "../src/reactive/PulseGuardReactive.sol";
import {PositionGuard} from "../src/guard/PositionGuard.sol";
import {PulseMath} from "../src/library/PulseMath.sol";
import {MockSystem} from "./mocks/MockSystem.sol";

contract PulseGuardReactiveTest is Test {
    uint64 internal seq;
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant ETH_SEPOLIA = 11_155_111;
    address payable internal constant SYSTEM = payable(0x8888888888888888888888888888888888888888);

    uint256 internal constant SYNC_TOPIC_0 = uint256(keccak256("Sync(uint256,uint256,uint256)"));
    uint256 internal constant SWAP_TOPIC_0 =
        uint256(keccak256("Swap(address,address,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_REGISTERED_TOPIC_0 =
        uint256(keccak256("RuleRegistered(address,uint256,uint256,uint256,uint16,uint256,uint256)"));
    uint256 internal constant RULE_CANCELLED_TOPIC_0 =
        uint256(keccak256("RuleCancelled(address,uint256,uint256,uint256)"));
    uint256 internal constant RULE_PROTECTED_TOPIC_0 =
        uint256(keccak256("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_FAILED_TOPIC_0 =
        uint256(keccak256("RuleFailed(address,uint256,string,uint256,uint256)"));
    uint256 internal constant RULE_ATTEMPT_TOPIC_0 =
        uint256(keccak256("RuleAttemptRefused(address,string,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_DISCARDED_TOPIC_0 =
        uint256(keccak256("RuleAttemptDiscarded(address,string,uint256,uint256,uint256)"));
    uint256 internal constant V2_SYNC_TOPIC_0 = uint256(keccak256("Sync(uint112,uint112)"));

    MockSystem internal sys;
    PulseGuardReactive internal reactive;

    address internal owner = makeAddr("owner");
    address internal poolA = makeAddr("poolA"); // execution venue on Base Sepolia
    address internal poolB = makeAddr("poolB"); // second venue on Base Sepolia
    address internal guardAddr = makeAddr("guard");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        MockSystem implementation = new MockSystem();
        vm.etch(SYSTEM, address(implementation).code);
        sys = MockSystem(SYSTEM);

        reactive = new PulseGuardReactive(owner);

        vm.startPrank(owner);
        reactive.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);
        reactive.addVenue(BASE_SEPOLIA, poolB, 30, true, 1e12);
        reactive.setDestination(BASE_SEPOLIA, guardAddr, 100);
        reactive.setExecPool(poolA);
        vm.stopPrank();

        // Seed both mirrors: 2,500 USDC per WETH on each venue.
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        _sync(poolB, BASE_SEPOLIA, 200_000e6, 80e18);
    }

    // -------------------------------------------------------------------------------------------
    // Subscriptions
    // -------------------------------------------------------------------------------------------

    function test_subscriptions_coverVenuesAndGuard() public view {
        // 2 venues x (Sync + V2 Sync + Swap) + 7 guard events
        assertEq(sys.activeSubscriptions(), 13);
    }

    function test_pause_unsubscribesEverything() public {
        vm.prank(owner);
        reactive.pause();
        assertEq(sys.activeSubscriptions(), 0);

        vm.prank(owner);
        reactive.unpause();
        assertEq(sys.activeSubscriptions(), 13);
    }

    function test_removeVenue_dropsSubscriptions() public {
        vm.prank(owner);
        reactive.removeVenue(poolB);

        // one venue left: Sync + V2 Sync + Swap, plus the seven guard events
        assertEq(sys.activeSubscriptions(), 10);
        assertEq(reactive.venuesLength(), 1);
        assertEq(reactive.execPool(), poolA);
    }

    /// @dev The execution venue is immutable with the guard; there is no call that can unbind it.
    function test_execVenueCannotBeRemovedOrRepointed() public {
        vm.startPrank(owner);
        vm.expectRevert(bytes("exec venue"));
        reactive.removeVenue(poolA);

        vm.expectRevert(bytes("exec venue fixed")); // one shot: already bound to ALPHA
        reactive.setExecPool(poolB);

        vm.expectRevert(bytes("destination fixed"));
        reactive.setDestination(BASE_SEPOLIA, makeAddr("otherGuard"), 100);
        vm.stopPrank();
    }

    /// @dev The one-shot configuration cannot be committed in an order that permanently preserves a mismatch:
    /// the destination chain must be fixed before an execution venue can be chosen, and neither can be zero.
    function test_oneShotConfigRequiresTheDestinationFirst() public {
        PulseGuardReactive fresh = new PulseGuardReactive(owner);
        vm.startPrank(owner);
        fresh.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);
        vm.expectRevert(bytes("destination first"));
        fresh.setExecPool(poolA);

        vm.expectRevert(bytes("chain"));
        fresh.setDestination(0, guardAddr, 100);
        vm.stopPrank();
    }

    function test_addVenue_rejectsDuplicatesAndCap() public {
        vm.startPrank(owner);
        vm.expectRevert();
        reactive.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);

        reactive.addVenue(BASE_SEPOLIA, makeAddr("poolC"), 30, true, 1e12);
        reactive.addVenue(BASE_SEPOLIA, makeAddr("poolD"), 30, true, 1e12);
        vm.expectRevert();
        reactive.addVenue(BASE_SEPOLIA, makeAddr("poolE"), 30, true, 1e12);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------------------------
    // Mirror
    // -------------------------------------------------------------------------------------------

    function test_react_updatesMirrorFromSync() public {
        _sync(poolA, BASE_SEPOLIA, 250_000e6, 100e18);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    function test_react_ignoresUnknownVenue() public {
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                makeAddr("rogue"),
                SYNC_TOPIC_0,
                address(0),
                abi.encode(1e6, 1e18, block.timestamp)
            )
        );
        assertEq(reactive.venuesLength(), 2);
        assertEq(sys.requestsLength(), 0);
    }

    function test_react_ignoresChainMismatch() public {
        vm.prank(SYSTEM);
        reactive.react(_record(1, poolA, SYNC_TOPIC_0, address(0), abi.encode(1e6, 1e18, block.timestamp)));
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    /// @dev A venue that publishes an unusable state loses its quote: the last good price is not carried
    ///      forward as if the venue still stood behind it.
    function test_zeroReserveLogInvalidatesTheQuote() public {
        IReactive.LogRecord memory good = _record(
            BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(200_000e6, 80e18, block.timestamp)
        );

        _sync(poolA, BASE_SEPOLIA, 0, 0);
        assertEq(reactive.currentTriggerPrice(), 0);

        // the watermark moved, so the old good log can no longer bring the price back
        vm.prank(SYSTEM);
        reactive.react(good);
        assertEq(reactive.currentTriggerPrice(), 0);
    }

    function test_react_rejectsNonSystemCaller() public {
        vm.expectRevert();
        vm.prank(bob);
        reactive.react(
            _record(BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(1e6, 1e18, block.timestamp))
        );
    }

    /// @dev A venue's own timestamp is bounded before it is narrowed: a wild value is dropped (and recorded)
    ///      and the venue loses its price, instead of the mirror inventing a fresh observation time for it.
    function test_wildOriginTimestampIsDroppedNotInvented() public {
        _registerRule(bob, 2e18, 2_400e18);

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                poolA,
                SYNC_TOPIC_0,
                address(0),
                abi.encode(194_000e6, 81e18, type(uint256).max - 1)
            )
        );

        // the venue published a time that cannot be one, so it has no price: nothing is judged on it
        assertEq(reactive.currentTriggerPrice(), 0);
        assertEq(sys.requestsLength(), 0);
    }

    // -------------------------------------------------------------------------------------------
    // Rule mirroring
    // -------------------------------------------------------------------------------------------

    function test_ruleRegistrationIsMirrored() public {
        _registerRule(bob, 2e18, 2_400e18);

        assertEq(reactive.rulesLength(), 1);
        PulseGuardReactive.Rule memory rule = reactive.ruleAt(0);
        assertEq(rule.user, bob);
        assertEq(rule.amountWeth, 2e18);
        assertEq(rule.stopPrice, 2_400e18);
        assertEq(uint256(rule.status), uint256(PulseGuardReactive.RuleStatus.Armed));
    }

    function test_ruleArmedBelowPriceFiresImmediately() public {
        // 2,600 stop while every venue quotes 2,500: the position is already past its stop.
        _registerRule(bob, 2e18, 2_600e18);
        assertEq(sys.requestsLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));
        assertEq(reactive.ruleAt(0).attemptId, 1);
    }

    function test_ruleRegistrationRejectsZeroStop() public {
        _registerRule(bob, 2e18, 0);
        assertEq(reactive.rulesLength(), 0);
    }

    function test_ruleFromOtherContractIsIgnored() public {
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                makeAddr("fakeGuard"),
                RULE_REGISTERED_TOPIC_0,
                bob,
                abi.encode(2e18, 2_400e18, 1, uint16(150), 0, block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), 0);
    }

    function test_ruleCancellationRemovesRule() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA, guardAddr, RULE_CANCELLED_TOPIC_0, bob, abi.encode(2e18, 1, block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), 0);
    }

    /// @dev A redelivered registration for an older version must not resurrect a replaced rule.
    function test_olderRegistrationCannotReplaceANewerRule() public {
        _registerRule(bob, 2e18, 2_400e18); // nonce 1
        _registerRuleWithNonce(bob, 1e18, 2_000e18, 3);
        assertEq(reactive.ruleAt(0).nonce, 3);
        assertEq(reactive.ruleAt(0).stopPrice, 2_000e18);

        _registerRuleWithNonce(bob, 2e18, 2_400e18, 2); // older version arrives late
        assertEq(reactive.ruleAt(0).nonce, 3);
        assertEq(reactive.ruleAt(0).stopPrice, 2_000e18);
    }

    /// @dev A truncated RuleFailed payload is dropped instead of decoded (a revert here is billed).
    function test_truncatedFailurePayloadIsDroppedNotReverted() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, guardAddr, RULE_FAILED_TOPIC_0, bob, abi.encode(2e18, "SWAP_REVERTED"))
        );
        assertEq(reactive.rulesLength(), 1);
    }

    /// @dev The version a user reached survives the rule slot: a redelivery of an older registration cannot
    /// re-arm a rule this mirror has already settled.
    function test_settledVersionCannotBeResurrected() public {
        _registerRule(bob, 2e18, 2_400e18); // v1
        _registerRuleWithNonce(bob, 2e18, 2_400e18, 2); // v2
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA, guardAddr, RULE_CANCELLED_TOPIC_0, bob, abi.encode(2e18, 2, block.timestamp)
            )
        ); // v2 cancelled: the slot is freed
        assertEq(reactive.rulesLength(), 0);

        // a redelivery of v1 (or v2) must be refused; only a genuinely new version may arm
        _registerRuleWithNonce(bob, 2e18, 2_400e18, 1);
        assertEq(reactive.rulesLength(), 0); // and the table stays empty

        _registerRuleWithNonce(bob, 2e18, 2_400e18, 3);
        assertEq(reactive.rulesLength(), 1);
        assertEq(reactive.ruleAt(0).nonce, 3);
    }

    /// @dev The same version re-announced while the rule is tracked is a no-op: a redelivery (or a
    /// `syncRule()` refresh) must not reset the status, the cooldown or the attempt budget, and must not
    /// give an in-flight request a second chance to be issued.
    function test_sameVersionReAnnouncementChangesNothing() public {
        _registerRuleWithNonce(bob, 2e18, 2_400e18, 1);
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18); // fires attempt 1, pending
        assertEq(sys.requestsLength(), 1);
        assertEq(reactive.ruleAt(0).attemptId, 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));

        // a redelivery of the same version, carrying different numbers for good measure
        _registerRuleWithNonce(bob, 1e18, 2_300e18, 1);

        assertEq(reactive.rulesLength(), 1);
        assertEq(reactive.ruleAt(0).amountWeth, 2e18); // untouched
        assertEq(reactive.ruleAt(0).stopPrice, 2_400e18);
        assertEq(reactive.ruleAt(0).attemptId, 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));
        assertEq(sys.requestsLength(), 1); // and no second request was issued
    }

    /// @dev A strictly newer version starts with a clean budget: the attempts an old version spent cannot
    /// follow the user into the rule they armed afterwards.
    function test_newVersionStartsWithAFreshBudget() public {
        _registerRuleWithNonce(bob, 2e18, 2_400e18, 1);
        for (uint256 i = 0; i < 2; i++) {
            vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
            _swap(poolA, BASE_SEPOLIA, 1e18, uint256(194_000 - i) * 1e6, 81e18);
        }
        assertEq(reactive.ruleAt(0).attempts, 2);

        // the user replaces the rule (a new version) while the old slot is still here; the stop is below the
        // current price so the re-registration itself does not fire
        _registerRuleWithNonce(bob, 2e18, 2_000e18, 2);
        assertEq(reactive.ruleAt(0).attempts, 0);
        assertEq(reactive.ruleAt(0).attemptId, 0);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
    }

    /// @dev A tolerance that cannot be decoded as a narrow type is rejected, not allowed to revert react().
    function test_wildToleranceIsRejectedNotReverted() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_REGISTERED_TOPIC_0,
                bob,
                abi.encode(1e18, 2_000e18, 2, uint256(1) << 200, 0, block.timestamp)
            )
        );
        assertEq(reactive.ruleAt(0).nonce, 1); // no change, no revert
    }

    function test_ruleCapIsEnforced() public {
        for (uint256 i = 0; i < reactive.MAX_RULES(); i++) {
            _registerRule(address(uint160(1000 + i)), 1e18, 2_400e18);
        }
        assertEq(reactive.rulesLength(), reactive.MAX_RULES());

        _registerRule(makeAddr("overflow"), 1e18, 2_400e18);
        assertEq(reactive.rulesLength(), reactive.MAX_RULES());
    }

    // -------------------------------------------------------------------------------------------
    // Blocker: a newer terminal event must free the older slot, and capacity must be reclaimed
    // -------------------------------------------------------------------------------------------

    /// @dev A terminal event for a newer version than the mirror is tracking is the guard's word about the
    /// rule the user actually has. The mirror adopts it, frees the slot, and the finished version can no
    /// longer be revived by a late registration - and no longer occupies a slot a live rule needs.
    function test_newerTerminalEventIsAdoptedAndFreesTheSlot() public {
        _registerRule(bob, 2e18, 2_600e18); // v1, armed below the price, so it is pending
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));

        // the mirror never saw v2 arm, but the guard protected it: that is the end of the user's rule
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_PROTECTED_TOPIC_0,
                bob,
                abi.encode(2e18, 4_800e6, 2_495e18, 4_750e6, 2, 1, block.timestamp)
            )
        );

        assertEq(reactive.rulesLength(), 0);
        (,,, uint256 seenNonce,,,,,,,) = reactive.rules(bob);
        assertEq(seenNonce, 2); // the version is remembered after the slot is freed

        // a late registration of the finished version must not revive it
        _registerRuleWithNonce(bob, 2e18, 2_400e18, 2);
        assertEq(reactive.rulesLength(), 0);

        // a genuinely new version is accepted
        _registerRuleWithNonce(bob, 2e18, 2_400e18, 3);
        assertEq(reactive.rulesLength(), 1);
    }

    /// @dev When the table is full, a slot whose rule has ended is reclaimed before a live user is refused.
    function test_capacityReclaimsDeadSlotsBeforeRejectingALiveRule() public {
        for (uint256 i = 0; i < reactive.MAX_RULES(); i++) {
            _registerRule(address(uint160(1000 + i)), 1e18, 2_400e18);
        }
        _registerRule(makeAddr("overflow"), 1e18, 2_400e18);
        assertEq(reactive.rulesLength(), reactive.MAX_RULES());

        // user 1000's rule ends on the guard as version 2, an event the mirror never applied
        address first = address(uint160(1000));
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA, guardAddr, RULE_CANCELLED_TOPIC_0, first, abi.encode(1e18, 2, block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), reactive.MAX_RULES() - 1);

        _registerRule(makeAddr("late"), 1e18, 2_400e18);
        assertEq(reactive.rulesLength(), reactive.MAX_RULES());
    }

    // -------------------------------------------------------------------------------------------
    // Trigger logic
    // -------------------------------------------------------------------------------------------

    function test_noCallbackWhilePriceIsAboveStop() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e17, 199_800e6, 80.1e18); // price ~2,494
        assertEq(sys.requestsLength(), 0);
    }

    function test_priceCross_firesOneCallbackWithComputedMinOut() public {
        _registerRule(bob, 2e18, 2_400e18);

        uint256 usdcReserve = 194_000e6;
        uint256 wethReserve = 81e18; // 2,395 USDC per WETH
        _swap(poolA, BASE_SEPOLIA, 1e18, usdcReserve, wethReserve);

        assertEq(sys.requestsLength(), 1);
        MockSystem.Request memory request = sys.lastRequest();
        assertEq(request.chainId, BASE_SEPOLIA);
        assertEq(request.recipient, guardAddr);
        assertEq(request.gasLimit, reactive.callbackGasLimit());

        uint256 expectedOut = PulseMath.amountOut(2e18, wethReserve, usdcReserve, 30);
        // 150 bps registered, 100 bps configured on the keeper: the tighter of the two is used.
        uint256 expectedMinOut = PulseMath.applySlippage(expectedOut, 100);

        (address sender_, address user_, uint256 minOut_, uint256 price_) = _decodeProtect(request.payload);
        assertEq(sender_, address(0));
        assertEq(user_, bob);
        assertEq(minOut_, expectedMinOut);
        assertEq(price_, (usdcReserve * 1e12 * 1e18) / wethReserve);

        // the decision carries its own number and the observation time it is built on
        assertEq(sys.lastCallbackAttemptId(), 1);
        assertEq(sys.lastCallbackObservedAt(), block.timestamp);
        assertEq(sys.lastCallbackDecidedAt(), block.timestamp);

        assertEq(reactive.fires(), 1);
        assertEq(reactive.lastTriggerUser(), bob);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));
    }

    function test_pendingRuleIsNotFiredTwiceWithinCooldown() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        _swap(poolA, BASE_SEPOLIA, 1e18, 193_000e6, 82e18);
        assertEq(sys.requestsLength(), 1);
    }

    function test_pendingRuleIsRetriedAfterCooldown() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 193_000e6, 82e18);
        assertEq(sys.requestsLength(), 2);
        assertEq(sys.lastCallbackAttemptId(), 2); // a new attempt, numbered
    }

    function test_pendingRuleRearmsWhenPriceRecovers() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _sync(poolA, BASE_SEPOLIA, 205_000e6, 80e18); // 2,562
        assertEq(sys.requestsLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
    }

    function test_protectedEventSettlesTheRule() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_PROTECTED_TOPIC_0,
                bob,
                abi.encode(2e18, 4_800e6, 2_395e18, 4_750e6, 1, 1, block.timestamp)
            )
        );

        // A settled rule frees its mirror slot, so the table is empty and cannot starve later rules.
        assertEq(reactive.rulesLength(), 0);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 190_000e6, 83e18);
        assertEq(sys.requestsLength(), 1);
    }

    function test_failedProtectionIsTerminal() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_FAILED_TOPIC_0,
                bob,
                abi.encode(2e18, "SWAP_REVERTED", 1, block.timestamp)
            )
        );

        // Failed is terminal too: the mirror drops the rule and the user re-arms explicitly.
        assertEq(reactive.rulesLength(), 0);
    }

    /// @dev A callback queued for rule v1 that fails must not unhook the rule the user re-armed as v2.
    function test_staleFailureDoesNotEndTheRearmedRule() public {
        _registerRule(bob, 2e18, 2_400e18); // v1
        _registerRuleWithNonce(bob, 1e18, 2_420e18, 2); // v2 replaces it

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_FAILED_TOPIC_0,
                bob,
                abi.encode(0, "STALE_RULE", 1, block.timestamp)
            )
        );

        // The re-armed rule is still there, still armed, and still able to fire.
        assertEq(reactive.rulesLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
        assertEq(reactive.ruleAt(0).nonce, 2);

        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18); // 2,395 is under the re-armed 2,420 stop
        assertEq(sys.requestsLength(), 1);
    }

    /// @dev The same failure, but naming the version the mirror tracks, does end it.
    function test_matchingFailureEndsTheRule() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_FAILED_TOPIC_0,
                bob,
                abi.encode(2e18, "SWAP_REVERTED", 1, block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), 0);
    }

    function test_anomalousVenueIsReportedNotUsed() public {
        _registerRule(bob, 2e18, 2_400e18);

        // Venue B quotes 1,200 USDC per WETH: >10% away from the execution venue, so it is reported as an
        // anomaly and the execution venue's own quote is not corroborated by it.
        _sync(poolB, BASE_SEPOLIA, 120_000e6, 100e18);
        assertEq(sys.requestsLength(), 0);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    /// @dev A stop is judged at the venue the position will be sold into: a cheaper quote elsewhere may not
    /// decide the sale, or Lasna would fire where the guard (which sells into ALPHA) cannot execute.
    function test_secondVenueAloneCannotFireTheRule() public {
        _registerRule(bob, 2e18, 2_400e18);

        // Venue B drops 4% to 2,400 while the execution venue stays at 2,500.
        _sync(poolB, BASE_SEPOLIA, 192_000e6, 80e18);
        assertEq(sys.requestsLength(), 0);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);

        // The execution venue itself crosses: that is the trigger, and the quote is its own.
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);
        assertEq(reactive.lastTriggerPrice(), (uint256(194_000e6) * 1e12 * 1e18) / 81e18);
    }

    /// @dev The answer to a manipulated execution venue: a dislocation on one pool is not a market crash, so
    /// the rule is not fired into it. The anomaly is public, the rule stays armed, and nothing is sold.
    function test_manipulatedExecutionVenueIsSuppressed() public {
        _registerRule(bob, 2e18, 2_400e18);

        // ALPHA is pushed 12% down while BETA still quotes 2,500: the crash is not corroborated.
        _swap(poolA, BASE_SEPOLIA, 1e18, 188_000e6, 84e18); // ~2,238
        assertEq(sys.requestsLength(), 0);
        assertEq(reactive.fires(), 0);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));

        // the second venue agrees and the same prices now corroborate: the protection acts
        _swap(poolB, BASE_SEPOLIA, 1e18, 187_000e6, 84e18); // ~2,226
        assertEq(sys.requestsLength(), 1);
        assertEq(reactive.fires(), 1);
    }

    /// @dev A stale second venue is an absent vote, not consent: the execution venue's price alone cannot
    /// carry a sale, so the trigger is withheld until something independent corroborates it again.
    function test_staleSecondVenueBlocksTheSingleVenueTrigger() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.warp(block.timestamp + reactive.MAX_QUOTE_AGE() + 1);

        // BETA's quote has expired; a fresh ALPHA log through the stop is not enough on its own
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 0);
        assertEq(reactive.fires(), 0);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));

        // once BETA publishes a fresh quote inside the band, the same kind of log does fire
        _sync(poolB, BASE_SEPOLIA, 194_500e6, 81e18);
        assertEq(sys.requestsLength(), 1);
        assertEq(reactive.fires(), 1);
    }

    /// @dev A deployment with one venue has no corroboration at all: it does not fire, and it says so.
    function test_singleVenueDeploymentCannotFire() public {
        PulseGuardReactive fresh = new PulseGuardReactive(owner);
        vm.startPrank(owner);
        fresh.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);
        fresh.setDestination(BASE_SEPOLIA, guardAddr, 100);
        fresh.setExecPool(poolA);
        vm.stopPrank();

        vm.prank(SYSTEM);
        fresh.react(
            _record(
                BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(190_000e6, 81e18, block.timestamp)
            )
        );
        vm.prank(SYSTEM);
        fresh.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_REGISTERED_TOPIC_0,
                bob,
                abi.encode(2e18, 2_600e18, 1, uint16(150), 0, block.timestamp)
            )
        );
        assertEq(fresh.fires(), 0);
        assertEq(sys.requestsLength(), 0);
    }

    /// @dev The view the dashboard reads separates the raw quote from the corroboration verdict.
    function test_corroborationStatusReportsVotes() public {
        (uint256 price, uint256 fresh, uint256 agreeing, uint256 disagreeing, bool ok) =
            reactive.corroborationStatus();
        assertEq(price, 2_500e18);
        assertEq(fresh, 1);
        assertEq(agreeing, 1);
        assertEq(disagreeing, 0);
        assertTrue(ok);

        _sync(poolB, BASE_SEPOLIA, 120_000e6, 100e18); // 1,200: far outside the band
        (price, fresh, agreeing, disagreeing, ok) = reactive.corroborationStatus();
        assertEq(fresh, 1);
        assertEq(agreeing, 0);
        assertEq(disagreeing, 1);
        assertFalse(ok);

        vm.warp(block.timestamp + reactive.MAX_QUOTE_AGE() + 1);
        (price,,,, ok) = reactive.corroborationStatus();
        assertEq(price, 0); // the execution venue's own quote is stale too
        assertFalse(ok);
    }

    function test_maxFiresPerReactAndCursorRotation() public {
        for (uint256 i = 0; i < 5; i++) {
            _registerRule(address(uint160(2000 + i)), 1e18, 2_400e18);
        }

        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), reactive.MAX_FIRES_PER_REACT());

        _swap(poolA, BASE_SEPOLIA, 1e18, 193_500e6, 81.2e18);
        assertEq(sys.requestsLength(), 5);
    }

    /// @dev A mirror nobody refreshed is not a quote: after the age limit the venue is simply unpriced.
    function test_staleQuoteIsNotUsed() public {
        _registerRule(bob, 2e18, 2_400e18);

        vm.warp(block.timestamp + reactive.MAX_QUOTE_AGE() + 1);
        assertEq(reactive.currentTriggerPrice(), 0);

        vm.prank(owner);
        reactive.poke();
        assertEq(sys.requestsLength(), 0);
    }

    /// @dev V2-shaped logs whose words overflow uint112 are dropped, not decoded into a revert: a revert in
    ///      react() is billed and pushes the contract towards debt.
    function test_v2PayloadWithHighBitsIsDropped() public {
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        uint256 before = reactive.currentTriggerPrice();

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA, poolA, V2_SYNC_TOPIC_0, address(0), abi.encode(uint256(1 << 200), uint256(1))
            )
        );

        assertEq(reactive.currentTriggerPrice(), before);
    }

    /// @dev Several rules firing on one log sell into the same curve, so each floor is priced on the depth
    ///      the previous sale left behind instead of on a price that no longer exists.
    function test_rulesFiredTogetherArePricedSequentially() public {
        for (uint256 i = 0; i < 3; i++) {
            _registerRule(address(uint160(3000 + i)), 2e18, 2_400e18);
        }

        uint256 usdcReserve = 194_000e6;
        uint256 wethReserve = 81e18;
        _swap(poolA, BASE_SEPOLIA, 1e18, usdcReserve, wethReserve);
        assertEq(sys.requestsLength(), 3);

        uint256 firstOut = PulseMath.amountOut(2e18, wethReserve, usdcReserve, 30);
        uint256 firstMin = PulseMath.applySlippage(firstOut, 100);
        uint256 usdcAfter = usdcReserve - firstOut;
        uint256 wethAfter = wethReserve + 2e18;
        uint256 secondOut = PulseMath.amountOut(2e18, wethAfter, usdcAfter, 30);
        uint256 secondMin = PulseMath.applySlippage(secondOut, 100);

        (,, uint256 minOut1,) = _decodeProtect(sys.requestAt(0).payload);
        (,, uint256 minOut2,) = _decodeProtect(sys.requestAt(1).payload);
        assertEq(minOut1, firstMin);
        assertEq(minOut2, secondMin);
        assertLt(minOut2, minOut1); // the second user is quoted on the shallower pool
    }

    function test_pausedContractDoesNothing() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(owner);
        reactive.pause();

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                poolA,
                SWAP_TOPIC_0,
                address(0),
                abi.encode(1e18, 0, 194_000e6, 81e18, block.timestamp)
            )
        );
        assertEq(sys.requestsLength(), 0);
    }

    function test_execPoolMustLiveOnTheDestinationChain() public {
        // a venue on another origin chain could never be sold into by a guard on Base, so it is refused
        address far = makeAddr("poolFar");
        PulseGuardReactive fresh = new PulseGuardReactive(owner);
        vm.startPrank(owner);
        fresh.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);
        fresh.addVenue(ETH_SEPOLIA, far, 30, true, 1e12);
        fresh.setDestination(BASE_SEPOLIA, guardAddr, 100);
        vm.expectRevert(bytes("wrong chain"));
        fresh.setExecPool(far);
        fresh.setExecPool(poolA);
        vm.stopPrank();
        assertEq(fresh.execPool(), poolA);
    }

    function test_noCallbackWithoutExecPool() public {
        PulseGuardReactive fresh = new PulseGuardReactive(owner);
        vm.startPrank(owner);
        fresh.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);
        fresh.setDestination(BASE_SEPOLIA, guardAddr, 100);
        vm.stopPrank();

        assertEq(fresh.execPool(), address(0));
        assertEq(fresh.venuesLength(), 1);
    }

    function test_pokeReevaluatesWithoutNewLog() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        vm.prank(owner);
        reactive.poke();
        assertEq(sys.requestsLength(), 2);
    }

    function test_onlyOwnerCanPoke() public {
        vm.expectRevert();
        vm.prank(bob);
        reactive.poke();
    }

    function testFuzz_priceCrossNeverReverts(uint96 usdcReserve, uint96 wethReserve) public {
        _registerRule(bob, 2e18, 2_400e18);
        uint256 usdcR = bound(uint256(usdcReserve), 1e6, 1e15);
        uint256 wethR = bound(uint256(wethReserve), 1e15, 1e21);
        _swap(poolA, BASE_SEPOLIA, 1e18, usdcR, wethR);
        assertLe(sys.requestsLength(), 1);
    }

    // -------------------------------------------------------------------------------------------
    // Bounded delivery: attempt ids, delayed answers, exhausted budgets
    // -------------------------------------------------------------------------------------------

    /// @dev A delayed answer to an earlier attempt must not clear the pending state of a newer one: the
    /// mirror re-arms only the attempt it is actually waiting for.
    function test_delayedAnswerCannotClearANewerAttempt() public {
        _registerRule(bob, 2e18, 2_600e18); // armed below the price: attempt 1
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 199_000e6, 80.2e18); // still below 2,600: attempt 2
        assertEq(reactive.ruleAt(0).attemptId, 2);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));

        _attemptRefused(bob, "VENUE_ABOVE_STOP", 1, 1, 1); // about attempt 1: too late to matter
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));

        _attemptRefused(bob, "VENUE_ABOVE_STOP", 1, 2, 1); // about attempt 2: this one is done with
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
    }

    /// @dev A discarded attempt (expired decision, duplicate delivery) also releases the mirror to try again.
    function test_discardedAttemptIsAcknowledged() public {
        _registerRule(bob, 2e18, 2_600e18);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));

        _attemptDiscarded(bob, "CALLBACK_EXPIRED", 1, 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
    }

    /// @dev An answer about another rule version changes nothing.
    function test_answerForAnotherVersionIsIgnored() public {
        _registerRule(bob, 2e18, 2_600e18);
        _attemptRefused(bob, "VENUE_ABOVE_STOP", 7, 1, 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));
    }

    /// @dev Five unanswered attempts ask the guard to end the rule; the mirror keeps its record (and the
    /// slot) until the guard's own end-of-rule event confirms it. Asking is not an acknowledgement.
    function test_exhaustedAttemptsAskForAnAbandonAndWaitForItsReceipt() public {
        _registerRule(bob, 2e18, 2_400e18);

        // Each round starts the price below the stop (2,350 against BETA's 2,500: inside the 10% band) and
        // moves the reserves by a token so the log is not read as a duplicate, so every round is one
        // attempt. Spending the budget is what this test is about, so the rounds are counted rather than
        // found by walking a curve - a walk here needs thousands of logs, which a block gas limit rightly
        // refuses and which made this test pass or fail by toolchain.
        for (uint256 i = 1; i <= reactive.MAX_DELIVERY_ATTEMPTS(); i++) {
            vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
            _swap(poolA, BASE_SEPOLIA, 1e18, uint256(235_000 - i) * 1e6, 100e18);
        }
        assertEq(reactive.ruleAt(0).attempts, reactive.MAX_DELIVERY_ATTEMPTS());
        assertEq(sys.abandonRequests(), 0);

        // the sixth round has no budget left: the guard is asked to end the rule
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 234_994e6, 100e18);

        assertEq(sys.abandonRequests(), 1);
        assertEq(sys.lastAbandonUser(), bob);
        assertEq(sys.lastAbandonNonce(), 1);
        assertEq(reactive.rulesLength(), 1); // still tracked: Base has not confirmed yet
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Abandoning));

        // a further round re-asks (bounded), and still does not forget the rule
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 234_993e6, 100e18);
        assertEq(sys.abandonRequests(), 2);
        assertEq(reactive.rulesLength(), 1);

        // the guard's own end-of-rule event is the acknowledgement that frees the slot
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_FAILED_TOPIC_0,
                bob,
                abi.encode(2e18, "ATTEMPTS_EXHAUSTED", 1, block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), 0);
        (,,, uint256 seenNonce,,,,,,,) = reactive.rules(bob);
        assertEq(seenNonce, 1); // the version is still remembered
    }

    /// @dev When the abandon request itself cannot be scheduled, the mirror keeps the rule and retries; after
    /// the bounded number of tries it stops paying REACT for it and says so, but it never pretends the rule
    /// is gone while Base still holds it.
    function test_unacknowledgedAbandonKeepsTheRecordAndStopsRetrying() public {
        _registerRule(bob, 2e18, 2_400e18);
        sys.setAbandonRevertFor(bob, true);

        for (uint256 i = 1; i <= reactive.MAX_DELIVERY_ATTEMPTS(); i++) {
            vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
            _swap(poolA, BASE_SEPOLIA, 1e18, uint256(235_000 - i) * 1e6, 100e18);
        }

        for (uint256 round = 0; round < reactive.MAX_ABANDON_TRIES(); round++) {
            vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
            _swap(poolA, BASE_SEPOLIA, 1e18, uint256(234_990 - round) * 1e6, 100e18);
        }

        assertEq(reactive.rulesLength(), 1);
        assertEq(reactive.ruleAt(0).abandonTries, reactive.MAX_ABANDON_TRIES());
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Abandoning));

        // no further request is made, and the record stays
        uint256 tries = reactive.ruleAt(0).abandonTries;
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 234_980e6, 100e18);
        assertEq(reactive.ruleAt(0).abandonTries, tries);
        assertEq(reactive.rulesLength(), 1);
    }

    /// @dev A rule that can never be priced runs out of budget the same way, instead of sitting armed for
    /// ever and holding the user's WETH.
    function test_unpriceableRuleRunsOutOfBudget() public {
        _registerRule(bob, 2e18, 2_400e18);

        // both venues publish a pool with no USDC in it: the execution venue quotes a price but no output
        for (uint256 round = 0; round < reactive.MAX_DELIVERY_ATTEMPTS() + 1; round++) {
            vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
            _sync(poolA, BASE_SEPOLIA, 1 + round, 81e18);
            _sync(poolB, BASE_SEPOLIA, 1 + round, 81e18);
        }

        assertEq(sys.requestsLength(), 0); // nothing was ever fired
        assertEq(sys.abandonRequests(), 1); // the guard was asked to end it
        assertEq(reactive.rulesLength(), 1); // ...and the mirror still holds the rule until that is confirmed
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Abandoning));
    }

    /// @dev A scheduler that refuses one rule's callback must not unwind the reaction, the reserve update or
    /// the callbacks requested for the other rules in the same transaction.
    function test_schedulerFailureIsIsolatedToItsOwnRule() public {
        address carol = makeAddr("carol");
        _registerRule(bob, 2e18, 2_400e18);
        _registerRule(carol, 2e18, 2_400e18);
        assertEq(sys.requestsLength(), 0);

        sys.setRevertFor(bob, true);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);

        // the reserve update survived, and carol's callback was still requested
        assertEq(reactive.currentTriggerPrice(), (uint256(194_000e6) * 1e12 * 1e18) / 81e18);
        assertEq(sys.requestsLength(), 1);
        assertEq(sys.lastCallbackUser(), carol);
        assertEq(reactive.fires(), 1);
    }

    // -------------------------------------------------------------------------------------------
    // Review round 3: the fixes must not leave a hole of their own
    // -------------------------------------------------------------------------------------------

    /// @dev A venue that publishes the *same* reserves again at a later time is still standing behind that
    /// price: its quote must not age out just because nobody traded.
    function test_sameReservesWithANewTimestampRefreshTheQuote() public {
        vm.warp(block.timestamp + reactive.MAX_QUOTE_AGE() + 1);
        assertEq(reactive.currentTriggerPrice(), 0); // the quote aged out

        // the venue republishes exactly the same reserves, now
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    /// @dev A rule waiting for the guard to confirm its end must keep asking even when nothing can be priced:
    /// an unpriceable venue is one of the ways a rule gets stuck in the first place.
    function test_abandonRetriesWithoutAPrice() public {
        _registerRule(bob, 2e18, 2_400e18);
        for (uint256 i = 1; i <= reactive.MAX_DELIVERY_ATTEMPTS(); i++) {
            vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
            _swap(poolA, BASE_SEPOLIA, 1e18, uint256(235_000 - i) * 1e6, 100e18);
        }
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 234_994e6, 100e18); // first abandon request
        assertEq(sys.abandonRequests(), 1);

        // the execution venue loses its quote entirely, and then BETA publishes: react() runs, but there is no
        // price to decide on. The abandon retry must not be waiting for one.
        _sync(poolA, BASE_SEPOLIA, 0, 0);
        assertEq(reactive.currentTriggerPrice(), 0);
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _sync(poolB, BASE_SEPOLIA, 201_000e6, 80e18);
        assertEq(sys.abandonRequests(), 2);
    }

    /// @dev The guard answering "I have no active rule at this version" is the acknowledgement that was lost
    /// with the end-of-rule event: the mirror stops tracking the rule instead of chasing it for ever.
    function test_ignoredCallbackSettlesAnAbandoningRule() public {
        _registerRule(bob, 2e18, 2_400e18);
        for (uint256 i = 1; i <= reactive.MAX_DELIVERY_ATTEMPTS(); i++) {
            vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
            _swap(poolA, BASE_SEPOLIA, 1e18, uint256(235_000 - i) * 1e6, 100e18);
        }
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 234_994e6, 100e18);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Abandoning));

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                uint256(keccak256("RuleCallbackIgnored(address,string,uint256,uint256)")),
                bob,
                abi.encode("NO_ACTIVE_RULE", uint256(1), block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), 0);
        (,,, uint256 seenNonce,, PulseGuardReactive.RuleStatus seenStatus,,,,,) = reactive.rules(bob);
        assertEq(seenNonce, 1);
        assertEq(uint256(seenStatus), uint256(PulseGuardReactive.RuleStatus.Cancelled));
    }

    /// @dev A late `RuleCancelled` for a version that was *paid* cannot rewrite the outcome: the record keeps
    /// saying the protection executed.
    function test_cancellationCannotOverwriteAPaidOutcome() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_PROTECTED_TOPIC_0,
                bob,
                abi.encode(2e18, 4_800e6, 2_395e18, 4_750e6, 1, 1, block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), 0);

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA, guardAddr, RULE_CANCELLED_TOPIC_0, bob, abi.encode(2e18, 1, block.timestamp)
            )
        );
        (,,,,, PulseGuardReactive.RuleStatus seenStatus,,,,,) = reactive.rules(bob);
        assertEq(uint256(seenStatus), uint256(PulseGuardReactive.RuleStatus.Done));
    }

    /// @dev A rule whose scheduling keeps failing at the head of the table must not starve the ones behind it:
    /// the cursor advances for every attempt, not only for the ones that succeed.
    function test_cursorAdvancesPastFailingRules() public {
        address carol = makeAddr("carol");
        address dave = makeAddr("dave");
        address erin = makeAddr("erin");
        _registerRule(bob, 1e18, 2_400e18);
        _registerRule(carol, 1e18, 2_400e18);
        _registerRule(dave, 1e18, 2_400e18);
        _registerRule(erin, 1e18, 2_400e18);
        sys.setRevertFor(bob, true);

        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 2); // bob's refusal did not stop carol and dave

        _swap(poolA, BASE_SEPOLIA, 1e18, 193_000e6, 82e18);
        assertEq(sys.requestsLength(), 3);
        assertEq(sys.lastCallbackUser(), erin); // the tail of the table got its turn
    }

    // -------------------------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------------------------

    function _record(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        address topic1_,
        bytes memory data_
    ) internal returns (IReactive.LogRecord memory) {
        return IReactive.LogRecord({
            chainId: chainId_,
            contractAddress: contract_,
            topic0: topic0_,
            topic1: uint256(uint160(topic1_)),
            topic2: 0,
            topic3: 0,
            data: data_,
            blockNumber: ++seq,
            opCode: 2,
            blockHash: 0,
            txHash: 0,
            logIndex: seq
        });
    }

    function _sync(address pool_, uint256 chainId_, uint256 usdc_, uint256 weth_) internal {
        vm.prank(SYSTEM);
        reactive.react(
            _record(chainId_, pool_, SYNC_TOPIC_0, address(0), abi.encode(usdc_, weth_, block.timestamp))
        );
    }

    function _swap(address pool_, uint256 chainId_, uint256 amountIn_, uint256 reserve0_, uint256 reserve1_)
        internal
    {
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                chainId_,
                pool_,
                SWAP_TOPIC_0,
                address(0),
                abi.encode(amountIn_, 0, reserve0_, reserve1_, block.timestamp)
            )
        );
    }

    /// @dev A plain Uniswap-V2 `Sync(uint112,uint112)` carries reserves but no observation time. The mirror
    /// accepts the shape (that is how a real V2 pair is followed) but does not price it: a quote with no
    /// trustworthy time is how a late delivery becomes a fresh price.
    function test_uniswapV2SyncShapeIsMirroredButNotPriced() public {
        _registerRule(bob, 2e18, 2_400e18);

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                poolA,
                V2_SYNC_TOPIC_0,
                address(0),
                abi.encode(uint112(240_000e6), uint112(100e18))
            )
        );
        assertEq(reactive.currentTriggerPrice(), 0); // reserves, but no publication time
        assertEq(sys.requestsLength(), 0);

        // a timestamped log from the same venue prices it again (different reserves, so it is a new state)
        _sync(poolA, BASE_SEPOLIA, 241_000e6, 100e18);
        assertEq(reactive.currentTriggerPrice(), 2_410e18);
    }

    /// @dev A malformed payload on a subscribed topic must be dropped: a revert here is still billed.
    function test_malformedLogIsDroppedNotReverted() public {
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        uint256 priceBefore = reactive.currentTriggerPrice();

        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(uint128(1), uint128(2)))
        );

        assertEq(reactive.currentTriggerPrice(), priceBefore);
    }

    /// @dev An older origin log that arrives late must not roll the mirror back to a stale price.
    function test_staleOriginLogCannotRollBackTheMirror() public {
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        IReactive.LogRecord memory old =
            _record(BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(190_000e6, 100e18));
        _sync(poolA, BASE_SEPOLIA, 250_000e6, 100e18);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);

        vm.prank(SYSTEM);
        reactive.react(old); // older (block, logIndex) than what the mirror already applied

        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    function _registerRule(address user_, uint256 amount_, uint256 stop_) internal {
        _registerRuleWithNonce(user_, amount_, stop_, 1);
    }

    function _registerRuleWithNonce(address user_, uint256 amount_, uint256 stop_, uint256 nonce_) internal {
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_REGISTERED_TOPIC_0,
                user_,
                abi.encode(amount_, stop_, nonce_, uint16(150), uint256(0), block.timestamp)
            )
        );
    }

    function _attemptRefused(
        address user_,
        string memory reason_,
        uint256 nonce_,
        uint256 attemptId_,
        uint256 attemptsSoFar_
    ) internal {
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_ATTEMPT_TOPIC_0,
                user_,
                abi.encode(reason_, nonce_, attemptId_, attemptsSoFar_, block.timestamp)
            )
        );
    }

    function _attemptDiscarded(address user_, string memory reason_, uint256 nonce_, uint256 attemptId_)
        internal
    {
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_DISCARDED_TOPIC_0,
                user_,
                abi.encode(reason_, nonce_, attemptId_, block.timestamp)
            )
        );
    }

    function _decodeProtect(bytes memory payload_)
        internal
        pure
        returns (address sender_, address user_, uint256 minOut_, uint256 price_)
    {
        require(bytes4(payload_) == PositionGuard.protect.selector, "selector");
        bytes memory args = new bytes(payload_.length - 4);
        for (uint256 i = 0; i < args.length; i++) {
            args[i] = payload_[i + 4];
        }
        return abi.decode(args, (address, address, uint256, uint256));
    }
}
