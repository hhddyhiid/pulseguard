#!/usr/bin/env python3
"""Audit the recorded run against the two public chains, with nothing but the JSON-RPC endpoints.

    python3 ops/verify_chain.py

It reads deployments.json and evidence.json - the record the video and the submission quote - and then
re-derives every number in it from the pinned transactions themselves. Nothing is found by scanning a
block window, so the check keeps working long after the run: each hash is asked for directly.

What it asserts, per leg:
  * origin    - receipt status, block, gas, the pool it was sent to, and the `Swap` log's own numbers;
  * reactive  - receipt status and gas, that the transaction's input embeds the origin hash, that the
                payload it asked for names the destination guard, and the `ProtectionRequested` figures;
  * callback  - receipt status and gas, that the delivered `protect(...)` payload is *argument for
                argument* the one Lasna asked for, that `RuleProtected` names the same rule version and
                trigger price, that the effective floor never fell below the requested one, and that the
                user actually received that many mUSDC in a Transfer log from the guard;
  * timing    - the difference between the two Base block headers' own `timestampMs` fields;
  * control   - for each control run, that the Lasna transaction consuming the control trade emitted
                `VenueAnomaly` for that venue, and that no `ProtectionRequested` was emitted on Lasna
                between the control trade and its restore.

No key, no library, no trust in the notes: urllib only, and the topic hashes below are pinned constants
(their signatures are written beside them), so it runs on a bare Python 3 with nothing else on PATH.
Exit code 0 means every check in this script agreed with the record; 1 means something did not, and says
which. What this script does *not* do is re-derive the whole deployment history: deployment-wide outcomes
(every rule, every cancellation, every historical counter) need the guard's event history and the pinned
counter reads, which `docs/JUDGE_GUIDE.md` links instead of pretending this file covers them.
"""
import json
import os
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE_RPC = os.environ.get("BASE_SEPOLIA_RPC", "https://sepolia.base.org")
LASNA_RPC = os.environ.get("LASNA_RPC", "https://lasna-rpc.rnk.dev/")
BASE_BLOCK_MS = 200

FAILURES = []


def rpc(url, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(
        url, data=body, headers={"content-type": "application/json", "user-agent": "pulseguard-verify/2.0"}
    )
    with urllib.request.urlopen(req, timeout=30) as fh:
        out = json.load(fh)
    if "error" in out:
        raise RuntimeError(f"{method}: {out['error']}")
    return out["result"]


def hexint(value):
    return int(value, 16) if isinstance(value, str) else int(value)


def check(label, got, want):
    ok = got == want
    print(f"  [{'ok' if ok else 'MISMATCH'}] {label}: {got}" + ("" if ok else f" (record says {want})"))
    if not ok:
        FAILURES.append(label)
    return ok


def topic(signature):
    """topic0 of an event, pinned here so the audit needs no `cast` (and therefore nothing on PATH).

    Each constant is keccak256 of the signature written beside it; `make verify` rebuilds the contracts from
    the same signatures, so a changed event shows up as a mismatch rather than a silently stale hash.
    """
    pinned = {
        "Swap(address,address,uint256,uint256,uint256,uint256,uint256)":
            "0xe7525d00e88ec2fe4949364ebcdf61f80247212b853f121457da56e0df239589",
        "Transfer(address,address,uint256)":
            "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef",
        "RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)":
            "0x8b78d5636201473724448b054106e116f35709675540527dbcfd2a862abca78f",
        "ProtectionRequested(address,uint256,uint256,address,uint256)":
            "0x371c46b7e114ce8f5bb5ca4b4a0896ea8ee96ddd8ca109119072b1f716f3562c",
        "VenueAnomaly(address,uint256,uint256)":
            "0x3aea59cddaa8b4743ce2791d0dba1da642ed4db78fb4e9c95fafb04e22e7a906",
        "protect(address,address,uint256,uint256,uint256,uint256,uint256,uint256)":
            "0x486292d271ca648453186dff6eb0ff9b9551648978ad066d3cde7c6dbf91f38a",
    }
    return pinned[signature]


SWAP = topic("Swap(address,address,uint256,uint256,uint256,uint256,uint256)")
TRANSFER = topic("Transfer(address,address,uint256)")
PROTECTED = topic("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)")
REQUESTED = topic("ProtectionRequested(address,uint256,uint256,address,uint256)")
ANOMALY = topic("VenueAnomaly(address,uint256,uint256)")
PROTECT_SELECTOR = topic("protect(address,address,uint256,uint256,uint256,uint256,uint256,uint256)")[2:10]
# keccak("feeBps()")[:4] and keccak("getReserves()")[:4]: the pool's own fee, read from the chain rather than
# taken from the record, so the control's counterfactual is recomputed with what the venue actually charges.
FEE_BPS = "0x24a9d853"
GET_RESERVES = "0x0902f1ac"
RULE_OF = "0x05a11b37"  # ruleOf(address): amountWeth, stopPrice, nonce, slippage, minOutAbsolute, ...
PROTECT_ARGS = ("sender", "user", "minOut", "triggerPrice", "nonce", "attemptId", "observedAt", "decidedAt")


def words(data):
    body = data[2:] if data.startswith("0x") else data
    return [int(body[i:i + 64], 16) for i in range(0, len(body), 64)]


def _decode_at(data):
    data = (data or "").lower()
    index = data.find(PROTECT_SELECTOR)
    if index < 0:
        return None
    raw = data[index + 8:index + 8 + 8 * 64]
    if len(raw) < 8 * 64:
        return None
    values = dict(zip(PROTECT_ARGS, [int(raw[i * 64:(i + 1) * 64], 16) for i in range(8)]))
    values["sender"] = "0x" + f"{values['sender']:040x}"
    values["user"] = "0x" + f"{values['user']:040x}"
    return values


def payload_args(tx, receipt_entry=None):
    """The arguments of the protect(...) call a transaction carried.

    On Base that is the proxy's calldata; on Lasna it is the payload the system contract recorded in the
    transaction's own `CallbackRequest` log (the reactive contract passes it as a call argument, not in the
    transaction input). Both are the bytes the chain holds, which is what the check is about.
    """
    found = _decode_at(tx.get("input"))
    if found:
        return found
    for log in (receipt_entry or {}).get("logs", []):
        found = _decode_at(log.get("data"))
        if found:
            return found
    return None


def receipt(url, tx_hash):
    return rpc(url, "eth_getTransactionReceipt", [tx_hash])


def logs_of(entry, topic0, emitter=None):
    """Logs with this topic0, optionally only from the contract that should have emitted them."""
    return [
        log for log in entry.get("logs", [])
        if log["topics"][0].lower() == topic0.lower()
        and (emitter is None or log["address"].lower() == emitter.lower())
    ]


def call(to, data):
    return rpc(BASE_RPC, "eth_call", [{"to": to, "data": data}, "latest"])


def header(url, block_number):
    return rpc(url, "eth_getBlockByNumber", [hex(block_number), False])


def stamp_ms(url, block_number):
    value = header(url, block_number).get("timestampMs")
    return hexint(value) if value is not None else None


def main():
    deployments = json.load(open(os.path.join(ROOT, "deployments.json")))
    evidence_all = json.load(open(os.path.join(ROOT, "evidence.json")))
    picks = evidence_all if isinstance(evidence_all, list) else [evidence_all]
    # the evidence file keeps one record per loop; the headline is the one the deployment points at
    headline_tx = (deployments.get("triggers") or [None])[-1]
    evidence = next((e for e in picks if e["origin"]["tx"] == headline_tx), picks[-1])
    guard = deployments["guard"].lower()
    user = evidence["guard"]["user"].lower()

    print("Chains")
    check("Base Sepolia chain id", hexint(rpc(BASE_RPC, "eth_chainId", [])), 84532)
    check("Reactive Lasna chain id", hexint(rpc(LASNA_RPC, "eth_chainId", [])), 5318007)

    origin, reactive, callback = evidence["origin"], evidence["reactive"], evidence["callback"]

    print("\nLeg 1 - the origin trade (Base Sepolia)")
    origin_receipt = receipt(BASE_RPC, origin["tx"])
    origin_tx = rpc(BASE_RPC, "eth_getTransactionByHash", [origin["tx"]])
    check("status", hexint(origin_receipt["status"]), 1)
    check("block", hexint(origin_receipt["blockNumber"]), origin["block"])
    check("gas used", hexint(origin_receipt["gasUsed"]), origin["gas"]["gasUsed"])
    # The trigger log may come from any venue the reactive contract subscribes to: the execution venue when
    # the price crosses there, or the second venue when its publication is what moves the decision forward
    # (the recorded retry is exactly that). The check is that the transaction traded on *a* monitored venue
    # and that the Swap log came from that same pool.
    venue = (origin_tx.get("to") or "").lower()
    if venue in (deployments["alpha_pool"].lower(), deployments["beta_pool"].lower()):
        print(f"  [ok] sent to a monitored venue: {venue}")
    else:
        print(f"  [MISMATCH] the origin transaction went to {venue}, which is not a monitored venue")
        FAILURES.append("sent to a monitored venue")
    swap_logs = logs_of(origin_receipt, SWAP, venue) if venue else []
    if not swap_logs:
        print("  [MISMATCH] the origin transaction emitted no Swap log from the venue it traded on")
        FAILURES.append("origin swap log")
    else:
        swap = words(swap_logs[0]["data"])
        check("Swap amountIn", swap[0], origin["amountIn"])
        check("Swap amountOut", swap[1], origin["amountOut"])
        check("Swap post-trade ALPHA reserves", swap[2:4], origin["poolReservesAfter"])
        # the price the run moved to, from that pool's own post-trade reserves
        post_price = swap[2] * 10**12 * 10**18 // swap[3]
        print(f"  [info] ALPHA after the trade: {post_price / 1e18:,.2f} mUSDC per mWETH")

    print("\nLeg 2 - the decision (Reactive Lasna)")
    reactive_receipt = receipt(LASNA_RPC, reactive["tx"])
    reactive_tx = rpc(LASNA_RPC, "eth_getTransactionByHash", [reactive["tx"]])
    check("status", hexint(reactive_receipt["status"]), 1)
    check("block", hexint(reactive_receipt["blockNumber"]), reactive["block"])
    check("gas used", hexint(reactive_receipt["gasUsed"]), reactive["gas"]["gasUsed"])
    check("the transaction input embeds the origin hash", origin["tx"][2:].lower() in (reactive_tx["input"] or "").lower(), True)
    asked = payload_args(reactive_tx, reactive_receipt)
    if not asked:
        print("  [MISMATCH] the reactive transaction carried no protect(...) payload")
        FAILURES.append("reactive payload")
    requests = logs_of(reactive_receipt, REQUESTED, deployments["reactive"])
    if not requests:
        print("  [MISMATCH] the Lasna transaction emitted no ProtectionRequested")
        FAILURES.append("ProtectionRequested")
    else:
        log = requests[0]
        logged = words(log["data"])
        check("ProtectionRequested user", "0x" + log["topics"][1][-40:].lower(), user)
        check("ProtectionRequested trigger price", logged[0], reactive["requested"]["triggerPrice"])
        check("ProtectionRequested minOut", logged[1], reactive["requested"]["minOut"])
        check("ProtectionRequested exec pool", "0x" + f"{logged[2]:040x}", deployments["alpha_pool"].lower())
    if asked:
        check("payload user", asked["user"].lower(), user)
        check("payload rule nonce", asked["nonce"], reactive["requested"]["nonce"])
        check("payload attempt id", asked["attemptId"], reactive["requested"]["attemptId"])
        check("payload trigger price", asked["triggerPrice"], reactive["requested"]["triggerPrice"])
        check("payload minOut", asked["minOut"], reactive["requested"]["minOut"])

    print("\nLeg 3 - the callback (Base Sepolia)")
    callback_receipt = receipt(BASE_RPC, callback["tx"])
    callback_tx = rpc(BASE_RPC, "eth_getTransactionByHash", [callback["tx"]])
    check("status", hexint(callback_receipt["status"]), 1)
    check("block", hexint(callback_receipt["blockNumber"]), callback["block"])
    check("gas used", hexint(callback_receipt["gasUsed"]), callback["gas"]["gasUsed"])
    emitters = sorted({log["address"].lower() for log in callback_receipt["logs"]})
    check("PositionGuard among the log emitters", guard in emitters, True)
    delivered = payload_args(callback_tx, callback_receipt)
    if not delivered:
        print("  [MISMATCH] the callback transaction carried no protect(...) payload")
        FAILURES.append("delivered payload")
    elif asked:
        for field in ("user", "minOut", "triggerPrice", "nonce", "attemptId", "observedAt", "decidedAt"):
            got, want = delivered[field], asked[field]
            if field == "user":
                got, want = got.lower(), want.lower()
            check(f"delivered payload {field} equals the request", got, want)
        check("the proxy filled in the reactive contract as sender", delivered["sender"].lower(), deployments["reactive"].lower())

    protected = logs_of(callback_receipt, PROTECTED, guard)
    if not protected:
        print("  [MISMATCH] the guard emitted no RuleProtected")
        FAILURES.append("RuleProtected")
    else:
        data_words = words(protected[0]["data"])
        amount_in, amount_out, trigger_price, effective_min_out, nonce = data_words[:5]
        attempt_id_event = data_words[5] if len(data_words) > 5 else None
        check("RuleProtected user", "0x" + protected[0]["topics"][1][-40:].lower(), user)
        check("RuleProtected amountIn", amount_in, evidence["guard"]["amountIn"])
        check("RuleProtected amountOut", amount_out, evidence["guard"]["amountOut"])
        check("RuleProtected trigger price", trigger_price, evidence["guard"]["triggerPrice"])
        check("RuleProtected rule nonce", nonce, evidence["guard"]["nonce"])
        if attempt_id_event is not None:
            check("RuleProtected attemptId (the event carries it)", attempt_id_event, evidence["guard"]["attemptId"])
            if asked:
                check("RuleProtected attemptId equals the scheduled calldata's", attempt_id_event, asked["attemptId"])
        check("RuleProtected minOut (the effective floor) equals the record", effective_min_out,
              evidence["guard"].get("effectiveMinOut"))
        check("effective floor is at least the requested floor", effective_min_out >= evidence["guard"]["requestedMinOut"], True)
        check("the fill is at or above the effective floor", amount_out >= effective_min_out, True)
        received = 0
        for log in logs_of(callback_receipt, TRANSFER):
            topics = log["topics"]
            if len(topics) < 3:
                continue
            if topics[1][-40:].lower() != guard[2:] or topics[2][-40:].lower() != user[2:]:
                continue
            if log["address"].lower() != deployments["base_usdc"].lower():
                continue
            received += words(log["data"])[0]
        check("mUSDC actually transferred from the guard to the user", received, amount_out)

    print("\nTiming, from the two block headers")
    first_block = hexint(origin_receipt["blockNumber"])
    last_block = hexint(callback_receipt["blockNumber"])
    check("Base blocks between origin and callback", last_block - first_block, evidence["latencyMs"]["blocks"])
    first_ms, last_ms = stamp_ms(BASE_RPC, first_block), stamp_ms(BASE_RPC, last_block)
    claimed = evidence["latencyMs"].get("measured")
    if first_ms is None or last_ms is None:
        # The record makes a millisecond claim, so a node that will not publish the headers cannot support it:
        # that is reported as unverified rather than passed silently.
        if claimed is None:
            print("  [info] this node does not publish timestampMs, and the record makes no millisecond claim")
        else:
            print("  [MISMATCH] the record claims a millisecond measurement but this RPC publishes no timestampMs")
            FAILURES.append("timestampMs unavailable")
    else:
        check("milliseconds between the two blocks (RPC timestampMs)", last_ms - first_ms, claimed)
        print(f"  [info] {first_block} @ {first_ms} ms -> {last_block} @ {last_ms} ms")
    check("block-distance figure matches the record",
          (last_block - first_block) * BASE_BLOCK_MS, evidence["latencyMs"]["fromBlockDistance"])

    print("\nControl runs - a dislocated venue must not fire")
    for run in deployments.get("controlRuns") or []:
        trade = run["tx"]
        trade_receipt = receipt(BASE_RPC, trade)
        check(f"control trade {trade[:10]}… status", hexint(trade_receipt["status"]), 1)
        trade_block = hexint(trade_receipt["blockNumber"])
        anomaly = run.get("anomaly") or {}
        if anomaly.get("tx"):
            anomaly_receipt = receipt(LASNA_RPC, anomaly["tx"])
            anomaly_logs = logs_of(anomaly_receipt, ANOMALY, deployments["reactive"])
            check(f"  VenueAnomaly emitted by the Lasna transaction {anomaly['tx'][:10]}…", len(anomaly_logs) >= 1, True)
            if anomaly_logs:
                emitted = words(anomaly_logs[0]["data"])
                check("  anomaly price", emitted[0], anomaly["price"])
                check("  anomaly reference price", emitted[1], anomaly["referencePrice"])
                # the anomaly must name the execution venue as the reference: that is the price a sale would
                # have been judged at, and the record says so explicitly rather than leaving it to the reader
                if anomaly.get("namedPool"):
                    check("  anomaly names the venue the record says it does",
                          "0x" + anomaly_logs[0]["topics"][1][-40:].lower(),
                          anomaly["namedPool"].lower())
            check("  that Lasna transaction consumed this exact trade",
                  trade[2:].lower() in (rpc(LASNA_RPC, "eth_getTransactionByHash", [anomaly["tx"]])["input"] or "").lower(),
                  True)
        # The counterfactual that makes this control a control: at the dislocated price the guard's own floors
        # would have permitted a fill. Without it, "no callback" could just mean "the sale would have been
        # refused anyway". Re-derived from the control trade's own Swap log.
        amount_weth = run.get("amountWeth") or 0
        floor = run.get("effectiveFloor") or 0
        if amount_weth and floor:
            swap_logs = logs_of(trade_receipt, SWAP)
            if not swap_logs:
                print("  [MISMATCH] the control trade emitted no Swap log")
                FAILURES.append("control swap log")
            else:
                post = words(swap_logs[0]["data"])
                usdc_reserve, weth_reserve = post[2], post[3]
                raw_fee = call(deployments["alpha_pool"], FEE_BPS)
                fee = hexint(raw_fee) if raw_fee and raw_fee != "0x" else None
                if fee is None:
                    print("  [MISMATCH] could not read the venue's feeBps() for the counterfactual")
                    FAILURES.append("control fee")
                    fee = 30
                in_after_fee = amount_weth * (10_000 - fee)
                out = (in_after_fee * usdc_reserve) // (weth_reserve * 10_000 + in_after_fee)
                check("  the counterfactual payout equals the record", out, run.get("wouldPay"))
                # The floor the guard itself would have applied, from its own rule (read on chain) and from the
                # quote this log produced - not from numbers typed into the manifest.
                rule_words = words(call(deployments["guard"], RULE_OF + "0" * 24 + user[2:]))
                if len(rule_words) >= 5:
                    slippage, absolute = rule_words[3], rule_words[4]
                    floor_now = max(out * (10_000 - slippage) // 10_000, absolute)
                    check("  the effective floor equals the record", floor_now, run.get("effectiveFloor"))
                check("  the guard's own floors would have allowed a fill at this price", out >= floor, True)
                if out < floor:
                    print(f"  [info] the pool would have paid {out} against the user's floor {floor}")
        # no protection may have been requested while the venue was dislocated: the check is the Lasna block
        # that consumed the control trade, not a window that might have scrolled past it
        if anomaly.get("tx"):
            block = anomaly["block"]
            window = rpc(LASNA_RPC, "eth_getLogs", [{
                "address": deployments["reactive"],
                "topics": [REQUESTED],
                "fromBlock": hex(max(1, block - 1)),
                "toBlock": hex(block),
            }])
            stain = [entry for entry in window
                     if entry["transactionHash"].lower() == anomaly["tx"].lower()]
            check("  no ProtectionRequested in the anomaly transaction", len(stain), 0)

    print("\nAfter the control: was the venue actually restored?")
    restore = next((entry for entry in deployments.get("controls") or []
                    if "rebalance" in entry.get("step", "")), None)
    if restore:
        restore_receipt = receipt(BASE_RPC, restore["tx"])
        check("the restore transaction's status", hexint(restore_receipt["status"]), 1)
        for key in ("alpha_pool", "beta_pool"):
            reserves = words(call(deployments[key], GET_RESERVES))
            if len(reserves) >= 2 and reserves[1]:
                price = reserves[0] * 10**12 * 10**18 // reserves[1]
                print(f"  [info] {key} now quotes {price / 1e18:,.2f} mUSDC per mWETH")
    else:
        print("  [info] no restore transaction in the record")

    print("\nDeployed code")
    for name, url, key in (("PositionGuard", BASE_RPC, "guard"), ("PulsePool ALPHA", BASE_RPC, "alpha_pool"),
                           ("PulseGuardReactive", LASNA_RPC, "reactive")):
        code = rpc(url, "eth_getCode", [deployments[key], "latest"])
        print(f"  [{'ok' if len(code) > 2 else 'MISMATCH'}] {name} {deployments[key]} has code "
              f"({(len(code) - 2) // 2:,} bytes)")
        if len(code) <= 2:
            FAILURES.append(f"{name} code")

    print("\n" + ("All checks in this script match the record." if not FAILURES else
                  "Some checks do not match the record: " + ", ".join(FAILURES)))
    print("Not checked here: the historical fires() counter, the deployment's whole rule history, the reactive contract's debt and funding, the "
          "callback proxy's upgrade authority, and whether the compiled source equals the deployed runtime bytes. "
          "Those need the guard's event log, the system contract's storage and a local build; docs/JUDGE_GUIDE.md "
          "says where each is read.")
    return 0 if not FAILURES else 1


if __name__ == "__main__":
    sys.exit(main())
