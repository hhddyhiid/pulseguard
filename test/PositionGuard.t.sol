// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { TestAsset } from "../src/token/TestAsset.sol";
import { PulsePool } from "../src/amm/PulsePool.sol";
import { PositionGuard } from "../src/guard/PositionGuard.sol";
import { IPayable } from "../src/reactive-lib/interfaces/IPayable.sol";

contract PositionGuardTest is Test {
    TestAsset internal usdc;
    TestAsset internal weth;
    PulsePool internal pool;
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
        uint256 timestamp
    );
    event RuleFailed(address indexed user, uint256 amountIn, string reason, uint256 nonce, uint256 timestamp);
    event RuleAttemptRefused(address indexed user, string reason, uint256 nonce, uint256 timestamp);

    function setUp() public {
        vm.deal(address(this), 10 ether);

        usdc = new TestAsset("Mock USDC", "mUSDC", 6, address(this));
        weth = new TestAsset("Mock WETH", "mWETH", 18, address(this));
        pool = new PulsePool(address(usdc), address(weth), 30);

        guard = new PositionGuard{ value: 1 ether }(IPayable(proxy), reactive, weth, usdc, address(pool));

        usdc.mint(lp, 500_000e6);
        weth.mint(lp, 500e18);
        vm.startPrank(lp);
        usdc.approve(address(pool), type(uint256).max);
        weth.approve(address(pool), type(uint256).max);
        pool.addLiquidity(200_000e6, 80e18, 0, block.timestamp + 1 hours);
        vm.stopPrank();

        weth.mint(alice, 10e18);
        weth.mint(trader, 100e18);
        vm.startPrank(trader);
        weth.approve(address(pool), type(uint256).max);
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
        emit RuleRegistered(alice, 2e18, 2_400e18, 1, SLIP, block.timestamp);
        guard.registerRule(2e18, 2_400e18, SLIP);
        vm.stopPrank();

        assertEq(guard.freeBalance(alice), 0);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active);
        assertFalse(rule.executed);
        assertEq(rule.amountWeth, 2e18);
        assertEq(rule.stopPrice, 2_400e18);
        assertEq(rule.maxSlippageBps, SLIP);
        assertEq(guard.activeRules(), 1);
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

    /// @dev A rule armed with a 100% (or 0 bps) tolerance would carry no floor at all, so it is refused.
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
        guard.protect(reactive, alice, 0, 2_300e18, 1, block.timestamp);
    }

    function test_protect_revertsForUnexpectedReactiveContract() public {
        _armAlice();
        vm.prank(proxy);
        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("CallbackNotAuthorized(address,address)")), bob, reactive));
        guard.protect(bob, alice, 0, 2_300e18, 1, block.timestamp);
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
        emit RuleProtected(alice, 2e18, expected, 2_323e18, minOut, 1, block.timestamp);

        vm.prank(proxy);
        guard.protect(reactive, alice, minOut, 2_323e18, 1, block.timestamp);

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
        emit RuleFailed(alice, 0, "STALE_RULE", 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_300e18, 1, block.timestamp); // the stale authorisation

        assertEq(guard.balance(alice), 2e18); // nothing sold
        assertEq(usdc.balanceOf(alice), 0);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active); // the re-armed rule survives the stale callback
        assertEq(rule.stopPrice, 3_000e18);
        assertEq(guard.activeRules(), 1);

        // the current version still executes normally
        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;
        vm.prank(proxy);
        guard.protect(reactive, alice, minOut, 2_300e18, nonceNow, block.timestamp);
        assertGt(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 0);
    }

    function test_protect_emitsRuleFailedWhenNoActiveRule() public {
        vm.prank(alice);
        guard.fund(2e18);

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleFailed(alice, 0, "NO_ACTIVE_RULE", 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_300e18, 1, block.timestamp);

        assertEq(guard.balance(alice), 2e18);
    }

    /// @dev The venue itself is the fact, not the reactive answer: a callback that arrives while the venue
    ///      is still above the user's stop sells nothing - and does not take the protection away.
    function test_protect_refusesWhenTheVenueIsStillAboveTheStop() public {
        _armAlice(); // stop 2,400, venue at 2,500

        uint256 minOut = (pool.quoteOut(address(weth), 2e18) * 9900) / 10_000;

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptRefused(alice, "VENUE_ABOVE_STOP", 0, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, minOut, 2_300e18, 1, block.timestamp);

        assertEq(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 2e18);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active); // still protected for the next crossing
        assertEq(rule.attempts, 1);
        assertEq(guard.activeRules(), 1);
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
        emit RuleProtected(alice, 2e18, expected, 2_323e18, userFloor, 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_323e18, 1, block.timestamp);

        assertEq(usdc.balanceOf(alice), expected);
        assertGe(usdc.balanceOf(alice), userFloor);
        assertEq(guard.balance(alice), 0);
    }

    /// @dev A better price than the callback assumed must not disarm the rule: the pool pays more than the
    /// floor the reactive side computed, and the protection still executes.
    function test_betterPriceThanTheCallbackAssumedStillExecutes() public {
        _armAlice();
        _crash();

        (uint256 expectedBefore, ,) = guard.previewFloor(alice);
        uint256 staleFloor = (expectedBefore * 9900) / 10_000; // 1% under the price *before* the improvement

        // the venue improves a little: still under the stop, but now pays more than the stale floor
        alpha_buy(1_000e6); // ~0.43 mWETH bought back: the venue pays a little more
        (, uint256 userFloorNow,) = guard.previewFloor(alice);
        assertGt(userFloorNow, staleFloor);

        vm.prank(proxy);
        guard.protect(reactive, alice, staleFloor, 2_323e18, 1, block.timestamp);

        assertGt(usdc.balanceOf(alice), 0);
        assertGe(usdc.balanceOf(alice), userFloorNow);
        assertEq(guard.balance(alice), 0);
    }

    function test_protect_acceptsExactlyTheUsersFloor() public {
        _armAlice();
        _crash();

        (, uint256 userFloor,) = guard.previewFloor(alice);
        vm.prank(proxy);
        guard.protect(reactive, alice, userFloor, 2_300e18, 1, block.timestamp);

        assertGt(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 0);
    }

    function test_swapFailureKeepsTheRuleAndTheEscrow() public {
        _armAlice();
        _crash();

        // an impossible floor makes the pool revert; the rule survives, the escrow is untouched
        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleAttemptRefused(alice, "SWAP_REVERTED", 0, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, type(uint256).max, 2_300e18, 1, block.timestamp);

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
        guard.protect(reactive, alice, 0, 2_300e18, 1, block.timestamp);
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
        new PositionGuard(IPayable(proxy), reactive, weth, usdc, address(wrong));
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
}
