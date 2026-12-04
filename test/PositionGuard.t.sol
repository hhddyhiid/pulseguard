// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {TestAsset} from "../src/token/TestAsset.sol";
import {PulsePool} from "../src/amm/PulsePool.sol";
import {PositionGuard} from "../src/guard/PositionGuard.sol";
import {IPayable} from "../src/reactive-lib/interfaces/IPayable.sol";

contract PositionGuardTest is Test {
    TestAsset internal usdc;
    TestAsset internal weth;
    PulsePool internal pool;
    /// @dev The second venue the guard re-reads at delivery. Same pair, same depth, its own price.
    PulsePool internal beta;
    PositionGuard internal guard;

    address payable internal proxy = payable(makeAddr("callbackProxy"));
    address internal reactive = makeAddr("reactive");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal lp = makeAddr("lp");
    address internal trader = makeAddr("trader");

    uint16 internal constant SLIP = 150;

    event RuleRegistered(
        address indexed user,
        uint256 amountWeth,
        uint256 stopPrice,
        uint256 nonce,
        uint16 maxSlippageBps,
        uint256 minOutAbsolute,
        uint256 timestamp
    );
    event RuleCancelled(address indexed user, uint256 amountWeth, uint256 nonce, uint256 timestamp);
    event RuleProtected(
        address indexed user,
        uint256 amountIn,
        uint256 amountOut,
        uint256 triggerPrice,
        uint256 minOut,
        uint256 nonce,
        uint256 attemptId,
        uint256 timestamp
    );
    event RuleFailed(address indexed user, uint256 amountIn, string reason, uint256 nonce, uint256 timestamp);
    event RuleAttemptRefused(
        address indexed user,
        string reason,
        uint256 nonce,
        uint256 attemptId,
        uint256 attemptsSoFar,
        uint256 timestamp
    );
    event RuleAttemptDiscarded(
        address indexed user, string reason, uint256 nonce, uint256 attemptId, uint256 timestamp
    );
    event RuleCallbackIgnored(address indexed user, string reason, uint256 nonce, uint256 timestamp);
    event CORROBORATION_LOST(
        address indexed user,
        string reason,
        uint256 execPrice,
        uint256 comparisonPrice,
        uint256 nonce,
        uint256 attemptId,
        uint256 timestamp
    );

    function setUp() public {
        vm.deal(address(this), 10 ether);

        usdc = new TestAsset("Mock USDC", "mUSDC", 6, address(this));
        weth = new TestAsset("Mock WETH", "mWETH", 18, address(this));
        pool = new PulsePool(address(usdc), address(weth), 30);
        beta = new PulsePool(address(usdc), address(weth), 30);

        guard = new PositionGuard{value: 1 ether}(
            IPayable(proxy), reactive, weth, usdc, address(pool), address(beta)
        );

        usdc.mint(lp, 500_000e6);
        weth.mint(lp, 500e18);
        vm.startPrank(lp);
        usdc.approve(address(pool), type(uint256).max);
        weth.approve(address(pool), type(uint256).max);
        pool.addLiquidity(200_000e6, 80e18, 0, block.timestamp + 1 hours);
        usdc.approve(address(beta), type(uint256).max);
        weth.approve(address(beta), type(uint256).max);
        beta.addLiquidity(200_000e6, 80e18, 0, block.timestamp + 1 hours);
        vm.stopPrank();

        weth.mint(alice, 10e18);
        weth.mint(trader, 100e18);
        vm.startPrank(trader);
        weth.approve(address(pool), type(uint256).max);
        weth.approve(address(beta), type(uint256).max);
        usdc.approve(address(beta), type(uint256).max);
        vm.stopPrank();

        vm.startPrank(alice);
        weth.approve(address(guard), type(uint256).max);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------------------------
    // Escrow
    // -------------------------------------------------------------------------------------------

    function test_fund_recordsBalance() public {
        vm.prank(alice);
        guard.fund(2e18);

        assertEq(guard.balance(alice), 2e18);
        assertEq(guard.freeBalance(alice), 2e18);
        assertEq(weth.balanceOf(address(guard)), 2e18);
    }

    function test_fund_revertsOnZero() public {
        vm.prank(alice);
        vm.expectRevert(PositionGuard.ZeroAmount.selector);
        guard.fund(0);
    }

    function test_withdraw_returnsEscrow() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.withdraw(1.5e18);
        vm.stopPrank();

        assertEq(guard.balance(alice), 0.5e18);
        assertEq(weth.balanceOf(alice), 9.5e18);
    }

    function test_withdraw_revertsAboveFreeBalance() public {
        vm.startPrank(alice);
        guard.fund(1e18);
        vm.expectRevert();
        guard.withdraw(2e18);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------------------------
    // Rules
    // -------------------------------------------------------------------------------------------

    function test_registerRule_locksAmountAndEmits() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleRegistered(alice, 2e18, 2_400e18, 1, SLIP, 0, block.timestamp);
        guard.registerRule(2e18, 2_400e18, SLIP);
        vm.stopPrank();

        assertEq(guard.freeBalance(alice), 0);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active);
        assertFalse(rule.executed);
        assertEq(rule.amountWeth, 2e18);
        assertEq(rule.stopPrice, 2_400e18);
        assertEq(rule.maxSlippageBps, SLIP);
        assertEq(rule.lastAttempt, 0);
        assertEq(guard.activeRules(), 1);
    }

    /// @dev The user's own absolute floor travels in the same event the mirror reads, and is enforced here.
    function test_registerRule_carriesTheAbsoluteFloor() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleRegistered(alice, 2e18, 2_400e18, 1, SLIP, 4_600e6, block.timestamp);
        guard.registerRule(2e18, 2_400e18, SLIP, 4_600e6);
        vm.stopPrank();

        assertEq(guard.ruleOf(alice).minOutAbsolute, 4_600e6);
    }

    function test_registerRule_rejectsAnAbsoluteFloorTheVenueCannotPay() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        uint256 quoted = pool.quoteOut(address(weth), 2e18);
        vm.expectRevert(PositionGuard.UnpriceablePosition.selector);
        guard.registerRule(2e18, 2_400e18, SLIP, quoted + 1);
        vm.stopPrank();
    }

    function test_registerRule_revertsAboveFreeBalance() public {
        vm.startPrank(alice);
        guard.fund(1e18);
        vm.expectRevert();
        guard.registerRule(2e18, 2_400e18, SLIP);
        vm.stopPrank();
    }

    function test_registerRule_revertsWhenAlreadyActive() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(1e18, 2_400e18, SLIP);
        vm.expectRevert(PositionGuard.RuleActive.selector);
        guard.registerRule(1e18, 2_400e18, SLIP);
        vm.stopPrank();
    }

    function test_registerRule_revertsOnZeroStop() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        vm.expectRevert(PositionGuard.InvalidStopPrice.selector);
        guard.registerRule(1e18, 0, SLIP);
        vm.stopPrank();
    }

    /// @dev A rule armed with 100% (or 0 bps) tolerance would carry no floor at all, so it is refused.
    function test_registerRule_rejectsAPositionTheVenueCannotPrice() public {
        weth.mint(alice, 500e18);
        vm.startPrank(alice);
        weth.approve(address(guard), type(uint256).max);
        guard.fund(500e18);
        vm.expectRevert(PositionGuard.UnpriceablePosition.selector);
        guard.registerRule(500e18, 2_400e18, SLIP); // more than half the venue's depth
        vm.stopPrank();
    }

    function test_registerRule_rejectsUnusableSlippage() public {
        vm.startPrank(alice);
        guard.fund(2e18);

        uint16 cap = guard.MAX_USER_SLIPPAGE_BPS();

        vm.expectRevert(PositionGuard.InvalidSlippage.selector);
        guard.registerRule(1e18, 2_400e18, 0);

        vm.expectRevert(PositionGuard.InvalidSlippage.selector);
        guard.registerRule(1e18, 2_400e18, cap + 1);

        guard.registerRule(1e18, 2_400e18, cap);
        vm.stopPrank();
    }

    /// @dev The guard's cap is below the mirror's table, so a user is never told "protected" by the guard
    ///      while the reactive side has no slot left to hold the rule.
    function test_ruleCapIsEnforcedOnThisSide() public {
        uint256 cap = guard.MAX_ACTIVE_RULES();
        assertLt(cap, 32);

        for (uint256 i = 0; i < cap; i++) {
            address user = address(uint160(5_000 + i));
            weth.mint(user, 1e18);
            vm.startPrank(user);
            weth.approve(address(guard), type(uint256).max);
            guard.fund(1e18);
            guard.registerRule(1e18, 1_000e18, SLIP);
            vm.stopPrank();
        }
        assertEq(guard.activeRules(), cap);

        weth.mint(bob, 1e18);
        vm.startPrank(bob);
        weth.approve(address(guard), type(uint256).max);
        guard.fund(1e18);
        vm.expectRevert(PositionGuard.RuleCapReached.selector);
        guard.registerRule(1e18, 1_000e18, SLIP);
        vm.stopPrank();
    }

    function test_cancelRule_namesTheVersionItCancels() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(2e18, 2_400e18, SLIP); // v1
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleCancelled(alice, 2e18, 1, block.timestamp);
        guard.cancelRule();
        guard.registerRule(2e18, 2_500e18, SLIP); // v2
        vm.stopPrank();
        assertEq(guard.ruleOf(alice).nonce, 2);
    }

    function test_cancelRule_freesThePosition() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(2e18, 2_400e18, SLIP);
        guard.cancelRule();
        vm.stopPrank();

        assertEq(guard.freeBalance(alice), 2e18);
        assertFalse(guard.ruleOf(alice).active);
        assertEq(guard.activeRules(), 0);
    }

    function test_withdraw_revertsWhileRuleHoldsFunds() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(2e18, 2_400e18, SLIP);
        vm.expectRevert();
        guard.withdraw(1);
        vm.stopPrank();

        vm.prank(alice);
        guard.cancelRule();
        vm.prank(alice);
        guard.withdraw(2e18);
        assertEq(guard.balance(alice), 0);
    }

    // -------------------------------------------------------------------------------------------
    // Callback authentication
    // -------------------------------------------------------------------------------------------

    function test_protect_revertsForNonProxyCaller() public {
        _armAlice();
        vm.prank(bob);
        vm.expectRevert();
        guard.protect(reactive, alice, 0, 2_300e18, 1, 1, block.timestamp, block.timestamp);
    }

    function test_protect_revertsForUnexpectedReactiveContract() public {
        _armAlice();
        vm.prank(proxy);
        vm.expectRevert(
            abi.encodeWithSelector(bytes4(keccak256("CallbackNotAuthorized(address,address)")), bob, reactive)
        );
        guard.protect(bob, alice, 0, 2_300e18, 1, 1, block.timestamp, block.timestamp);
    }

    // -------------------------------------------------------------------------------------------
    // Protection
    // -------------------------------------------------------------------------------------------

    function test_protect_swapsAndPaysTheUser() public {
        _armAlice();
        _crash(); // venue drops to ~2,323, under the 2,400 stop

        uint256 expected = pool.quoteOut(address(weth), 2e18);
        uint256 minOut = (expected * 9950) / 10_000; // tighter than the user's 150 bps

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleProtected(alice, 2e18, expected, 2_323e18, minOut, 1, 1, block.timestamp);

        _protect(alice, minOut, 2_323e18, 1, 1);

        assertEq(usdc.balanceOf(alice), expected);
        assertEq(guard.balance(alice), 0);
        assertEq(guard.activeRules(), 0);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertFalse(rule.active);
        assertTrue(rule.executed);
    }

    /// @dev A callback queued for an older rule must not execute the rule the user armed afterwards.
    function test_protect_rejectsCallbackForAnOlderRuleVersion() public {
        _armAlice(); // nonce 1
        _crash();

        vm.prank(alice);
        guard.cancelRule(); // stays v1: the mirror holds v1 and must settle v1
        vm.prank(alice);
        guard.registerRule(2e18, 3_000e18, SLIP); // v2, a different stop
        uint256 nonceNow = guard.ruleOf(alice).nonce;
        assertEq(nonceNow, 2);

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleCallbackIgnored(alice, "STALE_RULE", 1, block.timestamp);
        _protect(alice, 0, 2_300e18, 1, 1); // the stale authorisation

        assertEq(guard.balance(alice), 2e18); // nothing sold
        assertEq(usdc.balanceOf(alice), 0);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active); // the re-armed rule survives the stale callback
        assertEq(rule.stopPrice, 3_000e18);
        assertEq(guard.activeRules(), 1);

        // the current version still executes normally
        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;
        _protect(alice, minOut, 2_300e18, nonceNow, 1);
        assertGt(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 0);
    }

    function test_protect_emitsRuleCallbackIgnoredWhenNoActiveRule() public {
        vm.prank(alice);
        guard.fund(2e18);

        // deliberately not terminal: the mirror must not read an ignored callback as the end of a rule
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleCallbackIgnored(alice, "NO_ACTIVE_RULE", 1, block.timestamp);
        _protect(alice, 0, 2_300e18, 1, 1);

        assertEq(guard.balance(alice), 2e18);
    }

    /// @dev The venue itself is the fact, not the reactive answer: a callback that arrives while the venue
    ///      is still above the user's stop sells nothing - and does not take the protection away.
    function test_protect_refusesWhenTheVenueIsStillAboveTheStop() public {
        _armAlice(); // stop 2,400, venue at 2,500

        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptRefused(alice, "VENUE_ABOVE_STOP", 1, 1, 1, block.timestamp);
        _protect(alice, minOut, 2_300e18, 1, 1);

        assertEq(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 2e18);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active); // still protected for the next crossing
        assertEq(rule.attempts, 1);
        assertEq(rule.lastAttempt, 1);
        assertEq(guard.activeRules(), 1);
    }

    // -------------------------------------------------------------------------------------------
    // One decision, one attempt (the guard's dedupe)
    // -------------------------------------------------------------------------------------------

    /// @dev The same authenticated decision delivered twice is one refusal, not two: a proxy that retries
    ///      delivery - or an attacker who replays the payload - cannot spend the user's attempt budget.
    function test_duplicateDeliveryIsDiscardedAndCostsNoAttempt() public {
        _armAlice(); // venue still above the stop, so the attempt is refused

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptRefused(alice, "VENUE_ABOVE_STOP", 1, 1, 1, block.timestamp);
        _protect(alice, 1, 2_300e18, 1, 1);
        assertEq(guard.ruleOf(alice).attempts, 1);

        for (uint256 i = 0; i < 9; i++) {
            vm.expectEmit(true, false, false, true, address(guard));
            emit RuleAttemptDiscarded(alice, "DUPLICATE_ATTEMPT", 1, 1, block.timestamp);
            _protect(alice, 1, 2_300e18, 1, 1);
        }

        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertEq(rule.attempts, 1); // ten deliveries, one attempt
        assertTrue(rule.active);
        assertEq(guard.activeRules(), 1);
    }

    /// @dev Attempt ids are monotonic per rule version; a *new* decision is a new attempt.
    function test_newAttemptIdIsANewAttempt() public {
        _armAlice();
        _protect(alice, 1, 2_300e18, 1, 1);
        _protect(alice, 1, 2_300e18, 1, 2);
        assertEq(guard.ruleOf(alice).attempts, 2);
        assertEq(guard.ruleOf(alice).lastAttempt, 2);
    }

    /// @dev An out-of-order delivery of an older attempt changes nothing either.
    function test_olderAttemptIdCannotUndoANewerOne() public {
        _armAlice();
        _protect(alice, 1, 2_300e18, 1, 4);
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptDiscarded(alice, "DUPLICATE_ATTEMPT", 1, 2, block.timestamp);
        _protect(alice, 1, 2_300e18, 1, 2);
        assertEq(guard.ruleOf(alice).attempts, 1);
        assertEq(guard.ruleOf(alice).lastAttempt, 4);
    }

    /// @dev Five market refusals end that version, on the guard's side, and the escrow is free again.
    function test_fiveRefusalsEndTheRuleAndFreeTheEscrow() public {
        _armAlice();

        for (uint256 id = 1; id <= 4; id++) {
            _protect(alice, 1, 2_300e18, 1, id);
            assertTrue(guard.ruleOf(alice).active);
        }
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleFailed(alice, 2e18, "VENUE_ABOVE_STOP", 1, block.timestamp);
        _protect(alice, 1, 2_300e18, 1, 5);

        assertFalse(guard.ruleOf(alice).active);
        assertEq(guard.activeRules(), 0);
        assertEq(guard.freeBalance(alice), 2e18); // withdrawable without the user cancelling anything
        vm.prank(alice);
        guard.withdraw(2e18);
        assertEq(guard.balance(alice), 0);
    }

    /// @dev A new rule version starts its own attempt budget, so the guard's counter cannot reject it.
    function test_newVersionRestartsTheAttemptBudget() public {
        _armAlice();
        _protect(alice, 1, 2_300e18, 1, 1);
        _protect(alice, 1, 2_300e18, 1, 2);
        vm.startPrank(alice);
        guard.cancelRule();
        guard.registerRule(2e18, 2_000e18, SLIP); // v2, a stop the venue is still above
        vm.stopPrank();

        assertEq(guard.ruleOf(alice).attempts, 0);
        assertEq(guard.ruleOf(alice).lastAttempt, 0);
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptRefused(alice, "VENUE_ABOVE_STOP", 2, 1, 1, block.timestamp);
        _protect(alice, 1, 1_900e18, 2, 1); // attempt id 1 of the new version, quoting under the stop
        assertEq(guard.ruleOf(alice).attempts, 1);
    }

    // -------------------------------------------------------------------------------------------
    // Freshness: the decision and the price behind it are aged separately
    // -------------------------------------------------------------------------------------------

    /// @dev An attempt that is merely old is discarded: it costs nothing, and the next fresh one can still
    ///      protect the position.
    function test_expiredDecisionIsDiscardedAndCostsNoAttempt() public {
        _armAlice();
        _crash();

        vm.warp(block.timestamp + guard.CALLBACK_TTL() + 1);
        uint256 decidedAt = block.timestamp - guard.CALLBACK_TTL() - 1;
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptDiscarded(alice, "CALLBACK_EXPIRED", 1, 1, block.timestamp);
        // decided before the warp, observed with it: only the decision has aged out
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_323e18, 1, 1, block.timestamp, decidedAt);

        assertEq(guard.ruleOf(alice).attempts, 0);
        assertTrue(guard.ruleOf(alice).active);
        assertEq(guard.balance(alice), 2e18);
    }

    /// @dev A decision that is fresh but built on an hour-old price is not a decision: the relay could be
    ///      fast and the quote stale, and a stop-loss must never sell on a price the venue has left behind.
    function test_stalePriceObservationIsDiscarded() public {
        _armAlice();
        _crash();

        vm.warp(block.timestamp + guard.MAX_QUOTE_AGE() + 1);
        uint256 observedAt = block.timestamp - guard.MAX_QUOTE_AGE() - 1;
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptDiscarded(alice, "QUOTE_EXPIRED", 1, 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_323e18, 1, 1, observedAt, block.timestamp);

        assertEq(guard.ruleOf(alice).attempts, 0);
        assertTrue(guard.ruleOf(alice).active);
    }

    function test_futureStampsAreDiscarded() public {
        _armAlice();
        _crash();

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptDiscarded(alice, "TRIGGER_IN_FUTURE", 1, 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_323e18, 1, 1, block.timestamp, block.timestamp + 600);

        assertEq(guard.ruleOf(alice).attempts, 0);
        assertTrue(guard.ruleOf(alice).active);
    }

    /// @dev The floor is the user's: a callback naming a looser one is *raised* to the guard's own floor
    /// rather than refused, so a stale (or optimistic) number off-chain can never sell below the user's
    /// tolerance - and can never disarm a protection the venue was willing to fill.
    function test_minOutBelowTheUsersFloorIsRaisedNotRefused() public {
        _armAlice(); // 150 bps
        _crash();

        (uint256 expected, uint256 userFloor,) = guard.previewFloor(alice);
        assertEq(userFloor, (expected * (10_000 - SLIP)) / 10_000);

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleProtected(alice, 2e18, expected, 2_323e18, userFloor, 1, 1, block.timestamp);
        _protect(alice, 0, 2_323e18, 1, 1);

        assertEq(usdc.balanceOf(alice), expected);
        assertGe(usdc.balanceOf(alice), userFloor);
        assertEq(guard.balance(alice), 0);
    }

    /// @dev A better price than the callback assumed must not disarm the rule: the pool pays more than the
    /// floor the reactive side computed, and the protection still executes.
    function test_betterPriceThanTheCallbackAssumedStillExecutes() public {
        _armAlice();
        _crash();

        (uint256 expectedBefore,,) = guard.previewFloor(alice);
        uint256 staleFloor = (expectedBefore * 9900) / 10_000; // 1% under the price *before* the improvement

        alpha_buy(1_000e6); // ~0.43 mWETH bought back: the venue pays a little more
        (, uint256 userFloorNow,) = guard.previewFloor(alice);
        assertGt(userFloorNow, staleFloor);

        _protect(alice, staleFloor, 2_323e18, 1, 1);

        assertGt(usdc.balanceOf(alice), 0);
        assertGe(usdc.balanceOf(alice), userFloorNow);
        assertEq(guard.balance(alice), 0);
    }

    function test_protect_acceptsExactlyTheUsersFloor() public {
        _armAlice();
        _crash();

        (, uint256 userFloor,) = guard.previewFloor(alice);
        _protect(alice, userFloor, 2_300e18, 1, 1);

        assertGt(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 0);
    }

    // -------------------------------------------------------------------------------------------
    // The user's absolute floor: the answer to a manipulated venue
    // -------------------------------------------------------------------------------------------

    /// @dev Even with the venue pushed down, the guard refuses rather than fill below the number the user
    ///      set when arming the rule. The refusal is an attempt, not a sale.
    function test_absoluteFloorRefusesASaleBelowIt() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        uint256 quotedAtArming = pool.quoteOut(address(weth), 2e18);
        guard.registerRule(2e18, 2_400e18, SLIP, (quotedAtArming * 99) / 100); // ~99% of the pre-crash payout
        vm.stopPrank();

        _crash(); // a 7% dislocation: the quote is now below the absolute floor
        (uint256 expectedAfter,,) = guard.previewFloor(alice);
        assertLt(expectedAfter, guard.ruleOf(alice).minOutAbsolute);

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptRefused(alice, "BELOW_USER_FLOOR", 1, 1, 1, block.timestamp);
        _protect(alice, 0, 2_323e18, 1, 1);

        assertEq(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 2e18);
        assertTrue(guard.ruleOf(alice).active);
    }

    /// @dev And when the floor is met, the fill never lands under it, whatever the callback asked for.
    function test_fillNeverLandsBelowTheAbsoluteFloor() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        uint256 quotedAtArming = pool.quoteOut(address(weth), 2e18);
        uint256 absoluteFloor = (quotedAtArming * 92) / 100;
        guard.registerRule(2e18, 2_400e18, SLIP, absoluteFloor);
        vm.stopPrank();

        _crash();
        uint256 before = usdc.balanceOf(alice);
        _protect(alice, 0, 2_323e18, 1, 1); // asked for nothing; the guard's own floors decide

        uint256 paid = usdc.balanceOf(alice) - before;
        assertGt(paid, 0);
        assertGe(paid, absoluteFloor);
        assertEq(guard.ruleOf(alice).minOutAbsolute, absoluteFloor);
    }

    // -------------------------------------------------------------------------------------------
    // Bounded failure path
    // -------------------------------------------------------------------------------------------

    /// @dev The mirror can end a rule whose attempts are spent. That is what unlocks the escrow: without it
    ///      a rule whose callbacks never land keeps the user's WETH locked until they cancel by hand.
    function test_abandonEndsTheRuleAndFreesTheEscrow() public {
        _armAlice();

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleFailed(alice, 2e18, "ATTEMPTS_EXHAUSTED", 1, block.timestamp);
        vm.prank(proxy);
        guard.abandon(reactive, alice, 1);

        assertFalse(guard.ruleOf(alice).active);
        assertEq(guard.activeRules(), 0);
        assertEq(guard.freeBalance(alice), 2e18);
        vm.prank(alice);
        guard.withdraw(2e18);
        assertEq(weth.balanceOf(alice), 10e18);
    }

    /// @dev A stale abandonment cannot disarm the rule the user armed afterwards.
    function test_abandonForAnOlderVersionIsRefused() public {
        _armAlice();
        vm.startPrank(alice);
        guard.cancelRule();
        guard.registerRule(2e18, 2_500e18, SLIP); // v2
        vm.stopPrank();

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleCallbackIgnored(alice, "STALE_RULE", 1, block.timestamp);
        vm.prank(proxy);
        guard.abandon(reactive, alice, 1);

        assertTrue(guard.ruleOf(alice).active);
        assertEq(guard.activeRules(), 1);
    }

    function test_abandonIsAuthenticated() public {
        _armAlice();
        vm.prank(bob);
        vm.expectRevert();
        guard.abandon(reactive, alice, 1);

        vm.prank(proxy);
        vm.expectRevert();
        guard.abandon(bob, alice, 1);
        assertTrue(guard.ruleOf(alice).active);
    }

    // -------------------------------------------------------------------------------------------
    // syncRule is a repair tool, not a way to make the reactive chain pay for logs
    // -------------------------------------------------------------------------------------------

    /// @dev An address that never registered a rule cannot make the guard emit a subscribed event: the call
    /// reverts and nothing is logged, so a stranger cannot burn the shared REACT balance with it.
    function test_syncRule_emitsNothingForAnAddressWithNoRule() public {
        vm.prank(bob);
        vm.expectRevert(PositionGuard.NothingToSync.selector);
        guard.syncRule();

        // and it stays that way after a failed attempt
        vm.prank(bob);
        vm.expectRevert(PositionGuard.NothingToSync.selector);
        guard.syncRule();
    }

    function test_syncRule_isRateLimitedPerAddress() public {
        _armAlice();

        vm.prank(alice);
        guard.syncRule();
        assertEq(guard.lastSyncAt(alice), block.timestamp);

        vm.warp(block.timestamp + 10);
        vm.prank(alice);
        vm.expectRevert(PositionGuard.SyncTooSoon.selector);
        guard.syncRule();

        vm.warp(block.timestamp + guard.SYNC_COOLDOWN());
        vm.prank(alice);
        guard.syncRule(); // allowed again once the cooldown has passed
    }

    /// @dev Once the escrow is gone, the guard has nothing left to tell the mirror: a withdrawn account can no
    /// longer make the reactive chain pay to process its events.
    function test_syncRule_emitsNothingAfterThePositionIsWithdrawn() public {
        _armAlice();
        vm.startPrank(alice);
        guard.cancelRule();
        guard.withdraw(2e18);
        vm.stopPrank();
        assertEq(guard.balance(alice), 0);

        vm.prank(alice);
        vm.expectRevert(PositionGuard.NothingToSync.selector);
        guard.syncRule();
    }

    /// @dev A cancelled rule can still be re-announced (that is how a mirror that missed the cancellation
    /// repairs itself), but only once per cooldown.
    function test_syncRule_stillReportsACancellationOnce() public {
        _armAlice();
        vm.prank(alice);
        guard.cancelRule();

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleCancelled(alice, 2e18, 1, block.timestamp);
        vm.prank(alice);
        guard.syncRule();

        vm.prank(alice);
        vm.expectRevert(PositionGuard.SyncTooSoon.selector);
        guard.syncRule();
    }

    // -------------------------------------------------------------------------------------------
    // The callback validates before it records
    // -------------------------------------------------------------------------------------------

    /// @dev A decision number the mirror cannot have issued is discarded without touching the rule.
    function test_attemptIdOutOfRangeIsDiscarded() public {
        _armAlice();

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptDiscarded(alice, "ATTEMPT_ID_OUT_OF_RANGE", 1, 6, block.timestamp);
        _protect(alice, 0, 2_300e18, 1, 6);

        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertEq(rule.lastAttempt, 0);
        assertEq(rule.attempts, 0);
        assertTrue(rule.active);
    }

    /// @dev A payload that is already too old is discarded *before* its attempt number is recorded, so the
    /// fresh decision that follows can still use that number instead of looking like a duplicate.
    function test_stalePayloadDoesNotConsumeTheAttemptNumber() public {
        vm.warp(10_000); // room on the clock to build a decision that is already expired
        _armAlice();
        _crash();

        uint64 ttl = guard.CALLBACK_TTL();
        uint256 decidedAt = block.timestamp - ttl - 1;
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_300e18, 1, 1, block.timestamp, decidedAt);
        assertEq(guard.ruleOf(alice).lastAttempt, 0);

        // attempt 1 is still usable by a fresh decision
        _publishBeta(); // a witness that has gone quiet cannot corroborate a sale that is happening now
        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;
        _protect(alice, minOut, 2_300e18, 1, 1);
        assertGt(usdc.balanceOf(alice), 0);
    }

    // -------------------------------------------------------------------------------------------
    // The second venue, re-read at delivery
    // -------------------------------------------------------------------------------------------

    function test_corroboration_isBoundToASecondDistinctVenue() public {
        assertEq(guard.comparisonPool(), address(beta));
        (,,, uint16 deviationBps, bool corroborated, string memory reason) = guard.corroboration();
        assertTrue(corroborated);
        assertEq(bytes(reason).length, 0);
        assertLt(deviationBps, 100);
    }

    function test_corroboration_rejectsTheSamePoolTwice() public {
        vm.expectRevert(abi.encodeWithSelector(PositionGuard.InvalidComparisonPool.selector, address(pool)));
        new PositionGuard(IPayable(proxy), reactive, weth, usdc, address(pool), address(pool));
    }

    function test_corroboration_rejectsAWitnessOfAnotherPair() public {
        PulsePool other = new PulsePool(address(usdc), address(weth), 30);
        // A pool over a different pair would witness a price that has nothing to do with this position.
        TestAsset third = new TestAsset("Other", "OTH", 18, address(this));
        PulsePool wrong = new PulsePool(address(usdc), address(third), 30);
        vm.expectRevert();
        new PositionGuard(IPayable(proxy), reactive, weth, usdc, address(other), address(wrong));
    }

    /// @dev The sale goes through when the second venue is quoted *now* and agrees.
    function test_corroboration_paysWhenBothVenuesAgree() public {
        _armAlice();
        _crash();
        _publishBeta();
        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;
        _protect(alice, minOut, 2_300e18, 1, 1);
        assertGt(usdc.balanceOf(alice), 0);
        // After the sale the rule is done and the escrow is empty: nothing was refused on the way.
        assertFalse(guard.ruleOf(alice).active);
        assertEq(guard.ruleOf(alice).attempts, 0);
    }

    /// @dev The finding this whole release answers: corroboration checked on the reactive chain can be
    ///      stale by the time the callback lands. A witness that stopped quoting is refused here, the
    ///      position stays in escrow, the rule stays armed - and the very next decision can still protect it.
    function test_corroboration_refusesAQuietWitnessAndRecoversOnTheNextAttempt() public {
        _armAlice();
        vm.warp(block.timestamp + guard.COMPARISON_TTL() + 60); // the second venue has not quoted since
        _crash();

        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;
        vm.expectEmit(true, false, false, true, address(guard));
        emit CORROBORATION_LOST(
            alice, "COMPARISON_STALE", guard.venueSpotPrice(), 2_500e18, 1, 1, block.timestamp
        );
        _protect(alice, minOut, 2_300e18, 1, 1);

        // Nothing moved: the position is still escrowed and the rule is still live with one attempt spent.
        assertEq(guard.balance(alice), 2e18);
        assertEq(usdc.balanceOf(alice), 0);
        assertTrue(guard.ruleOf(alice).active);
        assertEq(guard.ruleOf(alice).attempts, 1);
        assertEq(guard.ruleOf(alice).lastAttempt, 1);
        assertEq(guard.activeRules(), 1);

        // The witness quotes again and the next numbered decision protects the same rule version.
        _publishBeta();
        vm.warp(block.timestamp + 1);
        _protect(alice, minOut, 2_300e18, 1, 2);
        assertGt(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 0);
        assertFalse(guard.ruleOf(alice).active);
    }

    /// @dev The other half: the second venue is quoting, but no longer about the same market. One venue
    ///      moving is exactly the case a single-venue stop-loss cannot see.
    function test_corroboration_refusesAVenueOutsideTheBand() public {
        _armAlice();
        _crash();
        // Push the second venue 15% up: it is fresh, and it disagrees.
        usdc.mint(trader, 40_000e6);
        vm.startPrank(trader);
        usdc.approve(address(beta), type(uint256).max);
        beta.swapExactIn(address(usdc), 40_000e6, 0, trader, block.timestamp + 1 minutes);
        vm.stopPrank();

        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;
        _protect(alice, minOut, 2_300e18, 1, 1);

        assertTrue(guard.ruleOf(alice).active);
        assertEq(guard.ruleOf(alice).attempts, 1);
        assertEq(guard.balance(alice), 2e18);
        (,,, uint16 deviationBps, bool corroborated, string memory reason) = guard.corroboration();
        assertFalse(corroborated);
        assertEq(reason, "VENUES_DIVERGE");
        assertGt(deviationBps, guard.MAX_VENUE_DEVIATION_BPS());
    }

    /// @dev A witness that never comes back cannot keep the two chains retrying for ever: the fifth refusal
    ///      ends the version on both chains, exactly like a market refusal does.
    function test_corroboration_lossSpendsTheAttemptBudget() public {
        _armAlice();
        vm.warp(block.timestamp + guard.COMPARISON_TTL() + 60);
        _crash();
        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;
        for (uint256 id = 1; id < guard.MAX_ATTEMPTS(); id++) {
            _protect(alice, minOut, 2_300e18, 1, id);
            assertTrue(guard.ruleOf(alice).active);
        }
        assertEq(guard.ruleOf(alice).attempts, uint8(guard.MAX_ATTEMPTS() - 1));

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleFailed(alice, 2e18, "COMPARISON_STALE", 1, block.timestamp);
        _protect(alice, minOut, 2_300e18, 1, guard.MAX_ATTEMPTS());
        assertFalse(guard.ruleOf(alice).active);
        assertEq(guard.activeRules(), 0);
        // The position never left: the user can still withdraw it.
        vm.prank(alice);
        guard.withdraw(2e18);
        assertEq(guard.balance(alice), 0);
    }

    /// @dev A venue that cannot say what it holds, or when it last quoted, cannot corroborate anything: the
    ///      sale is refused rather than trusted. (Uniswap V2 answers through its third reserve word; a venue
    ///      that answers neither is not a witness.)
    function test_corroboration_refusesAVenueThatCannotTestify() public {
        MuteVenue mute = new MuteVenue(address(usdc), address(weth));
        PositionGuard blind = new PositionGuard{value: 1 ether}(
            IPayable(proxy), reactive, weth, usdc, address(pool), address(mute)
        );
        assertEq(blind.comparisonPool(), address(mute));

        vm.startPrank(alice);
        weth.approve(address(blind), type(uint256).max);
        vm.stopPrank();
        // The mute venue is fresh by construction; it still cannot be read, so it is refused, not trusted.
        (,,,, bool corroborated, string memory reason) = blind.corroboration();
        assertFalse(corroborated);
        assertEq(reason, "COMPARISON_UNAVAILABLE");
    }

    // -------------------------------------------------------------------------------------------
    // Swaps and pause
    // -------------------------------------------------------------------------------------------

    function test_swapFailureKeepsTheRuleAndTheEscrow() public {
        _armAlice();
        _crash();

        // an impossible floor makes the pool revert; the rule survives, the escrow is untouched
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptRefused(alice, "SWAP_REVERTED", 1, 1, 1, block.timestamp);
        _protect(alice, type(uint256).max, 2_300e18, 1, 1);

        assertEq(guard.balance(alice), 2e18);
        assertEq(guard.freeBalance(alice), 0); // still locked by the rule
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active);
        assertFalse(rule.executed);
        assertEq(guard.activeRules(), 1);
    }

    function test_protect_revertsWhenPaused() public {
        _armAlice();
        guard.pause();
        vm.prank(proxy);
        vm.expectRevert(PositionGuard.Paused.selector);
        guard.protect(reactive, alice, 0, 2_300e18, 1, 1, block.timestamp, block.timestamp);
    }

    function test_pauseBlocksNewRules() public {
        vm.prank(alice);
        guard.fund(2e18);
        guard.pause();

        vm.prank(alice);
        vm.expectRevert(PositionGuard.Paused.selector);
        guard.registerRule(2e18, 2_400e18, SLIP);
    }

    /// @dev The venue is fixed at deployment and must trade exactly this pair; there is no owner call
    /// that can repoint the address allowed to spend escrowed funds.
    function test_constructorBindsThePoolToThisPair() public {
        PulsePool wrong = new PulsePool(address(usdc), address(0xDEAD), 30);
        vm.expectRevert();
        new PositionGuard(IPayable(proxy), reactive, weth, usdc, address(wrong), address(beta));
    }

    // -------------------------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------------------------

    function test_venueSpotPrice_matchesReserves() public view {
        assertEq(guard.venueSpotPrice(), 2_500e18);
    }

    function test_previewFloor_matchesTheTolerance() public {
        _armAlice();
        (uint256 expected, uint256 floor, uint256 spot) = guard.previewFloor(alice);
        assertEq(expected, pool.quoteOut(address(weth), 2e18));
        assertEq(floor, (expected * 9_850) / 10_000);
        assertEq(spot, 2_500e18);
    }

    // -------------------------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------------------------

    function _armAlice() internal {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(2e18, 2_400e18, SLIP);
        vm.stopPrank();
    }

    /// @dev Delivers one authenticated decision the way the callback proxy does, with the observed time and
    /// the decision time both "now" unless a test says otherwise.
    function _protect(address user_, uint256 minOut_, uint256 price_, uint256 nonce_, uint256 attemptId_)
        internal
    {
        vm.prank(proxy);
        guard.protect(reactive, user_, minOut_, price_, nonce_, attemptId_, block.timestamp, block.timestamp);
    }

    /// @dev Buys WETH out of the venue with USDC, which raises the venue's price a little.
    function alpha_buy(uint256 usdcIn) internal {
        usdc.mint(trader, usdcIn);
        vm.startPrank(trader);
        usdc.approve(address(pool), type(uint256).max);
        pool.swapExactIn(address(usdc), usdcIn, 0, trader, block.timestamp + 1 minutes);
        vm.stopPrank();
    }

    /// @dev Sells 3 WETH into the venue: 2,500 -> ~2,323 USDC per WETH, under the 2,400 stop.
    function _crash() internal {
        vm.prank(trader);
        pool.swapExactIn(address(weth), 3e18, 0, trader, block.timestamp + 1 minutes);
        assertLt(guard.venueSpotPrice(), 2_400e18);
    }

    /// @dev A dust trade on the second venue: it republishes its own quote without moving the market, which
    /// is what a live second market does and what the delivery-time check requires.
    function _publishBeta() internal {
        vm.prank(trader);
        beta.swapExactIn(address(weth), 0.01e18, 0, trader, block.timestamp + 1 minutes);
    }
}

/// @dev A venue that knows its pair but cannot say what it holds: the shape of a pool whose reserves are
///      reached some other way. It must be read as "cannot testify", never as agreement.
contract MuteVenue {
    address public immutable token0;
    address public immutable token1;

    constructor(address token0_, address token1_) {
        token0 = token0_;
        token1 = token1_;
    }
}
