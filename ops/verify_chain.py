#!/usr/bin/env python3
"""Re-check the recorded run against the two public chains, with nothing but the JSON-RPC endpoints.

    python3 ops/verify_chain.py

It reads deployments.json and evidence.json (the record the video and the submission quote), then asks
Base Sepolia and Reactive Lasna for the three transactions themselves: receipt status, block, gas, how
many logs each one emitted, and who each one was sent to. It also re-measures the loop from the block
distance, which is the number the README quote at 1.20 s.

No key, no library, no trust in the notes: urllib only, so it runs on a bare Python 3.
Exit code 0 means every check agreed with the record; 1 means something did not, and says which.
"""
import json
import os
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE_RPC = os.environ.get("BASE_SEPOLIA_RPC", "https://sepolia.base.org")
LASNA_RPC = os.environ.get("LASNA_RPC", "https://lasna-rpc.rnk.dev/")
BASE_BLOCK_SECONDS = 0.2


def rpc(url, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(url, data=body, headers={"content-type": "application/json", "user-agent": "pulseguard-verify/1.0"})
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
    return ok


def main():
    deployments = json.load(open(os.path.join(ROOT, "deployments.json")))
    evidence = json.load(open(os.path.join(ROOT, "evidence.json")))[0]
    guard = deployments["guard"].lower()
    ok = True

    print("Chains")
    base_id = hexint(rpc(BASE_RPC, "eth_chainId", []))
    lasna_id = hexint(rpc(LASNA_RPC, "eth_chainId", []))
    ok &= check("Base Sepolia chain id", base_id, 84532)
    ok &= check("Reactive Lasna chain id", lasna_id, 5318007)

    origin = evidence["origin"]
    reactive = evidence["reactive"]
    callback = evidence["callback"]

    print("\nThree legs of the loop")
    for name, url, leg in (
        ("origin event (Base Sepolia)", BASE_RPC, origin),
        ("reactive transaction (Lasna)", LASNA_RPC, reactive),
        ("callback (Base Sepolia)", BASE_RPC, callback),
    ):
        tx = rpc(url, "eth_getTransactionByHash", [leg["tx"]])
        receipt = rpc(url, "eth_getTransactionReceipt", [leg["tx"]])
        if tx is None or receipt is None:
            print(f"  [MISMATCH] {name}: transaction not found on this chain")
            ok = False
            continue
        print(f"  {name}: {leg['tx']}")
        ok &= check("    status", hexint(receipt["status"]), 1)
        ok &= check("    block", hexint(receipt["blockNumber"]), hexint(leg["block"]))
        ok &= check("    gas used", hexint(receipt["gasUsed"]), leg["gas"]["gasUsed"])
        ok &= check("    logs emitted", len(receipt["logs"]), leg["gas"]["logs"])
        if name.startswith("callback"):
            # the transaction goes to Reactive's callback proxy; the guard is the contract that emits
            emitters = sorted({log["address"].lower() for log in receipt["logs"]})
            ok &= check("    PositionGuard among the log emitters", guard in emitters, True)
            print(f"    sent to the callback proxy {tx['to']}")
            print(f"    log emitters: {emitters}")
            print(f"    log topics: {[log['topics'][0] for log in receipt['logs']]}")
        if name.startswith("origin"):
            ok &= check("    sent to the ALPHA pool", tx["to"].lower(), deployments["alpha_pool"].lower())

    print("\nLatency, from the blocks themselves")
    first = hexint(rpc(BASE_RPC, "eth_getTransactionReceipt", [origin["tx"]])["blockNumber"])
    last = hexint(rpc(BASE_RPC, "eth_getTransactionReceipt", [callback["tx"]])["blockNumber"])
    blocks = last - first
    ok &= check("Base Sepolia blocks between origin and callback", blocks, evidence["blockDistance"]["blocks"])
    measured = round(blocks * BASE_BLOCK_SECONDS * 1000)
    ok &= check("measured full loop, ms", measured, evidence["latencyMs"]["originToCallback"])
    print(f"  (evidence.json says {evidence['latencyMs']['originToCallback']} ms, "
          f"{evidence['blockDistance']['blocks']} blocks of {BASE_BLOCK_SECONDS * 1000:.0f} ms)")

    print("\nGuard state now")
    print(f"  PositionGuard {deployments['guard']} on Base Sepolia, "
          f"PulseGuardReactive {deployments['reactive']} on Lasna")
    print(f"  the recorded trigger: {deployments['triggers'][-1]}")
    print("\n" + ("All checks match the record." if ok else "Some checks do not match the record."))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
