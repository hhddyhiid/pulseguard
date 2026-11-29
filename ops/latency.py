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
    "base": "https://sepolia.basescan.org/tx/",
    "eth": "https://sepolia.etherscan.io/tx/",
    "lasna": "https://lasna.reactscan.net/tx/",
}


def rpc(chain, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    request = urllib.request.Request(RPC[chain], data=body, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = json.loads(response.read())
    if "error" in payload:
        raise RuntimeError(f"{chain} {method}: {payload['error']}")
    return payload["result"]


def block_timestamp(chain, block_number):
    block = rpc(chain, "eth_getBlockByNumber", [hex(block_number), False])
    return int(block["timestamp"], 16), block["number"]


def logs(chain, address, from_block, to_block):
    return rpc(
        chain,
        "eth_getLogs",
        [{"address": address, "fromBlock": hex(from_block), "toBlock": hex(to_block)}],
    )


def find_tx_by_log(chain, address, start_block, timeout=180):
    """Waits for the next log emitted by `address` and returns its transaction hash."""
    deadline = time.time() + timeout
    latest = int(rpc(chain, "eth_blockNumber", []), 16)
    cursor = start_block
    while time.time() < deadline:
        head = int(rpc(chain, "eth_blockNumber", []), 16)
        if head >= cursor:
            found = logs(chain, address, cursor, head)
            if found:
                entry = found[0]
                return entry["transactionHash"], int(entry["blockNumber"], 16)
            cursor = head + 1
        time.sleep(2)
    raise SystemExit(f"no log from {address} on {chain} within {timeout}s")


def main():
    origin_tx = sys.argv[1] if len(sys.argv) > 1 else STATE["triggers"][-1]
    reactive = STATE["reactive"]
    guard = STATE["guard"]

    origin_receipt = rpc("base", "eth_getTransactionReceipt", [origin_tx])
    origin_block = int(origin_receipt["blockNumber"], 16)
    origin_ts, origin_block_number = block_timestamp("base", origin_block)

    print(f"origin tx      {origin_tx}  block {origin_block_number}")
    print("waiting for the reactive leg on Lasna ...")
    reactive_tx, reactive_block = find_tx_by_log("lasna", reactive, max(1, _latest("lasna") - 50), timeout=240)
    reactive_ts, _ = block_timestamp("lasna", reactive_block)

    print("waiting for the callback on Base Sepolia ...")
    callback_tx, callback_block = find_tx_by_log("base", guard, origin_block, timeout=240)
    callback_ts, _ = block_timestamp("base", callback_block)

    record = {
        "loop": "origin event -> reactive -> callback",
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
            "originToReactive": (reactive_ts - origin_ts) * 1000,
            "reactiveToCallback": (callback_ts - reactive_ts) * 1000,
            "originToCallback": (callback_ts - origin_ts) * 1000,
        },
        "recordedAt": int(time.time()),
    }

    print()
    print(f"reactive tx    {reactive_tx}  block {reactive_block}  +{record['latencyMs']['originToReactive']} ms")
    print(f"callback tx    {callback_tx}  block {callback_block}  +{record['latencyMs']['originToCallback']} ms from origin")
    print()
    print(f"end-to-end     {record['latencyMs']['originToCallback'] / 1000:.2f} s")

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
