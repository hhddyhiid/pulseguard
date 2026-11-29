// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "../reactive-lib/interfaces/IPayable.sol";
import { AbstractCallback } from "../reactive-lib/base/AbstractCallback.sol";
import { ITestAsset } from "../interfaces/ITestAsset.sol";
import { IPulsePool } from "../interfaces/IPulsePool.sol";

/// @title PositionGuard
/// @notice Destination-side vault that holds a user's WETH and protects it once Reactive Network says the
///         stop price was crossed. It is the authoritative source of truth for a position: the reactive
///         contract only mirrors this contract's state and asks it to act.
/// @dev Two independent guards are enforced on the callback entry point:
///      - `onlyServiceProvider`: the call came from the chain's callback proxy.
///      - `onlyCallbackSender`: the address injected into the payload is the reactive contract we trust.
contract PositionGuard is AbstractCallback {
    struct Rule {
        uint256 amountWeth;
        uint256 stopPrice;
        uint256 nonce;
        bool active;
        bool executed;
        uint64 updatedAt;
    }

    error NotOwner(address caller_);
    error ZeroAddress();
    error ZeroAmount();
    error Paused();
    error RuleActive();
    error InsufficientBalance(uint256 requested_, uint256 free_);
    error PoolAlreadySet();
    error PoolNotSet();
    error InvalidStopPrice();

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event PoolSet(address indexed pool, uint256 timestamp);
    event GuardPaused(uint256 timestamp);
    event GuardUnpaused(uint256 timestamp);
    event Deposited(address indexed user, uint256 amount, uint256 balance, uint256 timestamp);
    event Withdrawn(address indexed user, uint256 amount, uint256 balance, uint256 timestamp);
    event RuleRegistered(address indexed user, uint256 amountWeth, uint256 stopPrice, uint256 nonce, uint256 timestamp);
    event RuleCancelled(address indexed user, uint256 amountWeth, uint256 nonce, uint256 timestamp);
    /// @dev Every event that can end a rule carries the version it ended, so the reactive mirror can tell
    /// "this is about the rule I am tracking" from "this is about a rule the user has since replaced".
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

    /// @notice WETH side of a position (18 decimals on the demo venue).
    ITestAsset public immutable weth;
    /// @notice USDC side, the asset a protected position is moved into (6 decimals on the demo venue).
    ITestAsset public immutable usdc;

    address public owner;
    address public pool;
    bool public paused;

    /// @notice Assets escrowed for a user. It only leaves through `withdraw` or a protection swap.
    mapping(address => uint256) public balance;
    /// @notice One protection rule per user: simple to reason about and to mirror on the reactive side.
    mapping(address => Rule) public rules;

    uint256 private _lock = 1;

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        _;
    }

    modifier nonReentrant() {
        require(_lock == 1, "reentrant");
        _lock = 2;
        _;
        _lock = 1;
    }

    constructor(IPayable callbackProxy_, address callbackSender_, ITestAsset weth_, ITestAsset usdc_)
        payable
        AbstractCallback(callbackProxy_, callbackSender_)
    {
        if (
            address(callbackProxy_) == address(0) || callbackSender_ == address(0) || address(weth_) == address(0)
                || address(usdc_) == address(0) || address(weth_) == address(usdc_)
        ) {
            revert ZeroAddress();
        }
        owner = msg.sender;
        weth = weth_;
        usdc = usdc_;
        emit OwnershipTransferred(address(0), msg.sender);
    }

    // ---------------------------------------------------------------------------------------------
    // Owner surface
    // ---------------------------------------------------------------------------------------------

    /// @notice Points the guard at the venue it will sell into. Callable once, before any rule.
    function setPool(address pool_) external onlyOwner {
        if (pool_ == address(0)) revert ZeroAddress();
        if (pool != address(0)) revert PoolAlreadySet();
        pool = pool_;
        // The guard is the one holding the escrowed WETH, so it approves the venue once, here.
        if (!weth.approve(pool_, type(uint256).max)) revert TransferFailed();
        emit PoolSet(pool_, block.timestamp);
    }

    function pause() external onlyOwner {
        paused = true;
        emit GuardPaused(block.timestamp);
    }

    function unpause() external onlyOwner {
        paused = false;
        emit GuardUnpaused(block.timestamp);
    }

    function transferOwnership(address newOwner_) external onlyOwner {
        if (newOwner_ == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner_);
        owner = newOwner_;
    }

    /// @notice Lets anyone settle the callback debt this contract owes the proxy, from its own ETH balance.
    function coverDebt() external {
        _coverDebt();
    }

    // ---------------------------------------------------------------------------------------------
    // User surface
    // ---------------------------------------------------------------------------------------------

    /// @notice Moves WETH into the guard. Nothing can be spent until a rule is registered.
    function fund(uint256 amount_) external nonReentrant {
        if (amount_ == 0) revert ZeroAmount();
        _pullWeth(msg.sender, amount_);
        balance[msg.sender] += amount_;
        emit Deposited(msg.sender, amount_, balance[msg.sender], block.timestamp);
    }

    /// @notice Arms a stop rule over part (or all) of the escrowed WETH.
    function registerRule(uint256 amountWeth_, uint256 stopPrice_) external {
        if (paused) revert Paused();
        if (amountWeth_ == 0) revert ZeroAmount();
        if (stopPrice_ == 0) revert InvalidStopPrice();

        Rule storage rule = rules[msg.sender];
        if (rule.active) revert RuleActive();

        uint256 free = freeBalance(msg.sender);
        if (free < amountWeth_) revert InsufficientBalance(amountWeth_, free);

        rule.amountWeth = amountWeth_;
        rule.stopPrice = stopPrice_;
        rule.nonce += 1;
        rule.active = true;
        rule.executed = false;
        rule.updatedAt = uint64(block.timestamp);

        emit RuleRegistered(msg.sender, amountWeth_, stopPrice_, rule.nonce, block.timestamp);
    }

    /// @notice Disarms the rule; the position stays in the guard and becomes withdrawable again.
    function cancelRule() external {
        Rule storage rule = rules[msg.sender];
        require(rule.active, "no active rule");
        rule.active = false;
        rule.nonce += 1;
        rule.updatedAt = uint64(block.timestamp);
        emit RuleCancelled(msg.sender, rule.amountWeth, rule.nonce, block.timestamp);
    }

    /// @notice Withdraws WETH that no active rule has claimed.
    function withdraw(uint256 amount_) external nonReentrant {
        if (amount_ == 0) revert ZeroAmount();
        uint256 free = freeBalance(msg.sender);
        if (free < amount_) revert InsufficientBalance(amount_, free);
        balance[msg.sender] -= amount_;
        if (!weth.transfer(msg.sender, amount_)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount_, balance[msg.sender], block.timestamp);
    }

    // ---------------------------------------------------------------------------------------------
    // Callback surface
    // ---------------------------------------------------------------------------------------------

    /// @notice Called by Reactive Network when a mirrored stop price was crossed.
    /// @param reactive_ Injected by the callback proxy: the reactive contract that requested the call.
    /// @param user_ Position owner, chosen by the reactive contract.
    /// @param minOut_ Floor computed on the reactive side from its own mirrored venue reserves.
    /// @param triggerPrice_ Price (1e18-scaled USDC per WETH) that tripped the rule, kept for the audit trail.
    /// @param nonce_ The rule version the reactive mirror decided on. A callback queued for an older rule
    ///        cannot execute the one the user armed afterwards, even if the reactive side is behind.
    function protect(address reactive_, address user_, uint256 minOut_, uint256 triggerPrice_, uint256 nonce_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
        nonReentrant
    {
        if (paused) revert Paused();

        Rule storage rule = rules[user_];
        if (!rule.active) {
            // The mirror was ahead of us (rule cancelled after the callback was queued). Nothing to do.
            // The event names the version the callback carried, not the current one, so it can never
            // end a rule the user armed in the meantime.
            emit RuleFailed(user_, 0, "NO_ACTIVE_RULE", nonce_, block.timestamp);
            return;
        }
        if (rule.nonce != nonce_) {
            // The user re-armed while this callback was in flight; the old authorisation is void.
            emit RuleFailed(user_, 0, "STALE_RULE", nonce_, block.timestamp);
            return;
        }
        if (triggerPrice_ > rule.stopPrice) {
            // A quote above the user's stop is not a stop-loss trigger, whoever computed it.
            emit RuleFailed(user_, 0, "PRICE_ABOVE_STOP", nonce_, block.timestamp);
            return;
        }

        address pool_ = pool;
        if (pool_ == address(0)) revert PoolNotSet();

        uint256 amountIn = rule.amountWeth;
        rule.active = false;
        rule.executed = true;
        rule.updatedAt = uint64(block.timestamp);

        // A failed swap must not leave the rule half-spent: the position stays in the guard and the
        // reactive contract learns about the failure through `RuleFailed` instead of a silent revert.
        try IPulsePool(pool_).swapExactIn(address(weth), amountIn, minOut_, address(this), block.timestamp + 5 minutes)
        returns (uint256 amountOut) {
            balance[user_] -= amountIn;
            if (!usdc.transfer(user_, amountOut)) revert TransferFailed();
            emit RuleProtected(user_, amountIn, amountOut, triggerPrice_, minOut_, rule.nonce, block.timestamp);
        } catch {
            rule.executed = false;
            emit RuleFailed(user_, amountIn, "SWAP_REVERTED", rule.nonce, block.timestamp);
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    /// @notice WETH the user could withdraw right now (escrow minus the amount an active rule has claimed).
    function freeBalance(address user_) public view returns (uint256) {
        uint256 held = balance[user_];
        Rule storage rule = rules[user_];
        if (rule.active && rule.amountWeth <= held) {
            return held - rule.amountWeth;
        }
        return held;
    }

    function ruleOf(address user_) external view returns (Rule memory) {
        return rules[user_];
    }

    // ---------------------------------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------------------------------

    function _pullWeth(address from_, uint256 amount_) private {
        if (!weth.transferFrom(from_, address(this), amount_)) revert TransferFailed();
    }
}
