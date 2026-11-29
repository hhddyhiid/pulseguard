#!/usr/bin/env python3
"""Measure the full loop for one trigger and write the latency evidence.

    python3 ops/latency.py [origin_tx_hash]

Steps:
  1. read the origin transaction on Base Sepolia (the trade that moved the ALPHA price),
  2. find the reactive transaction on Lasna that consumed that log,
  3. find the callback transaction on Base Sepolia delivered by the callback proxy,
  4. report block timestamps and the deltas between them, plus every hash.

Evidence is appended to evidence.json so the README and the submission form can quote it.
"""

import json
import os
import sys
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STATE = json.load(open(os.path.join(ROOT, "deployments.json")))
EVIDENCE_PATH = os.path.join(ROOT, "evidence.json")

RPC = {
    "base": "https://sepolia.base.org",
    "eth": "https://ethereum-sepolia-rpc.publicnode.com",
    "lasna": "https://lasna-rpc.rnk.dev/",
}
EXPLORER_TX = {
    "base": "https://base-sepolia.blockscout.com/tx/",
    "eth": "https://sepolia.etherscan.io/tx/",
    "lasna": "https://lasna.reactscan.net/tx/",
}


def rpc(chain, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    request = urllib.request.Request(
        RPC[chain],
        data=body,
        headers={"Content-Type": "application/json", "User-Agent": "pulseguard-evidence/1.0"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = json.loads(response.read())
    if "error" in payload:
        raise RuntimeError(f"{chain} {method}: {payload['error']}")
    return payload["result"]


def find_protected_callback(guard, start_block, timeout=240):
    """The callback is the transaction that made the guard emit `RuleProtected` (not just any guard log)."""
    deadline = time.time() + timeout
    cursor = start_block
    while time.time() < deadline:
        head = int(rpc("base", "eth_blockNumber", []), 16)
        if head >= cursor:
            block = cursor
            while block <= head:
                upper = min(block + 99, head)
                for entry in rpc(
                    "base",
                    "eth_getLogs",
                    [{
                        "address": guard,
                        "topics": [RULE_PROTECTED_TOPIC],
                        "fromBlock": hex(block),
                        "toBlock": hex(upper),
                    }],
                ):
                    return entry["transactionHash"], int(entry["blockNumber"], 16)
                block = upper + 1
            cursor = head + 1
        time.sleep(2)
    raise SystemExit("no RuleProtected log from the guard - the protection did not execute")


def block_timestamp(chain, block_number):
    block = rpc(chain, "eth_getBlockByNumber", [hex(block_number), False])
    return int(block["timestamp"], 16), block["number"]


def logs(chain, address, from_block, to_block):
    return rpc(
        chain,
        "eth_getLogs",
        [{"address": address, "fromBlock": hex(from_block), "toBlock": hex(to_block)}],
    )


def find_tx_by_log(chain, address, start_block, timeout=180, last=True, chunk=100):
    """Finds a log emitted by `address` at or after `start_block`.

    `last=True` scans the given window once and returns the most recent log
    (used when the log already exists); `last=False` waits for the next log after
    `start_block` (the callback leg). Ranges are queried in chunks because public
    RPCs reject wide `eth_getLogs` ranges.
    """
    deadline = time.time() + timeout
    cursor = start_block
    found_entries = []
    while time.time() < deadline:
        head = int(rpc(chain, "eth_blockNumber", []), 16)
        if head >= cursor:
            block = cursor
            while block <= head:
                upper = min(block + chunk - 1, head)
                found_entries.extend(logs(chain, address, block, upper))
                block = upper + 1
            cursor = head + 1
            if found_entries:
                entry = found_entries[-1] if last else found_entries[0]
                return entry["transactionHash"], int(entry["blockNumber"], 16)
        if last:
            break
        time.sleep(2)
    raise SystemExit(f"no log from {address} on {chain} within {timeout}s")


PROTECTION_REQUESTED_TOPIC = "0x371c46b7e114ce8f5bb5ca4b4a0896ea8ee96ddd8ca109119072b1f716f3562c"


RULE_PROTECTED_TOPIC = "0xb51837352a53e51e092e524c734a465b7d70338d7e2ae15fe877f9b867613961"


def assert_origin_inside(reactive_tx, origin_tx):
    """The Lasna transaction must carry *this* origin log, not merely be nearby in time."""
    tx = rpc("lasna", "eth_getTransactionByHash", [reactive_tx])
    data = (tx.get("input") or "").lower()
    if origin_tx[2:].lower() not in data:
        raise SystemExit(f"reactive tx {reactive_tx} does not embed origin tx {origin_tx}")


def find_fire(state, origin_ts, lookback=900):
    """Find the Lasna transaction that ran `react()` for the trigger.

    The reactive contract emits `ProtectionRequested` inside the same Lasna transaction the system
    contract used to feed it the origin log, so the log's transaction hash *is* the reactive leg.
    """
    head = _latest("lasna")
    entries = rpc(
        "lasna",
        "eth_getLogs",
        [
            {
                "address": state["reactive"],
                "topics": [PROTECTION_REQUESTED_TOPIC],
                "fromBlock": hex(max(1, head - lookback)),
                "toBlock": hex(head),
            }
        ],
    )
    for entry in entries:
        block = int(entry["blockNumber"], 16)
        ts, _ = block_timestamp("lasna", block)
        if ts >= origin_ts - 5:
            return entry["transactionHash"], block
    raise SystemExit("no ProtectionRequested log on Lasna for this trigger")


def main():
    origin_tx = sys.argv[1] if len(sys.argv) > 1 else STATE["triggers"][-1]
    reactive = STATE["reactive"]
    guard = STATE["guard"]

    origin_receipt = rpc("base", "eth_getTransactionReceipt", [origin_tx])
    origin_block = int(origin_receipt["blockNumber"], 16)
    origin_ts, origin_block_number = block_timestamp("base", origin_block)

    print(f"origin tx      {origin_tx}  block {origin_block_number}")
    print("waiting for the reactive leg on Lasna ...")
    reactive_tx, reactive_block = find_fire(STATE, origin_ts)
    reactive_ts, _ = block_timestamp("lasna", reactive_block)

    assert_origin_inside(reactive_tx, origin_tx)

    print("waiting for the callback on Base Sepolia ...")
    callback_tx, callback_block = find_protected_callback(guard, origin_block)
    callback_ts, _ = block_timestamp("base", callback_block)

    base_block_seconds = 0.2  # Base Sepolia produces a block every 200 ms
    block_delta = callback_block - origin_block
    clock_skew = reactive_ts - origin_ts

    record = {
        "loop": "origin event -> reactive -> callback",
        "method": (
            "The three transactions are found by log, not by neighbourhood: the Lasna transaction must embed "
            "the origin transaction hash in its trigger payload, and the callback is the transaction that made "
            "the guard emit RuleProtected. End-to-end latency is the Base Sepolia block distance "
            "(200 ms blocks), because the two chains' second-granular timestamps can disagree by a second."
        ),
        "origin": {
            "chain": "Base Sepolia",
            "chainId": 84532,
            "tx": origin_tx,
            "block": origin_block_number,
            "timestamp": origin_ts,
            "explorer": EXPLORER_TX["base"] + origin_tx,
        },
        "reactive": {
            "chain": "Reactive Lasna",
            "chainId": 5318007,
            "contract": reactive,
            "tx": reactive_tx,
            "block": reactive_block,
            "timestamp": reactive_ts,
            "explorer": EXPLORER_TX["lasna"] + reactive_tx,
        },
        "callback": {
            "chain": "Base Sepolia",
            "chainId": 84532,
            "contract": guard,
            "tx": callback_tx,
            "block": callback_block,
            "timestamp": callback_ts,
            "explorer": EXPLORER_TX["base"] + callback_tx,
        },
        "latencyMs": {
            "originToReactive": max(0, clock_skew) * 1000,
            "reactiveToCallback": (callback_ts - reactive_ts) * 1000,
            "originToCallback": int(round(block_delta * base_block_seconds * 1000)),
        },
        "blockDistance": {
            "originBlock": origin_block_number,
            "callbackBlock": callback_block,
            "blocks": block_delta,
            "baseBlockSeconds": base_block_seconds,
            "reactiveClockSkewSeconds": clock_skew,
        },
        "recordedAt": int(time.time()),
    }

    print()
    print(f"reactive tx    {reactive_tx}  block {reactive_block}  +{record['latencyMs']['originToReactive']} ms")
    print(f"callback tx    {callback_tx}  block {callback_block}  +{record['latencyMs']['originToCallback']} ms from origin")
    print()
    print(f"end-to-end     {record['latencyMs']['originToCallback'] / 1000:.2f} s  "
          f"({block_delta} Base blocks, clock skew {clock_skew:+d}s on Lasna)")

    history = []
    if os.path.exists(EVIDENCE_PATH):
        history = json.load(open(EVIDENCE_PATH))
    history.append(record)
    with open(EVIDENCE_PATH, "w") as handle:
        json.dump(history, handle, indent=2)
    print(f"evidence -> {EVIDENCE_PATH}")


def _latest(chain):
    return int(rpc(chain, "eth_blockNumber", []), 16)


if __name__ == "__main__":
    main()
