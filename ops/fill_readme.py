#!/usr/bin/env python3
"""Fill the README placeholders with the deployed addresses and the recorded loop.

    python3 ops/fill_readme.py

Reads deployments.json + evidence.json and replaces every `{{PLACEHOLDER}}` in README.md. Safe to run
again: a placeholder that is already filled is simply written with the current value.
"""

import json
import os
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
README = os.path.join(ROOT, "README.md")

EXPLORER = {
    "base": "https://base-sepolia.blockscout.com/tx/",
    "lasna": "https://lasna.reactscan.net/tx/",
}


def main():
    state = json.load(open(os.path.join(ROOT, "deployments.json")))
    evidence = []
    path = os.path.join(ROOT, "evidence.json")
    if os.path.exists(path):
        evidence = json.load(open(path))

    values = {
        "REACTIVE_ADDR": state.get("reactive", "—"),
        "USDC": state.get("base_usdc", "—"),
        "WETH": state.get("base_weth", "—"),
        "ALPHA_POOL": state.get("alpha_pool", "—"),
        "BETA_POOL": state.get("beta_pool", "—"),
        "GUARD_ADDR": state.get("guard", "—"),
        "USER": state.get("user", "—"),
    }

    if evidence:
        last = evidence[-1]
        ms = last["latencyMs"]
        values.update(
            {
                "TX_ORIGIN": last["origin"]["tx"],
                "URL_ORIGIN": last["origin"]["explorer"],
                "TX_REACTIVE": last["reactive"]["tx"],
                "URL_REACTIVE": last["reactive"]["explorer"],
                "TX_CALLBACK": last["callback"]["tx"],
                "URL_CALLBACK": last["callback"]["explorer"],
                "LAT_1": f"{ms['originToReactive'] / 1000:.2f} s",
                "LAT_2": f"{ms['reactiveToCallback'] / 1000:.2f} s",
                "LAT_3": f"{ms['originToCallback'] / 1000:.2f} s",
                "DATE": time.strftime("%Y-%m-%d %H:%M HKT", time.localtime(last["recordedAt"] + 8 * 3600)),
            }
        )

    text = open(README).read()
    missing = []
    for key, value in values.items():
        token = "{{" + key + "}}"
        if token in text:
            text = text.replace(token, str(value))
    for leftover in ("TX_ORIGIN", "TX_REACTIVE", "TX_CALLBACK", "REACTIVE_ADDR"):
        if "{{" + leftover + "}}" in text:
            missing.append(leftover)

    open(README, "w").write(text)
    print(f"README filled from deployments.json{' + evidence.json' if evidence else ''}")
    if missing:
        print("still missing (no evidence yet): " + ", ".join(missing))


if __name__ == "__main__":
    main()
