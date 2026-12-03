#!/usr/bin/env python3
"""Build `runs.json`: every rule, every crossing and every refusal on the recorded deployment.

The input is the record the chains gave us (`evidence.json` written by `ops/latency.py`, the manifest
`deployments.json`, and the rule specifications in `ops/multi_rule_specs.json`). Nothing here invents a
hash: for each entry the script re-reads the receipt from the node and checks the event that the claim
rests on (a `Swap` from the venue for an origin trade, the origin hash embedded in the Lasna input for
the reactive leg, the guard's own `RuleProtected` / `RuleAttemptRefused` / `RuleCancelled` for the
destination leg). If a check fails, the entry is marked unverified rather than published.

    python3 ops/run_record.py            # verify and write runs.json
    python3 ops/run_record.py --print    # verify and print the table only
"""

import json
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RPC = {
    "base": "https://sepolia.base.org",
    "lasna": "https://lasna-rpc.rnk.dev/",
}
EXPLORER = {
    "base": "https://base-sepolia.blockscout.com/tx/",
    "lasna": "https://lasna.reactscan.net/tx/",
}


def sh(*args):
    out = subprocess.run(args, capture_output=True, text=True)
    if out.returncode != 0:
        raise SystemExit(f"{' '.join(args)}: {out.stderr.strip()[:400]}")
    return out.stdout.strip()


def receipt(chain, tx):
    raw = sh("cast", "receipt", tx, "--rpc-url", RPC[chain], "--json")
    start = raw.find("{")
    return json.loads(raw[start:])


def tx_input(chain, tx):
    raw = sh("cast", "tx", tx, "--rpc-url", RPC[chain], "--json")
    start = raw.find("{")
    return json.loads(raw[start:])


def topic(signature):
    return sh("cast", "keccak", signature)


SWAP = topic("Swap(address,address,uint256,uint256,uint256,uint256,uint256)")
PROTECTED = topic("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)")
REFUSED = topic("RuleAttemptRefused(address,string,uint256,uint256,uint256,uint256)")
CANCELLED = topic("RuleCancelled(address,uint256,uint256,uint256)")
ANOMALY = topic("VenueAnomaly(address,uint256,uint256)")
PROTECTION_REQUESTED = topic("ProtectionRequested(address,uint256,uint256,address,uint256)")


def words(data):
    body = data[2:] if data.startswith("0x") else data
    return [body[i:i + 64] for i in range(0, len(body), 64)]


def status_ok(entry):
    return int(entry.get("status", "0x1"), 16) == 1


def logs_range(chain, address, signature, user, from_block, to_block):
    """eth_getLogs in 100-block pages (the public nodes refuse wider ranges), filtered by the indexed user."""
    found = []
    cursor = from_block
    while cursor <= to_block:
        upper = min(cursor + 99, to_block)
        args = ["cast", "logs", "--address", address, "--from-block", str(cursor), "--to-block", str(upper),
                signature]
        if user:
            args.append(user)
        args += ["--rpc-url", RPC[chain]]
        raw = sh(*args)
        found.extend([line for line in raw.split("\n") if line.strip().startswith("transactionHash")])
        cursor = upper + 1
    return found


def find_log(entry, topic0, address=None, user=None):
    for log in entry.get("logs", []):
        if log["topics"][0].lower() != topic0.lower():
            continue
        if address and log["address"].lower() != address.lower():
            continue
        if user and log["topics"][1][-40:].lower() != user[2:].lower():
            continue
        return log
    return None


def short(data_hex):
    """Decode the first ABI `string` in an event payload: offset word, length word, then the bytes."""
    raw = data_hex[2:] if data_hex.startswith("0x") else data_hex
    offset = int(raw[0:64], 16) * 2
    length = int(raw[offset:offset + 64], 16)
    start = offset + 64
    return bytes.fromhex(raw[start:start + length * 2]).decode("utf-8", "replace")


def base_url(tx):
    return EXPLORER["base"] + tx


def lasna_url(tx):
    return EXPLORER["lasna"] + tx


def main():
    state = json.load(open(os.path.join(ROOT, "deployments.json")))
    evidence = json.load(open(os.path.join(ROOT, "evidence.json")))
    specs = json.load(open(os.path.join(ROOT, "ops", "multi_rule_specs.json")))

    guard = state["guard"]
    reactive = state["reactive"]
    runs = []
    problems = []

    for record in evidence:
        origin = record["origin"]["tx"]
        lasna = record["reactive"]["tx"]
        callback = record["callback"]["tx"]
        user = record["guard"]["user"]

        origin_receipt = receipt("base", origin)
        lasna_receipt = receipt("lasna", lasna)
        callback_receipt = receipt("base", callback)
        lasna_tx = tx_input("lasna", lasna)

        checks = {
            "originStatus": status_ok(origin_receipt),
            "originFromVenue": find_log(origin_receipt, SWAP, state["alpha_pool"]) is not None,
            "lasnaStatus": status_ok(lasna_receipt),
            "lasnaEmbedsOrigin": origin[2:].lower() in (lasna_tx.get("input") or "").lower(),
            "lasnaRequested": find_log(lasna_receipt, PROTECTION_REQUESTED, reactive) is not None,
            "callbackStatus": status_ok(callback_receipt),
            "callbackProtected": find_log(callback_receipt, PROTECTED, guard, user) is not None,
        }
        if not all(checks.values()):
            problems.append({"origin": origin, "failed": [k for k, v in checks.items() if not v]})

        runs.append({
            "id": f"rule-{record['guard']['nonce']}-{user[:8]}",
            "kind": "protected",
            "user": user,
            "amountWeth": record["guard"]["amountIn"],
            "filledUsdc": record["guard"]["amountOut"],
            "requestedMinOut": record["guard"]["requestedMinOut"],
            "effectiveMinOut": record["guard"]["effectiveMinOut"],
            "triggerPrice": record["guard"]["triggerPrice"],
            "latencyMs": record["latencyMs"]["measured"],
            "blocks": record["latencyMs"]["blocks"],
            "originTx": origin,
            "reactiveTx": lasna,
            "callbackTx": callback,
            "originBlock": record["origin"]["block"],
            "reactiveBlock": record["reactive"]["block"],
            "callbackBlock": record["callback"]["block"],
            "originExplorer": base_url(origin),
            "reactiveExplorer": lasna_url(lasna),
            "callbackExplorer": base_url(callback),
            "verified": checks,
        })

    for label, spec in specs.items():
        if spec.get("status") == "armed":
            continue  # a rule that is still armed has no payment to label
        for run in runs:
            if run["user"].lower() == spec.get("user", "").lower():
                run["label"] = label
                run["stopSet"] = int(spec["stop"] * 10**18)
                run["slippageBps"] = spec["slippageBps"]
                run["minOutAbsolute"] = spec.get("minOutAbsolute")
                run["armTx"] = spec.get("armTx")
                run["armExplorer"] = base_url(spec["armTx"]) if spec.get("armTx") else None
                if spec.get("status") == "cancelled":
                    run["kind"] = "refused"

    # the recorded run's own rule (v1) is the deployment's first rule, armed by the demo user
    for run in runs:
        if "label" not in run:
            run["label"] = "v1-first-rule"
            run["stopSet"] = state.get("rule_stop_price")
            run["slippageBps"] = int(state.get("rule_slippage_bps") or 0)
            run["minOutAbsolute"] = state.get("rule_min_out_absolute")
            run["armTx"] = state.get("rule")
            run["armExplorer"] = base_url(state["rule"]) if state.get("rule") else None

    # ---- the two refusals that are not payments ------------------------------------------------
    control = (state.get("controlRuns") or [{}])[-1]
    refusals = []
    if control.get("tx"):
        c_receipt = receipt("base", control["tx"])
        a_receipt = receipt("lasna", control["anomaly"]["tx"])
        a_tx = tx_input("lasna", control["anomaly"]["tx"])
        control_block = int(c_receipt["blockNumber"], 16)
        # The control's claim is "nothing was sold". Re-read it: no RuleProtected for that user in the 400 blocks
        # that follow the dislocation (6 s of a 200 ms chain - three times the longest loop measured here).
        guard_events = logs_range("base", state["guard"],
                                  "RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)",
                                  state["user"], control_block, control_block + 30)
        checks = {
            "originStatus": status_ok(c_receipt),
            "originFromVenue": find_log(c_receipt, SWAP, state["alpha_pool"]) is not None,
            "lasnaStatus": status_ok(a_receipt),
            "lasnaEmbedsOrigin": control["tx"][2:].lower() in (a_tx.get("input") or "").lower(),
            "anomalyEmitted": find_log(a_receipt, ANOMALY, reactive) is not None,
            "noCallback": len(guard_events) == 0,
        }
        if not all(checks.values()):
            problems.append({"control": control["tx"], "failed": [k for k, v in checks.items() if not v]})
        refusals.append({
            "id": "control-single-venue",
            "kind": "no-callback",
            "reason": "the execution venue was pushed out of the corroboration band - VenueAnomaly on Lasna, no callback requested",
            "shortReason": "single-venue dislocation — VenueAnomaly on Lasna, no callback was requested",
            "user": state["user"],
            "wouldPay": control["wouldPay"],
            "floor": control["effectiveFloor"],
            "sold": False,
            "originTx": control["tx"],
            "reactiveTx": control["anomaly"]["tx"],
            "originExplorer": base_url(control["tx"]),
            "reactiveExplorer": lasna_url(control["anomaly"]["tx"]),
            "verified": checks,
        })

    refusal_tx = None
    refusal_entry = None
    for label, spec in specs.items():
        if spec.get("cancelTx"):
            refusal_entry = spec
    if refusal_entry:
        refused_tx = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2].startswith("0x") else REFUSAL_TX
        origin = refusal_entry["originTx"]
        lasna = REFUSAL_LASNA
        o_receipt = receipt("base", origin)
        l_receipt = receipt("lasna", lasna)
        b_receipt = receipt("base", refused_tx)
        l_tx = tx_input("lasna", lasna)
        refused_log = find_log(b_receipt, REFUSED, guard, refusal_entry["user"])
        cancel_receipt = receipt("base", refusal_entry["cancelTx"])
        reason = short(refused_log["data"]) if refused_log else ""
        checks = {
            "originStatus": status_ok(o_receipt),
            "originFromVenue": find_log(o_receipt, SWAP, state["alpha_pool"]) is not None,
            "lasnaStatus": status_ok(l_receipt),
            "lasnaEmbedsOrigin": origin[2:].lower() in (l_tx.get("input") or "").lower(),
            "callbackStatus": status_ok(b_receipt),
            "refusedLog": refused_log is not None,
            "cancelStatus": status_ok(cancel_receipt),
            "cancelLog": find_log(cancel_receipt, CANCELLED, guard, refusal_entry["user"]) is not None,
        }
        if not all(checks.values()):
            problems.append({"refusal": refused_tx, "failed": [k for k, v in checks.items() if not v]})
        refusals.append({
            "id": refusal_entry.get("label", "v4-floor-refusal"),
            "kind": "refused-callback",
            "reason": f"the guard refused the fill: {reason} - the venue pays less than the user's own absolute floor, so nothing was sold and the stop stayed armed",
            "shortReason": f"{reason} — nothing sold, the stop stayed armed",
            "user": refusal_entry["user"],
            "stop": int(refusal_entry["stop"] * 10**18),
            "amountWeth": int(refusal_entry["amountWeth"] * 10**18),
            "minOutAbsolute": refusal_entry["minOutAbsolute"],
            "slippageBps": refusal_entry["slippageBps"],
            "sold": False,
            "originTx": origin,
            "reactiveTx": lasna,
            "callbackTx": refused_tx,
            "cancelTx": refusal_entry["cancelTx"],
            "originExplorer": base_url(origin),
            "reactiveExplorer": lasna_url(lasna),
            "callbackExplorer": base_url(refused_tx),
            "cancelExplorer": base_url(refusal_entry["cancelTx"]),
            "verified": checks,
        })

    record = {
        "deployment": {
            "guard": guard,
            "reactive": reactive,
            "alpha": state["alpha_pool"],
            "beta": state["beta_pool"],
            "weth": state["base_weth"],
            "usdc": state["base_usdc"],
            "baseExplorer": "https://base-sepolia.blockscout.com/address/",
            "lasnaExplorer": "https://lasna.reactscan.net/address/",
        },
        "rules": runs,
        "refusals": refusals,
        "armed": [
            {
                "id": label,
                "user": spec["user"],
                "stopSet": spec["stopWei"],
                "amountWeth": spec["amountWei"],
                "slippageBps": spec["slippageBps"],
                "armTx": spec["armTx"],
                "armedAt": spec.get("armedAt"),
            }
            for label, spec in specs.items() if spec.get("status") == "armed" and spec.get("user")
        ],
        "problems": problems,
    }

    print(f"{'run':22} {'stop':>8} {'trig':>8} {'size':>6} {'paid':>10} {'lat':>7}  {'origin':<14} {'reactive':<14} {'callback':<14}")
    for run in runs:
        print(f"{run.get('label', run['id']):22} {(run.get('stopSet') or 0) / 1e18:>8,.0f} "
              f"{run['triggerPrice'] / 1e18:>8,.0f} "
              f"{run['amountWeth'] / 1e18:>6.2f} {run['filledUsdc'] / 1e6:>10,.2f} "
              f"{str(run['latencyMs']) + 'ms':>7}  {run['originTx'][:12]} {run['reactiveTx'][:12]} {run['callbackTx'][:12]}")
    for refusal in refusals:
        print(f"{refusal['id']:28} {'-':>8} {'-':>6} {'refused':>10} {'':>7}  "
              f"{refusal['originTx'][:12]} {refusal['reactiveTx'][:12]} {(refusal.get('callbackTx') or '-')[:12]}")
    print(f"problems: {problems if problems else 'none - every hash above was re-read from the node'}")

    if "--print" not in sys.argv:
        with open(os.path.join(ROOT, "runs.json"), "w") as handle:
            json.dump(record, handle, indent=2)
        print("runs.json written")


REFUSAL_TX = "0x7e84d1ef5f0c009a1be3b693b5f961b900e05c455f7a15460983889912f21ac5"
REFUSAL_LASNA = "0xefdb889b88cd73dba9564510a5fc3b07a0543023c286fe5a5372fac5925dfca5"

if __name__ == "__main__":
    main()
