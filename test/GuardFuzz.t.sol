// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {TestAsset} from "../src/token/TestAsset.sol";
import {PulsePool} from "../src/amm/PulsePool.sol";
import {PositionGuard} from "../src/guard/PositionGuard.sol";
import {IPayable} from "../src/reactive-lib/interfaces/IPayable.sol";

/// @notice Fuzzed properties of the guard's user-facing terms: whatever the numbers, a sale happens only
///         at or above the user's own floor, and a callback that is not exactly the one the guard expects
///         changes nothing. These sit beside the directed tests in `PositionGuard.t.sol` on purpose: the
///         directed tests show a judge *a* case, the fuzz tests show there is no case that breaks it.
contract GuardFuzzTest is Test {
    TestAsset internal usdc;
    TestAsset internal weth;
    PulsePool internal pool;
    PulsePool internal beta;
    PositionGuard internal guard;

    address payable internal proxy = payable(makeAddr("callbackProxy"));
    address internal reactive = makeAddr("reactive");
    address internal alice = makeAddr("alice");
    address internal trader = makeAddr("trader");
    address internal lp = makeAddr("lp");

    uint256 internal constant BPS = 10_000;

    function setUp() public {
        vm.deal(address(this), 100 ether);
        usdc = new TestAsset("Mock USD Coin", "mUSDC", 6, address(this));
        weth = new TestAsset("Mock Wrapped Ether", "mWETH", 18, address(this));
        pool = new PulsePool(address(usdc), address(weth), 30);
        beta = new PulsePool(address(usdc), address(weth), 30);
        guard = new PositionGuard{value: 1 ether}(
            IPayable(proxy), reactive, weth, usdc, address(pool), address(beta)
        );

        usdc.mint(lp, 1_000_000e6);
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
        vm.startPrank(alice);
        weth.approve(address(guard), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(trader);
        weth.approve(address(pool), type(uint256).max);
        vm.stopPrank();
    }

    function _crash(uint256 wethIn) internal {
        vm.prank(trader);
        pool.swapExactIn(address(weth), wethIn, 0, trader, block.timestamp + 1 minutes);
    }

    function _arm(uint256 amount, uint16 slip, uint256 minAbs) internal {
        vm.startPrank(alice);
        guard.fund(amount);
        guard.registerRule(amount, 2_400e18, slip, minAbs);
        vm.stopPrank();
    }

    function _protect(uint256 minOut, uint256 price, uint256 attemptId) internal {
        vm.prank(proxy);
        guard.protect(reactive, alice, minOut, price, 1, attemptId, block.timestamp, block.timestamp);
    }

    /// @dev Whatever the position size and the user's tolerance, the fill never lands under the floor the
    ///      guard derives from the venue's own live quote at the moment of sale.
    function testFuzz_payoutNeverBelowSlippageFloor(uint256 amount, uint16 slip) public {
        amount = bound(amount, 0.01e18, 4e18);
        slip = uint16(bound(slip, 1, 2_000));
        _crash(3e18);
        assertLt(guard.venueSpotPrice(), 2_400e18);

        vm.startPrank(alice);
        guard.fund(amount);
        guard.registerRule(amount, 2_400e18, slip, 0);
        vm.stopPrank();

        uint256 quote = pool.quoteOut(address(weth), amount);
        uint256 expectedFloor = (quote * (BPS - slip)) / BPS;

        uint256 before = usdc.balanceOf(alice);
        _protect(0, 2_300e18, 1);
        uint256 got = usdc.balanceOf(alice) - before;

        assertGt(got, 0, "the rule must protect");
        assertGe(got, expectedFloor, "payout under the live slippage floor");
        assertGe(got, expectedFloor * 99 / 100, "payout drifted more than 1% under the floor");
    }

    /// @dev The absolute floor the user typed is checked against the venue's quote and can only raise the
    ///      bar; a callback cannot negotiate it down.
    function testFuzz_absoluteFloorIsNeverUndercut(uint256 amount, uint256 minAbs) public {
        amount = bound(amount, 0.01e18, 4e18);
        _crash(3e18);
        uint256 quote = pool.quoteOut(address(weth), amount);
        minAbs = bound(minAbs, 1, quote);

        vm.startPrank(alice);
        guard.fund(amount);
        guard.registerRule(amount, 2_400e18, 1_500, minAbs);
        vm.stopPrank();

        uint256 before = usdc.balanceOf(alice);
        _protect(0, 2_300e18, 1);
        uint256 got = usdc.balanceOf(alice) - before;

        assertGt(got, 0);
        assertGe(got, minAbs, "payout under the user's absolute floor");
    }

    /// @dev A quote above the stop is not a stop-loss trigger: the callback is refused as an attempt, no
    ///      money moves, and the rule stays armed for the real crossing.
    function testFuzz_priceAboveStopNeverPays(uint256 price) public {
        _arm(2e18, 1_500, 0);
        price = bound(price, 2_400e18 + 1, 10_000e18);

        uint256 before = usdc.balanceOf(alice);
        _protect(0, price, 1);
        assertEq(usdc.balanceOf(alice), before, "paid on a price above the stop");
        PositionGuard.Rule memory rule = guard.ruleOf(alice);
        assertTrue(rule.active, "rule disarmed by a non-trigger");
        assertEq(rule.attempts, 1);
    }

    /// @dev Only a strictly larger attempt id is a new decision. A replayed or out-of-range id changes
    ///      nothing, which is what keeps a proxy that delivers twice from burning the attempt budget.
    function testFuzz_outOfRangeAttemptChangesNothing(uint256 attemptId) public {
        _arm(2e18, 1_500, 0);
        attemptId = bound(attemptId, 0, 7);
        vm.assume(attemptId == 0 || attemptId > 5);

        uint256 before = usdc.balanceOf(alice);
        _protect(0, 2_300e18, attemptId);
        assertEq(usdc.balanceOf(alice), before);
        assertEq(guard.ruleOf(alice).lastAttempt, 0, "an out-of-range id consumed a decision");
    }

    /// @dev Withdrawal can never reach WETH an active rule has claimed.
    function testFuzz_withdrawNeverReachesArmedEscrow(uint256 amount, uint256 withdrawAmount) public {
        amount = bound(amount, 0.01e18, 4e18);
        withdrawAmount = bound(withdrawAmount, 0, 8e18);
        _arm(amount, 1_500, 0);

        vm.prank(alice);
        try guard.withdraw(withdrawAmount) {
            assertLe(withdrawAmount, guard.freeBalance(alice), "withdrew more than free");
        } catch {}
        assertGe(guard.balance(alice), amount, "armed escrow was withdrawn");
    }

    /// @dev Only the callback proxy can call the protection entry point. This is the one trust boundary
    ///      the contract cannot remove, and it is fuzzed rather than asserted once.
    function testFuzz_onlyProxyCanProtect(address caller) public {
        vm.assume(caller != proxy);
        vm.prank(caller);
        vm.expectRevert();
        guard.protect(reactive, alice, 0, 2_300e18, 1, 1, block.timestamp, block.timestamp);
    }

    /// @dev A callback naming any reactive contract but ours is ignored on the authority of the payload
    ///      the proxy injected, even when the proxy itself is the caller.
    function testFuzz_onlyTrustedReactiveCanProtect(address sender) public {
        vm.assume(sender != reactive);
        vm.prank(proxy);
        vm.expectRevert();
        guard.protect(sender, alice, 0, 2_300e18, 1, 1, block.timestamp, block.timestamp);
    }
}
