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
/// It does five things that a plain "if event then call" glue contract does not:
///   1. Mirrors the reserves of every monitored venue from `Sync`/`Swap` logs, so it always knows the
///      current price on each chain without an oracle or an off-chain keeper.
///   2. Mirrors the user's protection rules from the destination guard's own events, so the guard stays
///      the source of truth for funds while the reactive side gets an executable copy.
///   3. Decides, per event, whether any armed rule is breached *and* whether the price it would act on is
///      corroborated: at least one other venue must publish a fresh quote of its own inside the band, and a
///      fresh venue outside the band blocks the sale outright. A single venue's dislocation is not a market
///      crash, and a venue that has gone quiet is an absent vote, not consent.
///   4. Computes the exact `minOut` floor for the protection swap from the mirrored reserves of the
///      execution venue, and carries both the decision time and the origin chain's price-observation time,
///      so the guard can age the decision and the price behind it separately.
///   5. Runs a per-rule state machine (Armed -> Pending -> Done/Failed, with an Abandoning window) with a
///      bounded attempt budget: every callback it issues is numbered, a callback that produces no answer is
///      retried after a cooldown, and a rule that has spent its attempts is asked to end on both chains. The
///      mirror keeps the slot until the guard's own end-of-rule event confirms it, because a mirror that
///      forgets a rule the chain holding the money still has is the deadlock this design exists to avoid.
contract PulseGuardReactive is AbstractReactive {
    /// @dev `None` means "this mirror has never seen a version for this user"; it is not a state a live rule
    /// can be in. `Abandoning` is the window between asking the guard to end a rule and the guard's own
    /// end-of-rule event arriving: the mirror keeps the slot (and keeps retrying) until Base acknowledges.
    enum RuleStatus {
        None,
        Armed,
        Pending,
        Done,
        Failed,
        Abandoning,
        Cancelled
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
        /// @dev When the *origin* chain says the price was published (the pool's own timestamp word, when the
        /// payload carries one). A log delivered late is an old price, not a fresh one.
        uint64 originTs;
        /// @dev Newest origin (block, logIndex) applied, so a late-arriving older log cannot roll the mirror back.
        uint64 lastBlock;
        uint64 lastIndex;
    }

    /// @dev Reservoirs a round of fires is priced against, moved forward after each sale.
    struct Sim {
        uint256 usdc;
        uint256 weth;
    }

    struct Rule {
        address user;
        uint256 amountWeth;
        uint256 stopPrice;
        uint256 nonce;
        uint16 maxSlippageBps;
        RuleStatus status;
        uint64 pendingUntil;
        /// @dev Decision number of the last callback issued for this rule version (0 when none yet).
        uint256 attemptId;
        /// @dev Callbacks issued for this version, refused or not. Bounded by MAX_DELIVERY_ATTEMPTS.
        uint8 attempts;
        /// @dev The user's own absolute payout floor, carried for the dashboard and the audit trail.
        uint256 minOutAbsolute;
        /// @dev How many times this mirror has asked the guard to end an exhausted rule. Bounded, so a
        /// channel that never delivers cannot spend REACT for ever on the same request.
        uint8 abandonTries;
    }

    // ---------------------------------------------------------------------------------------------
    // Event topics (topic0 of the logs this contract subscribes to)
    // ---------------------------------------------------------------------------------------------

    uint256 internal constant SYNC_TOPIC_0 = uint256(keccak256("Sync(uint256,uint256,uint256)"));
    /// @dev Uniswap-V2 shaped venues publish reserves as `Sync(uint112,uint112)`; both shapes are accepted.
    uint256 internal constant V2_SYNC_TOPIC_0 = uint256(keccak256("Sync(uint112,uint112)"));
    uint256 internal constant SWAP_TOPIC_0 = uint256(keccak256("Swap(address,address,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_REGISTERED_TOPIC_0 =
        uint256(keccak256("RuleRegistered(address,uint256,uint256,uint256,uint16,uint256,uint256)"));
    uint256 internal constant RULE_CANCELLED_TOPIC_0 =
        uint256(keccak256("RuleCancelled(address,uint256,uint256,uint256)"));
    uint256 internal constant RULE_PROTECTED_TOPIC_0 =
        uint256(keccak256("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_FAILED_TOPIC_0 =
        uint256(keccak256("RuleFailed(address,uint256,string,uint256,uint256)"));
    uint256 internal constant RULE_ATTEMPT_TOPIC_0 =
        uint256(keccak256("RuleAttemptRefused(address,string,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_DISCARDED_TOPIC_0 =
        uint256(keccak256("RuleAttemptDiscarded(address,string,uint256,uint256,uint256)"));
    /// @dev Not an end-of-rule event: the guard telling the mirror it will not act on a callback. Subscribed
    /// only so that a rule the mirror is still chasing can learn the guard no longer holds it at all.
    uint256 internal constant RULE_IGNORED_TOPIC_0 =
        uint256(keccak256("RuleCallbackIgnored(address,string,uint256,uint256)"));
    /// @dev `bytes32` of a 14-byte reason string, left-aligned exactly as a short ABI string word is.
    bytes32 internal constant REASON_NO_ACTIVE_RULE = bytes32("NO_ACTIVE_RULE");

    // ---------------------------------------------------------------------------------------------
    // Limits and defaults
    // ---------------------------------------------------------------------------------------------

    uint256 public constant MAX_VENUES = 4;
    uint256 public constant MAX_RULES = 32;
    /// @dev Bounds the work (and therefore the REACT cost) of a single reactive transaction.
    uint256 public constant MAX_FIRES_PER_REACT = 3;
    /// @dev A callback that has not produced an answer in this window is retried.
    uint64 public constant RETRY_COOLDOWN = 120;
    /// @dev A venue whose last usable log is older than this is not priced. A stale mirror is not a quote,
    /// and a stop-loss must never act on a number the venue has since disowned.
    uint64 public constant MAX_QUOTE_AGE = 3_600;
    uint64 public constant MIN_CALLBACK_GAS_LIMIT = 180_000;
    uint16 public constant MAX_SLIPPAGE_BPS = 1_000;
    /// @dev A venue quoting further than this from the execution venue is treated as manipulated, not as a
    /// trigger: the rule fires only when the price is corroborated by every other fresh venue.
    uint16 public constant MAX_VENUE_DEVIATION_BPS = 1_000;
    /// @dev Callbacks issued for one rule version before the rule is ended on both chains. Equal to the
    /// guard's own MAX_ATTEMPTS, so neither side can outlast the other.
    uint8 public constant MAX_DELIVERY_ATTEMPTS = 5;
    /// @dev How many times the mirror re-sends an abandon request before it stops spending REACT on one the
    /// channel will not deliver. The record stays (and says so) until the guard's own event arrives or the
    /// user cancels on Base.
    uint8 public constant MAX_ABANDON_TRIES = 3;
    /// @dev How far a venue's own timestamp may run ahead of this chain's clock. Anything further is a clock
    /// artefact, not an observation, and is dropped instead of narrowing into a reverting conversion.
    uint64 public constant MAX_ORIGIN_SKEW = 300;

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
    /// @dev Whether the user currently occupies a slot in `ruleUsers`; the rule struct itself outlives the
    /// slot so the highest version ever seen is never forgotten (a redelivered registration cannot revive it).
    mapping(address => bool) internal inTable;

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
    /// @dev The execution venue had a price but nothing independent to corroborate it: no fresh quote from any
    /// other venue, or a fresh one outside the band. No rule is evaluated on it.
    event VenueUncorroborated(address indexed execPool, uint256 price, uint256 freshVenues);
    event ReservesUpdated(address indexed pool, uint256 usdcReserve, uint256 wethReserve, uint256 timestamp);
    /// @dev The network refused to schedule a callback. The rule is untouched apart from the wasted attempt,
    /// and the rest of the round carries on: one rule's scheduling failure no longer unwinds the others.
    event CallbackRejected(address indexed user, uint256 attemptId, uint256 timestamp);
    /// @dev A rule spent its attempt budget and the guard was asked to end it. The slot stays until the
    /// guard's own end-of-rule event arrives: asking is not the same as being acknowledged.
    event RuleAbandonRequested(
        address indexed user, uint256 nonce, uint256 attempts, uint256 tryNumber, uint256 timestamp
    );
    /// @dev The abandon request was not acknowledged after the bounded number of tries. The mirror keeps the
    /// record (so nobody believes the rule is gone) and stops paying REACT for it; the user's `cancelRule()`
    /// on Base remains the release.
    event RuleAbandonUnacknowledged(address indexed user, uint256 nonce, uint256 tries, uint256 timestamp);
    /// @dev An end-of-rule event for a version this mirror never tracked; the version is remembered so a late
    /// registration cannot arm it afterwards.
    event RuleEndedUntracked(address indexed user, uint256 eventNonce, RuleStatus status);
    /// @dev A rule slot held by a rule that is no longer live was freed to make room.
    event RuleSlotReclaimed(address indexed user, uint256 nonce);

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
    /// @dev Deployment-time configuration: the guard is bound to its venue immutably, so repointing the
    ///      destination after the fact could leave Lasna deciding about one pool while the guard sells into
    ///      another. Re-pointing therefore needs a new guard and a new reactive contract, not a setter.
    function setDestination(uint256 chainId_, address guard_, uint16 slippageBps_) external onlyOwner {
        require(guard_ != address(0), "guard");
        require(chainId_ != 0, "chain");
        require(slippageBps_ <= MAX_SLIPPAGE_BPS, "slippage");
        require(guard == address(0), "destination fixed"); // one shot, at deployment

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
            originTs: 0,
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
        // The execution venue is where the guard sells: dropping it would leave the two chains bound to
        // different pools, so it goes with the contract, not with a setter.
        require(execPool != pool_, "exec venue");
        uint256 chainId = venue.chainId;
        if (!paused) _unsubscribeVenue(chainId, pool_);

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

    /// @notice The venue whose reserves price the protection swap and whose price is the trigger.
    /// @dev One shot at deployment, for the same reason as `setDestination`: the guard can only sell into
    ///      the venue it was deployed with, so a later switch here would make the two chains disagree. The
    ///      destination chain must already be fixed, so a venue can never be committed before the chain it
    ///      is compared against - the mismatch that used to be permanently unfixable.
    function setExecPool(address pool_) external onlyOwner {
        require(venues[pool_].registered, "unknown venue");
        require(destChainId != 0, "destination first");
        require(venues[pool_].chainId == destChainId, "wrong chain");
        require(execPool == address(0), "exec venue fixed");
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
            _settle(log_, RuleStatus.Cancelled);
        } else if (topic0 == RULE_PROTECTED_TOPIC_0) {
            _settle(log_, RuleStatus.Done);
        } else if (topic0 == RULE_FAILED_TOPIC_0) {
            _settle(log_, RuleStatus.Failed);
        } else if (topic0 == RULE_ATTEMPT_TOPIC_0) {
            _onAttemptAnswered(log_, true);
        } else if (topic0 == RULE_DISCARDED_TOPIC_0) {
            _onAttemptAnswered(log_, false);
        } else if (topic0 == RULE_IGNORED_TOPIC_0) {
            _onCallbackIgnored(log_);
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
        uint256 originTs;
        if (shape == 0) {
            (raw0, raw1, originTs) = abi.decode(log_.data, (uint256, uint256, uint256));
        } else if (shape == 1) {
            (,, raw0, raw1, originTs) = abi.decode(log_.data, (uint256, uint256, uint256, uint256, uint256));
        } else {
            // Decode as full words and bound afterwards: `abi.decode` to uint112 reverts on a payload whose
            // high bits are set, and a revert here is billed and pushes the contract towards debt.
            (uint256 v0, uint256 v1) = abi.decode(log_.data, (uint256, uint256));
            if (v0 > type(uint112).max || v1 > type(uint112).max) {
                emit MalformedLog(log_.contractAddress, log_.topic0, log_.data.length);
                return false;
            }
            raw0 = v0;
            raw1 = v1;
        }

        // The watermark advances for every log that decoded, including one whose reserves are refused, so a
        // late-arriving older log can never resurrect a price the venue has already left behind.
        venue.lastBlock = uint64(log_.blockNumber);
        venue.lastIndex = uint64(log_.logIndex);

        uint256 usdcReserve = venue.usdcIsToken0 ? raw0 : raw1;
        uint256 wethReserve = venue.usdcIsToken0 ? raw1 : raw0;

        if (usdcReserve == 0 || wethReserve == 0) {
            _invalidateQuote(venue, usdcReserve, wethReserve);
            return false;
        }
        if (usdcReserve > PulseMath.MAX_RESERVE || wethReserve > PulseMath.MAX_RESERVE) {
            _invalidateQuote(venue, usdcReserve, wethReserve);
            return false;
        }

        // The venue's own clock is bounded before it is narrowed to uint64: a payload carrying a wild value
        // must be dropped, not converted into a price nobody can age (or a uint64 that wraps). Read before the
        // equality check below, because the same reserves published again at a later time is a *fresh* quote:
        // a venue that has not traded must not age out of its freshness window just because nobody moved it.
        uint64 published = _boundedOriginTs(log_.contractAddress, log_.topic0, originTs);

        if (usdcReserve == venue.usdcReserve && wethReserve == venue.wethReserve) {
            // Same reserves, but a newer publication time: the venue is still standing behind this price. This
            // also prices a venue whose earlier log carried no time at all (a plain V2 `Sync`).
            if (published > venue.originTs) {
                venue.originTs = published;
                venue.updatedAt = uint64(block.timestamp);
                emit ReservesUpdated(venue.pool, usdcReserve, wethReserve, block.timestamp);
            }
            return false;
        }

        venue.usdcReserve = usdcReserve;
        venue.wethReserve = wethReserve;
        venue.updatedAt = uint64(block.timestamp);
        venue.originTs = published;

        emit ReservesUpdated(log_.contractAddress, usdcReserve, wethReserve, block.timestamp);
        return true;
    }

    /// @dev The origin timestamp we can trust: zero when the payload carried none, the venue's own value when
    /// it is a sane observation time, and dropped (with a record) when it could not be one.
    function _boundedOriginTs(address source_, uint256 topic0_, uint256 originTs_) private returns (uint64) {
        if (originTs_ == 0) return 0;
        if (originTs_ > block.timestamp + MAX_ORIGIN_SKEW || originTs_ > type(uint64).max) {
            emit MalformedLog(source_, topic0_, originTs_);
            return 0;
        }
        return uint64(originTs_);
    }

    /// @dev A venue that published an unusable state loses its quote until it publishes a usable one: the
    ///      last good price is not carried forward silently, because it may be the price that broke.
    function _invalidateQuote(Venue storage venue_, uint256 usdcReserve_, uint256 wethReserve_) private {
        venue_.usdcReserve = 0;
        venue_.wethReserve = 0;
        venue_.updatedAt = 0;
        venue_.originTs = 0;
        emit VenueAnomaly(venue_.pool, usdcReserve_, wethReserve_);
    }

    /// @dev Returns true when a usable rule was mirrored (and is therefore worth evaluating immediately).
    function _onRuleRegistered(LogRecord memory log_) private returns (bool) {
        address user = address(uint160(log_.topic1));
        // RuleRegistered(address indexed user, amountWeth, stopPrice, nonce, maxSlippageBps, minOutAbsolute, ts)
        if (log_.data.length != 192) {
            emit MalformedLog(guard, log_.topic0, log_.data.length);
            return false;
        }
        (uint256 amountWeth, uint256 stopPrice, uint256 nonce, uint256 toleranceWord, uint256 minOutAbsolute,) =
            abi.decode(log_.data, (uint256, uint256, uint256, uint256, uint256, uint256));
        // Decoded as a full word and bounded here: `abi.decode` to uint16 reverts on set high bits, and a
        // revert inside react() is billed.
        if (toleranceWord == 0 || toleranceWord > 2_000) {
            emit RuleRejected(user, "INVALID_TOLERANCE");
            return false;
        }
        uint16 maxSlippageBps = uint16(toleranceWord);

        if (amountWeth == 0 || stopPrice == 0) {
            emit RuleRejected(user, "INVALID_RULE");
            return false;
        }
        if (amountWeth > PulseMath.MAX_RESERVE) {
            // Out of range for the pool arithmetic: refusing it here keeps react() from reverting later.
            emit RuleRejected(user, "SIZE_OUT_OF_RANGE");
            return false;
        }

        Rule storage rule = rules[user];
        if (nonce == 0) {
            emit RuleRejected(user, "INVALID_RULE");
            return false;
        }
        // A redelivered older registration must not resurrect a rule the user has since replaced, or one
        // this mirror has already settled - the version counter survives the slot.
        if (nonce < rule.nonce) {
            emit RuleVersionMismatch(user, nonce, rule.nonce);
            return false;
        }
        if (nonce == rule.nonce) {
            // The same version the mirror is already tracking: a redelivery, or a `syncRule()` re-announcement.
            // It changes nothing at all - not the status, not the retry cooldown, not the attempt number - so a
            // duplicate cannot restart an in-flight decision or hand the user a second attempt budget.
            if (inTable[user]) return false;
            // Not tracked. The same version can only be adopted when this mirror never saw it; a version it
            // saw end stays ended (its terminal status is what `_settle` recorded), so a finished rule cannot
            // come back from a late delivery.
            if (rule.status != RuleStatus.None) {
                emit RuleVersionMismatch(user, nonce, rule.nonce);
                return false;
            }
        }
        if (!inTable[user]) {
            // Capacity is checked only after every slot that no longer holds a live rule has been reclaimed:
            // a mirror that refuses a live user because of its own stale entries is protecting nobody.
            if (ruleUsers.length >= MAX_RULES) {
                _reclaimDeadSlots();
                if (ruleUsers.length >= MAX_RULES) {
                    emit RuleRejected(user, "RULE_CAP");
                    return false;
                }
            }
            ruleUsers.push(user);
            inTable[user] = true;
        }

        rule.user = user;
        rule.amountWeth = amountWeth;
        rule.stopPrice = stopPrice;
        rule.nonce = nonce;
        rule.maxSlippageBps = maxSlippageBps;
        rule.minOutAbsolute = minOutAbsolute;
        rule.status = RuleStatus.Armed;
        rule.pendingUntil = 0;
        // A strictly newer version starts its own budget: nothing an old version spent (or its last decision
        // number) may follow the user into a rule they armed afterwards.
        rule.attempts = 0;
        rule.attemptId = 0;
        rule.abandonTries = 0;

        emit RuleMirrored(user, amountWeth, stopPrice);
        return true;
    }

    /// @dev Frees slots held by rules this mirror no longer tracks as live, and reports each one. A rule can
    /// only be in a terminal state and still in the table if its settlement was lost on the way here, so the
    /// sweep is safe: the guard remains the authority for the money either way. A rule whose abandon request
    /// went unacknowledged is also dead from this side (no REACT is spent on it any more) and is reclaimed the
    /// same way, with the record kept so the trail still says what happened.
    function _reclaimDeadSlots() private {
        uint256 i = 0;
        while (i < ruleUsers.length) {
            address user = ruleUsers[i];
            Rule storage rule = rules[user];
            bool live = rule.status == RuleStatus.Armed || rule.status == RuleStatus.Pending;
            // An `Abandoning` rule still inside its confirmation window is not dead: it is waiting for Base (or
            // for its own next retry). Only one that has explicitly given up (`pendingUntil` pinned to max after
            // the bounded retries) may be reclaimed for capacity.
            bool retrying = rule.status == RuleStatus.Abandoning && rule.pendingUntil != type(uint64).max;
            if (live || retrying) {
                i++;
                continue;
            }
            emit RuleSlotReclaimed(user, rule.nonce);
            _removeRule(user);
        }
    }

    /// @dev Word `i` of an ABI payload held in memory (bytes memory: length at data, content at data + 32).
    function _word(bytes memory data, uint256 i) private pure returns (uint256 v) {
        assembly {
            v := mload(add(add(data, 0x20), mul(i, 0x20)))
        }
    }

    /// @dev Reads the rule version an end-of-rule event refers to; a payload we cannot decode settles nothing.
    function _eventNonce(LogRecord memory log_, RuleStatus status) private pure returns (bool, uint256) {
        if (status == RuleStatus.Failed) {
            // RuleFailed(address,uint256,string,uint256,uint256): amountIn, offset, nonce, timestamp, string.
            // The nonce is read straight from its word: decoding the string would revert on a bad offset,
            // and a revert inside react() is still billed.
            if (log_.data.length < 160) return (false, 0);
            return (true, _word(log_.data, 2));
        }
        // RuleCancelled: amountWeth, nonce, timestamp   |   RuleProtected: amountIn, out, trigger, minOut, nonce, attemptId, ts
        uint256 expected = status == RuleStatus.Cancelled ? 96 : 224;
        if (log_.data.length != expected) return (false, 0);
        // RuleCancelled: nonce is word 1   |   RuleProtected: nonce is word 4
        uint256 word = status == RuleStatus.Cancelled ? 1 : 4;
        return (true, _word(log_.data, word));
    }

    /// @dev An attempt the guard answered - refused for a market reason, or discarded before it became one.
    /// Either way the callback is done with, and the mirror may price the next attempt from fresh reserves -
    /// but only when the event is about the attempt this rule is actually waiting for. A delayed answer to
    /// an earlier attempt can no longer clear a newer attempt's pending state.
    function _onAttemptAnswered(LogRecord memory log_, bool refused) private {
        address user = address(uint160(log_.topic1));
        if (!inTable[user]) return;
        Rule storage rule = rules[user];

        // Both payloads start with a dynamic string, so their static head is shifted by one word:
        //   RuleAttemptRefused(user, reason, nonce, attemptId, attemptsSoFar, ts)
        //   RuleAttemptDiscarded(user, reason, nonce, attemptId, ts)
        uint256 minimum = refused ? 192 : 160;
        if (log_.data.length < minimum) {
            emit MalformedLog(log_.contractAddress, log_.topic0, log_.data.length);
            return;
        }
        uint256 nonce = _word(log_.data, 1);
        uint256 attemptId = _word(log_.data, 2);
        if (nonce != rule.nonce || attemptId == 0 || attemptId != rule.attemptId) return;

        if (rule.status == RuleStatus.Pending) {
            rule.status = RuleStatus.Armed;
            // A refusal re-arms the rule, but not instantly: the next decision waits out the cooldown, so a
            // pool that keeps printing refused prices cannot spend the whole attempt budget in one second.
            rule.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;
            emit RuleSettled(user, RuleStatus.Armed, block.timestamp);
        }
    }

    function _settle(LogRecord memory log_, RuleStatus status) private {
        address user = address(uint160(log_.topic1));
        Rule storage rule = rules[user];
        (bool decoded, uint256 nonce) = _eventNonce(log_, status);
        if (!decoded) {
            emit MalformedLog(log_.contractAddress, log_.topic0, log_.data.length);
            return;
        }
        // Version 0 cannot exist: the guard's first rule is version 1. An event that names it is noise and
        // must not become a tombstone a real registration could later be compared against.
        if (nonce == 0) return;

        if (!inTable[user]) {
            // The mirror never tracked this rule (a delivery gap, or an event that overtook its registration).
            // Remember both the version and the fact that it ended, so a late registration of it cannot arm it
            // afterwards: a finished rule does not come back. An outcome it already recorded for the same
            // version is *not* overwritten - a late `RuleCancelled` (a user's `syncRule()` after a payment)
            // cannot rewrite "Done" into "Cancelled".
            if (nonce > rule.nonce || (nonce == rule.nonce && rule.status == RuleStatus.None)) {
                rule.nonce = nonce;
                rule.status = status;
                emit RuleEndedUntracked(user, nonce, status);
            }
            return;
        }

        if (nonce > rule.nonce) {
            // A newer version ended while an older one still occupied the slot: the guard is the authority, so
            // adopt the end of that version and free the slot. Without this the older entry would keep a slot
            // a live rule needs, and a redelivered registration of the finished version could revive it.
            rule.nonce = nonce;
            rule.status = status;
            rule.pendingUntil = 0;
            emit RuleSettled(user, status, block.timestamp);
            _removeRule(user);
            return;
        }
        if (nonce < rule.nonce) {
            // A callback for an older rule version reports its own nonce, so it cannot end the rule the user
            // armed afterwards.
            emit RuleVersionMismatch(user, nonce, rule.nonce);
            return;
        }

        rule.status = status;
        rule.pendingUntil = 0;
        emit RuleSettled(user, status, block.timestamp);
        // Terminal rules free their mirror slot: the cap counts live rules, not history. This is also the
        // acknowledgement that ends an `Abandoning` rule - the slot is held until the guard says it ended.
        _removeRule(user);
    }

    /// @dev The guard said it will not act on this callback because it has no *active* rule at the version the
    /// callback named. That is the missing acknowledgement for an `Abandoning` rule whose end-of-rule event was
    /// lost: the rule is not live on the chain that holds the money, so the mirror stops tracking it too. A
    /// `STALE_RULE` answer is not an end - the user armed a newer version, and that version has its own life.
    function _onCallbackIgnored(LogRecord memory log_) private {
        address user = address(uint160(log_.topic1));
        if (!inTable[user]) return;
        Rule storage rule = rules[user];
        // RuleCallbackIgnored(address, string reason, uint256 nonce, uint256 timestamp): a dynamic head, so
        // the reason offset is word 0, nonce word 1, timestamp word 2, length word 3, bytes word 4.
        if (log_.data.length < 5 * 32) {
            emit MalformedLog(log_.contractAddress, log_.topic0, log_.data.length);
            return;
        }
        if (_word(log_.data, 3) != 14 || _word(log_.data, 4) != uint256(REASON_NO_ACTIVE_RULE)) return;
        uint256 nonce = _word(log_.data, 1);
        if (nonce == 0 || nonce != rule.nonce) return;

        rule.status = RuleStatus.Cancelled;
        rule.pendingUntil = 0;
        emit RuleSettled(user, RuleStatus.Cancelled, block.timestamp);
        _removeRule(user);
    }
    /// @dev Frees the slot but keeps the version counter *and* the outcome: the struct is emptied of
    /// everything except those, so a later redelivery of a registration for a version that already ended is
    /// recognised as finished instead of re-arming it.
    function _removeRule(address user_) private {
        uint256 len = ruleUsers.length;
        for (uint256 i = 0; i < len; i++) {
            if (ruleUsers[i] == user_) {
                ruleUsers[i] = ruleUsers[len - 1];
                ruleUsers.pop();
                break;
            }
        }
        uint256 seen = rules[user_].nonce;
        RuleStatus outcome = rules[user_].status;
        delete rules[user_];
        rules[user_].nonce = seen;
        rules[user_].status = outcome;
        inTable[user_] = false;
    }

    // ---------------------------------------------------------------------------------------------
    // Decision
    // ---------------------------------------------------------------------------------------------

    function _evaluate() private {
        if (paused) return;
        address guard_ = guard;
        address execPool_ = execPool;
        if (guard_ == address(0) || execPool_ == address(0)) return;

        // Ending an exhausted rule does not depend on a price: a rule stuck in `Abandoning` must keep asking
        // Base even when the mirror cannot price anything - an unpriceable venue is one of the ways it gets
        // stuck. The price gate below is for *decisions*, not for bookkeeping.
        _retryAbandons();

        uint256 referencePrice = _venuePrice(execPool);
        if (referencePrice == type(uint256).max) return;

        uint256 triggerPrice = _triggerPrice(referencePrice);
        // No corroborated price means no decision: a rule is never fired on a quote the other venue
        // contradicts or fails to corroborate, and never re-armed on one either.
        if (triggerPrice == type(uint256).max) return;

        uint256 len = ruleUsers.length;
        if (len == 0) return;

        // Several rules can fire on one log. They all sell into the same venue, and each sale moves the
        // curve, so the reserves are simulated forward between fires: the second user's floor is computed
        // from the depth the first user left behind, not from a price that no longer exists.
        Sim memory sim = Sim({ usdc: venues[execPool_].usdcReserve, weth: venues[execPool_].wethReserve });
        _walkRules(triggerPrice, execPool_, len, sim);
    }

    /// @dev Re-sends the abandon request for every rule whose cooldown has run out. Runs before the price gate,
    /// with its own share of the per-reaction work budget.
    function _retryAbandons() private {
        uint256 len = ruleUsers.length;
        if (len == 0) return;
        uint64 nowTs = uint64(block.timestamp);
        uint256 start = cursor;
        uint256 work;
        for (uint256 i = 0; i < len && work < MAX_FIRES_PER_REACT; i++) {
            if (ruleUsers.length != len) break;
            address user = ruleUsers[(start + i) % len];
            Rule storage rule = rules[user];
            if (rule.status != RuleStatus.Abandoning) continue;
            if (nowTs < rule.pendingUntil) continue;
            work++;
            _abandon(user, rule);
        }
    }

    /// @dev One pass over the rule table for one decision. Split out of `_evaluate` so the walk keeps its
    /// locals inside the stack: this contract already spends most of its frames on the mirror and the
    /// decision path, and "too deep" is a compiler limit, not a design one.
    /// @dev Work, not just successes, is bounded: a scheduler that refuses every request must not let one
    /// reaction walk the whole table and ask for all 32 callbacks. Every attempt (or abandon) this round
    /// issues counts, whether the network accepted it or not.
    function _walkRules(uint256 triggerPrice_, address execPool_, uint256 len_, Sim memory sim_) private {
        uint256 start = cursor;
        uint256 fired;
        uint256 work;
        uint64 nowTs = uint64(block.timestamp);

        for (uint256 i = 0; i < len_ && work < MAX_FIRES_PER_REACT; i++) {
            // Ending a rule frees its slot by swapping the last entry into its place, which invalidates the
            // rest of this walk: the round stops here and the next log picks up from the new table.
            if (ruleUsers.length != len_) break;

            uint256 index = (start + i) % len_;
            address user = ruleUsers[index];
            Rule storage rule = rules[user];

            if (rule.status == RuleStatus.Armed) {
                if (triggerPrice_ > rule.stopPrice) continue;
                if (nowTs < rule.pendingUntil) continue; // a refused attempt waits out the cooldown
                work++;
                // The cursor advances for every attempt, not only for the ones that succeed: a rule whose
                // scheduling keeps failing at the head of the table would otherwise be asked for the whole
                // budget on every round while the rules behind it never get a turn.
                cursor = (index + 1) % len_;
                if (_attempt(user, rule, triggerPrice_, execPool_, sim_)) {
                    _simulateSale(execPool_, rule.amountWeth, sim_);
                    fired++;
                }
            } else if (rule.status == RuleStatus.Pending && nowTs >= rule.pendingUntil) {
                if (triggerPrice_ > rule.stopPrice) {
                    // Price recovered before the callback landed: re-arm instead of forcing the exit.
                    rule.status = RuleStatus.Armed;
                    rule.pendingUntil = 0;
                    emit RuleSettled(user, RuleStatus.Armed, block.timestamp);
                    continue;
                }
                work++;
                cursor = (index + 1) % len_;
                if (_attempt(user, rule, triggerPrice_, execPool_, sim_)) {
                    _simulateSale(execPool_, rule.amountWeth, sim_);
                    fired++;
                }
            } else if (rule.status == RuleStatus.Abandoning && nowTs >= rule.pendingUntil) {
                // The guard has not confirmed the end of this rule yet: ask again (bounded), never forget it.
                work++;
                _abandon(user, rule);
            }
        }
    }

    /// @dev One attempt at protecting a rule: issue a numbered callback, or - when the attempt budget is
    /// gone - ask the guard to end the rule. The mirror keeps its record of the rule until the guard's own
    /// end-of-rule event arrives: asking is not an acknowledgement.
    function _attempt(
        address user_,
        Rule storage rule_,
        uint256 triggerPrice_,
        address execPool_,
        Sim memory sim_
    ) private returns (bool) {
        if (rule_.attempts >= MAX_DELIVERY_ATTEMPTS) {
            _abandon(user_, rule_);
            return false;
        }
        if (_fire(user_, rule_, triggerPrice_, execPool_, sim_)) return true;

        // Unpriceable, or the scheduler refused: the attempt is spent either way, so a rule that can never
        // be acted on runs out of budget instead of retrying for ever. The cooldown keeps the next log from
        // hammering the same broken state.
        rule_.attempts += 1;
        rule_.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;
        return false;
    }

    /// @dev Asks the guard to end a rule whose attempt budget is spent, and keeps the slot until the guard's
    /// own `RuleFailed` for that version confirms it. Bounded: after MAX_ABANDON_TRIES the mirror stops
    /// spending REACT on a channel that is not delivering, says so, and keeps the record (the user's
    /// `cancelRule()` on Base remains the release for the escrow).
    function _abandon(address user_, Rule storage rule_) private {
        uint256 nonce = rule_.nonce;
        if (rule_.abandonTries >= MAX_ABANDON_TRIES) {
            if (rule_.pendingUntil != type(uint64).max) {
                rule_.pendingUntil = type(uint64).max;
                emit RuleAbandonUnacknowledged(user_, nonce, rule_.abandonTries, block.timestamp);
            }
            return;
        }

        rule_.abandonTries += 1;
        uint256 tries = rule_.abandonTries;
        bool acknowledgedPath = _request(
            abi.encodeWithSelector(PositionGuard.abandon.selector, address(0), user_, nonce)
        );
        rule_.status = RuleStatus.Abandoning;

        if (acknowledgedPath) {
            rule_.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;
            emit RuleAbandonRequested(user_, nonce, rule_.attempts, tries, block.timestamp);
            return;
        }

        emit CallbackRejected(user_, tries, block.timestamp);
        if (tries >= MAX_ABANDON_TRIES) {
            rule_.pendingUntil = type(uint64).max;
            emit RuleAbandonUnacknowledged(user_, nonce, tries, block.timestamp);
        } else {
            rule_.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;
        }
    }

    /// @dev How a sale of `amountIn_` into the venue moves the reserves the next fire is priced against.
    function _simulateSale(address pool_, uint256 amountIn_, Sim memory sim_) private view {
        uint256 out = PulseMath.amountOut(amountIn_, sim_.weth, sim_.usdc, _feeOf(pool_));
        sim_.usdc = sim_.usdc > out ? sim_.usdc - out : 0;
        sim_.weth = sim_.weth + amountIn_;
    }

    /// @dev Returns false when the rule could not be priced or the scheduler refused the callback.
    function _fire(
        address user_,
        Rule storage rule_,
        uint256 triggerPrice_,
        address execPool_,
        Sim memory sim_
    ) private returns (bool) {
        // The simulated sale must leave the venue inside the range the arithmetic can price, or the next
        // rule's floor would revert the whole (billed) reaction.
        if (sim_.weth + rule_.amountWeth > PulseMath.MAX_RESERVE) {
            emit RuleRejected(user_, "POOL_FULL");
            return false;
        }
        uint256 expectedOut = PulseMath.amountOut(rule_.amountWeth, sim_.weth, sim_.usdc, _feeOf(execPool_));
        if (expectedOut == 0) {
            emit RuleRejected(user_, "NO_DEPTH");
            return false;
        }

        // The floor the callback carries is never looser than the user's own tolerance: the guard will
        // re-measure the venue against that tolerance, so a looser number here would only be refused.
        uint256 bps = slippageBps < rule_.maxSlippageBps ? slippageBps : rule_.maxSlippageBps;
        uint256 minOut = PulseMath.applySlippage(expectedOut, bps);

        uint256 attemptId = rule_.attempts + 1;
        rule_.attemptId = attemptId;

        bytes memory payload = abi.encodeWithSelector(
            PositionGuard.protect.selector,
            address(0),
            user_,
            minOut,
            triggerPrice_,
            rule_.nonce,
            attemptId,
            _observedAt(execPool_),
            block.timestamp
        );

        if (!_request(payload)) {
            emit CallbackRejected(user_, attemptId, block.timestamp);
            return false;
        }

        rule_.attempts = uint8(attemptId);
        rule_.status = RuleStatus.Pending;
        rule_.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;

        fires += 1;
        lastFireAt = block.timestamp;
        lastTriggerPrice = triggerPrice_;
        lastTriggerUser = user_;
        lastMinOut = minOut;

        emit ProtectionRequested(user_, triggerPrice_, minOut, execPool_, block.timestamp);
        return true;
    }

    /// @dev Asks the network to schedule a callback. The call is isolated: a scheduler that refuses one
    /// request must not unwind the reserve update this reaction already applied, nor the callbacks it
    /// already requested for other users in the same transaction.
    function _request(bytes memory payload_) private returns (bool) {
        try SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: destChainId,
                recipient: guard,
                gasLimit: callbackGasLimit,
                payload: payload_
            })
        ) {
            return true;
        } catch {
            return false;
        }
    }

    /// @dev The origin time of the price this decision is built on. A venue is only priced when it published
    /// that time itself, so this is never the moment the mirror happened to receive a log.
    function _observedAt(address pool_) private view returns (uint256) {
        return uint256(venues[pool_].originTs);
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
        // A quote nobody has refreshed is not a quote - and the age that matters is the age the *origin*
        // chain gave it, not when the relay happened to deliver it. A venue that publishes no observation
        // time (a plain Uniswap-V2 `Sync`, whose payload carries no timestamp) can be mirrored but is not
        // priced: a number without a trustworthy time is exactly how a late delivery turns into a fresh
        // quote, and a stop-loss must never act on one.
        if (venue_.updatedAt == 0 || venue_.originTs == 0) return type(uint256).max;
        uint64 published = venue_.originTs;
        uint64 nowTs = uint64(block.timestamp);
        // Both comparisons are written as subtractions after an ordering check, so neither can overflow.
        if (nowTs > published && nowTs - published > MAX_QUOTE_AGE) return type(uint256).max;
        if (published > nowTs && published - nowTs > MAX_ORIGIN_SKEW) return type(uint256).max;
        return PulseMath.priceWethInUsdc(venue_.usdcReserve, venue_.usdcScale, venue_.wethReserve);
    }

    /// @dev The trigger is the *execution venue's* own price, because that is the price the position will
    /// actually be sold at - but only while at least one other venue corroborates it with a quote of its own
    /// that is fresh and inside the band. This is a quorum, not a veto: a venue with no fresh quote is not
    /// "no objection", it is an absent vote, and an absent vote cannot carry a sale. If the only venue with a
    /// price is the one the position would be sold into, nothing fires - that is the whole point of the
    /// second venue. A fresh venue further than the band away is reported as an anomaly and blocks the sale
    /// the same way.
    /// @return price_ The corroborated execution-venue price, or max uint256 when it is not corroborated.
    function _triggerPrice(uint256 referencePrice_) private returns (uint256 price_) {
        (uint256 fresh, uint256 agreeing, bool corroborated) = _vote(referencePrice_, true);
        if (!corroborated) {
            emit VenueUncorroborated(execPool, referencePrice_, fresh);
            return type(uint256).max;
        }
        if (fresh == 0 || agreeing == 0) {
            // No independent quote at all: one venue's price alone is not a market.
            emit VenueUncorroborated(execPool, referencePrice_, fresh);
            return type(uint256).max;
        }
        return referencePrice_;
    }

    /// @dev Counts the other venues' votes on `referencePrice_`, optionally reporting the ones that disagree.
    /// A quote is a vote only while it is fresh and priced.
    function _vote(uint256 referencePrice_, bool report_) private returns (uint256 fresh_, uint256 agreeing_, bool ok_) {
        uint256 band = (referencePrice_ * MAX_VENUE_DEVIATION_BPS) / PulseMath.BPS;
        ok_ = true;
        uint256 len = venueList.length;
        for (uint256 i = 0; i < len; i++) {
            address pool = venueList[i];
            if (pool == execPool) continue;

            uint256 quote = _venuePriceOf(venues[pool]);
            if (quote == type(uint256).max) continue;
            fresh_++;

            uint256 diff = quote > referencePrice_ ? quote - referencePrice_ : referencePrice_ - quote;
            if (diff > band) {
                if (report_) emit VenueAnomaly(pool, quote, referencePrice_);
                ok_ = false;
            } else {
                agreeing_++;
            }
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
        SYSTEM.subscribe(destChainId, guard_, RULE_ATTEMPT_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(destChainId, guard_, RULE_DISCARDED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(destChainId, guard_, RULE_IGNORED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function _unsubscribeGuard() private {
        address guard_ = guard;
        if (guard_ == address(0) || destChainId == 0) return;
        SYSTEM.unsubscribe(destChainId, guard_, RULE_REGISTERED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_CANCELLED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_PROTECTED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_FAILED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_ATTEMPT_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_DISCARDED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.unsubscribe(destChainId, guard_, RULE_IGNORED_TOPIC_0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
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

    /// @notice The price a stop is judged at: the execution venue's own quote (1e18-scaled USDC per WETH).
    /// @dev The same number the fill is priced against, so the reactive decision and the guard's own
    ///      verification can never be about two different prices. This is the raw venue quote: it is *not* a
    ///      statement that the quote is corroborated. Use `corroborationStatus()` for that, which is what the
    ///      dashboard labels.
    function currentTriggerPrice() external view returns (uint256 price_) {
        price_ = _venuePrice(execPool);
        if (price_ == type(uint256).max) return 0; // unpriced, reported as zero rather than a huge number
    }

    /// @notice Whether the execution venue's price is corroborated right now, and by how many venues.
    /// @return execPrice_   the execution venue's own quote, 0 when it has no fresh price
    /// @return fresh_       other venues with a fresh, priced quote
    /// @return agreeing_    of those, the ones inside the 10% band
    /// @return disagreeing_ of those, the ones outside it
    /// @return corroborated_ agreeing_ >= 1 and disagreeing_ == 0 and the execution venue is priced at all
    function corroborationStatus()
        external
        view
        returns (uint256 execPrice_, uint256 fresh_, uint256 agreeing_, uint256 disagreeing_, bool corroborated_)
    {
        uint256 price = _venuePrice(execPool);
        if (price == type(uint256).max) return (0, 0, 0, 0, false);
        execPrice_ = price;

        // A view cannot emit, so the votes are counted here without the anomaly report.
        uint256 band = (price * MAX_VENUE_DEVIATION_BPS) / PulseMath.BPS;
        uint256 len = venueList.length;
        for (uint256 i = 0; i < len; i++) {
            address pool = venueList[i];
            if (pool == execPool) continue;
            uint256 quote = _venuePriceOf(venues[pool]);
            if (quote == type(uint256).max) continue;
            fresh_++;
            uint256 diff = quote > price ? quote - price : price - quote;
            if (diff > band) disagreeing_++; else agreeing_++;
        }
        corroborated_ = fresh_ >= 1 && agreeing_ >= 1 && disagreeing_ == 0;
    }
}
