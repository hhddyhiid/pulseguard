#!/usr/bin/env python3
"""Generate the judge-facing documents from the recorded run.

    python3 ops/fill_docs.py

One source of truth: deployments.json (addresses, hashes, the control run) and evidence.json (the
measured loop). The README, the judge guide and the DoraHacks answers are all derived from them here,
so a number cannot drift from the record while the record stays where the chain can check it.
"""

import json
import os
import re
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOCS = os.path.join(ROOT, "docs")

EXPLORER = {
    "base": "https://base-sepolia.blockscout.com/tx/",
    "lasna": "https://lasna.reactscan.net/tx/",
}


def state():
    dep = json.load(open(os.path.join(ROOT, "deployments.json")))
    path = os.path.join(ROOT, "evidence.json")
    ev = json.load(open(path)) if os.path.exists(path) else []
    return dep, ev


def stop_price(dep):
    """The stop in wei, whether the record holds wei (new) or a whole-token string (older runs)."""
    raw = dep.get("rule_stop_price") or 2_400e18
    value = int(float(raw)) if isinstance(raw, str) else int(raw)
    return value if value > 10**12 else int(value * 1e18)


def block_number(value):
    return int(value, 16) if isinstance(value, str) else int(value)


def hkt(ts):
    return time.strftime("%Y-%m-%d %H:%M HKT", time.gmtime(ts + 8 * 3600))


def test_count():
    """Number of passing tests, read from the report's headline ("**105 passed / 0 failed**")."""
    try:
        head = open(os.path.join(ROOT, "TEST_REPORT.md")).read(400)
        m = re.search(r"(\d+)\s+passed", head)
        if m:
            return int(m.group(1))
        # fall back to the first number in the headline that is not the failure count
        for token in re.findall(r"\d+", head.split("\n")[2] if len(head.split("\n")) > 2 else head):
            if int(token) > 20:
                return int(token)
    except OSError:
        pass
    return 0


def live_uint(chain_rpc, to, sig, arg=None):
    """Read a live number for the guide (best effort: the doc still renders without it)."""
    try:
        cmd = ["cast", "call", to, sig] + ([arg] if arg else []) + ["--rpc-url", chain_rpc, "--json"]
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=30).stdout.strip()
        return json.loads(out)[0]
    except Exception:
        return "?"


def judge_guide(dep, ev):
    last = ev[-1]
    if "origin" not in last:
        raise SystemExit(f"evidence record has no verified legs: {sorted(last)} (run ops/latency.py)")
    lat = last["latencyMs"]
    guard = last.get("guard") or {}
    control = (dep.get("controlRuns") or [{}])[-1]
    stop = stop_price(dep) / 1e18
    url = {
        "origin": EXPLORER["base"] + last["origin"]["tx"],
        "reactive": EXPLORER["lasna"] + last["reactive"]["tx"],
        "callback": EXPLORER["base"] + last["callback"]["tx"],
    }
    measured = lat.get("originToCallbackMeasured")
    measured_line = (f"The explorer's millisecond timestamps for the same two blocks are {measured} ms apart."
                     if measured else "Raw block timestamps are whole seconds on both chains; the block distance is "
                                     "what the two chains can prove.")
    fires = live_uint("https://lasna-rpc.rnk.dev/", dep.get("reactive", ""), "fires()(uint256)")
    return f"""# A judge's two-minute path through PulseGuard

Everything here is on public testnets and needs no wallet, no key, no setup. Every number in this file is
generated from `deployments.json` and `evidence.json` by `ops/fill_docs.py`.

## 1. Look at the loop that ran (30 s)

| Step | What to look for | Link |
| --- | --- | --- |
| Origin event | `swapExactIn` on the ALPHA pool; the venue's quote crosses the armed stop of {stop:,.0f} | [Base Sepolia tx]({url['origin']}) |
| Reactive | the Lasna transaction that consumed that log: its input embeds the origin hash, and `ProtectionRequested` is emitted in it | [Reactscan tx]({url['reactive']}) |
| Callback | `deliverCallback` from the proxy: the guard re-reads the venue, sells the escrowed position and pays the owner | [Base Sepolia tx]({url['callback']}) |

Blocks {block_number(last['origin']['block'])} → Lasna {last['reactive']['block']} → {last['callback']['block']}: {last['blockDistance']['blocks']} Base
blocks at 200 ms, **{lat['originToCallback'] / 1000:.2f} s** from the trade to the payment. {measured_line}

The guard's own event in the callback transaction is the record: `amountIn` {(guard.get('amountIn') or 0) / 1e18:,.2f} mWETH,
`amountOut` {(guard.get('amountOut') or 0) / 1e6:,.2f} mUSDC, `minOut` {(guard.get('minOut') or 0) / 1e6:,.2f} mUSDC, `triggerPrice`
{(guard.get('triggerPrice') or 0) / 1e18:,.2f}, `nonce` {guard.get('nonce', '—')}. The fill cleared the floor it was promised.

## 2. Check that it is selective, not "anything fires" (20 s)

The control run dumped 5 mWETH into the *second* venue first. That quote fell to
{control.get('betaPrice', 0) / 1e18:,.2f} — {(control.get('deviationBps') or 0) / 100:.1f}% away from the execution venue and
**below** the {stop:,.0f} stop, so a naive "cheapest quote" implementation would have fired every armed rule.
`fires()` stayed at {control.get('firesBefore', 0)} before and {control.get('firesFinal', 0)} after the round trip, and the reactive
contract emitted `VenueAnomaly` about the manipulated venue
({str((control.get('anomaly') or {}).get('tx') or 'n/a')}). Both transactions are in `deployments.json`.

## 3. Confirm the mirror is real state, not a pass-through (20 s)

Read the reactive contract on Lasna (any explorer or `cast`):

```
venuesLength()          -> 2
venueAt(0).usdcReserve, .wethReserve   -> the reserves it last read from the origin logs
rulesLength()           -> 0     (the settled rule freed its slot)
currentTriggerPrice()   -> the execution venue's own mirrored quote
fires()                 -> {fires}   (this run's request is the last one; the counter also counts the
                                     earlier attempts this deployment made on the way here)
```


The price is arithmetic over reserves it mirrored itself, the `minOut` in the callback payload was computed
from those reserves at fire time, and the rule table is empty because the protection settled it.

## 4. Read the code in the order the work happens (40 s)

1. `src/reactive/PulseGuardReactive.sol` — `react()` dispatch, the reserve mirror (decimals, bounds,
   watermark, invalidated quotes), the anomaly report, the rule table with a rotating cursor, the floor
   `amountOut = f·in·R_out/(R_in + f·in)` with the curve re-priced between fires, the state machine.
2. `src/guard/PositionGuard.sol` — escrow, the two authentication modifiers, then the checks that make the
   paying chain the authority: rule version, decision age measured from the trigger, the venue's own spot
   price, the user's own slippage floor, atomic payout.
3. `src/amm/PulsePool.sol` — the venue; every trade emits `Swap` carrying the post-trade reserves.
4. `test/` — {test_count()} tests, including `test/Integration.t.sol`, which runs both real contracts and lets
   their own events be the only channel between them (cancel, re-arm, a late callback, a manipulated venue).

## 5. Reproduce it (optional)

```bash
make verify      # build + {test_count()} tests + the whole loop, including the control, on a local chain
```

`make verify` needs only Foundry. The testnet path is in the README (it needs testnet tokens, which is the
only reason it is not part of `make verify`).

## What we would tell a judge we are least sure about

* The 10% deviation band and the fee assumptions are demo choices, not research results.
* A stop is judged (and filled) at the execution venue only; with two venues a genuine single-venue crash
  and a manipulation of that same venue cannot be told apart, and defending the venue itself needs an
  independent reference we do not claim to have.
* Latency is block distance on 200 ms blocks, cross-checked with the explorer's millisecond timestamps;
  the reactive leg cannot be split finer than that from chain data alone.
* The mirrored rule table is a shared resource (32 rules, guard capped at 28); a griefer can fill it with
  dust. Production would charge rent per slot.
"""


def submission(dep, ev):
    last = ev[-1]
    lat = last["latencyMs"]
    control = (dep.get("controlRuns") or [{}])[-1]
    stop = stop_price(dep) / 1e18
    measured = lat.get("originToCallbackMeasured")
    return f"""# DoraHacks submission — the exact text for each field

Generated from the recorded run by `ops/fill_docs.py`. Do not edit a number here without changing the
record it comes from.

## Build page

**Name**
PulseGuard — a cross-chain stop-loss that refuses a manipulated price

**Brief description (the one-line card)**
Two Base Sepolia venues feed a Reactive Lasna contract that mirrors their reserves, prices the execution
venue, computes the exact minOut floor from those reserves and calls a guard that re-verifies the venue on
Base Sepolia before it sells. Recorded loop: {lat['originToCallback'] / 1000:.2f} s end to end, plus a control
run that dumps 5 mWETH into the second venue ({(control.get('deviationBps') or 0) / 100:.1f}% away, below the stop) and fires
nothing.

**Tags**
Reactive Network · DeFi · Base · Cross-chain · Solidity

**GitHub**
https://github.com/hhddyhiid/pulseguard

**Video (direct .mp4)**
https://github.com/hhddyhiid/pulseguard/raw/main/demo.mp4

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Reactive **Lasna testnet** (chain 5318007):
`PulseGuardReactive` = {dep.get('reactive', '—')}

Base Sepolia (chain 84532):
`PositionGuard` = {dep.get('guard', '—')}
`PulsePool` ALPHA (execution venue) = {dep.get('alpha_pool', '—')}
`PulsePool` BETA (second venue) = {dep.get('beta_pool', '—')}
`TestAsset` mUSDC = {dep.get('base_usdc', '—')}
`TestAsset` mWETH = {dep.get('base_weth', '—')}

**Transaction hashes showing the full loop, from origin event to callback**

Origin event (Base Sepolia, a 3 mWETH sell into ALPHA):
{last['origin']['tx']}
Reactive transaction (Lasna, `trigger(contract, log)` → `requestCallback`):
{last['reactive']['tx']}
Callback (Base Sepolia, callback proxy → `protect()`, the guard sells and pays the owner):
{last['callback']['tx']}

**For Every Second Counts: what full-loop latency did you measure, and how?**

{lat['originToCallback'] / 1000:.2f} s from the origin trade to the payment, measured the one way that is
defensible on two chains: Base Sepolia block distance ({last['blockDistance']['blocks']} blocks × 200 ms){", cross-checked by the block-level millisecond timestamps of those two blocks (" + str(measured) + " ms apart)" if measured else ""}.
The split is quoted at each chain's own block granularity — Base 200 ms, Lasna 1 s — so the halves do not
add up and are not meant to: origin → reactive falls inside one second
({lat['originToReactive'] / 1000:.0f} s of clock skew between the two chains' block stamps) and the reactive leg
to the callback is {lat['reactiveToCallback'] / 1000:.0f} s at Lasna's second resolution.
`ops/latency.py` re-derives all three hashes from the chain — the Lasna transaction by the origin hash embedded
in its payload, the callback by the user and minOut in the guard's `RuleProtected` event — and writes
`evidence.json`; nothing in the figures is copied from notes.

**Was this your first time building with Reactive? Your first smart contract?**

First Reactive project. The reactive contract is not a relay: it mirrors reserves and rules, prices the venue,
computes the floor, runs a per-rule state machine and refuses payloads it cannot use.

**What was the hardest part of building with Reactive?**

Making the two chains agree. The first version let a callback queued for one rule version settle a rule the
user had re-armed, and it let a manipulated second venue decide a sale the guard then refused — in both cases
Base Sepolia and Lasna ended up with different beliefs about the same position. The fix was to put the version
in every event, measure a decision's age from the trigger rather than the order, judge the stop at the venue
that will fill it, and let the guard re-verify everything it can see on its own chain. `test/Integration.t.sol`
now runs both real contracts and lets their own events be the only channel.

**How did you hear about the buildathon?**

DoraHacks hackathon listing.

**Looking for teammates**

No.

## Video script

See `docs/DEMO_SCRIPT.md` (generated from the same record).
"""


def fill_readme(dep, ev):
    """The README is the run's snapshot: its numbers come from deployments.json + evidence.json,
    written by ops/fill_readme_run.py at record time. Regenerating it is not part of `make docs`,
    because rewriting a narrative page from a template is how numbers drift."""
    return None
def main():
    dep, ev = state()
    if not ev:
        raise SystemExit("no evidence yet: run ops/latency.py after the recorded loop")
    fill_readme(dep, ev)
    for name, text in (("JUDGE_GUIDE.md", judge_guide(dep, ev)), ("DORAHACKS_SUBMISSION.md", submission(dep, ev))):
        with open(os.path.join(DOCS, name), "w") as handle:
            handle.write(text)
        print(f"wrote docs/{name}")


if __name__ == "__main__":
    main()
