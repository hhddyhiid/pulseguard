// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { TestAsset } from "../src/token/TestAsset.sol";
import { PulsePool } from "../src/amm/PulsePool.sol";
import { PulseMath } from "../src/library/PulseMath.sol";

contract PulsePoolTest is Test {
    TestAsset internal usdc;
    TestAsset internal weth;
    PulsePool internal pool;

    address internal lp = makeAddr("lp");
    address internal trader = makeAddr("trader");

    uint256 internal constant USDC_SUPPLY = 1_000_000e6;
    uint256 internal constant WETH_SUPPLY = 1_000e18;

    event Sync(uint256 reserve0, uint256 reserve1, uint256 timestamp);
    event Swap(
        address indexed sender,
        address indexed tokenIn,
        uint256 amountIn,
        uint256 amountOut,
        uint256 reserve0,
        uint256 reserve1,
        uint256 timestamp
    );

    function setUp() public {
        usdc = new TestAsset("Mock USDC", "mUSDC", 6, address(this));
        weth = new TestAsset("Mock WETH", "mWETH", 18, address(this));
        pool = new PulsePool(address(usdc), address(weth), 30);

        usdc.mint(lp, 500_000e6);
        weth.mint(lp, 500e18);
        usdc.mint(trader, 100_000e6);
        weth.mint(trader, 100e18);

        vm.startPrank(lp);
        usdc.approve(address(pool), type(uint256).max);
        weth.approve(address(pool), type(uint256).max);
        pool.addLiquidity(100_000e6, 40e18, 0, block.timestamp + 1 hours);
        vm.stopPrank();

        vm.startPrank(trader);
        usdc.approve(address(pool), type(uint256).max);
        weth.approve(address(pool), type(uint256).max);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------------------------
    // Liquidity
    // -------------------------------------------------------------------------------------------

    function test_firstLiquidity_locksMinimum() public view {
        assertEq(pool.reserve0(), 100_000e6);
        assertEq(pool.reserve1(), 40e18);
        assertEq(pool.balanceOf(address(0xdEaD)), pool.MINIMUM_LIQUIDITY());
        assertGt(pool.totalSupply(), 0);
    }

    function test_addLiquidity_proportionalShares() public {
        uint256 supplyBefore = pool.totalSupply();

        vm.startPrank(lp);
        uint256 shares = pool.addLiquidity(10_000e6, 4e18, 0, block.timestamp + 1 hours);
        vm.stopPrank();

        assertEq(shares, (10_000e6 * supplyBefore) / 100_000e6);
        assertEq(pool.reserve0(), 110_000e6);
        assertEq(pool.reserve1(), 44e18);
        assertEq(pool.totalSupply(), supplyBefore + shares);
    }

    function test_addLiquidity_revertsBelowMinShares() public {
        vm.startPrank(lp);
        vm.expectRevert(PulsePool.InsufficientLiquidityMinted.selector);
        pool.addLiquidity(10_000e6, 4e18, type(uint256).max, block.timestamp + 1 hours);
        vm.stopPrank();
    }

    function test_removeLiquidity_returnsProportional() public {
        uint256 shares = pool.balanceOf(lp) / 2;
        uint256 usdcBefore = usdc.balanceOf(lp);
        uint256 wethBefore = weth.balanceOf(lp);

        vm.prank(lp);
        (uint256 amount0, uint256 amount1) = pool.removeLiquidity(shares, 0, 0, block.timestamp + 1 hours);

        assertEq(usdc.balanceOf(lp) - usdcBefore, amount0);
        assertEq(weth.balanceOf(lp) - wethBefore, amount1);
        assertEq(pool.reserve0(), 100_000e6 - amount0);
        assertEq(pool.reserve1(), 40e18 - amount1);
    }

    function test_removeLiquidity_revertsOnSlippage() public {
        uint256 shares = pool.balanceOf(lp) / 2;
        vm.prank(lp);
        vm.expectRevert();
        pool.removeLiquidity(shares, type(uint256).max, type(uint256).max, block.timestamp + 1 hours);
    }

    function test_removeLiquidity_revertsAboveBalance() public {
        uint256 everyShare = pool.totalSupply();
        vm.startPrank(lp);
        vm.expectRevert();
        pool.removeLiquidity(everyShare, 0, 0, block.timestamp + 1 hours);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------------------------
    // Swaps
    // -------------------------------------------------------------------------------------------

    function test_swap_emitsSyncAndSwapWithPostTradeReserves() public {
        uint256 expected = pool.quoteOut(address(weth), 1e18);

        vm.expectEmit(true, true, false, true, address(pool));
        emit Swap(trader, address(weth), 1e18, expected, 100_000e6 - expected, 41e18, block.timestamp);
        vm.expectEmit(false, false, false, true, address(pool));
        emit Sync(100_000e6 - expected, 41e18, block.timestamp);

        vm.prank(trader);
        uint256 out = pool.swapExactIn(address(weth), 1e18, 0, trader, block.timestamp + 1 hours);

        assertEq(out, expected);
        assertEq(pool.reserve0(), 100_000e6 - expected);
        assertEq(pool.reserve1(), 41e18);
        assertEq(usdc.balanceOf(trader), 100_000e6 + expected);
        assertEq(weth.balanceOf(trader), 99e18);
    }

    function test_swap_movesPrice() public {
        uint256 priceBefore = PulseMath.priceWethInUsdc(pool.reserve0(), 1e12, pool.reserve1());
        vm.prank(trader);
        pool.swapExactIn(address(weth), 1.5e18, 0, trader, block.timestamp + 1 hours);
        uint256 priceAfter = PulseMath.priceWethInUsdc(pool.reserve0(), 1e12, pool.reserve1());
        assertLt(priceAfter, priceBefore);
        // ~7% drop for a 1.5 WETH sell into a 40 WETH pool
        assertApproxEqRel(priceAfter, 2_323e18, 0.01e18);
    }

    function test_swap_revertsOnSlippage() public {
        vm.prank(trader);
        vm.expectRevert();
        pool.swapExactIn(address(weth), 1e18, 2_500e6, trader, block.timestamp + 1 hours);
    }

    function test_swap_revertsOnExpiredDeadline() public {
        vm.warp(1_000_000);
        vm.prank(trader);
        vm.expectRevert();
        pool.swapExactIn(address(weth), 1e18, 0, trader, block.timestamp - 1);
    }

    function test_swap_revertsOnZeroAmount() public {
        vm.prank(trader);
        vm.expectRevert(PulsePool.ZeroAmount.selector);
        pool.swapExactIn(address(weth), 0, 0, trader, block.timestamp + 1 hours);
    }

    function test_swap_revertsOnUnknownToken() public {
        vm.prank(trader);
        vm.expectRevert(PulsePool.ZeroAddress.selector);
        pool.swapExactIn(address(0xdead), 1e18, 0, trader, block.timestamp + 1 hours);
    }

    function testFuzz_swap_neverDecreasesK(uint96 wethIn) public {
        uint256 amountIn = bound(uint256(wethIn), 1e12, 90e18);
        uint256 kBefore = pool.reserve0() * pool.reserve1();
        vm.prank(trader);
        pool.swapExactIn(address(weth), amountIn, 0, trader, block.timestamp + 1 hours);
        uint256 kAfter = pool.reserve0() * pool.reserve1();
        assertGe(kAfter, kBefore);
    }

    function testFuzz_swap_neverRemovesMoreThanReserve(uint96 usdcIn) public {
        uint256 amountIn = bound(uint256(usdcIn), 1e3, 99_000e6);
        uint256 reserve1Before = pool.reserve1();
        vm.prank(trader);
        uint256 out = pool.swapExactIn(address(usdc), amountIn, 0, trader, block.timestamp + 1 hours);
        assertLt(out, reserve1Before);
    }
}
