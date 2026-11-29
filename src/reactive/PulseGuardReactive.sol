// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "../reactive-lib/interfaces/ISystemContract.sol";
import { IReactive } from "../reactive-lib/interfaces/IReactive.sol";
import { AbstractReactive } from "../reactive-lib/base/AbstractReactive.sol";
import { PulseMath } from "../library/PulseMath.sol";
import { PositionGuard } from "../guard/PositionGuard.sol";

/// @title PulseGuardReactive
/// @notice The brain of PulseGuard, deployed on Reactive Network (Lasna testnet).
///
/// It does four things that a plain "if event then call" glue contract does not:
///   1. Mirrors the reserves of every monitored venue from `Sync`/`Swap` logs, so it always knows the
///      current price on each chain without an oracle or an off-chain keeper.
///   2. Mirrors the user's protection rules from the destination guard's own events, so the guard stays
///      the source of truth for funds while the reactive side gets an executable copy.
///   3. Decides, per event, whether any armed rule is breached, and computes the exact `minOut` floor for
///      the protection swap from the mirrored reserves of the execution venue.
///   4. Runs a small state machine per rule (Armed -> Pending -> Done/Failed) with a retry cooldown, so a
///      callback that never lands cannot leave a position silently unprotected.
contract PulseGuardReactive is AbstractReactive {
    enum RuleStatus {
        None,
        Armed,
        Pending,
        Done,
        Failed
    }

    struct Venue {
        uint256 chainId;
        address pool;
        uint16 feeBps;
        uint256 usdcScale;
        bool usdcIsToken0;
        bool registered;
        uint256 usdcReserve;
        uint256 wethReserve;
        uint64 updatedAt;
        /// @dev Newest origin (block, logIndex) applied, so a late-arriving older log cannot roll the mirror back.
        uint64 lastBlock;
        uint64 lastIndex;
    }

    struct Rule {
        address user;
        uint256 amountWeth;
        uint256 stopPrice;
        uint256 nonce;
        RuleStatus status;
        uint64 pendingUntil;
    }

    // ---------------------------------------------------------------------------------------------
    // Event topics (topic0 of the logs this contract subscribes to)
    // ---------------------------------------------------------------------------------------------

    uint256 internal constant SYNC_TOPIC_0 = uint256(keccak256("Sync(uint256,uint256,uint256)"));
    /// @dev Uniswap-V2 shaped venues publish reserves as `Sync(uint112,uint112)`; both shapes are accepted.
    uint256 internal constant V2_SYNC_TOPIC_0 = uint256(keccak256("Sync(uint112,uint112)"));
    uint256 internal constant SWAP_TOPIC_0 = uint256(keccak256("Swap(address,address,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_REGISTERED_TOPIC_0 = uint256(keccak256("RuleRegistered(address,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_CANCELLED_TOPIC_0 =
        uint256(keccak256("RuleCancelled(address,uint256,uint256,uint256)"));
    uint256 internal constant RULE_PROTECTED_TOPIC_0 =
        uint256(keccak256("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_FAILED_TOPIC_0 =
        uint256(keccak256("RuleFailed(address,uint256,string,uint256,uint256)"));

    // ---------------------------------------------------------------------------------------------
    // Limits and defaults
    // ---------------------------------------------------------------------------------------------

    uint256 public constant MAX_VENUES = 4;
    uint256 public constant MAX_RULES = 32;
    /// @dev Bounds the work (and therefore the REACT cost) of a single reactive transaction.
    uint256 public constant MAX_FIRES_PER_REACT = 3;
    /// @dev A callback that has not produced `RuleProtected`/`RuleFailed` in this window is retried.
    uint64 public constant RETRY_COOLDOWN = 120;
    uint64 public constant MIN_CALLBACK_GAS_LIMIT = 180_000;
    uint16 public constant MAX_SLIPPAGE_BPS = 1_000;
    /// @dev A venue quoting further than this from the execution venue is treated as manipulated, not as a trigger.
    uint16 public constant MAX_VENUE_DEVIATION_BPS = 1_000;

    // ---------------------------------------------------------------------------------------------
    // Config
    // ---------------------------------------------------------------------------------------------

    address public owner;
    uint256 public destChainId;
    address public guard;
    address public execPool;
    uint16 public slippageBps = 100;
    uint64 public callbackGasLimit = 300_000;
    bool public paused;

    address[] public venueList;
    address[] public ruleUsers;
    mapping(address => Venue) public venues;
    mapping(address => Rule) public rules;

    // ---------------------------------------------------------------------------------------------
    // Telemetry (read by the dashboard and the latency report)
    // ---------------------------------------------------------------------------------------------

    uint256 public fires;
    uint256 public lastFireAt;
    uint256 public lastTriggerPrice;
    address public lastTriggerUser;
    uint256 public lastMinOut;
    uint256 public cursor;

    // ---------------------------------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------------------------------

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event DestinationSet(uint256 indexed chainId, address indexed guard, uint16 slippageBps);
    event VenueAdded(uint256 indexed chainId, address indexed pool, uint16 feeBps);
    event VenueRemoved(uint256 indexed chainId, address indexed pool);
    event ExecPoolSet(address indexed pool);
    event VenuesSubscribed(uint256 count);
    event VenuesUnsubscribed(uint256 count);
    event ReactivePaused(uint256 timestamp);
    event ReactiveUnpaused(uint256 timestamp);
    event RuleMirrored(address indexed user, uint256 amountWeth, uint256 stopPrice);
    event RuleRejected(address indexed user, string reason);
    /// @dev A subscribed topic arrived with a payload length we cannot decode; it is dropped, not reverted.
    event MalformedLog(address indexed source, uint256 topic0, uint256 length);
    /// @dev An end-of-rule event named a version the mirror is not tracking; it is ignored, not applied.
    event RuleVersionMismatch(address indexed user, uint256 eventNonce, uint256 mirroredNonce);
    event RuleSettled(address indexed user, RuleStatus status, uint256 timestamp);
    event ProtectionRequested(
        address indexed user, uint256 triggerPrice, uint256 minOut, address execPool, uint256 timestamp
    );
    event VenueAnomaly(address indexed pool, uint256 price, uint256 referencePrice);
    event ReservesUpdated(address indexed pool, uint256 usdcReserve, uint256 wethReserve, uint256 timestamp);

    // ---------------------------------------------------------------------------------------------
    // Modifiers
    // ---------------------------------------------------------------------------------------------

    modifier onlyOwner() {
        require(msg.sender == owner, "not owner");
        _;
    }

    constructor(address owner_) payable {
        require(owner_ != address(0), "owner");
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);
    }

    // ---------------------------------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------------------------------

    function transferOwnership(address newOwner_) external onlyOwner {
        require(newOwner_ != address(0), "owner");
        emit OwnershipTransferred(owner, newOwner_);
        owner = newOwner_;
    }

    /// @notice Sets where protection callbacks go and how much slippage a protection may accept.
    /// @dev Re-subscribing only happens when the pair actually changes, so calling this twice does not
    ///      leave duplicate subscriptions behind.
    function setDestination(uint256 chainId_, address guard_, uint16 slippageBps_) external onlyOwner {
        require(guard_ != address(0), "guard");
        require(slippageBps_ <= MAX_SLIPPAGE_BPS, "slippage");

        if (!paused && (chainId_ != destChainId || guard_ != guard)) {
            _unsubscribeGuard();
        }

        destChainId = chainId_;
        guard = guard_;
        slippageBps = slippageBps_;

        if (!paused) _subscribeGuard();
        emit DestinationSet(chainId_, guard_, slippageBps_);
    }

    function setSlippage(uint16 slippageBps_) external onlyOwner {
        require(slippageBps_ <= MAX_SLIPPAGE_BPS, "slippage");
        slippageBps = slippageBps_;
    }

    function setCallbackGasLimit(uint64 gasLimit_) external onlyOwner {
        require(gasLimit_ >= MIN_CALLBACK_GAS_LIMIT, "gas");
        callbackGasLimit = gasLimit_;
    }

    /// @notice Starts mirroring a venue pool: its `Sync` and `Swap` logs now feed the price mirror.
    /// @param usdcIsToken0_ Which side of the pool is the USDC leg.
    /// @param usdcScale_ 10 ** (18 - usdcDecimals), so both legs can be compared on an 18-decimal footing.
    function addVenue(uint256 chainId_, address pool_, uint16 feeBps_, bool usdcIsToken0_, uint256 usdcScale_)
        external
        onlyOwner
    {
        require(venueList.length < MAX_VENUES, "venues");
        require(pool_ != address(0), "pool");
        require(!venues[pool_].registered, "registered");
        require(feeBps_ < PulseMath.BPS, "fee");
        require(usdcScale_ > 0 && usdcScale_ <= 1e18, "scale");
        require(chainId_ != 0, "chain");

        venues[pool_] = Venue({
            chainId: chainId_,
            pool: pool_,
            feeBps: feeBps_,
            usdcScale: usdcScale_,
            usdcIsToken0: usdcIsToken0_,
            registered: true,
            usdcReserve: 0,
            wethReserve: 0,
            updatedAt: 0,
            lastBlock: 0,
            lastIndex: 0
        });
        venueList.push(pool_);

        if (!paused) _subscribeVenue(chainId_, pool_);

        emit VenueAdded(chainId_, pool_, feeBps_);
    }

    function removeVenue(address pool_) external onlyOwner {
        Venue storage venue = venues[pool_];
        require(venue.registered, "unknown venue");
        uint256 chainId = venue.chainId;
        if (!paused) _unsubscribeVenue(chainId, pool_);
        if (execPool == pool_) execPool = address(0);

        delete venues[pool_];
        uint256 len = venueList.length;
        for (uint256 i = 0; i < len; i++) {
            if (venueList[i] == pool_) {
                venueList[i] = venueList[len - 1];
                venueList.pop();
                break;
            }
        }
        emit VenueRemoved(chainId, pool_);
    }

    /// @notice The venue whose reserves price the protection swap and whose price is the reference point.
    function setExecPool(address pool_) external onlyOwner {
        require(venues[pool_].registered, "unknown venue");
        require(destChainId == 0 || venues[pool_].chainId == destChainId, "wrong chain");
        execPool = pool_;
        emit ExecPoolSet(pool_);
    }

    /// @notice Stops everything: unsubscribes, so no REACT is spent while the guard is being serviced.
    function pause() external onlyOwner {
        if (paused) return;
        paused = true;
        _unsubscribeAll();
        emit ReactivePaused(block.timestamp);
    }

    function unpause() external onlyOwner {
        if (!paused) return;
        paused = false;
        _subscribeAll();
        emit ReactiveUnpaused(block.timestamp);
    }

    /// @notice Re-evaluates rules without a fresh log (retry path for a lost or failed callback).
    function poke() external onlyOwner {
        _evaluate();
    }

    /// @notice Settles the reactive gas debt from this contract's REACT balance.
    function coverDebt() external {
        _coverDebt();
    }

    // ---------------------------------------------------------------------------------------------
    // Reactive entry point
    // ---------------------------------------------------------------------------------------------

    /// @inheritdoc IReactive
    function react(LogRecord memory log_) external onlySystem {
        if (paused) return;

        uint256 topic0 = log_.topic0;

        if (topic0 == SYNC_TOPIC_0 || topic0 == SWAP_TOPIC_0 || topic0 == V2_SYNC_TOPIC_0) {
            uint8 shape = topic0 == SWAP_TOPIC_0 ? 1 : (topic0 == V2_SYNC_TOPIC_0 ? 2 : 0);
            if (_onReserves(log_, shape)) {
                _evaluate();
            }
            return;
        }

        if (log_.chainId != destChainId || log_.contractAddress != guard) return;

        if (topic0 == RULE_REGISTERED_TOPIC_0) {
            if (_onRuleRegistered(log_)) {
                // A rule armed below the current price should not wait for the next trade.
                _evaluate();
            }
        } else if (topic0 == RULE_CANCELLED_TOPIC_0) {
            _settle(log_, RuleStatus.None);
        } else if (topic0 == RULE_PROTECTED_TOPIC_0) {
            _settle(log_, RuleStatus.Done);
        } else if (topic0 == RULE_FAILED_TOPIC_0) {
            _settle(log_, RuleStatus.Failed);
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Mirror handling
    // ---------------------------------------------------------------------------------------------

    /// @dev Returns true when the mirror actually changed (and rules are worth re-evaluating).
    /// @param shape 0 = our `Sync(uint256,uint256,uint256)`, 1 = our `Swap(...)`, 2 = V2 `Sync(uint112,uint112)`.
    function _onReserves(LogRecord memory log_, uint8 shape) private returns (bool) {
        Venue storage venue = venues[log_.contractAddress];
        if (!venue.registered || venue.chainId != log_.chainId) return false;

        // A malformed log with a subscribed topic must never revert react(): a revert is still billed and
        // pushes the contract towards debt, which silently stops every later reaction.
        uint256 expected = shape == 2 ? 64 : (shape == 0 ? 96 : 160);
        if (log_.data.length != expected) {
            emit MalformedLog(log_.contractAddress, log_.topic0, log_.data.length);
            return false;
        }

        // Logs can arrive out of order relative to the order they were written on the origin chain.
        if (log_.blockNumber < venue.lastBlock) return false;
        if (log_.blockNumber == venue.lastBlock && log_.logIndex <= venue.lastIndex) return false;

        uint256 raw0;
        uint256 raw1;
        if (shape == 0) {
            (raw0, raw1,) = abi.decode(log_.data, (uint256, uint256, uint256));
        } else if (shape == 1) {
            (,, raw0, raw1,) = abi.decode(log_.data, (uint256, uint256, uint256, uint256, uint256));
        } else {
            (uint112 v0, uint112 v1) = abi.decode(log_.data, (uint112, uint112));
            raw0 = uint256(v0);
            raw1 = uint256(v1);
        }

        uint256 usdcReserve = venue.usdcIsToken0 ? raw0 : raw1;
        uint256 wethReserve = venue.usdcIsToken0 ? raw1 : raw0;

        if (usdcReserve == 0 || wethReserve == 0) return false;
        if (usdcReserve > PulseMath.MAX_RESERVE || wethReserve > PulseMath.MAX_RESERVE) {
            emit VenueAnomaly(log_.contractAddress, 0, 0);
            return false;
        }
        if (usdcReserve == venue.usdcReserve && wethReserve == venue.wethReserve) return false;

        venue.usdcReserve = usdcReserve;
        venue.wethReserve = wethReserve;
        venue.updatedAt = uint64(block.timestamp);
        venue.lastBlock = uint64(log_.blockNumber);
        venue.lastIndex = uint64(log_.logIndex);

        emit ReservesUpdated(log_.contractAddress, usdcReserve, wethReserve, block.timestamp);
        return true;
    }

    /// @dev Returns true when a usable rule was mirrored (and is therefore worth evaluating immediately).
    function _onRuleRegistered(LogRecord memory log_) private returns (bool) {
        address user = address(uint160(log_.topic1));
        if (log_.data.length != 128) {
            emit MalformedLog(guard, log_.topic0, log_.data.length);
            return false;
        }
        (uint256 amountWeth, uint256 stopPrice, uint256 nonce,) =
            abi.decode(log_.data, (uint256, uint256, uint256, uint256));

        if (amountWeth == 0 || stopPrice == 0) {
            emit RuleRejected(user, "INVALID_RULE");
            return false;
        }

        Rule storage rule = rules[user];
        if (rule.status == RuleStatus.None) {
            if (ruleUsers.length >= MAX_RULES) {
                emit RuleRejected(user, "RULE_CAP");
                return false;
            }
            ruleUsers.push(user);
        }

        rule.user = user;
        rule.amountWeth = amountWeth;
        rule.stopPrice = stopPrice;
        rule.nonce = nonce;
        rule.status = RuleStatus.Armed;
        rule.pendingUntil = 0;

        emit RuleMirrored(user, amountWeth, stopPrice);
        return true;
    }

    /// @dev A guard-side event settles the mirrored rule; the guard remains the authority for the money.
    /// @dev Word `i` of an ABI payload held in memory (bytes memory: length at data, content at data + 32).
    function _word(bytes memory data, uint256 i) private pure returns (uint256 v) {
        assembly {
            v := mload(add(add(data, 0x20), mul(i, 0x20)))
        }
    }

    /// @dev Reads the rule version an end-of-rule event refers to; a payload we cannot decode settles nothing.
    function _eventNonce(LogRecord memory log_, RuleStatus status) private pure returns (bool, uint256) {
        if (status == RuleStatus.Failed) {
            // RuleFailed(address,uint256,string,uint256,uint256): amountIn, string, nonce, timestamp
            if (log_.data.length < 128) return (false, 0);
            (,, uint256 nonce,) = abi.decode(log_.data, (uint256, string, uint256, uint256));
            return (true, nonce);
        }
        // RuleCancelled: amountWeth, nonce, timestamp   |   RuleProtected: amountIn, out, trigger, minOut, nonce, ts
        uint256 expected = status == RuleStatus.None ? 96 : 192;
        if (log_.data.length != expected) return (false, 0);
        // RuleCancelled: nonce is word 1   |   RuleProtected: nonce is word 4
        uint256 word = status == RuleStatus.None ? 1 : 4;
        return (true, _word(log_.data, word));
    }

    function _settle(LogRecord memory log_, RuleStatus status) private {
        address user = address(uint160(log_.topic1));
        Rule storage rule = rules[user];
        if (rule.status == RuleStatus.None) return;

        // Only the version the event is about may be settled. A callback for an older rule reports its own
        // nonce, so it cannot end (or unhook) the rule the user armed afterwards.
        (bool decoded, uint256 nonce) = _eventNonce(log_, status);
        if (!decoded) {
            emit MalformedLog(log_.contractAddress, log_.topic0, log_.data.length);
            return;
        }
        if (nonce != rule.nonce) {
            emit RuleVersionMismatch(user, nonce, rule.nonce);
            return;
        }

        rule.status = status;
        rule.pendingUntil = 0;

        // Terminal rules free their mirror slot: the cap counts live rules, not history.
        if (status == RuleStatus.None || status == RuleStatus.Done || status == RuleStatus.Failed) {
            emit RuleSettled(user, status, block.timestamp);
            _removeRule(user);
        } else {
            emit RuleSettled(user, status, block.timestamp);
        }
    }

    function _removeRule(address user_) private {
        uint256 len = ruleUsers.length;
        for (uint256 i = 0; i < len; i++) {
            if (ruleUsers[i] == user_) {
                ruleUsers[i] = ruleUsers[len - 1];
                ruleUsers.pop();
                break;
            }
        }
        delete rules[user_];
    }

    // ---------------------------------------------------------------------------------------------
    // Decision
    // ---------------------------------------------------------------------------------------------

    function _evaluate() private {
        if (paused) return;
        address guard_ = guard;
        address execPool_ = execPool;
        if (guard_ == address(0) || execPool_ == address(0)) return;

        uint256 referencePrice = _venuePrice(execPool);
        if (referencePrice == type(uint256).max) return;

        uint256 triggerPrice = _triggerPrice(referencePrice);
        uint256 len = ruleUsers.length;
        if (len == 0) return;

        uint256 start = cursor;
        uint256 fired;
        uint64 nowTs = uint64(block.timestamp);

        for (uint256 i = 0; i < len && fired < MAX_FIRES_PER_REACT; i++) {
            uint256 index = (start + i) % len;
            address user = ruleUsers[index];
            Rule storage rule = rules[user];

            if (rule.status == RuleStatus.Armed) {
                if (triggerPrice > rule.stopPrice) continue;
                _fire(user, rule, triggerPrice, execPool_);
                fired++;
                cursor = (index + 1) % len;
            } else if (rule.status == RuleStatus.Pending && nowTs >= rule.pendingUntil) {
                if (triggerPrice > rule.stopPrice) {
                    // Price recovered before the callback landed: re-arm instead of forcing the exit.
                    rule.status = RuleStatus.Armed;
                    rule.pendingUntil = 0;
                    emit RuleSettled(user, RuleStatus.Armed, block.timestamp);
                    continue;
                }
                _fire(user, rule, triggerPrice, execPool_);
                fired++;
                cursor = (index + 1) % len;
            }
        }
    }

    function _fire(address user_, Rule storage rule_, uint256 triggerPrice_, address execPool_) private {
        Venue storage exec = venues[execPool_];

        uint256 expectedOut = PulseMath.amountOut(
            rule_.amountWeth, exec.wethReserve, exec.usdcReserve, _feeOf(execPool_)
        );
        if (expectedOut == 0) return;

        uint256 minOut = PulseMath.applySlippage(expectedOut, slippageBps);

        bytes memory payload = abi.encodeWithSelector(
            PositionGuard.protect.selector, address(0), user_, minOut, triggerPrice_, rule_.nonce
        );

        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: destChainId,
                recipient: guard,
                gasLimit: callbackGasLimit,
                payload: payload
            })
        );

        rule_.status = RuleStatus.Pending;
        rule_.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;

        fires += 1;
        lastFireAt = block.timestamp;
        lastTriggerPrice = triggerPrice_;
        lastTriggerUser = user_;
        lastMinOut = minOut;

        emit ProtectionRequested(user_, triggerPrice_, minOut, execPool_, block.timestamp);
    }

    // ---------------------------------------------------------------------------------------------
    // Prices
    // ---------------------------------------------------------------------------------------------

    /// @notice Price of 1 WETH in USDC (1e18 scale) at a mirrored venue; max uint256 when unknown.
    function _venuePrice(address pool_) private view returns (uint256) {
        Venue storage venue = venues[pool_];
        return _venuePriceOf(venue);
    }

    function _venuePriceOf(Venue storage venue_) private view returns (uint256) {
        if (venue_.usdcReserve == 0 || venue_.wethReserve == 0) return type(uint256).max;
        return PulseMath.priceWethInUsdc(venue_.usdcReserve, venue_.usdcScale, venue_.wethReserve);
    }

    /// @dev The lowest credible quote across venues: a stop-loss should answer the worst venue first, but a
    ///      venue quoting far outside the reference band is treated as manipulated rather than as a trigger.
    function _triggerPrice(uint256 referencePrice_) private returns (uint256 price_) {
        price_ = referencePrice_;
        uint256 band = (referencePrice_ * MAX_VENUE_DEVIATION_BPS) / PulseMath.BPS;

        uint256 len = venueList.length;
        for (uint256 i = 0; i < len; i++) {
            address pool = venueList[i];
            if (pool == execPool) continue;

            uint256 quote = _venuePriceOf(venues[pool]);
            if (quote == type(uint256).max) continue;

            uint256 diff = quote > referencePrice_ ? quote - referencePrice_ : referencePrice_ - quote;
            if (diff > band) {
                emit VenueAnomaly(pool, quote, referencePrice_);
                continue;
            }
            if (quote < price_) price_ = quote;
        }
    }

    function _feeOf(address pool_) private view returns (uint256) {
        return venues[pool_].feeBps;
    }

    // ---------------------------------------------------------------------------------------------
    // Subscriptions
    // ---------------------------------------------------------------------------------------------

    function _subscribeVenue(uint256 chainId_, address pool_) private {
        SYSTEM.subscribe(chainId_, pool_, SYNC_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(chainId_, pool_, V2_SYNC_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(chainId_, pool_, SWAP_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function _unsubscribeVenue(uint256 chainId_, address pool_) private {
        SYSTEM.unsubscribe(chainId_, pool_, SYNC_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(chainId_, pool_, V2_SYNC_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(chainId_, pool_, SWAP_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function _subscribeGuard() private {
        address guard_ = guard;
        if (guard_ == address(0) || destChainId == 0 || paused) return;
        SYSTEM.subscribe(destChainId, guard_, RULE_REGISTERED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(destChainId, guard_, RULE_CANCELLED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(destChainId, guard_, RULE_PROTECTED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(destChainId, guard_, RULE_FAILED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function _unsubscribeGuard() private {
        address guard_ = guard;
        if (guard_ == address(0) || destChainId == 0) return;
        SYSTEM.unsubscribe(destChainId, guard_, RULE_REGISTERED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_CANCELLED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_PROTECTED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_FAILED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function _subscribeAll() private {
        uint256 len = venueList.length;
        for (uint256 i = 0; i < len; i++) {
            _subscribeVenue(venues[venueList[i]].chainId, venueList[i]);
        }
        _subscribeGuard();
        emit VenuesSubscribed(len);
    }

    function _unsubscribeAll() private {
        uint256 len = venueList.length;
        for (uint256 i = 0; i < len; i++) {
            _unsubscribeVenue(venues[venueList[i]].chainId, venueList[i]);
        }
        _unsubscribeGuard();
        emit VenuesUnsubscribed(len);
    }

    // ---------------------------------------------------------------------------------------------
    // Views for the dashboard
    // ---------------------------------------------------------------------------------------------

    function venuesLength() external view returns (uint256) {
        return venueList.length;
    }

    function venueAt(uint256 index_) external view returns (Venue memory) {
        return venues[venueList[index_]];
    }

    function rulesLength() external view returns (uint256) {
        return ruleUsers.length;
    }

    function ruleAt(uint256 index_) external view returns (Rule memory) {
        return rules[ruleUsers[index_]];
    }

    /// @notice Lowest credible quote across mirrored venues (1e18-scaled USDC per WETH).
    function currentTriggerPrice() external view returns (uint256) {
        uint256 referencePrice = _venuePrice(execPool);
        if (referencePrice == type(uint256).max) return 0;

        uint256 price = referencePrice;
        uint256 band = (referencePrice * MAX_VENUE_DEVIATION_BPS) / PulseMath.BPS;
        uint256 len = venueList.length;
        for (uint256 i = 0; i < len; i++) {
            address pool = venueList[i];
            if (pool == execPool) continue;
            uint256 quote = _venuePrice(pool);
            if (quote == type(uint256).max) continue;
            uint256 diff = quote > referencePrice ? quote - referencePrice : referencePrice - quote;
            if (diff > band) continue;
            if (quote < price) price = quote;
        }
        return price;
    }
}
