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
/// @dev Five independent guards are enforced on the callback entry point:
///      - `onlyServiceProvider`: the call came from the chain's callback proxy.
///      - `onlyCallbackSender`: the address injected into the payload is the reactive contract we trust.
///      - one attempt, one effect: every decision carries a monotonically increasing attempt id, and only
///        its first delivery may change escrow or spend one of the user's five attempts. A redelivery, a
///        duplicate or a replayed callback is discarded without touching the rule.
///      - the user's own rules: the callback must name the live rule version, its decision and the price
///        observation it was computed from must both be fresh, and the venue must *actually* be at or below
///        the stop on this chain, so a wrong or compromised reactive answer cannot sell a position whose
///        stop was never crossed.
///      - the user's own floors: a quote-relative floor from this chain's live reserves and an absolute
///        minimum payout the user set themselves, so neither an off-chain authority nor an admin setting
///        here can push a fill below what the user accepted.
///      - the second venue, re-read here: the reactive side decides from a mirror of both venues, but the
///        mirror's picture is already old when the callback lands - the whole point of a cross-chain
///        callback is that time passed. So the guard asks the second venue again, on this chain, at the
///        moment of the sale: it must have published within `COMPARISON_TTL` and must still agree with the
///        execution venue inside `MAX_VENUE_DEVIATION_BPS`. If either fails the sale is refused with
///        `CORROBORATION_LOST`, the position stays escrowed and the rule stays armed. A witness that
///        cannot answer at all is not consent.
///
/// @dev Trust boundary, stated plainly: `onlyCallbackSender` trusts the address the destination chain's
/// callback proxy injects into the payload, and that proxy is an upgradeable contract operated by Reactive
/// Network. Nothing on Base Sepolia can prove by itself that a payload was produced on Lasna - the proof is
/// the proxy operator's. This contract is therefore built so that a mistaken or malicious payload cannot
/// move funds outside the user's own terms: the sale only happens into the immutable venue, only while that
/// venue quotes at or below the user's stop, only above the user's absolute floor, only once per attempt id,
/// and only while the rule is live. A compromised proxy can waste gas; it cannot choose a price.
contract PositionGuard is AbstractCallback {
    struct Rule {
        uint256 amountWeth;
        uint256 stopPrice;
        uint256 nonce;
        uint16 maxSlippageBps;
        /// @dev Absolute floor in USDC the user will accept for the whole position, checked against the
        /// venue's own quote. 0 means "no absolute floor beyond the quote-relative one".
        uint256 minOutAbsolute;
        /// @dev How many attempts this rule version has seen refused for a *market* reason (price recovered,
        /// no depth, below the user's floor, swap reverted). The rule stays armed until it is protected or
        /// the user cancels - a stop-loss that gives up because the market moved is not a stop-loss - but the
        /// count is bounded so an impossible rule cannot make the two chains retry for ever.
        uint8 attempts;
        bool active;
        bool executed;
        uint64 updatedAt;
        /// @dev Highest attempt id this rule version has already acted on. The reactive side numbers its
        /// decisions 1, 2, 3... for a version, so a replayed or re-delivered callback is recognised as one
        /// it has already seen and cannot spend a second attempt.
        uint256 lastAttempt;
    }

    error NotOwner(address caller_);
    error ZeroAddress();
    error ZeroAmount();
    error Paused();
    error RuleActive();
    error RuleCapReached();
    error InsufficientBalance(uint256 requested_, uint256 free_);
    error PoolNotSet();
    error PoolPairMismatch(address token0_, address token1_);
    error InvalidStopPrice();
    error InvalidSlippage();
    error UnpriceablePosition();
    error NothingToSync();
    error SyncTooSoon();
    error InvalidComparisonPool(address pool_);

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event PoolSet(address indexed pool, uint256 timestamp);
    event GuardPaused(uint256 timestamp);
    event GuardUnpaused(uint256 timestamp);
    event Deposited(address indexed user, uint256 amount, uint256 balance, uint256 timestamp);
    event Withdrawn(address indexed user, uint256 amount, uint256 balance, uint256 timestamp);
    event RuleRegistered(
        address indexed user,
        uint256 amountWeth,
        uint256 stopPrice,
        uint256 nonce,
        uint16 maxSlippageBps,
        uint256 minOutAbsolute,
        uint256 timestamp
    );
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
        uint256 attemptId,
        uint256 timestamp
    );
    event RuleFailed(address indexed user, uint256 amountIn, string reason, uint256 nonce, uint256 timestamp);
    /// @dev An attempt was refused for a market reason and the rule is still armed. The event names both the
    /// rule version and the attempt it is about, so the mirror re-arms only the attempt it is actually
    /// waiting for - a delayed refusal can no longer clear a newer attempt's pending state.
    event RuleAttemptRefused(
        address indexed user,
        string reason,
        uint256 nonce,
        uint256 attemptId,
        uint256 attemptsSoFar,
        uint256 timestamp
    );
    /// @dev An attempt was ignored before it became one (a duplicate delivery, or a decision/price that was
    /// already too old). Nothing changed on this chain: the rule, its attempt budget and the escrow are all
    /// exactly as they were.
    event RuleAttemptDiscarded(
        address indexed user, string reason, uint256 nonce, uint256 attemptId, uint256 timestamp
    );
    /// @dev A callback named a rule this guard no longer has active, or a version the user has replaced. It is
    /// deliberately *not* a terminal event: the mirror must not read "I ignored your callback" as "the rule
    /// ended", or a stale payload could tombstone a rule the user armed afterwards.
    event RuleCallbackIgnored(address indexed user, string reason, uint256 nonce, uint256 timestamp);
    /// @dev The delivery-time corroboration failed: at the moment the money was about to move, the second
    /// venue no longer backed the execution venue's price - it had gone quiet, could not be read, or quoted
    /// outside the band. Nothing was sold: the escrow is untouched and the rule keeps its version, so the
    /// next decision can still protect it. `reason` says which of the three it was.
    event CORROBORATION_LOST(
        address indexed user,
        string reason,
        uint256 execPrice,
        uint256 comparisonPrice,
        uint256 nonce,
        uint256 attemptId,
        uint256 timestamp
    );

    uint256 internal constant BPS = 10_000;
    /// @dev A callback computed from a mirrored price is only actionable for this long *after the trigger
    /// it was computed from*. The order itself may stand for as long as the user likes: a stop armed this
    /// morning must still execute on this afternoon's crash, and only a decision that has gone stale may
    /// be refused.
    uint64 public constant CALLBACK_TTL = 300;
    /// @dev How old the *price observation* behind a decision may be when the callback lands. Kept at the
    /// mirror's own quote age: a decision relayed inside its lifetime can still be built on an hour-old
    /// price, and stale reserves are exactly what a stop-loss must not sell on.
    uint64 public constant MAX_QUOTE_AGE = 3_600;
    /// @dev How far a trigger timestamp may run ahead of this chain's clock (the two chains' clocks are
    /// independent, so a small lead is normal and must not be read as a forgery).
    uint64 public constant MAX_TRIGGER_SKEW = 60;
    /// @dev Ceiling on a user's accepted slippage, so a rule can never be armed with a worthless floor.
    uint16 public constant MAX_USER_SLIPPAGE_BPS = 2_000;
    /// @dev The same ceiling the pool arithmetic and the mirror use: a larger position could not be priced,
    /// and a rule the mirror must drop would leave the two chains disagreeing about who is protected.
    uint256 public constant MAX_POSITION_WEI = 1e30;
    /// @dev After this many market-refused attempts the rule is ended and both chains are told, so an
    /// impossible rule (a stop the venue can never fill) cannot retry for ever. The mirror uses the same
    /// number for the attempts it *issues*, so a callback that never lands is bounded on that side too.
    uint8 public constant MAX_ATTEMPTS = 5;
    /// @dev Deliberately below the reactive mirror's 32-rule table: the guard that holds the money must be
    /// the one that fills first, otherwise a user is told "protected" while the mirror has no slot for it.
    uint256 public constant MAX_ACTIVE_RULES = 28;
    /// @dev How far the second venue's quote may sit from the execution venue's at delivery time. The same
    /// 10% band the reactive side uses to decide, applied again on the chain that holds the money.
    uint16 public constant MAX_VENUE_DEVIATION_BPS = 1_000;
    /// @dev How old the second venue's own quote may be when the sale happens. Deliberately far shorter than
    /// `MAX_QUOTE_AGE`: the mirror may act on an hour-old observation to *notice* a crossing, but a sale
    /// happening now needs a witness that quoted recently - a quote that merely still exists is what a quiet
    /// or abandoned venue looks like, and a quiet venue is an absent vote, not consent.
    uint64 public constant COMPARISON_TTL = 300;
    /// @dev How often an account may re-announce its rule state. `syncRule()` is how a user repairs a mirror
    /// that missed an event; it is not a way for a stranger with no position to make the shared reactive
    /// chain pay for logs. An address that never registered a rule gets no event at all, and an address that
    /// did can re-announce at most once a minute.
    uint64 public constant SYNC_COOLDOWN = 60;

    /// @notice WETH side of a position (18 decimals on the demo venue).
    ITestAsset public immutable weth;
    /// @notice USDC side, the asset a protected position is moved into (6 decimals on the demo venue).
    ITestAsset public immutable usdc;
    /// @notice 10 ** (18 - usdc decimals), to compare both sides of the venue on an 18-decimal footing.
    uint256 public immutable usdcScale;

    /// @notice The venue this guard may sell into. Immutable: the address that can spend a user's escrow
    /// is fixed at deployment and visible in the deployment transaction, so no later owner action can
    /// repoint it at a contract that pays nothing.
    address public immutable pool;
    /// @notice The second venue this guard re-reads at delivery. Also immutable, for the same reason: the
    /// witness a sale is corroborated by is fixed at deployment and visible in the constructor calldata.
    address public immutable comparisonPool;
    address public owner;
    bool public paused;
    /// @notice Rules currently armed across all users, capped so the mirror can always hold them all.
    uint256 public activeRules;

    /// @notice Assets escrowed for a user. It only leaves through `withdraw` or a protection swap.
    mapping(address => uint256) public balance;
    /// @notice One protection rule per user: simple to reason about and to mirror on the reactive side.
    mapping(address => Rule) public rules;
    /// @notice Last time an account announced its rule state (`syncRule()`), for the per-address cooldown.
    mapping(address => uint64) public lastSyncAt;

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

    constructor(
        IPayable callbackProxy_,
        address callbackSender_,
        ITestAsset weth_,
        ITestAsset usdc_,
        address pool_,
        address comparisonPool_
    ) payable AbstractCallback(callbackProxy_, callbackSender_) {
        if (
            address(callbackProxy_) == address(0) || callbackSender_ == address(0) || address(weth_) == address(0)
                || address(usdc_) == address(0) || address(weth_) == address(usdc_) || pool_ == address(0)
        ) {
            revert ZeroAddress();
        }
        // The venue must trade exactly this pair: a guard pointed at something else would be approving an
        // address that cannot return these tokens at all.
        address token0 = IPulsePool(pool_).token0();
        address token1 = IPulsePool(pool_).token1();
        if (
            !(
                (token0 == address(weth_) && token1 == address(usdc_))
                    || (token0 == address(usdc_) && token1 == address(weth_))
            )
        ) {
            revert PoolPairMismatch(token0, token1);
        }
        // The comparison venue has to be a *different* market in the same pair. The same pool twice would
        // turn the check into "does the venue agree with itself", which is exactly the reassurance a
        // manipulated venue gives.
        if (comparisonPool_ == address(0) || comparisonPool_ == pool_) revert InvalidComparisonPool(comparisonPool_);
        address cToken0 = IPulsePool(comparisonPool_).token0();
        address cToken1 = IPulsePool(comparisonPool_).token1();
        if (
            !(
                (cToken0 == address(weth_) && cToken1 == address(usdc_))
                    || (cToken0 == address(usdc_) && cToken1 == address(weth_))
            )
        ) {
            revert PoolPairMismatch(cToken0, cToken1);
        }

        uint8 usdcDecimals = usdc_.decimals();
        if (usdcDecimals > 18) revert ZeroAddress();
        usdcScale = 10 ** (18 - usdcDecimals);
        owner = msg.sender;
        weth = weth_;
        usdc = usdc_;
        pool = pool_;
        comparisonPool = comparisonPool_;
        // The guard holds the escrowed WETH, so it approves the venue once, here. The comparison venue is
        // only ever read, never approved: it receives nothing from this contract.
        if (!weth_.approve(pool_, type(uint256).max)) revert TransferFailed();
        emit PoolSet(pool_, block.timestamp);
        emit OwnershipTransferred(address(0), msg.sender);
    }

    // ---------------------------------------------------------------------------------------------
    // Owner surface
    // ---------------------------------------------------------------------------------------------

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

    /// @notice Arms a stop rule over part (or all) of the escrowed WETH, with the quote-relative floor only.
    function registerRule(uint256 amountWeth_, uint256 stopPrice_, uint16 maxSlippageBps_) external {
        _registerRule(amountWeth_, stopPrice_, maxSlippageBps_, 0);
    }

    /// @notice Arms a stop rule over part (or all) of the escrowed WETH.
    /// @param amountWeth_ WETH to sell if the stop is crossed.
    /// @param stopPrice_ Price (1e18-scaled USDC per WETH) at or below which the position is sold.
    /// @param maxSlippageBps_ How far below the venue's own quote the fill may land. Verified here at
    ///        execution time against live reserves, so it is the user's floor, not the keeper's promise.
    /// @param minOutAbsolute_ USDC the user will accept for the whole position, regardless of the quote.
    ///        This is the answer to a manipulated venue: even if both price sources are pushed down, the
    ///        sale is refused rather than filled at a price the user never accepted. 0 disables it.
    function registerRule(uint256 amountWeth_, uint256 stopPrice_, uint16 maxSlippageBps_, uint256 minOutAbsolute_)
        external
    {
        _registerRule(amountWeth_, stopPrice_, maxSlippageBps_, minOutAbsolute_);
    }

    function _registerRule(uint256 amountWeth_, uint256 stopPrice_, uint16 maxSlippageBps_, uint256 minOutAbsolute_)
        private
    {
        if (paused) revert Paused();
        if (amountWeth_ == 0) revert ZeroAmount();
        if (amountWeth_ > MAX_POSITION_WEI) revert ZeroAmount();
        if (stopPrice_ == 0) revert InvalidStopPrice();
        if (maxSlippageBps_ == 0 || maxSlippageBps_ > MAX_USER_SLIPPAGE_BPS) revert InvalidSlippage();

        Rule storage rule = rules[msg.sender];
        if (rule.active) revert RuleActive();
        if (activeRules >= MAX_ACTIVE_RULES) revert RuleCapReached();

        uint256 free = freeBalance(msg.sender);
        if (free < amountWeth_) revert InsufficientBalance(amountWeth_, free);
        // A rule the venue cannot fill is not protection. The position must be priceable *and* fit the depth
        // it will be sold into: a sale larger than half the venue's WETH reserve is one the user would not
        // recognise, and the pool would quote it a price that has nothing to do with the market.
        uint256 depth = venueWethReserve();
        if (depth == 0 || amountWeth_ > depth / 2) revert UnpriceablePosition();
        uint256 quoted = IPulsePool(pool).quoteOut(address(weth), amountWeth_);
        if (quoted == 0) revert UnpriceablePosition();
        // An absolute floor above what the venue pays today would arm a rule that can only ever be refused.
        if (minOutAbsolute_ > quoted) revert UnpriceablePosition();

        rule.amountWeth = amountWeth_;
        rule.stopPrice = stopPrice_;
        rule.maxSlippageBps = maxSlippageBps_;
        rule.minOutAbsolute = minOutAbsolute_;
        rule.nonce += 1;
        rule.active = true;
        rule.executed = false;
        rule.attempts = 0;
        rule.lastAttempt = 0;
        rule.updatedAt = uint64(block.timestamp);
        activeRules += 1;

        emit RuleRegistered(
            msg.sender, amountWeth_, stopPrice_, rule.nonce, maxSlippageBps_, minOutAbsolute_, block.timestamp
        );
    }

    /// @notice Disarms the rule; the position stays in the guard and becomes withdrawable again.
    /// @dev The version is *not* bumped here: the mirror holds the version that is being cancelled, and an
    /// event that named a different one would leave the mirror tracking a rule this chain no longer has.
    function cancelRule() external {
        Rule storage rule = rules[msg.sender];
        require(rule.active, "no active rule");
        rule.active = false;
        rule.updatedAt = uint64(block.timestamp);
        activeRules -= 1;
        emit RuleCancelled(msg.sender, rule.amountWeth, rule.nonce, block.timestamp);
    }

    /// @notice Re-announces the live rule so the mirror can pick it up again (after a pause, or if the
    /// original registration was never consumed). Emits the same event the mirror subscribes to.
    /// @dev Bounded on purpose: an account that never had a rule emits nothing (reverting costs the caller
    /// gas and creates no subscribed log for the reactive chain to pay for), and an account with history can
    /// re-announce at most once per `SYNC_COOLDOWN`. Without this, any address could repeatedly make Lasna
    /// process a guard event and spend the shared REACT balance.
    function syncRule() external {
        Rule storage rule = rules[msg.sender];
        if (rule.nonce == 0) revert NothingToSync();
        // Nothing left in the guard means nothing for the mirror to learn from a re-announcement: the rule is
        // gone and so is the escrow it was about. Without this an account could cancel, withdraw, and then keep
        // emitting subscribed events once a minute for ever.
        if (!rule.active && balance[msg.sender] == 0) revert NothingToSync();
        uint64 last = lastSyncAt[msg.sender];
        if (last != 0 && block.timestamp < uint256(last) + SYNC_COOLDOWN) revert SyncTooSoon();
        lastSyncAt[msg.sender] = uint64(block.timestamp);

        if (rule.active) {
            emit RuleRegistered(
                msg.sender,
                rule.amountWeth,
                rule.stopPrice,
                rule.nonce,
                rule.maxSlippageBps,
                rule.minOutAbsolute,
                block.timestamp
            );
        } else {
            // The authoritative answer for a rule that is gone is the cancellation, not silence: a mirror
            // that missed the original event (a pause, a delivery gap) can then drop its copy.
            emit RuleCancelled(msg.sender, rule.amountWeth, rule.nonce, block.timestamp);
        }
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
    /// @param minOut_ Floor computed on the reactive side from its own mirrored venue reserves. Checked
    ///        here against the venue's live reserves and the user's own slippage tolerance.
    /// @param triggerPrice_ Price (1e18-scaled USDC per WETH) that tripped the rule, kept for the audit trail.
    /// @param nonce_ The rule version the reactive mirror decided on. A callback queued for an older rule
    ///        cannot execute the one the user armed afterwards, even if the reactive side is behind.
    /// @param attemptId_ The mirror's decision number for this rule version (1, 2, 3...). Only a strictly
    ///        larger id is a new attempt; anything else has already been seen and is discarded.
    /// @param observedAt_ When the *origin chain* published the price this decision was computed from. The
    ///        decision cannot be fresher than the price behind it, so this is aged separately.
    /// @param decidedAt_ When the trigger was observed on the reactive chain. The decision's age is
    ///        measured from here, never from when the order was placed.
    function protect(
        address reactive_,
        address user_,
        uint256 minOut_,
        uint256 triggerPrice_,
        uint256 nonce_,
        uint256 attemptId_,
        uint256 observedAt_,
        uint256 decidedAt_
    ) external onlyServiceProvider onlyCallbackSender(reactive_) nonReentrant {
        if (paused) revert Paused();

        Rule storage rule = rules[user_];
        if (!rule.active) {
            // The mirror was ahead of us (rule cancelled after the callback was queued). Nothing to do, and
            // nothing terminal to say: the event names the version the callback carried, not the current one,
            // and a tombstone here could end a rule the user armed in the meantime.
            emit RuleCallbackIgnored(user_, "NO_ACTIVE_RULE", nonce_, block.timestamp);
            return;
        }
        if (rule.nonce != nonce_) {
            // The user re-armed while this callback was in flight; the old authorisation is void.
            emit RuleCallbackIgnored(user_, "STALE_RULE", nonce_, block.timestamp);
            return;
        }

        // A decision number is 1..MAX_ATTEMPTS: the mirror issues at most that many for one version, so a
        // payload claiming anything else is not a decision this system can have made.
        if (attemptId_ == 0 || attemptId_ > MAX_ATTEMPTS) {
            emit RuleAttemptDiscarded(user_, "ATTEMPT_ID_OUT_OF_RANGE", nonce_, attemptId_, block.timestamp);
            return;
        }

        // Two kinds of "no". An *attempt* that is merely old (or claims the future) is discarded without
        // touching the rule: the mirror keeps tracking the same version, and the next fresh attempt can
        // still protect the position. A *verdict* about the world - the venue is not under the stop, there
        // is no liquidity, the fill would be under the user's own absolute floor - is an attempt refused,
        // and five of those end that version on both chains at once.
        //
        // Every age check runs *before* the attempt is recorded: a stale or malformed payload must not consume
        // the decision number a fresh one will carry, or a single delayed delivery could make the next valid
        // attempt look like a duplicate.
        if (decidedAt_ > block.timestamp + MAX_TRIGGER_SKEW) {
            emit RuleAttemptDiscarded(user_, "TRIGGER_IN_FUTURE", nonce_, attemptId_, block.timestamp);
            return;
        }
        if (block.timestamp > decidedAt_ && block.timestamp - decidedAt_ > CALLBACK_TTL) {
            emit RuleAttemptDiscarded(user_, "CALLBACK_EXPIRED", nonce_, attemptId_, block.timestamp);
            return;
        }
        if (observedAt_ > block.timestamp + MAX_TRIGGER_SKEW) {
            emit RuleAttemptDiscarded(user_, "QUOTE_IN_FUTURE", nonce_, attemptId_, block.timestamp);
            return;
        }
        if (observedAt_ == 0 || (block.timestamp > observedAt_ && block.timestamp - observedAt_ > MAX_QUOTE_AGE)) {
            emit RuleAttemptDiscarded(user_, "QUOTE_EXPIRED", nonce_, attemptId_, block.timestamp);
            return;
        }

        // One decision, one attempt. A proxy that delivers the same payload twice (or a mirror that
        // re-broadcasts an old one) must not be able to spend the user's whole attempt budget on a single
        // refusal: the second delivery changes nothing at all.
        if (attemptId_ <= rule.lastAttempt) {
            emit RuleAttemptDiscarded(user_, "DUPLICATE_ATTEMPT", nonce_, attemptId_, block.timestamp);
            return;
        }
        rule.lastAttempt = attemptId_;

        string memory refusal = _refusalReason(rule, triggerPrice_);
        if (bytes(refusal).length != 0) {
            _refuseAttempt(user_, rule, refusal, attemptId_);
            return;
        }

        // The last gate before the money moves: the second venue is asked again, here, now. The mirror's
        // corroboration happened on Lasna before the callback crossed; the cross-chain delay is precisely
        // the window in which a witness can stop agreeing, and this chain is the only one that can see it.
        (string memory lost, uint256 execPrice, uint256 comparisonPrice, ) = _corroboration();
        if (bytes(lost).length != 0) {
            _loseCorroboration(user_, rule, lost, execPrice, comparisonPrice, attemptId_);
            return;
        }

        _execute(user_, rule, minOut_, triggerPrice_, attemptId_);
    }

    /// @notice Ends a rule version whose attempts are exhausted, on the mirror's request.
    /// @dev The bounded failure path that the five-attempt limit needs in order to actually unlock escrow:
    /// a rule whose callbacks never land, or which the venue can never fill, is ended here by the authority
    /// that issued the attempts, and the user's WETH becomes withdrawable again. Guarded exactly like
    /// `protect`: the callback proxy, the trusted reactive contract and the live rule version must all
    /// match, so it cannot be used to disarm somebody else's protection.
    function abandon(address reactive_, address user_, uint256 nonce_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        Rule storage rule = rules[user_];
        if (!rule.active) {
            emit RuleCallbackIgnored(user_, "NO_ACTIVE_RULE", nonce_, block.timestamp);
            return;
        }
        if (rule.nonce != nonce_) {
            emit RuleCallbackIgnored(user_, "STALE_RULE", nonce_, block.timestamp);
            return;
        }
        _endRule(user_, rule, rule.amountWeth, "ATTEMPTS_EXHAUSTED");
    }

    /// @dev The sale itself. The effective floor is the highest of what the reactive side asked for, what
    /// this venue pays today within the user's own tolerance, and the user's absolute floor: the guard can
    /// only make it stricter.
    function _execute(
        address user_,
        Rule storage rule_,
        uint256 minOut_,
        uint256 triggerPrice_,
        uint256 attemptId_
    ) private {
        uint256 amountIn = rule_.amountWeth;
        uint256 nonce = rule_.nonce;

        uint256 liveOut = IPulsePool(pool).quoteOut(address(weth), amountIn);
        uint256 userFloor = (liveOut * (BPS - rule_.maxSlippageBps)) / BPS;
        uint256 effectiveMinOut = minOut_ > userFloor ? minOut_ : userFloor;
        if (rule_.minOutAbsolute > effectiveMinOut) effectiveMinOut = rule_.minOutAbsolute;

        rule_.active = false;
        rule_.executed = true;
        rule_.updatedAt = uint64(block.timestamp);

        // A failed swap must not leave the rule half-spent: the position stays in the guard and the
        // reactive contract learns about the failure through `RuleAttemptRefused` instead of a silent revert.
        uint256 amountOut;
        try IPulsePool(pool).swapExactIn(
            address(weth), amountIn, effectiveMinOut, address(this), block.timestamp + 5 minutes
        ) returns (uint256 out) {
            amountOut = out;
        } catch {
            // The venue could not fill at the floor the guard itself derived: an attempt that failed, not a
            // verdict. The rule stays armed and the next decision is quoted from fresh reserves.
            rule_.active = true;
            rule_.executed = false;
            rule_.attempts += 1;
            rule_.updatedAt = uint64(block.timestamp);
            if (rule_.attempts >= MAX_ATTEMPTS) {
                _endRule(user_, rule_, amountIn, "SWAP_REVERTED");
                return;
            }
            emit RuleAttemptRefused(user_, "SWAP_REVERTED", nonce, attemptId_, rule_.attempts, block.timestamp);
            return;
        }

        // The payout is settled outside the try/catch and reverts the whole call if it fails: the tokens
        // must never rest in the guard with no rule and no owner to claim them.
        balance[user_] -= amountIn;
        activeRules -= 1;
        if (!usdc.transfer(user_, amountOut)) revert TransferFailed();
        emit RuleProtected(user_, amountIn, amountOut, triggerPrice_, effectiveMinOut, nonce, attemptId_, block.timestamp);
    }

    /// @dev Every reason this chain refuses to act on a callback that names the live rule, checked against
    ///      this chain's own state. Empty string means the protection may proceed.
    function _refusalReason(Rule storage rule_, uint256 triggerPrice_) private view returns (string memory) {
        // A quote above the user's stop is not a stop-loss trigger, whoever computed it.
        if (triggerPrice_ > rule_.stopPrice) return "PRICE_ABOVE_STOP";

        address pool_ = pool;
        if (pool_ == address(0)) return "POOL_NOT_SET";

        // Independent confirmation on the chain that holds the money: the venue itself must be at or below
        // the stop right now. The reactive answer is a hint; this is the fact the swap is based on.
        uint256 spot = venueSpotPrice();
        if (spot == type(uint256).max) return "VENUE_UNAVAILABLE";
        if (spot > rule_.stopPrice) return "VENUE_ABOVE_STOP";

        // The requested floor is *raised* to the user's own floors below, never refused for being too
        // tight: if the venue improved since the reactive side computed its number, refusing would disarm a
        // protection the user still needs while the pool was willing to pay more.
        uint256 liveOut = IPulsePool(pool_).quoteOut(address(weth), rule_.amountWeth);
        if (liveOut == 0) return "NO_LIQUIDITY";
        // ...but the one number that is never overridden is the user's absolute floor: below it the
        // protection does not sell, whatever the quote says, and this counts as a refused attempt.
        if (liveOut < rule_.minOutAbsolute) return "BELOW_USER_FLOOR";
        return "";
    }

    /// @dev The sale was refused because the second venue stopped backing the execution venue's price. The
    /// attempt is counted (so an always-quiet witness cannot keep the two chains retrying for ever) and
    /// reported in both vocabularies: the named event for the audit trail, and the refusal event the mirror
    /// already understands, which re-arms the rule after its cooldown. The position is untouched.
    function _loseCorroboration(
        address user_,
        Rule storage rule_,
        string memory reason_,
        uint256 execPrice_,
        uint256 comparisonPrice_,
        uint256 attemptId_
    ) private {
        rule_.attempts += 1;
        rule_.updatedAt = uint64(block.timestamp);
        emit CORROBORATION_LOST(
            user_, reason_, execPrice_, comparisonPrice_, rule_.nonce, attemptId_, block.timestamp
        );
        if (rule_.attempts >= MAX_ATTEMPTS) {
            _endRule(user_, rule_, rule_.amountWeth, reason_);
            return;
        }
        emit RuleAttemptRefused(user_, reason_, rule_.nonce, attemptId_, rule_.attempts, block.timestamp);
    }

    /// @dev A market refusal keeps the rule armed (the mirror re-evaluates on the next log and re-quotes
    /// from fresh reserves) until MAX_ATTEMPTS, after which the rule ends on both sides with a terminal
    /// `RuleFailed` naming its version.
    function _refuseAttempt(address user_, Rule storage rule_, string memory reason_, uint256 attemptId_) private {
        rule_.attempts += 1;
        rule_.updatedAt = uint64(block.timestamp);
        if (rule_.attempts >= MAX_ATTEMPTS) {
            _endRule(user_, rule_, rule_.amountWeth, reason_);
            return;
        }
        emit RuleAttemptRefused(user_, reason_, rule_.nonce, attemptId_, rule_.attempts, block.timestamp);
    }

    function _endRule(address user_, Rule storage rule_, uint256 amountIn_, string memory reason_) private {
        rule_.active = false;
        rule_.updatedAt = uint64(block.timestamp);
        activeRules -= 1;
        emit RuleFailed(user_, amountIn_, reason_, rule_.nonce, block.timestamp);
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

    /// @notice The WETH the venue holds right now (0 when it cannot be read).
    function venueWethReserve() public view returns (uint256) {
        (uint256 reserve0, uint256 reserve1) = IPulsePool(pool).getReserves();
        return IPulsePool(pool).token0() == address(weth) ? reserve0 : reserve1;
    }

    /// @notice The venue's own price right now, 1e18-scaled USDC per WETH; max uint256 when unusable.
    /// @dev Read straight from the pool's reserves, so it cannot be influenced by anything off this chain.
    function venueSpotPrice() public view returns (uint256 price_) {
        address pool_ = pool;
        if (pool_ == address(0)) return type(uint256).max;

        (uint256 reserve0, uint256 reserve1) = IPulsePool(pool_).getReserves();
        bool wethIsToken0 = IPulsePool(pool_).token0() == address(weth);
        uint256 wethReserve = wethIsToken0 ? reserve0 : reserve1;
        uint256 usdcReserve = wethIsToken0 ? reserve1 : reserve0;
        if (wethReserve == 0 || usdcReserve == 0) return type(uint256).max;

        price_ = (usdcReserve * usdcScale * 1e18) / wethReserve;
    }

    /// @notice The delivery-time corroboration, as the guard sees it right now: both venues' own prices, how
    /// old the second venue's quote is, and whether a sale would be allowed through.
    /// @dev The dashboard and any judge can call this without sending a transaction, so the check that
    /// gates the sale is not something they have to take from the logs.
    function corroboration()
        external
        view
        returns (
            uint256 execPrice_,
            uint256 comparisonPrice_,
            uint64 comparisonPublishedAt_,
            uint16 deviationBps_,
            bool corroborated_,
            string memory reason_
        )
    {
        (reason_, execPrice_, comparisonPrice_, comparisonPublishedAt_) = _corroboration();
        corroborated_ = bytes(reason_).length == 0;
        if (execPrice_ != 0 && comparisonPrice_ != 0) {
            uint256 diff = execPrice_ > comparisonPrice_ ? execPrice_ - comparisonPrice_ : comparisonPrice_ - execPrice_;
            deviationBps_ = uint16((diff * BPS) / execPrice_);
        }
    }

    /// @notice What the venue would pay for the user's position right now, and the user's own floors.
    function previewFloor(address user_)
        external
        view
        returns (uint256 expectedOut_, uint256 userFloor_, uint256 spot_)
    {
        Rule storage rule = rules[user_];
        spot_ = venueSpotPrice();
        if (pool != address(0) && rule.amountWeth > 0) {
            expectedOut_ = IPulsePool(pool).quoteOut(address(weth), rule.amountWeth);
            userFloor_ = (expectedOut_ * (BPS - rule.maxSlippageBps)) / BPS;
            if (rule.minOutAbsolute > userFloor_) userFloor_ = rule.minOutAbsolute;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Corroboration at delivery
    // ---------------------------------------------------------------------------------------------

    /// @dev Asks both venues, on this chain, for their own price and the time they published it. Empty
    /// reason means a sale is corroborated: the witness quoted within `COMPARISON_TTL` and is inside the band.
    function _corroboration()
        private
        view
        returns (string memory reason_, uint256 execPrice_, uint256 comparisonPrice_, uint64 publishedAt_)
    {
        (bool execOk, uint256 execPrice, ) = _venueReading(pool);
        if (!execOk) return ("EXEC_VENUE_UNAVAILABLE", 0, 0, 0);
        (bool compOk, uint256 compPrice, uint64 compAt) = _venueReading(comparisonPool);
        if (!compOk) return ("COMPARISON_UNAVAILABLE", execPrice, 0, 0);
        if (compAt == 0 || (block.timestamp > compAt && block.timestamp - compAt > COMPARISON_TTL)) {
            return ("COMPARISON_STALE", execPrice, compPrice, compAt);
        }
        uint256 diff = execPrice > compPrice ? execPrice - compPrice : compPrice - execPrice;
        if (diff * BPS > execPrice * MAX_VENUE_DEVIATION_BPS) {
            return ("VENUES_DIVERGE", execPrice, compPrice, compAt);
        }
        return ("", execPrice, compPrice, compAt);
    }

    /// @dev One venue's testimony: its price (1e18-scaled USDC per WETH) and when it last published it.
    /// @dev The publication time comes from the venue itself - `lastSyncAt()` for this project's pool, and
    /// Uniswap V2's third reserve word (`blockTimestampLast`) for a real pair - so a venue brought in with a
    /// single `addVenue` on the reactive side can still corroborate here. A venue that answers neither is
    /// reported as unreadable rather than trusted.
    function _venueReading(address venue_) private view returns (bool ok_, uint256 price_, uint64 publishedAt_) {
        if (venue_ == address(0)) return (false, 0, 0);
        (bool reservesOk, bytes memory reserves) =
            venue_.staticcall(abi.encodeWithSelector(IPulsePool.getReserves.selector));
        if (!reservesOk || reserves.length < 64) return (false, 0, 0);
        uint256 reserve0 = _word(reserves, 0);
        uint256 reserve1 = _word(reserves, 1);
        // Uniswap V2 shape: getReserves() returns (reserve0, reserve1, blockTimestampLast).
        if (reserves.length >= 96) publishedAt_ = uint64(_word(reserves, 2));
        (bool stampOk, bytes memory stamp) =
            venue_.staticcall(abi.encodeWithSelector(IPulsePool.lastSyncAt.selector));
        if (stampOk && stamp.length >= 32) publishedAt_ = uint64(_word(stamp, 0));

        (bool token0Ok, bytes memory token0Data) =
            venue_.staticcall(abi.encodeWithSelector(IPulsePool.token0.selector));
        if (!token0Ok || token0Data.length < 32) return (false, 0, publishedAt_);
        bool wethIsToken0 = address(uint160(_word(token0Data, 0))) == address(weth);
        uint256 wethReserve = wethIsToken0 ? reserve0 : reserve1;
        uint256 usdcReserve = wethIsToken0 ? reserve1 : reserve0;
        if (wethReserve == 0 || usdcReserve == 0) return (false, 0, publishedAt_);
        price_ = (usdcReserve * usdcScale * 1e18) / wethReserve;
        ok_ = true;
    }

    function _word(bytes memory data_, uint256 index_) private pure returns (uint256 value_) {
        assembly {
            value_ := mload(add(add(data_, 32), mul(index_, 32)))
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------------------------------

    function _pullWeth(address from_, uint256 amount_) private {
        if (!weth.transferFrom(from_, address(this), amount_)) revert TransferFailed();
    }
}
