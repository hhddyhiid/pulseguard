#!/usr/bin/env python3
"""Measure the full loop for one trigger and write the latency evidence.

    python3 ops/latency.py [origin_tx_hash]

Steps:
  1. read the origin transaction on Base Sepolia (the trade that moved the execution venue's price),
  2. find the Lasna transaction that consumed *that* log (it must embed the origin hash) and read the
     `protect(...)` payload it asked for, argument by argument,
  3. find the Base transaction that delivered *that exact payload* to the guard and the `RuleProtected`
     log the guard emitted for it,
  4. compare the two payloads field by field, and measure the loop from Base Sepolia's own millisecond
     block stamps (`timestampMs`), with the block distance recorded beside it.

Nothing here is inferred from a neighbourhood, a counter or an explorer's rounded page: every number is
read from a receipt, a transaction input or a block header on the two chains.
"""

import json
import os
import subprocess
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

BASE_BLOCK_MS = 200  # Base Sepolia produces a block every 200 ms

PROTECT_ARGS = ("sender", "user", "minOut", "triggerPrice", "nonce", "attemptId", "observedAt", "decidedAt")


def topic(signature):
    """topic0 of an event, from its signature - never a copied constant."""
    out = subprocess.run(["cast", "keccak", signature], capture_output=True, text=True, check=True)
    return out.stdout.strip()


RULE_PROTECTED_TOPIC = topic("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)")
PROTECTION_REQUESTED_TOPIC = topic("ProtectionRequested(address,uint256,uint256,address,uint256)")
VENUE_ANOMALY_TOPIC = topic("VenueAnomaly(address,uint256,uint256)")
PROTECT_SELECTOR = topic("protect(address,address,uint256,uint256,uint256,uint256,uint256,uint256)")[2:10]


def rpc(chain, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    request = urllib.request.Request(
        RPC[chain],
        data=body,
        headers={"Content-Type": "application/json", "User-Agent": "pulseguard-evidence/2.0"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = json.loads(response.read())
    if "error" in payload:
        raise RuntimeError(f"{chain} {method}: {payload['error']}")
    return payload["result"]


def decode_words(data):
    body = data[2:] if data.startswith("0x") else data
    return [int(body[i:i + 64], 16) for i in range(0, len(body), 64)]


def block_header(chain, block_number):
    return rpc(chain, "eth_getBlockByNumber", [hex(block_number), False])


def block_timestamp(chain, block_number):
    return int(block_header(chain, block_number)["timestamp"], 16)


def block_timestamp_ms(chain, block_number):
    """The block header's own millisecond stamp, when the node publishes one (Base Sepolia does)."""
    header = block_header(chain, block_number)
    value = header.get("timestampMs") or header.get("timestamp_ms")
    if value is None:
        return None
    return int(value, 16) if isinstance(value, str) else int(value)


def tx_gas(chain, tx_hash):
    receipt = rpc(chain, "eth_getTransactionReceipt", [tx_hash])
    if not receipt:
        return None
    return {
        "gasUsed": int(receipt["gasUsed"], 16),
        "status": int(receipt.get("status", "0x1"), 16),
        "logs": len(receipt.get("logs", [])),
    }


def _decode_at(data):
    """The eight static arguments that follow the `protect(...)` selector inside `data`, if it is there."""
    data = (data or "").lower()
    index = data.find(PROTECT_SELECTOR)
    if index < 0:
        return None
    args = data[index + 8:index + 8 + 8 * 64]
    if len(args) < 8 * 64:
        return None
    fields = dict(zip(PROTECT_ARGS, [int(args[i * 64:(i + 1) * 64], 16) for i in range(8)]))
    fields["sender"] = "0x" + f"{fields['sender']:040x}"
    fields["user"] = "0x" + f"{fields['user']:040x}"
    return fields


def protect_payload(tx_hash, chain):
    """The arguments of the `protect(...)` call a transaction carried, or None.

    On Base the callback proxy forwards the payload in its calldata, so the transaction input holds it. On
    Lasna the reactive contract does not pass the payload as calldata: it hands it to the system contract,
    which records it in the `CallbackRequest` log of the same transaction. Both places are searched, because
    the claim being checked is "these are the bytes that were asked for", not "here is where they live".
    """
    tx = rpc(chain, "eth_getTransactionByHash", [tx_hash])
    found = _decode_at(tx.get("input"))
    if found:
        return found
    receipt = rpc(chain, "eth_getTransactionReceipt", [tx_hash])
    for log in receipt.get("logs", []):
        found = _decode_at(log.get("data"))
        if found:
            return found
    return None


def tx_embeds(reactive_tx, origin_tx):
    tx = rpc("lasna", "eth_getTransactionByHash", [reactive_tx])
    return origin_tx[2:].lower() in ((tx.get("input") or "").lower())


def find_reactive_leg(origin_tx, origin_ts, timeout=240, lookback=4000):
    """The Lasna transaction that ran react() for this exact origin log (it must embed the hash)."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        head = int(rpc("lasna", "eth_blockNumber", []), 16)
        entries = rpc(
            "lasna",
            "eth_getLogs",
            [{
                "address": STATE["reactive"],
                "topics": [PROTECTION_REQUESTED_TOPIC],
                "fromBlock": hex(max(1, head - lookback)),
                "toBlock": hex(head),
            }],
        )
        for entry in reversed(entries):
            block = int(entry["blockNumber"], 16)
            if block_timestamp("lasna", block) < origin_ts - 30:
                continue
            if not tx_embeds(entry["transactionHash"], origin_tx):
                continue
            # ProtectionRequested(address indexed user, uint256 triggerPrice, uint256 minOut,
            #                     address execPool, uint256 timestamp)
            words = decode_words(entry["data"])
            return {
                "tx": entry["transactionHash"],
                "block": block,
                "user": "0x" + entry["topics"][1][-40:],
                "triggerPrice": words[0],
                "minOut": words[1],
                "execPool": "0x" + f"{words[2]:040x}",
                "timestamp": words[3],
            }
        time.sleep(4)
    raise SystemExit("no ProtectionRequested log on Lasna embeds this origin transaction")


def find_callback(guard, requested, start_block, timeout=240):
    """The Base transaction that delivered this exact payload and the guard's RuleProtected for it."""
    deadline = time.time() + timeout
    cursor = start_block
    while time.time() < deadline:
        head = int(rpc("base", "eth_blockNumber", []), 16)
        while cursor <= head:
            upper = min(cursor + 99, head)
            for entry in rpc(
                "base",
                "eth_getLogs",
                [{
                    "address": guard,
                    "topics": [RULE_PROTECTED_TOPIC],
                    "fromBlock": hex(cursor),
                    "toBlock": hex(upper),
                }],
            ):
                words = decode_words(entry["data"])
                if len(words) < 5:
                    continue
                if entry["topics"][1][-40:].lower() != requested["user"][-40:].lower():
                    continue
                # The version *and* the trigger price have to be the ones this decision carried: a later
                # attempt for the same user (or a re-armed rule) is a different event.
                if words[2] != requested["triggerPrice"] or words[4] != requested["nonce"]:
                    continue
                delivered = protect_payload(entry["transactionHash"], "base")
                if not delivered:
                    continue
                if any(delivered[key] != requested[key] for key in
                       ("user", "minOut", "triggerPrice", "nonce", "attemptId", "observedAt", "decidedAt")):
                    continue
                return entry["transactionHash"], int(entry["blockNumber"], 16), words, delivered
            cursor = upper + 1
        time.sleep(2)
    raise SystemExit("no callback delivered this exact payload - the protection did not execute")


def main():
    origin_tx = sys.argv[1] if len(sys.argv) > 1 else (STATE.get("triggers") or [])[-1]
    if not origin_tx:
        raise SystemExit("no origin transaction given and none recorded in deployments.json")
    guard = STATE["guard"]

    origin_receipt = rpc("base", "eth_getTransactionReceipt", [origin_tx])
    origin_block = int(origin_receipt["blockNumber"], 16)
    origin_ts = block_timestamp("base", origin_block)
    origin_ms = block_timestamp_ms("base", origin_block)
    swap_topic = topic("Swap(address,address,uint256,uint256,uint256,uint256,uint256)")
    origin_swap = next((entry for entry in origin_receipt["logs"] if entry["topics"][0] == swap_topic), None)
    origin_words = decode_words(origin_swap["data"]) if origin_swap else []
    print(f"origin tx      {origin_tx}  block {origin_block}")

    print("waiting for the reactive leg on Lasna ...")
    reactive = find_reactive_leg(origin_tx, origin_ts)
    requested = protect_payload(reactive["tx"], "lasna")
    if not requested:
        raise SystemExit("the Lasna transaction carried no protect(...) payload")
    print(f"reactive tx    {reactive['tx']}  block {reactive['block']}")
    print(f"requested      attempt {requested['attemptId']} · rule v{requested['nonce']} · "
          f"minOut {requested['minOut'] / 1e6:,.2f} mUSDC · trigger {requested['triggerPrice'] / 1e18:,.2f}")

    print("waiting for the callback on Base Sepolia ...")
    callback_tx, callback_block, protected, delivered = find_callback(guard, requested, origin_block)
    callback_ts = block_timestamp("base", callback_block)
    callback_ms = block_timestamp_ms("base", callback_block)

    reactive_ts = block_timestamp("lasna", reactive["block"])
    blocks = callback_block - origin_block
    by_blocks = blocks * BASE_BLOCK_MS
    measured = (callback_ms - origin_ms) if (origin_ms is not None and callback_ms is not None) else None

    amount_in, amount_out, trigger_price, effective_min_out, nonce = protected[:5]
    attempt_id_event = protected[5] if len(protected) > 5 else None
    if attempt_id_event is not None and attempt_id_event != requested["attemptId"]:
        raise SystemExit(
            f"the guard's RuleProtected names attempt {attempt_id_event}, Lasna asked for {requested['attemptId']}"
        )
    if not (amount_out >= requested["minOut"]):
        raise SystemExit(f"the fill {amount_out} is under the requested floor {requested['minOut']}")

    record = {
        "loop": "origin event -> reactive -> callback",
        "method": (
            "The three transactions are tied together by content, not by proximity. The Lasna transaction "
            "must embed the origin transaction hash in its trigger payload; the Base transaction must carry "
            "the same protect(...) arguments the reactive contract asked for (destination guard, user, "
            "minOut, trigger price, rule nonce, attempt id, price-observation time, decision time, with the "
            "proxy filling in the sender), and its RuleProtected log must name that rule version and trigger "
            "price. Latency is the difference between the two Base block headers' own `timestampMs` fields, "
            "read from the node; the block distance is recorded beside it because individual hop durations "
            "are not observable from the two ledgers."
        ),
        "origin": {
            "chain": "Base Sepolia",
            "chainId": 84532,
            "tx": origin_tx,
            "block": origin_block,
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
            "contract": STATE["reactive"],
            "tx": reactive["tx"],
            "block": reactive["block"],
            "timestamp": reactive_ts,
            "explorer": EXPLORER_TX["lasna"] + reactive["tx"],
            "gas": tx_gas("lasna", reactive["tx"]),
            "requested": requested,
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
            "delivered": delivered,
        },
        "guard": {
            "user": requested["user"],
            "requestedMinOut": requested["minOut"],
            "effectiveMinOut": effective_min_out,
            "amountIn": amount_in,
            "amountOut": amount_out,
            "triggerPrice": trigger_price,
            "nonce": nonce,
            # From the guard's own event (and the calldata that produced it), not copied from the request.
            "attemptId": attempt_id_event,
            "attemptIdInCalldata": requested["attemptId"],
        },
        "latencyMs": {
            "measured": measured,
            "source": "Base Sepolia block header `timestampMs`, origin block to callback block",
            "fromBlockDistance": by_blocks,
            "blocks": blocks,
            "blockMs": BASE_BLOCK_MS,
        },
        "recordedAt": int(time.time()),
    }

    history = []
    if os.path.exists(EVIDENCE_PATH):
        history = json.load(open(EVIDENCE_PATH))
    history.append(record)
    with open(EVIDENCE_PATH, "w") as handle:
        json.dump(history, handle, indent=2)

    print(f"callback tx    {callback_tx}  block {callback_block}")
    print(f"payload        identical on both sides: {requested['attemptId']} attempt id, "
          f"v{requested['nonce']}, minOut {requested['minOut']}")
    print(f"filled         {amount_out / 1e6:,.2f} mUSDC (floor {effective_min_out / 1e6:,.2f}) "
          f"for {amount_in / 1e18:,.2f} mWETH at {trigger_price / 1e18:,.2f}")
    print()
    if measured is not None:
        print(f"end-to-end     {measured} ms  (Base block {origin_block} -> {callback_block}, "
              f"{blocks} blocks at {BASE_BLOCK_MS} ms = {by_blocks} ms)")
    else:
        print(f"end-to-end     block distance only: {blocks} blocks at {BASE_BLOCK_MS} ms = {by_blocks} ms")
    print(f"gas            origin {record['origin']['gas']['gasUsed']:,} · "
          f"reactive {record['reactive']['gas']['gasUsed']:,} · "
          f"callback {record['callback']['gas']['gasUsed']:,}")
    print(f"evidence -> {EVIDENCE_PATH}")


if __name__ == "__main__":
    main()
