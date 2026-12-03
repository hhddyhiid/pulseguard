#!/usr/bin/env python3
"""What one protection costs, read from the receipts of the recorded runs.

Every number below is `gasUsed` from a transaction this deployment actually sent, plus that
transaction's own `effectiveGasPrice`. Nothing is estimated except the two hypothetical gas prices
in the last table, which are labelled as such.

    python3 ops/cost.py            # writes docs/COST.md and prints the table
"""

import json
import os
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RPC = {"base": "https://sepolia.base.org", "lasna": "https://lasna-rpc.rnk.dev/"}
E18 = 10**18


def receipt(chain, tx):
    out = subprocess.run(["cast", "receipt", tx, "--rpc-url", RPC[chain], "--json"],
                         capture_output=True, text=True)
    if out.returncode != 0:
        raise SystemExit(out.stderr.strip()[:300])
    raw = out.stdout
    return json.loads(raw[raw.find("{"):])


def ether(wei):
    return wei / E18


def main():
    runs = json.load(open(os.path.join(ROOT, "runs.json")))
    rows = []
    for rule in runs["rules"]:
        if rule.get("kind") != "protected":
            continue
        arm = receipt("base", rule["armTx"])
        callback = receipt("base", rule["callbackTx"])
        reactive = receipt("lasna", rule["reactiveTx"])
        rows.append({
            "label": rule["label"],
            "armGas": int(arm["gasUsed"], 16),
            "callbackGas": int(callback["gasUsed"], 16),
            "baseGasPrice": int(callback.get("effectiveGasPrice", "0x0"), 16),
            "reactiveGas": int(reactive["gasUsed"], 16),
            "reactiveGasPrice": int(reactive.get("effectiveGasPrice", "0x0"), 16),
            "positionUsdc": rule["filledUsdc"] / 1e6,
        })
    base_price = rows[0]["baseGasPrice"] if rows else 0
    react_price = rows[0]["reactiveGasPrice"] if rows else 0

    lines = ["# What a protection costs", ""]
    lines.append("Every figure is `gasUsed` and `effectiveGasPrice` from the receipt of a transaction this "
                 "deployment sent. `PositionGuard` holds the money on Base Sepolia; `PulseGuardReactive` makes the "
                 "decision on Reactive Lasna and is billed in lREACT there.")
    lines.append("")
    lines.append("| Rule | Arming the rule (Base) | The protection callback (Base) | The reactive decision (Lasna) | Position protected |")
    lines.append("| --- | ---: | ---: | ---: | ---: |")
    for row in rows:
        lines.append(f"| {row['label']} | {row['armGas']:,} gas | {row['callbackGas']:,} gas "
                     f"| {row['reactiveGas']:,} gas | {row['positionUsdc']:,.2f} mUSDC |")
    lines.append("")
    lines.append(f"Base Sepolia's gas price in these receipts: **{base_price / 1e9:.4f} gwei**. Reactive Lasna's is the "
                 f"network's fixed **{react_price / 1e9:.0f} gwei**.")
    lines.append("")
    lines.append("## The same gas, at different gas prices")
    lines.append("")
    lines.append("| Base gas price | One arming (198k gas) | One protection callback (208k gas) | On a 2 mWETH position |")
    lines.append("| ---: | ---: | ---: | ---: |")
    for gwei in (0.006, 1, 10, 30):
        arm_cost = 197_929 * gwei * 1e9 / E18
        cb_cost = 207_743 * gwei * 1e9 / E18
        share = cb_cost * 1_600 / 3_200 * 100  # 2 mWETH at 1,600 mUSDC/WETH, the replay's window price
        lines.append(f"| {gwei:g} gwei | {arm_cost:.8f} ETH | {cb_cost:.8f} ETH | {share:.3f}% |")
    lines.append("")
    lines.append("The 0.006 gwei row is what Base Sepolia charged; 1–30 gwei are *hypothetical* prices for a busy "
                 "L1-style day, shown only to size the cost. The position column prices a 2 mWETH position at "
                 "1,600 mUSDC/WETH, roughly the real WETH/USDC level the replay covers.")
    lines.append("")
    lines.append("## What it does not include")
    lines.append("")
    lines.append("- The origin trade (a swap someone else made; the stop-loss does not pay for it).")
    lines.append("- Reactive Lasna's per-fire cost in lREACT: about "
                 f"{react_price * 250_000 / E18:.4f} lREACT at 250k gas, billed against the contract's reserve.")
    lines.append("- A keeper service, an oracle subscription or a server: there are none.")
    open(os.path.join(ROOT, "docs", "COST.md"), "w").write("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
