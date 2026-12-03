// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, Vm} from "forge-std/Test.sol";
import {TestAsset} from "../src/token/TestAsset.sol";
import {PulsePool} from "../src/amm/PulsePool.sol";
import {PositionGuard} from "../src/guard/PositionGuard.sol";
import {PulseGuardReactive} from "../src/reactive/PulseGuardReactive.sol";
import {IReactive} from "../src/reactive-lib/interfaces/IReactive.sol";
import {IPayable} from "../src/reactive-lib/interfaces/IPayable.sol";
import {MockSystem} from "./mocks/MockSystem.sol";

/// @title Cross-contract integration
/// @notice Both real contracts, one EVM, the real events as the only channel between them - nothing here
///         hand-writes a payload the guard would not emit. The tests exist because the two sides can only
///         disagree through the event loop, so the event loop is what gets exercised.
contract IntegrationTest is Test {
    uint256 internal constant BASE_SEPOLIA = 84532;
    address payable internal constant SYSTEM = payable(0x8888888888888888888888888888888888888888);

    MockSystem internal sys;
    TestAsset internal usdc;
    TestAsset internal weth;
    PulsePool internal alpha;
    PulsePool internal beta;
    PulseGuardReactive internal reactive;
    PositionGuard internal guard;

    address payable internal proxy = payable(makeAddr("callbackProxy"));
    address internal owner = address(this);
    address internal alice = makeAddr("alice");
    address internal trader = makeAddr("trader");

    uint256 internal constant STOP = 2_400e18;
    uint256 internal constant POSITION = 2e18;
    uint16 internal constant SLIP = 150;

    function setUp() public {
        MockSystem implementation = new MockSystem();
        vm.etch(SYSTEM, address(implementation).code);
        sys = MockSystem(SYSTEM);

        usdc = new TestAsset("Mock USDC", "mUSDC", 6, address(this));
        weth = new TestAsset("Mock WETH", "mWETH", 18, address(this));

        // The pools are deployed before the guard: the guard is bound to its venue at construction.
        alpha = new PulsePool(address(usdc), address(weth), 30);
        beta = new PulsePool(address(usdc), address(weth), 30);

        reactive = new PulseGuardReactive(address(this));
        guard =
            new PositionGuard{value: 1 ether}(
                IPayable(proxy), address(reactive), weth, usdc, address(alpha), address(beta)
            );

        reactive.addVenue(BASE_SEPOLIA, address(alpha), 30, true, 1e12);
        reactive.addVenue(BASE_SEPOLIA, address(beta), 30, true, 1e12);
        reactive.setDestination(BASE_SEPOLIA, address(guard), 100);
        reactive.setExecPool(address(alpha));

        usdc.mint(address(this), 1_000_000e6);
        weth.mint(address(this), 400e18);
        usdc.approve(address(alpha), type(uint256).max);
        weth.approve(address(alpha), type(uint256).max);
        usdc.approve(address(beta), type(uint256).max);
        weth.approve(address(beta), type(uint256).max);
        alpha.addLiquidity(200_000e6, 80e18, 0, block.timestamp + 1 hours);
        beta.addLiquidity(200_000e6, 80e18, 0, block.timestamp + 1 hours);

        weth.mint(alice, 10e18);
        weth.mint(trader, 100e18);
        vm.startPrank(alice);
        weth.approve(address(guard), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(trader);
        weth.approve(address(alpha), type(uint256).max);
        weth.approve(address(beta), type(uint256).max);
        vm.stopPrank();

        vm.recordLogs();
        _syncVenues();
    }

    // -------------------------------------------------------------------------------------------
    // The happy path, both contracts, real events only
    // -------------------------------------------------------------------------------------------

    function test_wholeLoop_usingOnlyTheEventsTheContractsEmit() public {
        // 1. the user arms a rule; the guard's own event is what the mirror consumes
        vm.startPrank(alice);
        guard.fund(POSITION);
        guard.registerRule(POSITION, STOP, SLIP);
        vm.stopPrank();
        _feedGuardEvent();

        assertEq(reactive.rulesLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
        assertEq(reactive.ruleAt(0).nonce, 1);

        // 2. a trade moves the execution venue through the stop
        vm.prank(trader);
        alpha.swapExactIn(address(weth), 3e18, 0, trader, block.timestamp + 1 hours);
        _feedPoolSwap(address(alpha));

        assertEq(sys.requestsLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));

        // 3. the proxy delivers exactly the payload the reactive contract requested
        (
            ,
            address payloadUser,
            uint256 minOut,
            uint256 price,
            uint256 version,
            uint256 attemptId,
            uint256 observedAt,
            uint256 decidedAt
        ) = _decodeProtect(sys.lastRequest().payload);
        assertEq(payloadUser, alice);
        assertEq(version, 1);
        assertEq(attemptId, 1);

        uint256 before = usdc.balanceOf(alice);
        vm.prank(proxy);
        guard.protect(
            address(reactive), payloadUser, minOut, price, version, attemptId, observedAt, decidedAt
        );
        uint256 paid = usdc.balanceOf(alice) - before;

        // 4. the guard's receipt is what settles the mirror, and both sides now say "done"
        _feedGuardEvent();
        assertEq(reactive.rulesLength(), 0); // slot freed
        assertEq(guard.activeRules(), 0);
        assertEq(guard.balance(alice), 0);
        assertGt(paid, 0);
        assertGe(paid, minOut);
    }

    // -------------------------------------------------------------------------------------------
    // Cancel and re-arm, from the guard's real events
    // -------------------------------------------------------------------------------------------

    /// @dev A cancel emitted by the *real* guard must clear the mirror. (A hand-written event with the
    ///      wrong version is exactly how this bug survived the unit tests before.)
    function test_cancelEventFromTheGuardClearsTheMirror() public {
        vm.startPrank(alice);
        guard.fund(POSITION);
        guard.registerRule(POSITION, STOP, SLIP);
        vm.stopPrank();
        _feedGuardEvent();
        assertEq(reactive.rulesLength(), 1);

        vm.prank(alice);
        guard.cancelRule();
        _feedGuardEvent();

        assertEq(reactive.rulesLength(), 0);
        assertEq(guard.activeRules(), 0);
        assertEq(guard.freeBalance(alice), POSITION);
    }

    /// @dev Cancel, re-arm, then a callback queued for the cancelled version arrives late: the guard keeps
    ///      the new rule, the mirror keeps tracking it, and the funds are untouched.
    function test_lateCallbackForACancelledVersionDoesNotEndTheNewRule() public {
        vm.startPrank(alice);
        guard.fund(POSITION);
        guard.registerRule(POSITION, STOP, SLIP); // v1
        vm.stopPrank();
        _feedGuardEvent();

        vm.prank(trader);
        alpha.swapExactIn(address(weth), 3e18, 0, trader, block.timestamp + 1 hours);
        _feedPoolSwap(address(alpha)); // v1 fires, callback queued
        (,, uint256 minOutV1, uint256 priceV1,,,,) = _decodeProtect(sys.lastRequest().payload);

        // the user changes their mind before the callback lands
        vm.startPrank(alice);
        guard.cancelRule();
        guard.registerRule(POSITION, 2_300e18, SLIP); // v2: still below the current 2,322.8
        vm.stopPrank();
        _feedGuardEvent(); // cancel (v1) and register (v2) arrive in order

        assertEq(reactive.rulesLength(), 1);
        assertEq(reactive.ruleAt(0).nonce, 2);

        // the stale delivery arrives
        vm.prank(proxy);
        guard.protect(address(reactive), alice, minOutV1, priceV1, 1, 1, block.timestamp, block.timestamp);
        _feedGuardEvent();

        assertEq(usdc.balanceOf(alice), 0); // nothing sold
        assertEq(guard.balance(alice), POSITION);
        assertEq(reactive.rulesLength(), 1); // the re-armed rule is still tracked
        assertEq(reactive.ruleAt(0).nonce, 2);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));

        // and v2 still protects the position: 1 mWETH takes the venue under its own 2,300 stop. The second
        // venue trades down with it, because a stop fires on a corroborated price and not on one alone.
        vm.prank(trader);
        alpha.swapExactIn(address(weth), 1e18, 0, trader, block.timestamp + 1 hours);
        _feedPoolSwap(address(alpha));
        vm.prank(trader);
        beta.swapExactIn(address(weth), 1e18, 0, trader, block.timestamp + 1 hours);
        _feedPoolSwap(address(beta));
        assertEq(sys.requestsLength(), 2);
    }

    // -------------------------------------------------------------------------------------------
    // The guard is the authority: a decision it refuses cannot end the user's rule silently
    // -------------------------------------------------------------------------------------------

    /// @dev A manipulated second venue may not decide the sale, so the reactive side never fires on it and
    ///      the guard is never asked to refuse. Both chains keep the rule.
    function test_secondVenueSignalDoesNotFireOrEndTheRule() public {
        vm.startPrank(alice);
        guard.fund(POSITION);
        guard.registerRule(POSITION, STOP, SLIP);
        vm.stopPrank();
        _feedGuardEvent();

        vm.prank(trader);
        beta.swapExactIn(address(weth), 5e18, 0, trader, block.timestamp + 1 hours);
        _feedPoolSwap(address(beta));

        assertEq(sys.requestsLength(), 0);
        assertEq(reactive.rulesLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
        assertEq(guard.activeRules(), 1);
    }

    /// @dev After a pause the mirror has no rule; the user's own re-announcement (syncRule) restores it,
    /// and the position is protected again without re-registering anything.
    function test_userReAnnouncesALostRule() public {
        // the rule is armed while the reactive contract is paused: the event is emitted, nobody consumes it
        reactive.pause();
        vm.startPrank(alice);
        guard.fund(POSITION);
        guard.registerRule(POSITION, STOP, SLIP);
        vm.stopPrank();
        _feedGuardEvent(); // paused: react() ignores it
        reactive.unpause();
        assertEq(reactive.rulesLength(), 0);

        vm.prank(trader);
        alpha.swapExactIn(address(weth), 3e18, 0, trader, block.timestamp + 1 hours);
        _feedPoolSwap(address(alpha));
        assertEq(sys.requestsLength(), 0); // the mirror does not know the rule yet

        // the user asks the guard to re-announce it: the mirror picks it up and protects immediately
        vm.prank(alice);
        guard.syncRule();
        _feedGuardEvent();
        assertEq(reactive.rulesLength(), 1);
        assertEq(sys.requestsLength(), 1);
    }

    /// @dev A price that recovered when the callback lands: the guard refuses the attempt, the mirror re-arms
    /// from the guard's own event, and the next crossing is protected without the user doing anything.
    function test_recoveredPriceDoesNotTakeTheProtectionAway() public {
        vm.startPrank(alice);
        guard.fund(POSITION);
        guard.registerRule(POSITION, STOP, SLIP);
        vm.stopPrank();
        _feedGuardEvent();

        vm.prank(trader);
        alpha.swapExactIn(address(weth), 3e18, 0, trader, block.timestamp + 1 hours);
        alpha.swapExactIn(address(usdc), 5_000e6, 0, trader, block.timestamp + 1 hours); // price back above the stop
        _feedPoolSwap(address(alpha));

        (
            ,,
            uint256 minOut,
            uint256 price,
            uint256 version,
            uint256 attemptId,
            uint256 observedAt,
            uint256 decidedAt
        ) = _decodeProtect(sys.lastRequest().payload);
        vm.prank(proxy);
        guard.protect(address(reactive), user(), minOut, price, version, attemptId, observedAt, decidedAt);
        _feedGuardEvent(); // RuleAttemptRefused

        assertEq(usdc.balanceOf(alice), 0);
        assertEq(guard.activeRules(), 1); // still protected
        assertEq(reactive.rulesLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));

        // and the next crossing still fires once the refusal cooldown has passed
        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        vm.prank(trader);
        alpha.swapExactIn(address(weth), 3e18, 0, trader, block.timestamp + 1 hours);
        _feedPoolSwap(address(alpha));
        assertEq(sys.requestsLength(), 2);
    }

    // -------------------------------------------------------------------------------------------
    // Helpers: deliver the real logs the way Reactive Network does
    // -------------------------------------------------------------------------------------------

    uint256 internal seq;

    function user() internal view returns (address) {
        return alice;
    }

    function _feedGuardEvent() internal {
        _feedAll(address(guard));
    }

    function _feedPoolSwap(address pool) internal {
        _feedAll(pool);
    }

    /// @dev Delivers every log the address emitted since the last drain, in chain order, exactly as the
    ///      network would: a swap emits Swap *and* Sync, and both are subscribed.
    function _feedAll(address emitter) internal {
        Vm.Log[] memory entries = vm.getRecordedLogs();
        vm.recordLogs();

        uint256 found;
        for (uint256 i = 0; i < entries.length; i++) {
            if (entries[i].emitter == emitter) found++;
        }
        require(found > 0, "no log from that address");

        for (uint256 i = 0; i < entries.length; i++) {
            Vm.Log memory entry = entries[i];
            if (entry.emitter != emitter) continue;
            IReactive.LogRecord memory record = IReactive.LogRecord({
                chainId: BASE_SEPOLIA,
                contractAddress: entry.emitter,
                topic0: uint256(entry.topics[0]),
                topic1: entry.topics.length > 1 ? uint256(entry.topics[1]) : 0,
                topic2: entry.topics.length > 2 ? uint256(entry.topics[2]) : 0,
                topic3: entry.topics.length > 3 ? uint256(entry.topics[3]) : 0,
                data: entry.data,
                blockNumber: ++seq,
                opCode: 2,
                blockHash: 0,
                txHash: 0,
                logIndex: seq
            });
            vm.prank(SYSTEM);
            reactive.react(record);
        }
    }

    function _syncVenues() internal {
        address[2] memory pools = [address(alpha), address(beta)];
        for (uint256 i = 0; i < pools.length; i++) {
            (uint256 r0, uint256 r1) = PulsePool(pools[i]).getReserves();
            vm.prank(SYSTEM);
            reactive.react(
                IReactive.LogRecord({
                    chainId: BASE_SEPOLIA,
                    contractAddress: pools[i],
                    topic0: uint256(keccak256("Sync(uint256,uint256,uint256)")),
                    topic1: 0,
                    topic2: 0,
                    topic3: 0,
                    data: abi.encode(r0, r1, block.timestamp),
                    blockNumber: ++seq,
                    opCode: 2,
                    blockHash: 0,
                    txHash: 0,
                    logIndex: seq
                })
            );
        }
    }

    function _decodeProtect(bytes memory payload_)
        internal
        pure
        returns (
            address sender,
            address payloadUser,
            uint256 minOut,
            uint256 price,
            uint256 nonce,
            uint256 attemptId,
            uint256 observedAt,
            uint256 decidedAt
        )
    {
        require(bytes4(payload_) == PositionGuard.protect.selector, "selector");
        bytes memory args = new bytes(payload_.length - 4);
        for (uint256 i = 0; i < args.length; i++) {
            args[i] = payload_[i + 4];
        }
        return abi.decode(args, (address, address, uint256, uint256, uint256, uint256, uint256, uint256));
    }
}
