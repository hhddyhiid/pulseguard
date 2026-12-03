// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title IPulsePool
/// @notice The venue interface the guard trades against and the reactive contract mirrors.
interface IPulsePool {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function feeBps() external view returns (uint16);
    function reserve0() external view returns (uint256);
    function reserve1() external view returns (uint256);

    function getReserves() external view returns (uint256 reserve0_, uint256 reserve1_);

    /// @notice When this venue last published a price (the chain clock of its last reserve change).
    /// @dev A venue that cannot answer this cannot act as a witness at delivery time: a quote with no
    ///      publication time is as likely to be a week old as a second old. Uniswap V2 pairs answer through
    ///      `getReserves()`'s third word (`blockTimestampLast`) instead, so both shapes are accepted.
    function lastSyncAt() external view returns (uint64 timestamp_);

    function quoteOut(address tokenIn_, uint256 amountIn_) external view returns (uint256 amountOut_);

    function swapExactIn(
        address tokenIn_,
        uint256 amountIn_,
        uint256 minOut_,
        address to_,
        uint256 deadline_
    ) external returns (uint256 amountOut_);
}
