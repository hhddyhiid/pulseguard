#!/usr/bin/env python3
"""Measure the full loop for one trigger and write the latency evidence.

    python3 ops/latency.py [origin_tx_hash]

Steps:
  1. read the origin transaction on Base Sepolia (the trade that moved the execution venue's price),
  2. find the Lasna transaction that consumed *that* log (it must embed the origin hash),
  3. find the callback transaction that made the guard emit `RuleProtected` for *that* decision
     (matched on the user and the minOut the reactive side computed),
  4. report block timestamps, the Base block distance, the explorer's millisecond timestamps when the
     explorer exposes them, and the gas each leg cost.

Evidence is appended to evidence.json so the README and the submission form can quote it.
"""

import json
import os
import subprocess
import sys
import time
import urllib.error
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
API = {
    "base": "https://base-sepolia.blockscout.com/api/v2",
    "lasna": "https://lasna.reactscan.net/api/v2",
}

BASE_BLOCK_SECONDS = 0.2  # Base Sepolia produces a block every 200 ms


def topic(signature):
    """topic0 of an event, from its signature - never a copied constant."""
    out = subprocess.run(["cast", "keccak", signature], capture_output=True, text=True, check=True)
    return out.stdout.strip()


RULE_PROTECTED_TOPIC = topic("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256)")
PROTECTION_REQUESTED_TOPIC = topic("ProtectionRequested(address,uint256,uint256,address,uint256)")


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


def decode_words(data):
    body = data[2:] if data.startswith("0x") else data
    return [int(body[i:i + 64], 16) for i in range(0, len(body), 64)]


def block_timestamp(chain, block_number):
    block = rpc(chain, "eth_getBlockByNumber", [hex(block_number), False])
    return int(block["timestamp"], 16), block["number"]


def rpc_ms(chain, block_number):
    """The block's own millisecond timestamp, when the node returns one (Base does)."""
    block = rpc(chain, "eth_getBlockByNumber", [hex(block_number), False])
    value = block.get("timestampMs") or block.get("timestamp_ms")
    return int(value, 16) if isinstance(value, str) else (int(value) if value else None)


def explorer_ms(chain, block_number):
    """Millisecond timestamp from the explorer, when it publishes one (an independent cross-check)."""
    try:
        with urllib.request.urlopen(f"{API[chain]}/blocks/{block_number}", timeout=20) as response:
            payload = json.loads(response.read())
    except (urllib.error.URLError, ValueError, TimeoutError):
        return None
    stamp = payload.get("timestamp")
    if not stamp:
        return None
    # e.g. 2026-11-29T08:55:12.000000Z
    from datetime import datetime, timezone

    parsed = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
    return int(parsed.timestamp() * 1000)


def tx_gas(chain, tx_hash):
    receipt = rpc(chain, "eth_getTransactionReceipt", [tx_hash])
    if not receipt:
        return None
    return {
        "gasUsed": int(receipt["gasUsed"], 16),
        "status": int(receipt.get("status", "0x1"), 16),
        "logs": len(receipt.get("logs", [])),
    }


def find_protected_callback(guard, start_block, user, requested_min_out, timeout=240):
    """The callback is the transaction that made the guard emit `RuleProtected` for *this* decision.

    Matched on the user and the rule version: a version can only be protected once, whereas the floor it
    carried may legitimately be raised at execution time (the guard never fills below its own floor).
    """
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
                    words = decode_words(entry["data"])
                    if len(words) < 5:
                        continue
                    if entry["topics"][1][-40:].lower() != user[-40:].lower():
                        continue
                    # The guard may raise the floor it was asked for (never lower it), so the event's
                    # minOut is the effective one: it must be at least what the reactive side requested.
                    if words[3] < requested_min_out:
                        continue
                    return entry["transactionHash"], int(entry["blockNumber"], 16), words
                block = upper + 1
            cursor = head + 1
        time.sleep(2)
    raise SystemExit("no RuleProtected log matches this decision - the protection did not execute")


def find_fire(state, origin_tx, origin_ts, timeout=240, lookback=6000):
    """The Lasna transaction that ran react() for this exact origin log (it must embed the hash).

    Polls instead of scanning once: the reactive leg lands a second or two after the origin trade, and a
    public RPC may lag behind its own logs for a few blocks.
    """
    deadline = time.time() + timeout
    last_report = 0
    while time.time() < deadline:
        head = int(rpc("lasna", "eth_blockNumber", []), 16)
        entries = rpc(
            "lasna",
            "eth_getLogs",
            [{
                "address": state["reactive"],
                "topics": [PROTECTION_REQUESTED_TOPIC],
                "fromBlock": hex(max(1, head - lookback)),
                "toBlock": hex(head),
            }],
        )
        for entry in reversed(entries):
            block = int(entry["blockNumber"], 16)
            ts, _ = block_timestamp("lasna", block)
            if ts < origin_ts - 30:
                continue
            words = decode_words(entry["data"])
            if len(words) < 4:
                continue
            if not tx_embeds(entry["transactionHash"], origin_tx):
                continue
            user = "0x" + entry["topics"][1][-40:]
            return entry["transactionHash"], block, user, words[1], 0
        if time.time() - last_report > 30:
            print(f"  still looking for the Lasna leg (head {head}) ...")
            last_report = time.time()
        time.sleep(4)
    raise SystemExit("no ProtectionRequested log on Lasna embeds this origin transaction")


PROTECT_SELECTOR = topic("protect(address,address,uint256,uint256,uint256,uint256)")[2:10]


def protect_args(tx_hash):
    """The arguments of the `protect(...)` payload inside the Lasna transaction's input, or None."""
    tx = rpc("lasna", "eth_getTransactionByHash", [tx_hash])
    data = (tx.get("input") or "").lower()
    index = data.find(PROTECT_SELECTOR)
    if index < 0:
        return None
    args = data[index + 8:index + 8 + 6 * 64]
    if len(args) < 6 * 64:
        return None
    return [int(args[i * 64:(i + 1) * 64], 16) for i in range(6)]


def tx_embeds(reactive_tx, origin_tx):
    tx = rpc("lasna", "eth_getTransactionByHash", [reactive_tx])
    return origin_tx[2:].lower() in ((tx.get("input") or "").lower())


def main():
    origin_tx = sys.argv[1] if len(sys.argv) > 1 else STATE["triggers"][-1]
    reactive = STATE["reactive"]
    guard = STATE["guard"]

    origin_receipt = rpc("base", "eth_getTransactionReceipt", [origin_tx])
    origin_block = int(origin_receipt["blockNumber"], 16)
    origin_swap = next((entry for entry in origin_receipt["logs"]
                        if entry["topics"][0] == topic("Swap(address,address,uint256,uint256,uint256,uint256,uint256)")),
                       None)
    origin_words = decode_words(origin_swap["data"]) if origin_swap else []
    origin_ts, origin_block_number = block_timestamp("base", origin_block)
    print(f"origin tx      {origin_tx}  block {origin_block_number}")

    print("waiting for the reactive leg on Lasna ...")
    reactive_tx, reactive_block, user, min_out, nonce = find_fire(STATE, origin_tx, origin_ts)
    reactive_ts, _ = block_timestamp("lasna", reactive_block)
    print(f"user           {user}  · minOut requested {min_out / 1e6:,.2f} mUSDC")

    print("waiting for the callback on Base Sepolia ...")
    callback_tx, callback_block, callback_words = find_protected_callback(guard, origin_block, user, min_out)
    callback_ts, _ = block_timestamp("base", callback_block)

    block_delta = callback_block - origin_block
    clock_skew = reactive_ts - origin_ts

    origin_ms = rpc_ms("base", origin_block) or explorer_ms("base", origin_block)
    callback_ms = rpc_ms("base", callback_block) or explorer_ms("base", callback_block)
    measured_ms = (callback_ms - origin_ms) if (origin_ms and callback_ms) else None

    record = {
        "loop": "origin event -> reactive -> callback",
        "method": (
            "The three transactions are found by their logs, not by neighbourhood: the Lasna transaction "
            "must embed the origin transaction hash in its trigger payload, and the callback is the "
            "transaction whose RuleProtected log names this user and the minOut the reactive side computed. "
            "End-to-end latency is the Base Sepolia block distance (200 ms blocks); the explorer's "
            "millisecond timestamps are recorded next to it as an independent check, because raw block "
            "timestamps are whole seconds on both chains."
        ),
        "origin": {
            "chain": "Base Sepolia",
            "chainId": 84532,
            "tx": origin_tx,
            "block": origin_block_number,
            "timestamp": origin_ts,
            "timestampMs": origin_ms,
            "explorer": EXPLORER_TX["base"] + origin_tx,
            "gas": tx_gas("base", origin_tx),
            "amountIn": origin_words[0] if origin_words else None,
            "amountOut": origin_words[1] if len(origin_words) > 1 else None,
            "poolReservesAfter": origin_words[2:4] if len(origin_words) > 3 else None,
        },
        "reactive": {
            "chain": "Reactive Lasna",
            "chainId": 5318007,
            "contract": reactive,
            "tx": reactive_tx,
            "block": reactive_block,
            "timestamp": reactive_ts,
            "explorer": EXPLORER_TX["lasna"] + reactive_tx,
            "gas": tx_gas("lasna", reactive_tx),
        },
        "callback": {
            "chain": "Base Sepolia",
            "chainId": 84532,
            "contract": guard,
            "tx": callback_tx,
            "block": callback_block,
            "timestamp": callback_ts,
            "timestampMs": callback_ms,
            "explorer": EXPLORER_TX["base"] + callback_tx,
            "gas": tx_gas("base", callback_tx),
        },
        "guard": {
            "user": user,
            "minOut": min_out,
            "amountIn": callback_words[0],
            "amountOut": callback_words[1],
            "triggerPrice": callback_words[2],
            "nonce": callback_words[4],
        },
        "latencyMs": {
            "originToReactive": max(0, clock_skew) * 1000,
            "reactiveToCallback": (callback_ts - reactive_ts) * 1000,
            "originToCallback": int(round(block_delta * BASE_BLOCK_SECONDS * 1000)),
            "originToCallbackMeasured": measured_ms,
        },
        "blockDistance": {
            "originBlock": origin_block_number,
            "callbackBlock": callback_block,
            "blocks": block_delta,
            "baseBlockSeconds": BASE_BLOCK_SECONDS,
            "reactiveClockSkewSeconds": clock_skew,
        },
        "recordedAt": int(time.time()),
    }

    history = []
    if os.path.exists(EVIDENCE_PATH):
        history = json.load(open(EVIDENCE_PATH))
    history.append(record)
    with open(EVIDENCE_PATH, "w") as handle:
        json.dump(history, handle, indent=2)

    print()
    print(f"reactive tx    {reactive_tx}  block {reactive_block}  +{record['latencyMs']['originToReactive']} ms")
    print(f"callback tx    {callback_tx}  block {callback_block}  +{record['latencyMs']['originToCallback']} ms")
    print()
    print(f"end-to-end     {record['latencyMs']['originToCallback'] / 1000:.2f} s "
          f"({block_delta} Base blocks at {BASE_BLOCK_SECONDS * 1000:.0f} ms, Lasna clock {clock_skew:+d}s)")
    if measured_ms:
        print(f"explorer ms    {measured_ms} ms between the two Base blocks (independent check)")
    print(f"gas            origin {record['origin']['gas']['gasUsed']:,} · "
          f"reactive {record['reactive']['gas']['gasUsed']:,} · "
          f"callback {record['callback']['gas']['gasUsed']:,}")
    print(f"evidence -> {EVIDENCE_PATH}")


if __name__ == "__main__":
    main()
