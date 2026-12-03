#!/usr/bin/env python3
"""Mutation testing for PulseGuard.

Each mutant is a single, meaningful change to a guard rule. A mutant is *killed* when the test suite
fails with it in place; it *survives* (a hole in the suite) when every test still passes. The script
restores the source from git after every run, so it never leaves the tree modified.

    python3 script/mutants.py              # all mutants
    python3 script/mutants.py --only 7     # one mutant, verbose

A compile error is reported as INVALID, never as killed: a mutant that does not build proves nothing.
"""
from __future__ import annotations

import argparse
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
GUARD = "src/guard/PositionGuard.sol"
REACTIVE = "src/reactive/PulseGuardReactive.sol"

# (id, file, needle, replacement, what the mutation removes)
MUTANTS = [
    # --- the user's own terms -------------------------------------------------------------
    (1, GUARD, 'if (rule_.minOutAbsolute > effectiveMinOut) effectiveMinOut = rule_.minOutAbsolute;',
     'if (false) effectiveMinOut = rule_.minOutAbsolute;', "the user's absolute floor"),
    (2, GUARD, "uint256 userFloor = (liveOut * (BPS - rule_.maxSlippageBps)) / BPS;",
     "uint256 userFloor = 0;", "the quote-relative slippage floor"),
    (3, GUARD, 'if (liveOut < rule_.minOutAbsolute) return "BELOW_USER_FLOOR";',
     'if (false) return "BELOW_USER_FLOOR";', "refusing a fill under the absolute floor"),
    (4, GUARD, 'if (spot > rule_.stopPrice) return "VENUE_ABOVE_STOP";',
     'if (false) return "VENUE_ABOVE_STOP";', "the destination-side confirmation of the stop"),
    (5, GUARD, 'if (triggerPrice_ > rule_.stopPrice) return "PRICE_ABOVE_STOP";',
     'if (false) return "PRICE_ABOVE_STOP";', "refusing a quote above the stop"),
    (6, GUARD, "uint256 effectiveMinOut = minOut_ > userFloor ? minOut_ : userFloor;",
     "uint256 effectiveMinOut = minOut_;", "raising the reactive floor to the local one"),

    # --- one decision, one effect ---------------------------------------------------------
    (7, GUARD, "if (attemptId_ <= rule.lastAttempt) {", "if (false) {", "duplicate-attempt rejection"),
    (8, GUARD, "rule.lastAttempt = attemptId_;", "rule.lastAttempt = rule.lastAttempt;", "recording the attempt"),
    (9, GUARD, "if (attemptId_ == 0 || attemptId_ > MAX_ATTEMPTS) {", "if (false) {", "the attempt-id range"),
    (10, GUARD, "if (rule.nonce != nonce_) {", "if (false) {", "the rule-version binding"),
    (11, GUARD, "if (rule_.attempts >= MAX_ATTEMPTS) {\n                _endRule(user_, rule_, amountIn, \"SWAP_REVERTED\");",
     "if (false) {\n                _endRule(user_, rule_, amountIn, \"SWAP_REVERTED\");",
     "the bounded failure path after a reverted swap"),
    (12, GUARD, "rule_.active = false;\n        rule_.executed = true;",
     "rule_.executed = true;", "disarming the rule when it executes"),
    (13, GUARD, "balance[user_] -= amountIn;", "balance[user_] = balance[user_];", "debiting the seller's escrow"),

    # --- freshness, pause, and the escrow -------------------------------------------------
    (14, GUARD, "if (block.timestamp > decidedAt_ && block.timestamp - decidedAt_ > CALLBACK_TTL) {",
     "if (false) {", "the callback TTL"),
    (15, GUARD, "if (observedAt_ == 0 || (block.timestamp > observedAt_ && block.timestamp - observedAt_ > MAX_QUOTE_AGE)) {",
     "if (false) {", "the quote-age check"),
    (16, GUARD, "if (decidedAt_ > block.timestamp + MAX_TRIGGER_SKEW) {", "if (false) {", "the future-trigger check"),
    (17, GUARD, "if (paused) revert Paused();\n\n        Rule storage rule = rules[user_];",
     "Rule storage rule = rules[user_];", "the pause on the callback path"),
    (18, GUARD, "if (free < amount_) revert InsufficientBalance(amount_, free);",
     "if (free + 1 < amount_) revert InsufficientBalance(amount_, free);", "the exact withdrawal bound"),
    (19, GUARD, "if (depth == 0 || amountWeth_ > depth / 2) revert UnpriceablePosition();",
     "if (depth == 0 || amountWeth_ > depth * 2) revert UnpriceablePosition();", "the depth limit on a position"),

    # --- the quorum that gives the project its name ---------------------------------------
    (20, REACTIVE, "if (diff > band) {", "if (false) {", "the anomaly veto"),
    (21, REACTIVE, "ok_ = false;", "ok_ = true;", "marking a disagreeing venue as a block"),
    (22, REACTIVE, "if (fresh == 0 || agreeing == 0) {", "if (false) {", "the quorum requirement"),
    (23, REACTIVE, "uint256 band = (referencePrice_ * MAX_VENUE_DEVIATION_BPS) / PulseMath.BPS;",
     "uint256 band = type(uint256).max;", "the corroboration band"),
    (24, REACTIVE, "uint256 minOut = PulseMath.applySlippage(expectedOut, bps);",
     "uint256 minOut = 0;", "the floor handed to the destination chain"),
    (25, REACTIVE, "if (nowTs > published && nowTs - published > MAX_QUOTE_AGE) return type(uint256).max;",
     "if (false) return type(uint256).max;", "the freshness of a mirrored venue quote"),
]


def sh(cmd: str, timeout: int = 900) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, shell=True, cwd=ROOT, capture_output=True, text=True, timeout=timeout)


def restore() -> None:
    sh("git checkout -- " + GUARD + " " + REACTIVE)


def run_suite() -> tuple[str, str]:
    env = dict(os.environ)
    env["FOUNDRY_PROFILE"] = "mutants"
    env["PATH"] = "/workspace/bin:" + env.get("PATH", "")
    p = subprocess.run("forge test", shell=True, cwd=ROOT, capture_output=True, text=True,
                       timeout=900, env=env)
    out = p.stdout + p.stderr
    if "Compiler run failed" in out or "Error (" in out and "Compilation" in out:
        return "INVALID", out
    if p.returncode != 0 or " failed" in out:
        return "KILLED", out
    return "SURVIVED", out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", type=int, default=None)
    args = ap.parse_args()

    selected = [m for m in MUTANTS if args.only in (None, m[0])]
    results = []
    for mid, path, needle, repl, what in selected:
        src = (ROOT / path).read_text()
        if needle not in src:
            print(f"[{mid:2d}] SKIP   {what}: needle not found")
            results.append((mid, "SKIP", what))
            continue
        (ROOT / path).write_text(src.replace(needle, repl, 1))
        try:
            status, out = run_suite()
        finally:
            restore()
        tail = "" if status == "KILLED" else "\n" + "\n".join(out.strip().splitlines()[-6:])
        print(f"[{mid:2d}] {status:8s} {what}{tail}", flush=True)
        results.append((mid, status, what))

    killed = sum(1 for _, s, _ in results if s == "KILLED")
    survived = [r for r in results if r[1] == "SURVIVED"]
    invalid = [r for r in results if r[1] == "INVALID"]
    skipped = [r for r in results if r[1] == "SKIP"]
    print()
    print(f"mutants: {len(results)}  killed: {killed}  survived: {len(survived)}  "
          f"invalid: {len(invalid)}  skipped: {len(skipped)}")
    if survived:
        print("survivors (the suite does not notice these):")
        for mid, _, what in survived:
            print(f"  - #{mid} {what}")
    return 0 if not survived and not invalid and not skipped else 1


if __name__ == "__main__":
    sys.exit(main())
