// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { PulseMath } from "../src/library/PulseMath.sol";

contract PulseMathTest is Test {
    uint256 internal constant USDC_SCALE = 1e12;

    function test_priceWethInUsdc_matchesReserves() public pure {
        // 100,000 USDC + 40 WETH -> 2,500 USDC per WETH, 1e18 scale
        uint256 price = PulseMath.priceWethInUsdc(100_000e6, USDC_SCALE, 40e18);
        assertEq(price, 2_500e18);
    }

    function test_priceWethInUsdc_revertsOnEmptyReserve() public {
        vm.expectRevert(PulseMath.ZeroReserve.selector);
        this.priceOf(0, 40e18);
    }

    function test_priceWethInUsdc_revertsWhenReserveTooLarge() public {
        vm.expectRevert(PulseMath.ReserveTooLarge.selector);
        this.priceOf(1e31, 40e18);
    }

    function priceOf(uint256 usdc, uint256 weth) external pure returns (uint256) {
        return PulseMath.priceWethInUsdc(usdc, USDC_SCALE, weth);
    }

    function test_amountOut_matchesConstantProductFormula() public pure {
        // in=1e18, Rin=40e18, Rout=100_000e6, fee=30bps
        uint256 out = PulseMath.amountOut(1e18, 40e18, 100_000e6, 30);
        // ((1e18 * 9970) * 100_000e6) / (40e18 * 10_000 + 1e18 * 9970)
        uint256 inWithFee = 1e18 * 9970;
        uint256 expected = (inWithFee * 100_000e6) / (40e18 * 10_000 + inWithFee);
        assertEq(out, expected);
        assertGt(out, 2_400e6);
        assertLt(out, 2_500e6);
    }

    function test_amountOut_revertsOnBadFee() public {
        vm.expectRevert(PulseMath.InvalidFee.selector);
        this.outOf(1e18, 40e18, 100_000e6, PulseMath.BPS);
    }

    function outOf(uint256 amountIn, uint256 rIn, uint256 rOut, uint256 fee) external pure returns (uint256) {
        return PulseMath.amountOut(amountIn, rIn, rOut, fee);
    }

    function test_amountOut_monotonicInSize() public pure {
        uint256 a = PulseMath.amountOut(1e18, 40e18, 100_000e6, 30);
        uint256 b = PulseMath.amountOut(2e18, 40e18, 100_000e6, 30);
        assertGt(b, a);
        // strictly sub-linear: twice the input buys less than twice the output
        assertLt(b, a * 2);
    }

    /// @dev Every input the library accepts stays inside the reserve it sells into, at any size.
    function testFuzz_amountOut_neverDrainsReserve(uint96 amountIn, uint64 rin, uint64 rout) public pure {
        uint256 inAmount = uint256(amountIn) + 1;
        uint256 reserveIn = uint256(rin) + 1e6;
        uint256 reserveOut = uint256(rout) + 1e6;
        uint256 out = PulseMath.amountOut(inAmount, reserveIn, reserveOut, 30);
        assertLt(out, reserveOut);
    }

    /// @dev The input is bounded, so no intermediate product can overflow: the library refuses instead.
    function test_amountOut_revertsOnInputAboveTheReserveCeiling() public {
        vm.expectRevert(PulseMath.ReserveTooLarge.selector);
        this.outOf(PulseMath.MAX_RESERVE + 1, 40e18, 100_000e6, 30);
    }

    function test_applySlippage() public pure {
        assertEq(PulseMath.applySlippage(1_000e6, 100), 990e6);
        assertEq(PulseMath.applySlippage(1_000e6, 0), 1_000e6);
    }

    function test_sqrt() public pure {
        assertEq(PulseMath.sqrt(0), 0);
        assertEq(PulseMath.sqrt(1), 1);
        assertEq(PulseMath.sqrt(2), 1);
        assertEq(PulseMath.sqrt(15), 3);
        assertEq(PulseMath.sqrt(16), 4);
        assertEq(PulseMath.sqrt(1e18), 1e9);
    }

    function testFuzz_sqrt_isFloor(uint96 value) public pure {
        uint256 s = PulseMath.sqrt(uint256(value));
        assertLe(s * s, uint256(value));
        assertGt((s + 1) * (s + 1), uint256(value));
    }
}
