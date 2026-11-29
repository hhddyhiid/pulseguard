// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title ITestAsset
/// @notice The slice of ERC-20 that the guard and the pool actually use.
interface ITestAsset {
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account_) external view returns (uint256);
    function allowance(address owner_, address spender_) external view returns (uint256);
    function transfer(address to_, uint256 amount_) external returns (bool);
    function approve(address spender_, uint256 amount_) external returns (bool);
    function transferFrom(address from_, address to_, uint256 amount_) external returns (bool);
}
