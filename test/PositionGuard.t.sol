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

    event RuleRegistered(address indexed user, uint256 amountWeth, uint256 stopPrice, uint256 nonce, uint256 timestamp);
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

    function setUp() public {
        vm.deal(address(this), 10 ether);

        usdc = new TestAsset("Mock USDC", "mUSDC", 6, address(this));
        weth = new TestAsset("Mock WETH", "mWETH", 18, address(this));
        pool = new PulsePool(address(usdc), address(weth), 30);

        guard = new PositionGuard{ value: 1 ether }(IPayable(proxy), reactive, weth, usdc);

        usdc.mint(lp, 500_000e6);
        weth.mint(lp, 500e18);
        vm.startPrank(lp);
        usdc.approve(address(pool), type(uint256).max);
        weth.approve(address(pool), type(uint256).max);
        pool.addLiquidity(200_000e6, 80e18, 0, block.timestamp + 1 hours);
        vm.stopPrank();

        guard.setPool(address(pool));

        weth.mint(alice, 10e18);
        usdc.mint(alice, 0);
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
        emit RuleRegistered(alice, 2e18, 2_400e18, 1, block.timestamp);
        guard.registerRule(2e18, 2_400e18);
        vm.stopPrank();

        assertEq(guard.freeBalance(alice), 0);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active);
        assertFalse(rule.executed);
        assertEq(rule.amountWeth, 2e18);
        assertEq(rule.stopPrice, 2_400e18);
    }

    function test_registerRule_revertsAboveFreeBalance() public {
        vm.startPrank(alice);
        guard.fund(1e18);
        vm.expectRevert();
        guard.registerRule(2e18, 2_400e18);
        vm.stopPrank();
    }

    function test_registerRule_revertsWhenAlreadyActive() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(1e18, 2_400e18);
        vm.expectRevert(PositionGuard.RuleActive.selector);
        guard.registerRule(1e18, 2_400e18);
        vm.stopPrank();
    }

    function test_registerRule_revertsOnZeroStop() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        vm.expectRevert(PositionGuard.InvalidStopPrice.selector);
        guard.registerRule(1e18, 0);
        vm.stopPrank();
    }

    function test_cancelRule_freesThePosition() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(2e18, 2_400e18);
        guard.cancelRule();
        vm.stopPrank();

        assertEq(guard.freeBalance(alice), 2e18);
        assertFalse(guard.ruleOf(alice).active);
    }

    function test_withdraw_revertsWhileRuleHoldsFunds() public {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(2e18, 2_400e18);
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
        guard.protect(reactive, alice, 0, 2_300e18, 1);
    }

    function test_protect_revertsForUnexpectedReactiveContract() public {
        _armAlice();
        vm.prank(proxy);
        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("CallbackNotAuthorized(address,address)")), bob, reactive));
        guard.protect(bob, alice, 0, 2_300e18, 1);
    }

    // -------------------------------------------------------------------------------------------
    // Protection
    // -------------------------------------------------------------------------------------------

    function test_protect_swapsAndPaysTheUser() public {
        _armAlice();
        uint256 expected = pool.quoteOut(address(weth), 2e18);
        uint256 minOut = (expected * 9900) / 10_000;

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleProtected(alice, 2e18, expected, 2_300e18, minOut, 1, block.timestamp);

        vm.prank(proxy);
        guard.protect(reactive, alice, minOut, 2_300e18, 1);

        assertEq(usdc.balanceOf(alice), expected);
        assertEq(guard.balance(alice), 0);
        assertEq(pool.reserve1(), 82e18);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertFalse(rule.active);
        assertTrue(rule.executed);
    }

    /// @dev A callback queued for an older rule must not execute the rule the user armed afterwards.
    function test_protect_rejectsCallbackForAnOlderRuleVersion() public {
        _armAlice(); // nonce 1

        vm.prank(alice);
        guard.cancelRule(); // nonce 2
        vm.prank(alice);
        guard.registerRule(2e18, 3_000e18); // nonce 3, a different stop
        uint256 nonceNow = guard.ruleOf(alice).nonce;
        assertEq(nonceNow, 3);

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleFailed(alice, 0, "STALE_RULE", 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_300e18, 1); // the stale authorisation

        assertEq(guard.balance(alice), 2e18); // nothing sold
        assertEq(usdc.balanceOf(alice), 0);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active);
        assertEq(rule.stopPrice, 3_000e18);

        // the current version still executes normally
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 3_000e18, nonceNow);
        assertGt(usdc.balanceOf(alice), 0);
        assertEq(guard.balance(alice), 0);
    }

    function test_protect_emitsRuleFailedWhenNoActiveRule() public {
        vm.prank(alice);
        guard.fund(2e18);

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleFailed(alice, 0, "NO_ACTIVE_RULE", 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, 0, 2_300e18, 1);

        assertEq(guard.balance(alice), 2e18);
    }

    function test_protect_emitsRuleFailedOnSlippageAndKeepsFunds() public {
        _armAlice();

        vm.expectEmit(true, false, false, true, address(guard));
        emit RuleFailed(alice, 2e18, "SWAP_REVERTED", 1, block.timestamp);
        vm.prank(proxy);
        guard.protect(reactive, alice, type(uint256).max, 2_300e18, 1);

        assertEq(guard.balance(alice), 2e18);
        assertEq(guard.freeBalance(alice), 2e18);
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertFalse(rule.active);
        assertFalse(rule.executed);
    }

    function test_protect_revertsWhenPaused() public {
        _armAlice();
        guard.pause();
        vm.prank(proxy);
        vm.expectRevert(PositionGuard.Paused.selector);
        guard.protect(reactive, alice, 0, 2_300e18, 1);
    }

    function test_pauseBlocksNewRules() public {
        vm.prank(alice);
        guard.fund(2e18);
        guard.pause();

        vm.prank(alice);
        vm.expectRevert(PositionGuard.Paused.selector);
        guard.registerRule(2e18, 2_400e18);
    }

    function test_setPool_onlyOnce() public {
        vm.expectRevert(PositionGuard.PoolAlreadySet.selector);
        guard.setPool(address(0xBEEF));
    }

    function _armAlice() internal {
        vm.startPrank(alice);
        guard.fund(2e18);
        guard.registerRule(2e18, 2_400e18);
        vm.stopPrank();
    }
}
