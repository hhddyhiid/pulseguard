#!/usr/bin/env python3
"""Regenerate TEST_REPORT.md from a real `forge test --json` run.

    python3 ops/test_report.py
"""
import json
import os
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "TEST_REPORT.md")

def main():
    raw = subprocess.run(["forge", "test", "--json"], cwd=ROOT, capture_output=True, text=True).stdout
    data = json.loads(raw[raw.find("{"):])
    rows = []
    for suite, info in sorted(data.items()):
        for name, result in sorted(info.get("test_results", {}).items()):
            status = "PASS" if result.get("status") == "Success" else "FAIL"
            rows.append((suite, name, status))
    total = len(rows)
    failed = sum(1 for r in rows if r[2] != "PASS")

    lines = [
        "# Test report — PulseGuard",
        "",
        f"Generated with `forge test` on {time.strftime('%Y-%m-%d')}: **{total - failed} passed / {failed} failed** "
        f"({total} tests). Regenerate with `python3 ops/test_report.py`.",
        "",
        "| Suite | Test | Result |",
        "| --- | --- | --- |",
    ]
    for suite, name, status in rows:
        lines.append(f"| {suite.split(':')[-1]} | `{name}` | {status} |")
    lines += [
        "",
        "## What the notable ones protect",
        "",
        "* `test_protect_rejectsCallbackForAnOlderRuleVersion` — a callback queued for rule v1 cannot sell the",
        "  position the user armed as rule v3; the guard answers `STALE_RULE` and the funds stay put.",
        "* `test_uniswapV2SyncShapeIsMirrored` — the mirror accepts a real Uniswap-V2 `Sync(uint112,uint112)`,",
        "  so a venue does not have to be our own pool to be watched.",
        "* `test_maxFiresPerReactAndCursorRotation` — more armed rules than one reaction may serve rotate",
        "  instead of starving the tail.",
        "* `test_failedProtectionIsTerminal` / `test_protectedEventSettlesTheRule` — a settled rule frees its",
        "  mirror slot, so history cannot fill the rule cap.",
        "* `testFuzz_priceCrossNeverReverts` — random reserve pairs cannot make a price read revert.",
        "",
    ]
    with open(OUT, "w") as fh:
        fh.write("\n".join(lines))
    print(f"wrote {OUT}: {total - failed} passed / {failed} failed")


if __name__ == "__main__":
    main()
