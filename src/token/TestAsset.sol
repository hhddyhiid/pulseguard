// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ITestAsset } from "../interfaces/ITestAsset.sol";

/// @title TestAsset
/// @notice Minimal, dependency-free ERC-20 used for the two demo assets on a testnet.
/// @dev Testnet only: the deployer keeps the mint right and there is no supply cap.
contract TestAsset is ITestAsset {
    error NotOwner(address caller_);
    error ZeroAddress();
    error InsufficientBalance(address owner_, uint256 balance_, uint256 needed_);
    error InsufficientAllowance(address owner_, uint256 allowance_, uint256 needed_);

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    string private _name;
    string private _symbol;
    uint8 private immutable _decimals;

    address public owner;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    constructor(string memory name_, string memory symbol_, uint8 decimals_, address owner_) {
        if (owner_ == address(0)) revert ZeroAddress();
        _name = name_;
        _symbol = symbol_;
        _decimals = decimals_;
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);
    }

    function name() external view returns (string memory) {
        return _name;
    }

    function symbol() external view returns (string memory) {
        return _symbol;
    }

    function decimals() external view returns (uint8) {
        return _decimals;
    }

    /// @notice Testnet faucet helper: the deployer mints supply to any address.
    function mint(address to_, uint256 amount_) external onlyOwner {
        if (to_ == address(0)) revert ZeroAddress();
        totalSupply += amount_;
        balanceOf[to_] += amount_;
        emit Transfer(address(0), to_, amount_);
    }

    function transferOwnership(address newOwner_) external onlyOwner {
        if (newOwner_ == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner_);
        owner = newOwner_;
    }

    function approve(address spender_, uint256 amount_) external returns (bool) {
        allowance[msg.sender][spender_] = amount_;
        emit Approval(msg.sender, spender_, amount_);
        return true;
    }

    function transfer(address to_, uint256 amount_) external returns (bool) {
        _transfer(msg.sender, to_, amount_);
        return true;
    }

    function transferFrom(address from_, address to_, uint256 amount_) external returns (bool) {
        uint256 allowed = allowance[from_][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < amount_) revert InsufficientAllowance(from_, allowed, amount_);
            allowance[from_][msg.sender] = allowed - amount_;
        }
        _transfer(from_, to_, amount_);
        return true;
    }

    function _transfer(address from_, address to_, uint256 amount_) private {
        if (to_ == address(0)) revert ZeroAddress();
        uint256 balance = balanceOf[from_];
        if (balance < amount_) revert InsufficientBalance(from_, balance, amount_);
        unchecked {
            balanceOf[from_] = balance - amount_;
            balanceOf[to_] += amount_;
        }
        emit Transfer(from_, to_, amount_);
    }
}
