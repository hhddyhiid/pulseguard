// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ISystemContract} from "../../src/reactive-lib/interfaces/ISystemContract.sol";
import {IReactive} from "../../src/reactive-lib/interfaces/IReactive.sol";

/// @title MockSystem
/// @notice Stand-in for the Reactive Network system contract at 0x8888...8888.
/// @dev Etched into the real system address in tests, so the reactive contract under test talks to exactly
///      the interface it will talk to on Lasna, and the test can inspect every subscription and callback.
contract MockSystem {
    struct Subscription {
        uint256 chainId;
        address contract_;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
        bool active;
    }

    struct Request {
        uint256 chainId;
        address recipient;
        uint64 gasLimit;
        bytes payload;
    }

    Subscription[] public subscriptions;
    Request[] public requests;
    uint256 public activeSubscriptions;
    /// @notice Last decoded `protect(...)` payload, for inspection.
    address public lastCallbackUser;
    uint256 public lastCallbackMinOut;
    uint256 public lastCallbackTriggerPrice;
    uint256 public lastCallbackNonce;
    uint256 public lastCallbackAttemptId;
    uint256 public lastCallbackObservedAt;
    uint256 public lastCallbackDecidedAt;
    /// @notice Last decoded `abandon(...)` payload, for inspection.
    address public lastAbandonUser;
    uint256 public lastAbandonNonce;
    uint256 public abandonRequests;
    uint256 public subscribeCalls;
    uint256 public unsubscribeCalls;
    /// @notice Test-only: the scheduler refuses every callback naming this user (see setRevertFor).
    mapping(address => bool) public schedulerRefuses;
    /// @notice Test-only: the scheduler refuses abandonment requests for this user.
    mapping(address => bool) public abandonRefuses;

    function subscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external {
        subscriptions.push(
            Subscription({
                chainId: chainId_,
                contract_: contract_,
                topic0: topic0_,
                topic1: topic1_,
                topic2: topic2_,
                topic3: topic3_,
                active: true
            })
        );
        activeSubscriptions++;
        subscribeCalls++;
    }

    function unsubscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external {
        unsubscribeCalls++;
        uint256 len = subscriptions.length;
        for (uint256 i = len; i > 0; i--) {
            Subscription storage sub = subscriptions[i - 1];
            if (
                sub.active && sub.chainId == chainId_ && sub.contract_ == contract_ && sub.topic0 == topic0_
                    && sub.topic1 == topic1_ && sub.topic2 == topic2_ && sub.topic3 == topic3_
            ) {
                sub.active = false;
                activeSubscriptions--;
                return;
            }
        }
    }

    /// @notice Test-only: make the scheduler refuse the callback for one user, to prove the failure is
    /// isolated to that rule instead of unwinding the whole reaction.
    function setRevertFor(address user_, bool refuse_) external {
        schedulerRefuses[user_] = refuse_;
    }

    /// @notice Test-only: make the scheduler refuse abandon requests, so the acknowledgement path can be
    /// exercised without delivering anything.
    function setAbandonRevertFor(address user_, bool refuse_) external {
        abandonRefuses[user_] = refuse_;
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config_) external {
        bytes memory payload = config_.payload;

        // protect(address,address,uint256,uint256,uint256,uint256,uint256,uint256): six addresses/words
        // after the selector, so the static payload is 4 + 8 * 32 bytes.
        if (payload.length == 4 + 8 * 32) {
            bytes memory args = new bytes(8 * 32);
            for (uint256 i = 0; i < args.length; i++) {
                args[i] = payload[i + 4];
            }
            (
                ,
                address user_,
                uint256 minOut_,
                uint256 price_,
                uint256 nonce_,
                uint256 attemptId_,
                uint256 observedAt_,
                uint256 decidedAt_
            ) = abi.decode(args, (address, address, uint256, uint256, uint256, uint256, uint256, uint256));
            if (schedulerRefuses[user_]) revert("scheduler refused");
            lastCallbackUser = user_;
            lastCallbackMinOut = minOut_;
            lastCallbackTriggerPrice = price_;
            lastCallbackNonce = nonce_;
            lastCallbackAttemptId = attemptId_;
            lastCallbackObservedAt = observedAt_;
            lastCallbackDecidedAt = decidedAt_;
        } else if (payload.length == 4 + 3 * 32) {
            // abandon(address,address,uint256)
            bytes memory args = new bytes(3 * 32);
            for (uint256 i = 0; i < args.length; i++) {
                args[i] = payload[i + 4];
            }
            (, address user_, uint256 nonce_) = abi.decode(args, (address, address, uint256));
            if (abandonRefuses[user_]) revert("scheduler refused");
            // An abandonment is recorded separately: `requests` is the ledger of *protection* callbacks.
            lastAbandonUser = user_;
            lastAbandonNonce = nonce_;
            abandonRequests++;
            return;
        }

        requests.push(
            Request({
                chainId: config_.chainId,
                recipient: config_.recipient,
                gasLimit: config_.gasLimit,
                payload: config_.payload
            })
        );
    }

    function requestCallback(ISystemContract.CallbackVersion, bytes memory) external pure {
        revert("unsupported");
    }

    function debt(address) external pure returns (uint256) {
        return 0;
    }

    function pay(uint256) external {}

    function subscriptionsLength() external view returns (uint256) {
        return subscriptions.length;
    }

    function requestsLength() external view returns (uint256) {
        return requests.length;
    }

    function lastRequest() external view returns (Request memory) {
        return requests[requests.length - 1];
    }

    function requestAt(uint256 index_) external view returns (Request memory) {
        return requests[index_];
    }

    /// @notice Test-only: deliver a log record to a reactive contract as if the network had.
    /// @dev Etched at the real system address this makes msg.sender correct for `onlySystem`.
    function fire(
        address reactive_,
        uint256 chainId_,
        address origin_,
        uint256 topic0_,
        uint256 topic1_,
        bytes calldata data_,
        uint256 logIndex_
    ) external {
        IReactive(payable(reactive_))
            .react(
                IReactive.LogRecord({
                    chainId: chainId_,
                    contractAddress: origin_,
                    topic0: topic0_,
                    topic1: topic1_,
                    topic2: 0,
                    topic3: 0,
                    data: data_,
                    blockNumber: block.number,
                    opCode: 3,
                    blockHash: 0,
                    txHash: 0,
                    logIndex: logIndex_
                })
            );
    }

    receive() external payable {}
}
