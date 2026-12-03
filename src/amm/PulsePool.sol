// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ITestAsset } from "../interfaces/ITestAsset.sol";
import { IPulsePool } from "../interfaces/IPulsePool.sol";
import { PulseMath } from "../library/PulseMath.sol";

/// @title PulsePool
/// @notice A small constant-product venue (x*y=k, 0.30% fee) that publishes every reserve change.
/// @dev The pool exists so the demo has a real price discovery venue: trades move the price, the pool emits
///      `Sync`/`Swap` carrying the post-trade reserves, and the reactive contract mirrors those numbers.
contract PulsePool is IPulsePool {
    error ZeroAddress();
    error ZeroAmount();
    error IdenticalTokens();
    error Expired(uint256 deadline);
    error SlippageExceeded(uint256 amountOut, uint256 minOut);
    error InsufficientLiquidityMinted();
    error InsufficientLiquidityBurned();
    error ZeroOutput();
    error InsufficientShares(uint256 shares, uint256 balance);
    error TransferFailed();
    error Reentrancy();
    error ReserveTooLarge();
    error DeadlineTooFar();

    /// @notice Emitted on every reserve change together with the chain clock that produced it.
    event Sync(uint256 reserve0, uint256 reserve1, uint256 timestamp);

    /// @notice Emitted for every trade; `data` carries the post-trade reserves so an observer needs one log.
    event Swap(
        address indexed sender,
        address indexed tokenIn,
        uint256 amountIn,
        uint256 amountOut,
        uint256 reserve0,
        uint256 reserve1,
        uint256 timestamp
    );

    event LiquidityAdded(
        address indexed provider, uint256 amount0, uint256 amount1, uint256 shares, uint256 reserve0, uint256 reserve1
    );
    event LiquidityRemoved(
        address indexed provider, uint256 amount0, uint256 amount1, uint256 shares, uint256 reserve0, uint256 reserve1
    );

    uint256 public constant MINIMUM_LIQUIDITY = 1_000;
    uint256 public constant MAX_DEADLINE_WINDOW = 1 hours;

    /// @notice LP shares are tracked internally: this venue never needs a separate LP token.
    string public constant name = "PulsePool LP";
    string public constant symbol = "PULSE-LP";
    uint8 public constant decimals = 18;

    address public immutable override token0;
    address public immutable override token1;
    uint16 public immutable override feeBps;

    uint256 public override reserve0;
    uint256 public override reserve1;
    /// @notice When this pool last published a price, in the chain's own clock.
    /// @dev The venue's testimony at delivery time: a comparison quote that nobody has refreshed for minutes
    ///      is a weaker witness than one published seconds ago, and the destination chain can only tell the
    ///      difference if the pool says *when* it last quoted. Every reserve change stamps it.
    uint64 public override lastSyncAt;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;

    uint256 private _lock = 1;

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;
        _;
        _lock = 1;
    }

    constructor(address token0_, address token1_, uint16 feeBps_) {
        if (token0_ == address(0) || token1_ == address(0)) revert ZeroAddress();
        if (token0_ == token1_) revert IdenticalTokens();
        if (feeBps_ >= PulseMath.BPS) revert PulseMath.InvalidFee();
        token0 = token0_;
        token1 = token1_;
        feeBps = feeBps_;
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    function getReserves() external view override returns (uint256, uint256) {
        return (reserve0, reserve1);
    }

    /// @notice How much `tokenOut` a swap of `amountIn_` would return right now.
    function quoteOut(address tokenIn_, uint256 amountIn_) public view override returns (uint256) {
        (uint256 reserveIn, uint256 reserveOut) = _sides(tokenIn_);
        return PulseMath.amountOut(amountIn_, reserveIn, reserveOut, feeBps);
    }

    // ---------------------------------------------------------------------------------------------
    // Liquidity
    // ---------------------------------------------------------------------------------------------

    /// @notice Deposits both assets proportionally and mints LP shares.
    function addLiquidity(uint256 amount0Desired_, uint256 amount1Desired_, uint256 minShares_, uint256 deadline_)
        external
        nonReentrant
        returns (uint256 shares_)
    {
        _checkDeadline(deadline_);
        if (amount0Desired_ == 0 || amount1Desired_ == 0) revert ZeroAmount();

        uint256 _totalSupply = totalSupply;
        uint256 amount0;
        uint256 amount1;

        if (_totalSupply == 0) {
            uint256 liquidity = PulseMath.sqrt(amount0Desired_ * amount1Desired_);
            if (liquidity <= MINIMUM_LIQUIDITY) revert InsufficientLiquidityMinted();
            shares_ = liquidity - MINIMUM_LIQUIDITY;
            // The locked minimum is part of the supply from the first mint on.
            balanceOf[address(0xdEaD)] = MINIMUM_LIQUIDITY;
            _totalSupply = MINIMUM_LIQUIDITY;
            amount0 = amount0Desired_;
            amount1 = amount1Desired_;
        } else {
            uint256 shares0 = (amount0Desired_ * _totalSupply) / reserve0;
            uint256 shares1 = (amount1Desired_ * _totalSupply) / reserve1;
            shares_ = shares0 < shares1 ? shares0 : shares1;
            if (shares_ == 0) revert InsufficientLiquidityMinted();
            // Round the pulled amounts up so the pool is never left short.
            amount0 = _ceilDiv(shares_ * reserve0, _totalSupply);
            amount1 = _ceilDiv(shares_ * reserve1, _totalSupply);
        }
        if (shares_ < minShares_) revert InsufficientLiquidityMinted();

        _safeTransferFrom(token0, msg.sender, address(this), amount0);
        _safeTransferFrom(token1, msg.sender, address(this), amount1);

        totalSupply = _totalSupply + shares_;
        balanceOf[msg.sender] += shares_;

        reserve0 += amount0;
        reserve1 += amount1;
        // The trading path bounds the input reserve; liquidity has to respect the same ceiling or it can
        // push the pool into a state where a later swap reverts on arithmetic it cannot influence.
        if (reserve0 > PulseMath.MAX_RESERVE || reserve1 > PulseMath.MAX_RESERVE) revert ReserveTooLarge();

        lastSyncAt = uint64(block.timestamp);
        emit LiquidityAdded(msg.sender, amount0, amount1, shares_, reserve0, reserve1);
        emit Sync(reserve0, reserve1, block.timestamp);
    }

    /// @notice Burns LP shares and returns both assets proportionally.
    function removeLiquidity(uint256 shares_, uint256 min0_, uint256 min1_, uint256 deadline_)
        external
        nonReentrant
        returns (uint256 amount0, uint256 amount1)
    {
        _checkDeadline(deadline_);
        uint256 holderBalance = balanceOf[msg.sender];
        if (holderBalance < shares_) revert InsufficientShares(shares_, holderBalance);

        uint256 _totalSupply = totalSupply;
        amount0 = (shares_ * reserve0) / _totalSupply;
        amount1 = (shares_ * reserve1) / _totalSupply;
        if (amount0 == 0 || amount1 == 0) revert InsufficientLiquidityBurned();
        if (amount0 < min0_ || amount1 < min1_) revert SlippageExceeded(amount0, min0_);

        balanceOf[msg.sender] = holderBalance - shares_;
        totalSupply = _totalSupply - shares_;
        reserve0 -= amount0;
        reserve1 -= amount1;

        _safeTransfer(token0, msg.sender, amount0);
        _safeTransfer(token1, msg.sender, amount1);

        lastSyncAt = uint64(block.timestamp);
        emit LiquidityRemoved(msg.sender, amount0, amount1, shares_, reserve0, reserve1);
        emit Sync(reserve0, reserve1, block.timestamp);
    }

    // ---------------------------------------------------------------------------------------------
    // Trading
    // ---------------------------------------------------------------------------------------------

    /// @notice Sells exactly `amountIn_` of `tokenIn_` for the other asset.
    function swapExactIn(address tokenIn_, uint256 amountIn_, uint256 minOut_, address to_, uint256 deadline_)
        external
        override
        nonReentrant
        returns (uint256 amountOut_)
    {
        _checkDeadline(deadline_);
        if (amountIn_ == 0) revert ZeroAmount();
        if (to_ == address(0)) revert ZeroAddress();

        (uint256 reserveIn, uint256 reserveOut) = _sides(tokenIn_);
        amountOut_ = PulseMath.amountOut(amountIn_, reserveIn, reserveOut, feeBps);
        if (amountOut_ == 0) revert ZeroOutput();
        if (amountOut_ < minOut_) revert SlippageExceeded(amountOut_, minOut_);

        address tokenOut = tokenIn_ == token0 ? token1 : token0;
        _safeTransferFrom(tokenIn_, msg.sender, address(this), amountIn_);
        _safeTransfer(tokenOut, to_, amountOut_);

        uint256 newReserveIn = reserveIn + amountIn_;
        uint256 newReserveOut = reserveOut - amountOut_;
        if (newReserveIn > PulseMath.MAX_RESERVE) revert ReserveTooLarge();

        if (tokenIn_ == token0) {
            reserve0 = newReserveIn;
            reserve1 = newReserveOut;
        } else {
            reserve0 = newReserveOut;
            reserve1 = newReserveIn;
        }

        lastSyncAt = uint64(block.timestamp);
        emit Swap(msg.sender, tokenIn_, amountIn_, amountOut_, reserve0, reserve1, block.timestamp);
        emit Sync(reserve0, reserve1, block.timestamp);
    }

    // ---------------------------------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------------------------------

    function _checkDeadline(uint256 deadline_) private view {
        if (block.timestamp > deadline_) revert Expired(deadline_);
        if (deadline_ > block.timestamp + MAX_DEADLINE_WINDOW) revert DeadlineTooFar();
    }

    function _sides(address tokenIn_) private view returns (uint256 reserveIn, uint256 reserveOut) {
        if (tokenIn_ == token0) return (reserve0, reserve1);
        if (tokenIn_ == token1) return (reserve1, reserve0);
        revert ZeroAddress();
    }

    function _ceilDiv(uint256 a, uint256 b) private pure returns (uint256) {
        return a == 0 ? 0 : (a - 1) / b + 1;
    }

    function _safeTransfer(address token_, address to_, uint256 amount_) private {
        if (!_callToken(token_, abi.encodeCall(ITestAsset.transfer, (to_, amount_)))) revert TransferFailed();
    }

    function _safeTransferFrom(address token_, address from_, address to_, uint256 amount_) private {
        if (!_callToken(token_, abi.encodeCall(ITestAsset.transferFrom, (from_, to_, amount_)))) {
            revert TransferFailed();
        }
    }

    /// @dev Accepts both strict (returns true) and silent (returns nothing) ERC-20 implementations.
    function _callToken(address token_, bytes memory data_) private returns (bool) {
        (bool ok, bytes memory ret) = token_.call(data_);
        if (!ok) return false;
        if (ret.length == 0) return token_.code.length > 0;
        return ret.length >= 32 && abi.decode(ret, (bool));
    }
}
