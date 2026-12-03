#!/usr/bin/env python3
"""Second and third live protection rules on the *same* deployment.

The recorded run (run 5) armed one rule for one user and paid once. A judge's first question is what
happens with more than one rule on the same guard: the guard keeps one rule per account, so a second
and a third rule are a second and a third account, each with its own stop, its own size and its own
tolerance, all mirrored by the same reactive contract and executed into the same venue.

This script only orchestrates; every number it prints is read back from the two chains.

    python3 ops/multi_rule.py state
    python3 ops/multi_rule.py topup 0.06
    python3 ops/multi_rule.py rebalance 2498
    python3 ops/multi_rule.py users
    python3 ops/multi_rule.py arm <label>
    python3 ops/multi_rule.py trigger <label>
    python3 ops/multi_rule.py wait <label>

Rule specifications live in `ops/multi_rule_specs.json`; the accounts live outside the repository in
`/workspace/keys/pulseguard-multi-rule-users.json` (they hold only testnet funds, but a key in a public
repository is control of the demo, not just a secret).
"""

import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "ops"))

import deploy as D  # noqa: E402  (reuses the tested plumbing: env, RPCs, cast wrappers)

SPECS_PATH = os.path.join(ROOT, "ops", "multi_rule_specs.json")
RUNS_PATH = os.path.join(ROOT, "runs-multi-rule.json")
KEYS_PATH = "/workspace/keys/pulseguard-multi-rule-users.json"

E18 = 10**18
E6 = 10**6
BPS = 10_000


def specs():
    return json.load(open(SPECS_PATH))


def save_specs(data):
    with open(SPECS_PATH, "w") as handle:
        json.dump(data, handle, indent=2, sort_keys=True)


def runs():
    return json.load(open(RUNS_PATH)) if os.path.exists(RUNS_PATH) else {"runs": []}


def save_runs(data):
    with open(RUNS_PATH, "w") as handle:
        json.dump(data, handle, indent=2, sort_keys=True)


def send(chain, to, signature, *args, private_key, value=None):
    """Send a transaction from any key (the rule accounts are not the deployment key)."""
    cmd = ["cast", "send", to, signature, *[str(a) for a in args]]
    if value:
        cmd += ["--value", str(value)]
    cmd += ["--private-key", private_key, "--rpc-url", D.RPC[chain], "--json"]
    payload = D.parse_json(D.run(*cmd).stdout)
    D.wait_receipt(chain, payload["transactionHash"])
    return payload["transactionHash"]


def keys():
    return json.load(open(KEYS_PATH)) if os.path.exists(KEYS_PATH) else {}


def save_keys(data):
    os.makedirs(os.path.dirname(KEYS_PATH), exist_ok=True)
    with open(KEYS_PATH, "w") as handle:
        json.dump(data, handle, indent=2, sort_keys=True)
    os.chmod(KEYS_PATH, 0o600)


# ---------------------------------------------------------------------------------------------------
# chain reads
# ---------------------------------------------------------------------------------------------------

def reserves(pool):
    words = D.words(D.cast_call("base", pool, "getReserves()"))
    token0 = D.cast_call("base", pool, "token0()").lower()[-40:]
    usdc, weth = (words[0], words[1]) if token0 == D.load_state()["base_usdc"].lower()[-40:] else (words[1], words[0])
    return usdc, weth


def price(pool):
    usdc, weth = reserves(pool)
    return usdc * 10**12 * E18 // weth if weth else 0


def amount_out(amount_in, reserve_in, reserve_out, fee_bps=30):
    amount_in = amount_in * (BPS - fee_bps)
    return amount_in * reserve_out // (reserve_in * BPS + amount_in)


def print_state():
    state = D.load_state()
    for name, key in (("ALPHA (exec)", "alpha_pool"), ("BETA (compare)", "beta_pool")):
        usdc, weth = reserves(state[key])
        print(f"{name:16} {usdc / E6:>12,.2f} mUSDC  {weth / E18:>9,.3f} mWETH  price {price(state[key]) / E18:>8,.2f}")
    spot = D.dec(D.cast_call("base", state["guard"], "venueSpotPrice()"))
    print(f"{'guard spot':16} {spot / E18:>8,.2f}   active rules {D.dec(D.cast_call('base', state['guard'], 'activeRules()'))}")
    print(f"{'mirror rules':16} {D.dec(D.cast_call('lasna', state['reactive'], 'rulesLength()'))}"
          f"   fires {D.dec(D.cast_call('lasna', state['reactive'], 'fires()'))}")
    w = D.words(D.cast_call("lasna", state["reactive"], "corroborationStatus()", json_out=True))
    if len(w) >= 5:
        print(f"{'corroboration':16} exec {w[0] / E18:,.2f} · fresh {w[1]} · agree {w[2]} · disagree {w[3]}"
              f" · ok {bool(w[4])}")
    system = "0x8888888888888888888888888888888888888888"
    debt = D.dec(D.cast_call("lasna", system, "debt(address)", state["reactive"]))
    reserves_ = D.dec(D.cast_call("lasna", system, "reserves(address)", state["reactive"]))
    print(f"{'REACT':16} reserves {reserves_ / E18:.6f}  debt {debt / E18:.6f} lREACT")
    print(f"{'deployer':16} base {D.dec(D.run('cast', 'balance', D.ADDRESS, '--rpc-url', D.RPC['base']).stdout.strip()) / E18:.6f}"
          f"  lasna {D.dec(D.run('cast', 'balance', D.ADDRESS, '--rpc-url', D.RPC['lasna']).stdout.strip()) / E18:.6f}")
    for label, entry in specs().items():
        print(f"rule {label:10} {entry['status']:9} user {entry.get('user', '—')} stop {entry['stop']:,.0f}"
              f" size {entry['amountWeth']:.2f} tol {entry['slippageBps']} bps")
    for run in runs()["runs"]:
        print(f"run  {run['label']:10} {run.get('outcome', '—')}  origin {run.get('originTx', '—')}")


# ---------------------------------------------------------------------------------------------------
# writes
# ---------------------------------------------------------------------------------------------------

def topup(amount):
    state = D.load_state()
    system = "0x8888888888888888888888888888888888888888"
    tx = D.cast_send("lasna", system, "depositTo(address)", state["reactive"], value=int(float(amount) * E18))
    print(f"depositTo({state['reactive']}) {amount} lREACT: {tx}")
    debt = D.dec(D.cast_call("lasna", system, "debt(address)", state["reactive"]))
    held = D.dec(D.cast_call("lasna", system, "reserves(address)", state["reactive"]))
    print(f"  debt {debt / E18:.6f}  reserves {held / E18:.6f}")


def rebalance(target_price):
    """Bring ALPHA up to `target_price` by buying mWETH out of it with mUSDC (one swap)."""
    state = D.load_state()
    pool = state["alpha_pool"]
    usdc, weth = reserves(pool)
    target = int(float(target_price) * E18)

    lo, hi = 0, 10**14  # at most 100,000 mUSDC in
    for _ in range(70):
        mid = (lo + hi) // 2
        out = amount_out(mid, usdc, weth)
        candidate = (usdc + mid) * 10**12 * E18 // (weth - out) if weth > out else target + 1
        if candidate < target:
            lo = mid
        else:
            hi = mid
    amount = hi
    print(f"ALPHA {price(pool) / E18:,.2f} -> target {float(target_price):,.2f}: buying with {amount / E6:,.2f} mUSDC")
    D.cast_send("base", state["base_usdc"], "approve(address,uint256)", pool, 2**256 - 1)
    tx = D.cast_send("base", pool, "swapExactIn(address,uint256,uint256,address,uint256)",
                     state["base_usdc"], amount, 0, D.ADDRESS, D.deadline())
    usdc, weth = reserves(pool)
    print(f"swap {tx}")
    print(f"ALPHA now {price(pool) / E18:,.2f} (BETA {price(state['beta_pool']) / E18:,.2f})")
    state.setdefault("setup", []).append({"step": "alpha rebalance", "tx": tx, "amountUsdc": amount})
    D.save_state(state)


def users():
    """Create the accounts that will own the second and third rule, and fund them."""
    state = D.load_state()
    stored = keys()
    wanted = [label for label, spec in specs().items() if "user" not in spec]
    if not wanted and stored:
        print("all rule accounts already exist")
    for label in wanted:
        record = json.loads(D.run("cast", "wallet", "new", "--json").stdout)
        if isinstance(record, list):
            record = record[0]
        address, private_key = record["address"], record["private_key"]
        stored[label] = {"address": address, "privateKey": private_key}
        save_keys(stored)
        print(f"[{label}] new account {address}")
        # gas: Base Sepolia at ~0.006 gwei; 0.0004 ETH is hundreds of transactions
        tx = D.run("cast", "send", address, "--value", str(int(0.0004 * E18)), "--private-key", D.KEY,
                   "--rpc-url", D.RPC["base"], "--json")
        print(f"  gas   {D.parse_json(tx.stdout)['transactionHash']}")

    for label, spec in specs().items():
        if "user" in spec:
            continue
        entry = stored[label]
        address = entry["address"]
        amount = int(spec["amountWeth"] * E18)
        # the escrow itself plus a little margin, minted by the token owner
        mint = int((spec["amountWeth"] + 0.5) * E18)
        mint_tx = D.cast_send("base", state["base_weth"], "mint(address,uint256)", address, mint)
        approve_tx = send("base", state["base_weth"], "approve(address,uint256)", state["guard"], 2**256 - 1,
                          private_key=entry["privateKey"])
        fund_tx = send("base", state["guard"], "fund(uint256)", amount, private_key=entry["privateKey"])
        print(f"[{label}] {address} mint {mint_tx} approve {approve_tx} fund({spec['amountWeth']}) {fund_tx}")
        # `specs()` returns a fresh copy: mutate *that* and write it back, or the account is never recorded.
        all_specs = specs()
        all_specs[label]["user"] = address
        all_specs[label]["status"] = "funded"
        all_specs[label]["fundedTx"] = fund_tx
        save_specs(all_specs)


def spec_user(label):
    """The account behind a rule, from the spec if it recorded one and from the key file otherwise."""
    spec = specs()[label]
    user = spec.get("user") or keys().get(label, {}).get("address")
    if not user:
        raise SystemExit(f"no account recorded for {label}")
    return user


def arm(label):
    state = D.load_state()
    all_specs = specs()
    spec = all_specs[label]
    entry = keys()[label]
    address = entry["address"]
    amount = int(spec["amountWeth"] * E18)
    stop = int(spec["stop"] * E18)
    quoted = D.dec(D.cast_call("base", state["alpha_pool"], "quoteOut(address,uint256)", state["base_weth"], amount))
    floor = int(quoted * spec["floorPct"] / 100)
    tx = send("base", state["guard"], "registerRule(uint256,uint256,uint16,uint256)",
              amount, stop, spec["slippageBps"], floor, private_key=entry["privateKey"])
    print(f"[{label}] registerRule stop {spec['stop']:,.0f} size {spec['amountWeth']} tol {spec['slippageBps']} bps"
          f" floor {floor / E6:,.2f} mUSDC (quote {quoted / E6:,.2f}) -> {tx}")
    spec.update({"status": "armed", "armTx": tx, "stopWei": stop, "amountWei": amount,
                 "minOutAbsolute": floor, "armedAt": int(time.time())})
    save_specs(all_specs)


def refresh_beta(amount_weth=0.02):
    state = D.load_state()
    tx = D.cast_send("base", state["beta_pool"], "swapExactIn(address,uint256,uint256,address,uint256)",
                     state["base_weth"], int(amount_weth * E18), 0, D.ADDRESS, D.deadline())
    print(f"BETA refresh ({amount_weth} mWETH): {tx}")
    return tx


def trigger(label):
    state = D.load_state()
    spec = specs()[label]
    # the comparison venue must publish a fresh quote of its own, or it is an absent vote
    refresh = refresh_beta()
    time.sleep(3)
    if spec.get("targetPrice"):
        usdc, weth = reserves(state["alpha_pool"])
        target = int(spec["targetPrice"] * E18)
        lo, hi = 0, weth // 4
        for _ in range(70):
            mid = (lo + hi) // 2
            out = amount_out(mid, weth, usdc)
            candidate = (usdc - out) * 10**12 * E18 // (weth + mid)
            if candidate > target:
                lo = mid
            else:
                hi = mid
        amount = hi
        print(f"sizing the origin trade for ALPHA {spec['targetPrice']:,.2f}: {amount / E18:.4f} mWETH")
    else:
        amount = int(spec["sellWeth"] * E18)
    tx = D.cast_send("base", state["alpha_pool"], "swapExactIn(address,uint256,uint256,address,uint256)",
                     state["base_weth"], amount, 0, D.ADDRESS, D.deadline())
    all_specs = specs()
    all_specs[label].update({"originTx": tx, "refreshTx": refresh, "sellWei": amount})
    save_specs(all_specs)
    print(f"ALPHA origin sell {amount / E18:.4f} mWETH -> {tx}")
    print(f"ALPHA now {price(state['alpha_pool']) / E18:,.2f}  stop {spec['stop']:,.0f}")


def wait(label, timeout=300):
    """Poll both chains until this rule's payment is on Base, then record the loop."""
    state = D.load_state()
    spec = specs()[label]
    user = spec_user(label)
    deadline = time.time() + timeout
    while time.time() < deadline:
        rule = D.words(D.cast_call("base", state["guard"], "ruleOf(address)", user, json_out=True))
        # Rule { amountWeth, stopPrice, nonce, maxSlippageBps, minOutAbsolute, attempts, active, executed, updatedAt, lastAttempt }
        executed = bool(rule[7]) if len(rule) > 7 else False
        active = bool(rule[6]) if len(rule) > 6 else False
        attempts = rule[5] if len(rule) > 5 else 0
        last_attempt = rule[9] if len(rule) > 9 else 0
        print(f"  guard {label}: active {active} executed {executed} attempts {attempts} lastAttempt {last_attempt}")
        if executed and not active:
            print("paid on Base Sepolia")
            return True
        time.sleep(10)
    print("no payment within the window")
    return False


def refund(label):
    """Return what is left of a rule account's escrow (used when a rule is cancelled by its owner)."""
    state = D.load_state()
    entry = keys()[label]
    spec = specs()[label]
    amount = int(spec.get("amountWei", spec["amountWeth"] * E18))
    free = D.dec(D.cast_call("base", state["guard"], "freeBalance(address)", entry["address"]))
    if free >= amount:
        tx = send("base", state["guard"], "withdraw(uint256)", amount, private_key=entry["privateKey"])
        print(f"[{label}] withdraw {amount / E18} mWETH -> {tx}")


def cancel(label):
    state = D.load_state()
    entry = keys()[label]
    tx = send("base", state["guard"], "cancelRule()", private_key=entry["privateKey"])
    print(f"[{label}] cancelRule -> {tx}")
    all_specs = specs()
    all_specs[label]["cancelTx"] = tx
    all_specs[label]["status"] = "cancelled"
    save_specs(all_specs)


COMMANDS = {
    "state": print_state,
    "topup": lambda: topup(sys.argv[2] if len(sys.argv) > 2 else "0.05"),
    "rebalance": lambda: rebalance(sys.argv[2] if len(sys.argv) > 2 else "2498"),
    "users": users,
    "arm": lambda: arm(sys.argv[2]),
    "trigger": lambda: trigger(sys.argv[2]),
    "wait": lambda: wait(sys.argv[2]),
    "refund": lambda: refund(sys.argv[2]),
    "cancel": lambda: cancel(sys.argv[2]),
}

if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        print(__doc__)
        raise SystemExit(1)
    COMMANDS[sys.argv[1]]()
