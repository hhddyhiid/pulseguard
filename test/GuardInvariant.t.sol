// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test} from "forge-std/Test.sol";
import {TestAsset} from "../src/token/TestAsset.sol";
import {PulsePool} from "../src/amm/PulsePool.sol";
import {PositionGuard} from "../src/guard/PositionGuard.sol";
import {IPayable} from "../src/reactive-lib/interfaces/IPayable.sol";

/// @dev One user, one guard, a handler that can only do what a user and the callback proxy can do.
///      The invariants below are properties of the contract, not of a scripted sequence: the fuzzer
///      chooses the order of funding, arming, market moves, callbacks, cancellations and withdrawals.
contract GuardHandler is Test {
    PositionGuard public guard;
    TestAsset public weth;
    TestAsset public usdc;
    PulsePool public pool;
    /// @dev The witness venue: the handler never moves its price with a crash, but keeps it published, the
    /// way a real second market keeps quoting while the first one is being pushed around.
    PulsePool public beta;

    address payable public proxy;
    address public reactive;
    address public user;
    address public trader;

    uint256 public payouts;
    uint256 public paidOut;
    uint256 public underFloor;
    uint256 public doublePayments;
    uint256 public postExecutionPayments;
    uint256 public cancelled;
    mapping(uint256 nonce => uint256 count) public payoutsPerNonce;

    constructor(
        PositionGuard guard_,
        TestAsset weth_,
        TestAsset usdc_,
        PulsePool pool_,
        PulsePool beta_,
        address payable proxy_,
        address reactive_,
        address user_,
        address trader_
    ) {
        guard = guard_;
        weth = weth_;
        usdc = usdc_;
        pool = pool_;
        beta = beta_;
        proxy = proxy_;
        reactive = reactive_;
        user = user_;
        trader = trader_;
        vm.deal(address(this), 10 ether);
        vm.prank(weth.owner());
        weth.mint(user, 20e18);
        vm.prank(weth.owner());
        weth.mint(trader, 200e18);
        vm.startPrank(user);
        weth.approve(address(guard), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(trader);
        weth.approve(address(pool), type(uint256).max);
        usdc.approve(address(pool), type(uint256).max);
        weth.approve(address(beta), type(uint256).max);
        vm.stopPrank();
    }

    function fund(uint256 amount) external {
        amount = bound(amount, 0, 4e18);
        if (amount == 0) return;
        vm.prank(user);
        try guard.fund(amount) {} catch {}
    }

    function withdraw(uint256 amount) external {
        amount = bound(amount, 1, 8e18);
        vm.prank(user);
        try guard.withdraw(amount) {} catch {}
    }

    function arm(uint256 amount, uint256 stopPrice, uint16 slip, uint256 minAbs) external {
        amount = bound(amount, 1, 4e18);
        uint256 spot = guard.venueSpotPrice();
        if (spot == type(uint256).max || spot == 0) return;
        stopPrice = bound(stopPrice, spot / 4, spot * 2);
        slip = uint16(bound(slip, 1, 2_000));
        minAbs = bound(minAbs, 0, 1e15);
        vm.prank(user);
        try guard.registerRule(amount, stopPrice, slip, minAbs) {} catch {}
    }

    function cancel() external {
        PositionGuard.Rule memory rule = guard.ruleOf(user);
        if (!rule.active) return;
        vm.prank(user);
        try guard.cancelRule() {
            cancelled += 1;
        } catch {}
    }

    /// @dev Pushes the execution venue's price down, the way the recorded origin run did.
    function crash(uint256 wethIn) external {
        wethIn = bound(wethIn, 0, 3e18);
        if (wethIn == 0) return;
        vm.prank(trader);
        try pool.swapExactIn(address(weth), wethIn, 0, trader, block.timestamp + 1 minutes) {} catch {}
    }

    /// @dev Pushes it back up, so a decision taken earlier can become stale before it lands.
    function pump(uint256 usdcIn) external {
        usdcIn = bound(usdcIn, 0, 5_000e6);
        if (usdcIn == 0) return;
        vm.prank(usdc.owner());
        usdc.mint(trader, usdcIn);
        vm.prank(trader);
        try pool.swapExactIn(address(usdc), usdcIn, 0, trader, block.timestamp + 1 minutes) {} catch {}
    }

    function callback(uint256 minOut, uint256 triggerPrice, uint256 attemptId) external {
        PositionGuard.Rule memory rule = guard.ruleOf(user);
        if (rule.nonce == 0) return;
        bool wasExecuted = rule.executed;
        uint256 before = usdc.balanceOf(user);
        minOut = bound(minOut, 0, 1e15);
        triggerPrice = bound(triggerPrice, 0, rule.stopPrice * 2 + 1);
        attemptId = bound(attemptId, 0, 7);

        vm.prank(proxy);
        try guard.protect(
            reactive, user, minOut, triggerPrice, rule.nonce, attemptId, block.timestamp, block.timestamp
        ) {
            uint256 got = usdc.balanceOf(user) - before;
            if (got == 0) return;
            payouts += 1;
            paidOut += got;
            payoutsPerNonce[rule.nonce] += 1;
            if (payoutsPerNonce[rule.nonce] > 1) doublePayments += 1;
            if (wasExecuted) postExecutionPayments += 1;
            // The user's own absolute floor is the one number the guard can never lower.
            if (got < rule.minOutAbsolute) underFloor += 1;
        } catch {}
    }

    function warp(uint256 secondsForward) external {
        vm.warp(block.timestamp + bound(secondsForward, 1, 7 days));
        // Time passing is what makes a witness go quiet. A dust trade on the second venue keeps it published
        // (a real market does this by itself), so the fuzz run explores both the corroborated and the quiet
        // witness instead of ending every rule's life in a permanent refusal.
        uint256 quiet = block.timestamp - beta.lastSyncAt();
        if (quiet > 240 && weth.balanceOf(trader) > 0.02e18) {
            vm.prank(trader);
            try beta.swapExactIn(address(weth), 0.01e18, 0, trader, block.timestamp + 1 minutes) {} catch {}
        }
    }
}

/// @notice Properties that must hold after any sequence of the actions above.
contract GuardInvariantTest is Test {
    TestAsset internal usdc;
    TestAsset internal weth;
    PulsePool internal pool;
    PulsePool internal beta;
    PositionGuard internal guard;
    GuardHandler internal handler;

    address payable internal proxy = payable(makeAddr("callbackProxy"));
    address internal reactive = makeAddr("reactive");
    address internal user = makeAddr("user");
    address internal trader = makeAddr("trader");
    address internal lp = makeAddr("lp");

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

        handler = new GuardHandler(guard, weth, usdc, pool, beta, proxy, reactive, user, trader);
        targetContract(address(handler));
        excludeSender(address(handler));
    }

    /// @dev No WETH may appear from anywhere but the user's deposit, and none may leave except by
    ///      withdrawal or by a protected sale the user armed. Anything else is a hole in the escrow.
    function invariant_escrowEqualsRecordedBalance() public view {
        assertEq(weth.balanceOf(address(guard)), guard.balance(user), "guard WETH != recorded escrow");
    }

    /// @dev Every payout respects the absolute floor the user set at arm time. A compromised reactive
    ///      answer, a stale quote or a manipulated proxy can waste gas, never sell below the user's terms.
    function invariant_neverPaysBelowUserFloor() public view {
        assertEq(handler.underFloor(), 0, "payout below the user's absolute floor");
    }

    /// @dev One decision, one effect: no rule version can ever pay twice, and a rule that already
    ///      executed cannot be made to pay again by a replayed or duplicate callback.
    function invariant_onePayoutPerVersion() public view {
        assertEq(handler.doublePayments(), 0, "a rule version paid twice");
        assertEq(handler.postExecutionPayments(), 0, "payment after the rule executed");
    }

    /// @dev The attempt budget is what bounds an impossible rule. It may never be exceeded, and an
    ///      active rule always has its full amount covered by the escrow it claims.
    function invariant_attemptsAndCoverage() public view {
        PositionGuard.Rule memory rule = guard.ruleOf(user);
        assertLe(rule.attempts, guard.MAX_ATTEMPTS(), "attempt budget exceeded");
        if (rule.active) {
            assertGe(guard.balance(user), rule.amountWeth, "active rule not covered by escrow");
        }
    }

    /// @dev After every protected sale the user's USDC only ever grew by the recorded payouts: the guard
    ///      never pays a third party, and never keeps a cut.
    function invariant_payoutsOnlyToTheOwner() public view {
        assertEq(usdc.balanceOf(address(guard)), 0, "guard retained USDC");
        assertEq(usdc.balanceOf(user), handler.paidOut(), "user USDC != recorded payouts");
    }
}
