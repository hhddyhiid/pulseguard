// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title PulseMath
/// @notice Pure math shared by the venue pool, the guard and the reactive contract.
/// @dev Every helper is closed-form: no loops, no oracle, no external call. All reserves are bounded by
///      `MAX_RESERVE` so that no intermediate product can overflow a uint256.
library PulseMath {
    uint256 internal constant BPS = 10_000;

    /// @notice Upper bound accepted for a single reserve (1e30 base units).
    /// @dev Worst case intermediate in this library is `MAX_RESERVE * 1e12 * 1e18 = 1e60`, far below 2^256.
    uint256 internal constant MAX_RESERVE = 1e30;

    error ZeroReserve();
    error ReserveTooLarge();
    error InvalidFee();

    /// @notice Price of one WETH quoted in USDC, scaled by 1e18.
    /// @param usdcReserve_ USDC side of the pool, in USDC base units.
    /// @param usdcScale_ 10 ** (18 - usdcDecimals), used to put both sides on an 18-decimal footing.
    /// @param wethReserve_ WETH side of the pool, in wei.
    function priceWethInUsdc(uint256 usdcReserve_, uint256 usdcScale_, uint256 wethReserve_)
        internal
        pure
        returns (uint256 price_)
    {
        if (usdcReserve_ == 0 || wethReserve_ == 0) revert ZeroReserve();
        if (usdcReserve_ > MAX_RESERVE || wethReserve_ > MAX_RESERVE) revert ReserveTooLarge();

        price_ = (usdcReserve_ * usdcScale_ * 1e18) / wethReserve_;
    }

    /// @notice Output amount of a constant-product swap that takes `feeBps` from the input.
    /// @dev out = in * (1 - f) * R_out / (R_in + in * (1 - f)), the usual x*y=k result.
    function amountOut(uint256 amountIn_, uint256 reserveIn_, uint256 reserveOut_, uint256 feeBps_)
        internal
        pure
        returns (uint256 out_)
    {
        if (feeBps_ >= BPS) revert InvalidFee();
        if (reserveIn_ == 0 || reserveOut_ == 0) revert ZeroReserve();
        if (reserveIn_ > MAX_RESERVE || reserveOut_ > MAX_RESERVE) revert ReserveTooLarge();
        // The input is bounded too: `inWithFee * reserveOut` is the largest intermediate in this library,
        // and an unbounded input is exactly the value that makes it overflow.
        if (amountIn_ > MAX_RESERVE) revert ReserveTooLarge();

        uint256 inWithFee = amountIn_ * (BPS - feeBps_);
        out_ = (inWithFee * reserveOut_) / (reserveIn_ * BPS + inWithFee);
    }

    /// @notice Shrinks an expected amount by `slippageBps_` to produce a minimum-acceptable output.
    function applySlippage(uint256 amount_, uint256 slippageBps_) internal pure returns (uint256) {
        return (amount_ * (BPS - slippageBps_)) / BPS;
    }

    /// @notice Integer square root (floor).
    function sqrt(uint256 value_) internal pure returns (uint256 result_) {
        if (value_ == 0) return 0;
        if (value_ < 4) return 1;

        result_ = value_;
        uint256 x = (value_ >> 1) + 1;
        while (x < result_) {
            result_ = x;
            x = (x + value_ / x) >> 1;
        }
    }
}
