// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { IReactive } from "../src/reactive-lib/interfaces/IReactive.sol";
import { PulseGuardReactive } from "../src/reactive/PulseGuardReactive.sol";
import { PositionGuard } from "../src/guard/PositionGuard.sol";
import { PulseMath } from "../src/library/PulseMath.sol";
import { MockSystem } from "./mocks/MockSystem.sol";

contract PulseGuardReactiveTest is Test {
    uint64 internal seq;
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant ETH_SEPOLIA = 11_155_111;
    address payable internal constant SYSTEM = payable(0x8888888888888888888888888888888888888888);

    uint256 internal constant SYNC_TOPIC_0 = uint256(keccak256("Sync(uint256,uint256,uint256)"));
    uint256 internal constant SWAP_TOPIC_0 =
        uint256(keccak256("Swap(address,address,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_REGISTERED_TOPIC_0 =
        uint256(keccak256("RuleRegistered(address,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_CANCELLED_TOPIC_0 =
        uint256(keccak256("RuleCancelled(address,uint256,uint256,uint256)"));
    uint256 internal constant RULE_PROTECTED_TOPIC_0 =
        uint256(keccak256("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256)"));
    uint256 internal constant RULE_FAILED_TOPIC_0 =
        uint256(keccak256("RuleFailed(address,uint256,string,uint256,uint256)"));

    MockSystem internal sys;
    PulseGuardReactive internal reactive;

    address internal owner = makeAddr("owner");
    address internal poolA = makeAddr("poolA"); // execution venue on Base Sepolia
    address internal poolB = makeAddr("poolB"); // second venue on Ethereum Sepolia
    address internal guardAddr = makeAddr("guard");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        MockSystem implementation = new MockSystem();
        vm.etch(SYSTEM, address(implementation).code);
        sys = MockSystem(SYSTEM);

        reactive = new PulseGuardReactive(owner);

        vm.startPrank(owner);
        reactive.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);
        reactive.addVenue(ETH_SEPOLIA, poolB, 30, true, 1e12);
        reactive.setDestination(BASE_SEPOLIA, guardAddr, 100);
        reactive.setExecPool(poolA);
        vm.stopPrank();

        // Seed both mirrors: 2,500 USDC per WETH on each venue.
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        _sync(poolB, ETH_SEPOLIA, 200_000e6, 80e18);
    }

    // -------------------------------------------------------------------------------------------
    // Subscriptions
    // -------------------------------------------------------------------------------------------

    function test_subscriptions_coverVenuesAndGuard() public view {
        assertEq(sys.activeSubscriptions(), 10); // 2 venues x (Sync + V2 Sync + Swap) + 4 guard events
    }

    function test_pause_unsubscribesEverything() public {
        vm.prank(owner);
        reactive.pause();
        assertEq(sys.activeSubscriptions(), 0);

        vm.prank(owner);
        reactive.unpause();
        assertEq(sys.activeSubscriptions(), 10);
    }

    function test_removeVenue_dropsSubscriptionsAndExecPool() public {
        vm.startPrank(owner);
        reactive.setExecPool(poolA);
        reactive.removeVenue(poolA);
        vm.stopPrank();

        // one venue left: Sync + V2 Sync + Swap, plus the four guard events
        assertEq(sys.activeSubscriptions(), 7);
        assertEq(reactive.execPool(), address(0));
        assertEq(reactive.venuesLength(), 1);
    }

    function test_addVenue_rejectsDuplicatesAndCap() public {
        vm.startPrank(owner);
        vm.expectRevert();
        reactive.addVenue(BASE_SEPOLIA, poolA, 30, true, 1e12);

        reactive.addVenue(BASE_SEPOLIA, makeAddr("poolC"), 30, true, 1e12);
        reactive.addVenue(BASE_SEPOLIA, makeAddr("poolD"), 30, true, 1e12);
        vm.expectRevert();
        reactive.addVenue(BASE_SEPOLIA, makeAddr("poolE"), 30, true, 1e12);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------------------------
    // Mirror
    // -------------------------------------------------------------------------------------------

    function test_react_updatesMirrorFromSync() public {
        _sync(poolA, BASE_SEPOLIA, 250_000e6, 100e18);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    function test_react_ignoresUnknownVenue() public {
        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, makeAddr("rogue"), SYNC_TOPIC_0, address(0), abi.encode(1e6, 1e18, block.timestamp))
        );
        assertEq(reactive.venuesLength(), 2);
        assertEq(sys.requestsLength(), 0);
    }

    function test_react_ignoresChainMismatch() public {
        vm.prank(SYSTEM);
        reactive.react(_record(1, poolA, SYNC_TOPIC_0, address(0), abi.encode(1e6, 1e18, block.timestamp)));
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    function test_react_ignoresEmptyReserves() public {
        _sync(poolA, BASE_SEPOLIA, 0, 0);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    function test_react_rejectsNonSystemCaller() public {
        vm.expectRevert();
        vm.prank(bob);
        reactive.react(_record(BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(1e6, 1e18, block.timestamp)));
    }

    // -------------------------------------------------------------------------------------------
    // Rule mirroring
    // -------------------------------------------------------------------------------------------

    function test_ruleRegistrationIsMirrored() public {
        _registerRule(bob, 2e18, 2_400e18);

        assertEq(reactive.rulesLength(), 1);
        PulseGuardReactive.Rule memory rule = reactive.ruleAt(0);
        assertEq(rule.user, bob);
        assertEq(rule.amountWeth, 2e18);
        assertEq(rule.stopPrice, 2_400e18);
        assertEq(uint256(rule.status), uint256(PulseGuardReactive.RuleStatus.Armed));
    }

    function test_ruleArmedBelowPriceFiresImmediately() public {
        // 2,600 stop while every venue quotes 2,500: the position is already past its stop.
        _registerRule(bob, 2e18, 2_600e18);
        assertEq(sys.requestsLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));
    }

    function test_ruleRegistrationRejectsZeroStop() public {
        _registerRule(bob, 2e18, 0);
        assertEq(reactive.rulesLength(), 0);
    }

    function test_ruleFromOtherContractIsIgnored() public {
        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                makeAddr("fakeGuard"),
                RULE_REGISTERED_TOPIC_0,
                bob,
                abi.encode(2e18, 2_400e18, 1, block.timestamp)
            )
        );
        assertEq(reactive.rulesLength(), 0);
    }

    function test_ruleCancellationRemovesRule() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(SYSTEM);
        reactive.react(_record(BASE_SEPOLIA, guardAddr, RULE_CANCELLED_TOPIC_0, bob, abi.encode(2e18, 1, block.timestamp)));
        assertEq(reactive.rulesLength(), 0);
    }

    function test_ruleCapIsEnforced() public {
        for (uint256 i = 0; i < reactive.MAX_RULES(); i++) {
            _registerRule(address(uint160(1000 + i)), 1e18, 2_400e18);
        }
        assertEq(reactive.rulesLength(), reactive.MAX_RULES());

        _registerRule(makeAddr("overflow"), 1e18, 2_400e18);
        assertEq(reactive.rulesLength(), reactive.MAX_RULES());
    }

    // -------------------------------------------------------------------------------------------
    // Trigger logic
    // -------------------------------------------------------------------------------------------

    function test_noCallbackWhilePriceIsAboveStop() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e17, 199_800e6, 80.1e18); // price ~2,494
        assertEq(sys.requestsLength(), 0);
    }

    function test_priceCross_firesOneCallbackWithComputedMinOut() public {
        _registerRule(bob, 2e18, 2_400e18);

        uint256 usdcReserve = 194_000e6;
        uint256 wethReserve = 81e18; // 2,395 USDC per WETH
        _swap(poolA, BASE_SEPOLIA, 1e18, usdcReserve, wethReserve);

        assertEq(sys.requestsLength(), 1);
        MockSystem.Request memory request = sys.lastRequest();
        assertEq(request.chainId, BASE_SEPOLIA);
        assertEq(request.recipient, guardAddr);
        assertEq(request.gasLimit, reactive.callbackGasLimit());

        uint256 expectedOut = PulseMath.amountOut(2e18, wethReserve, usdcReserve, 30);
        uint256 expectedMinOut = PulseMath.applySlippage(expectedOut, 100);

        (address sender_, address user_, uint256 minOut_, uint256 price_) = _decodeProtect(request.payload);
        assertEq(sender_, address(0));
        assertEq(user_, bob);
        assertEq(minOut_, expectedMinOut);
        assertEq(price_, (usdcReserve * 1e12 * 1e18) / wethReserve);

        assertEq(reactive.fires(), 1);
        assertEq(reactive.lastTriggerUser(), bob);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Pending));
    }

    function test_pendingRuleIsNotFiredTwiceWithinCooldown() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        _swap(poolA, BASE_SEPOLIA, 1e18, 193_000e6, 82e18);
        assertEq(sys.requestsLength(), 1);
    }

    function test_pendingRuleIsRetriedAfterCooldown() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 193_000e6, 82e18);
        assertEq(sys.requestsLength(), 2);
    }

    function test_pendingRuleRearmsWhenPriceRecovers() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _sync(poolA, BASE_SEPOLIA, 205_000e6, 80e18); // 2,562
        assertEq(sys.requestsLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
    }

    function test_protectedEventSettlesTheRule() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);

        vm.prank(SYSTEM);
        reactive.react(
            _record(
                BASE_SEPOLIA,
                guardAddr,
                RULE_PROTECTED_TOPIC_0,
                bob,
                abi.encode(2e18, 4_800e6, 2_395e18, 4_750e6, 1, block.timestamp)
            )
        );

        // A settled rule frees its mirror slot, so the table is empty and cannot starve later rules.
        assertEq(reactive.rulesLength(), 0);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        _swap(poolA, BASE_SEPOLIA, 1e18, 190_000e6, 83e18);
        assertEq(sys.requestsLength(), 1);
    }

    function test_failedProtectionIsTerminal() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);

        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, guardAddr, RULE_FAILED_TOPIC_0, bob, abi.encode(2e18, "SWAP_REVERTED", 1, block.timestamp))
        );

        // Failed is terminal too: the mirror drops the rule and the user re-arms explicitly.
        assertEq(reactive.rulesLength(), 0);
    }

    /// @dev A callback queued for rule v1 that fails must not unhook the rule the user re-armed as v2.
    function test_staleFailureDoesNotEndTheRearmedRule() public {
        _registerRule(bob, 2e18, 2_400e18); // v1
        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, guardAddr, RULE_REGISTERED_TOPIC_0, bob, abi.encode(1e18, 2_420e18, 2, block.timestamp))
        ); // v2 replaces it

        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, guardAddr, RULE_FAILED_TOPIC_0, bob, abi.encode(0, "STALE_RULE", 1, block.timestamp))
        );

        // The re-armed rule is still there, still armed, and still able to fire.
        assertEq(reactive.rulesLength(), 1);
        assertEq(uint256(reactive.ruleAt(0).status), uint256(PulseGuardReactive.RuleStatus.Armed));
        assertEq(reactive.ruleAt(0).nonce, 2);

        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18); // 2,395 is under the re-armed 2,420 stop
        assertEq(sys.requestsLength(), 1);
    }

    /// @dev The same failure, but naming the version the mirror tracks, does end it.
    function test_matchingFailureEndsTheRule() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, guardAddr, RULE_FAILED_TOPIC_0, bob, abi.encode(2e18, "SWAP_REVERTED", 1, block.timestamp))
        );
        assertEq(reactive.rulesLength(), 0);
    }

    function test_anomalousVenueIsIgnored() public {
        _registerRule(bob, 2e18, 2_400e18);

        // Venue B quotes 1,200 USDC per WETH: >10% away from the 2,500 reference, so it is not a trigger.
        _sync(poolB, ETH_SEPOLIA, 120_000e6, 100e18);
        assertEq(sys.requestsLength(), 0);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    function test_healthySecondVenueCanTrigger() public {
        _registerRule(bob, 2e18, 2_400e18);

        // Venue B drops 4% to 2,400 while venue A stays at 2,500: the lowest credible quote triggers.
        _sync(poolB, ETH_SEPOLIA, 192_000e6, 80e18);
        assertEq(sys.requestsLength(), 1);
        assertEq(reactive.lastTriggerPrice(), 2_400e18);
    }

    function test_maxFiresPerReactAndCursorRotation() public {
        for (uint256 i = 0; i < 5; i++) {
            _registerRule(address(uint160(2000 + i)), 1e18, 2_400e18);
        }

        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), reactive.MAX_FIRES_PER_REACT());

        _swap(poolA, BASE_SEPOLIA, 1e18, 193_500e6, 81.2e18);
        assertEq(sys.requestsLength(), 5);
    }

    function test_pausedContractDoesNothing() public {
        _registerRule(bob, 2e18, 2_400e18);
        vm.prank(owner);
        reactive.pause();

        vm.prank(SYSTEM);
        reactive.react(_record(BASE_SEPOLIA, poolA, SWAP_TOPIC_0, address(0), abi.encode(1e18, 0, 194_000e6, 81e18, block.timestamp)));
        assertEq(sys.requestsLength(), 0);
    }

    function test_execPoolMustLiveOnTheDestinationChain() public {
        // poolB is on the other origin chain: the guard could never sell into it, so the config is refused.
        vm.prank(owner);
        vm.expectRevert(bytes("wrong chain"));
        reactive.setExecPool(poolB);
    }

    function test_noCallbackWithoutExecPool() public {
        vm.startPrank(owner);
        reactive.setExecPool(poolA);
        reactive.removeVenue(poolA);
        vm.stopPrank();

        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 0);
    }

    function test_pokeReevaluatesWithoutNewLog() public {
        _registerRule(bob, 2e18, 2_400e18);
        _swap(poolA, BASE_SEPOLIA, 1e18, 194_000e6, 81e18);
        assertEq(sys.requestsLength(), 1);

        vm.warp(block.timestamp + reactive.RETRY_COOLDOWN() + 1);
        vm.prank(owner);
        reactive.poke();
        assertEq(sys.requestsLength(), 2);
    }

    function test_onlyOwnerCanPoke() public {
        vm.expectRevert();
        vm.prank(bob);
        reactive.poke();
    }

    function testFuzz_priceCrossNeverReverts(uint96 usdcReserve, uint96 wethReserve) public {
        _registerRule(bob, 2e18, 2_400e18);
        uint256 usdcR = bound(uint256(usdcReserve), 1e6, 1e15);
        uint256 wethR = bound(uint256(wethReserve), 1e15, 1e21);
        _swap(poolA, BASE_SEPOLIA, 1e18, usdcR, wethR);
        assertLe(sys.requestsLength(), 1);
    }

    // -------------------------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------------------------

    function _record(uint256 chainId_, address contract_, uint256 topic0_, address topic1_, bytes memory data_)
        internal
        returns (IReactive.LogRecord memory)
    {
        return IReactive.LogRecord({
            chainId: chainId_,
            contractAddress: contract_,
            topic0: topic0_,
            topic1: uint256(uint160(topic1_)),
            topic2: 0,
            topic3: 0,
            data: data_,
            blockNumber: ++seq,
            opCode: 2,
            blockHash: 0,
            txHash: 0,
            logIndex: seq
        });
    }

    function _sync(address pool_, uint256 chainId_, uint256 usdc_, uint256 weth_) internal {
        vm.prank(SYSTEM);
        reactive.react(_record(chainId_, pool_, SYNC_TOPIC_0, address(0), abi.encode(usdc_, weth_, block.timestamp)));
    }

    function _swap(address pool_, uint256 chainId_, uint256 amountIn_, uint256 reserve0_, uint256 reserve1_) internal {
        vm.prank(SYSTEM);
        reactive.react(
            _record(chainId_, pool_, SWAP_TOPIC_0, address(0), abi.encode(amountIn_, 0, reserve0_, reserve1_, block.timestamp))
        );
    }

    uint256 internal constant V2_SYNC_TOPIC_0 = uint256(keccak256("Sync(uint112,uint112)"));

    /// @dev A real Uniswap-V2 pair publishes reserves as `Sync(uint112,uint112)`; the mirror accepts both shapes.
    function test_uniswapV2SyncShapeIsMirrored() public {
        _registerRule(bob, 2e18, 2_400e18);

        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, poolA, V2_SYNC_TOPIC_0, address(0), abi.encode(uint112(250_000e6), uint112(100e18)))
        );
        assertEq(reactive.currentTriggerPrice(), 2_500e18);
        assertEq(sys.requestsLength(), 0);

        // The same pair trades down 4%: the V2-shaped log alone must be enough to fire the rule.
        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, poolA, V2_SYNC_TOPIC_0, address(0), abi.encode(uint112(240_000e6), uint112(100e18)))
        );
        assertEq(reactive.lastTriggerPrice(), 2_400e18);
        assertEq(sys.requestsLength(), 1);
    }

    /// @dev A malformed payload on a subscribed topic must be dropped: a revert here is still billed.
    function test_malformedLogIsDroppedNotReverted() public {
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        uint256 priceBefore = reactive.currentTriggerPrice();

        vm.prank(SYSTEM);
        reactive.react(_record(BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(uint128(1), uint128(2))));

        assertEq(reactive.currentTriggerPrice(), priceBefore);
    }

    /// @dev An older origin log that arrives late must not roll the mirror back to a stale price.
    function test_staleOriginLogCannotRollBackTheMirror() public {
        _sync(poolA, BASE_SEPOLIA, 200_000e6, 80e18);
        IReactive.LogRecord memory old = _record(
            BASE_SEPOLIA, poolA, SYNC_TOPIC_0, address(0), abi.encode(190_000e6, 100e18)
        );
        _sync(poolA, BASE_SEPOLIA, 250_000e6, 100e18);
        assertEq(reactive.currentTriggerPrice(), 2_500e18);

        vm.prank(SYSTEM);
        reactive.react(old); // older (block, logIndex) than what the mirror already applied

        assertEq(reactive.currentTriggerPrice(), 2_500e18);
    }

    function _registerRule(address user_, uint256 amount_, uint256 stop_) internal {
        vm.prank(SYSTEM);
        reactive.react(
            _record(BASE_SEPOLIA, guardAddr, RULE_REGISTERED_TOPIC_0, user_, abi.encode(amount_, stop_, 1, block.timestamp))
        );
    }

    function _decodeProtect(bytes memory payload_)
        internal
        pure
        returns (address sender_, address user_, uint256 minOut_, uint256 price_)
    {
        require(bytes4(payload_) == PositionGuard.protect.selector, "selector");
        bytes memory args = new bytes(payload_.length - 4);
        for (uint256 i = 0; i < args.length; i++) {
            args[i] = payload_[i + 4];
        }
        return abi.decode(args, (address, address, uint256, uint256));
    }
}
