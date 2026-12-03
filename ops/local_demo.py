#!/usr/bin/env python3
"""End-to-end proof of the whole system on a local EVM — no testnet funds needed.

    python3 ops/local_demo.py

It starts anvil, deploys the four contracts, seeds two venues, escrows a position and arms a stop, then

  1. dumps WETH into ALPHA (a real swap, a real `Swap` log),
  2. replays that log into the reactive contract exactly as Reactive Network would
     (the test MockSystem is etched at 0x8888…8888, so `onlySystem` passes),
  3. reads the callback request the reactive contract made and delivers it to the guard
     from the callback proxy address, as the network does,
  4. prints the balances before and after.

It exercises the same code paths as the testnet deployment: the same topics, the same payload, the
same `minOut` arithmetic. This is how the wiring was validated before spending a single testnet token.
"""

import json
import os
import socket
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SYSTEM = "0x8888888888888888888888888888888888888888"
PROXY = "0x476F44b11F5C942c58f4c8E3d0300E5710743585"  # the Base Sepolia callback proxy
def _free_port():
    """Any free local port: two demos (or two reviewers) can run at the same time."""
    probe = socket.socket()
    probe.bind(("127.0.0.1", 0))
    port = probe.getsockname()[1]
    probe.close()
    return port


ANVIL_PORT = int(os.environ.get("ANVIL_PORT") or _free_port())
RPC = f"http://127.0.0.1:{ANVIL_PORT}"
DEPLOYER = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"
DEPLOYER_KEY = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
TRADER = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8"
TRADER_KEY = "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"
CHAIN = 84532  # pretend to be Base Sepolia so subscriptions and events look identical
STOP = 2_400
POSITION = 2


def sh(*args, check=True):
    result = subprocess.run(list(args), cwd=ROOT, capture_output=True, text=True)
    if check and result.returncode != 0:
        raise SystemExit(f"{' '.join(args)}\n{result.stdout}\n{result.stderr}")
    return result.stdout.strip()


def parse(out):
    start = out.find("{")
    return json.loads(out[start:]) if start >= 0 else {}


def deploy(contract, *args, key=DEPLOYER_KEY, value=None):
    path = contract if contract.startswith(("test/", "src/")) else f"src/{contract}"
    cmd = ["forge", "create", "--rpc-url", RPC, "--private-key", key, "--broadcast", "--json",
           f"{path}.sol:{contract.split('/')[-1]}"]
    # `--value` goes *before* the variadic `--constructor-args`: older forge versions read everything
    # after that flag as constructor arguments and fail with "expected 1 but got 3".
    if value:
        cmd += ["--value", str(value)]
    if args:
        cmd += ["--constructor-args", *[str(a) for a in args]]
    payload = parse(sh(*cmd))
    return payload.get("deployedTo") or payload.get("contractAddress")


def send(to, sig, *args, key=DEPLOYER_KEY, frm=None, check=True):
    cmd = ["cast", "send", to, sig, *[str(a) for a in args], "--rpc-url", RPC, "--json"]
    cmd += (["--from", frm, "--unlocked"] if frm else ["--private-key", key])
    payload = parse(sh(*cmd, check=check))
    # a reverted transaction still exits 0 and still has a hash: read its status, never assume success
    status = payload.get("status")
    if status not in (None, "0x1", 1, True):
        reason = sh("cast", "call", to, sig, *[str(a) for a in args], "--rpc-url", RPC,
                    "--from", frm or DEPLOYER, check=False)
        raise SystemExit(f"{sig} reverted on-chain ({status}): {reason}")
    return payload.get("transactionHash")


def call(to, sig, *args):
    """Raw return data of an eth_call."""
    return sh("cast", "call", to, sig, *[str(a) for a in args], "--rpc-url", RPC)


def words(raw):
    body = raw[2:] if raw.startswith("0x") else raw
    return [int(body[i:i + 64], 16) for i in range(0, len(body), 64)]


def one(to, sig, *args):
    """Single-value calls: the first return word, as an int."""
    return words(call(to, sig, *args))[0]


def dec(value):
    if isinstance(value, int):
        return value
    if isinstance(value, bool):
        return int(value)
    return int(str(value), 16)


def word(value):
    return f"{value:064x}"


def topic(signature):
    """topic0 as an int (for log records sent to react()) ..."""
    return int(sh("cast", "keccak", signature), 16)


def topic_hex(signature):
    """... and as the 0x-prefixed string a receipt carries."""
    return "0x%064x" % topic(signature)


def fire(reactive, chain, origin, topic0, topic1, data):
    return send(SYSTEM, "fire(address,uint256,address,uint256,uint256,bytes,uint256)",
                reactive, chain, origin, topic0, topic1, data, 0)


def _token0_is(pool, token):
    return sh("cast", "call", pool, "token0()", "--rpc-url", RPC)[-40:].lower() == token[-40:].lower()


def _price(pool, weth, usdc):
    """The pool's own spot price in mUSDC per mWETH, 1e18 scaled."""
    r0, r1 = words(call(pool, "getReserves()"))[:2]
    if _token0_is(pool, weth):
        weth_reserve, usdc_reserve = r0, r1
    else:
        weth_reserve, usdc_reserve = r1, r0
    if weth_reserve == 0:
        return 0.0
    return usdc_reserve * 10**12 * 10**18 / weth_reserve / 1e18


def _publish_swap(reactive, pool, token_in, before, after, chain=CHAIN, sender=None):
    """Emit the exact Swap log the pool emitted, as the network would deliver it to react()."""
    r0_before, r1_before = before
    r0_after, r1_after = after
    if _token0_is(pool, token_in):
        amount_in, amount_out = r0_after - r0_before, r1_before - r1_after
    else:
        amount_in, amount_out = r1_after - r1_before, r0_before - r0_after
    payload = "0x" + word(amount_in) + word(amount_out) + word(r0_after) + word(r1_after) + word(int(time.time()))
    return fire(reactive, chain, pool, topic("Swap(address,address,uint256,uint256,uint256,uint256,uint256)"),
                int(sender or TRADER, 16), payload)


def _rebalance(reactive, pool, reference, weth, usdc, deadline):
    """Trade `pool` back to `reference`'s price, publishing each swap the way the network would."""
    from math import isqrt

    for _ in range(4):
        target = _price(reference, weth, usdc)
        current = _price(pool, weth, usdc)
        if not target or not current or abs(current - target) / target < 0.01:
            return
        r0, r1 = words(call(pool, "getReserves()"))[:2]
        ref0, ref1 = words(call(reference, "getReserves()"))[:2]
        if not r0 or not r1 or not ref1:
            return
        ratio = ref0 * 10**18 // ref1  # raw USDC per raw WETH
        target_usdc = isqrt(r0 * r1 * ratio // 10**18)
        if target_usdc > r0:
            delta = min(target_usdc - r0, one(usdc, "balanceOf(address)", DEPLOYER) // 4)
            token_in, amount_in = usdc, delta
        else:
            delta = r0 - target_usdc
            token_in, amount_in = weth, min(max(1, delta * r1 // (r0 + delta) + 1),
                                            one(weth, "balanceOf(address)", DEPLOYER) // 4)
        if amount_in <= 0:
            return
        before = (r0, r1)
        send(pool, "swapExactIn(address,uint256,uint256,address,uint256)", token_in, amount_in, 0, DEPLOYER, deadline)
        after = words(call(pool, "getReserves()"))[:2]
        _publish_swap(reactive, pool, token_in, before, after, sender=DEPLOYER)


def main():
    anvil = subprocess.Popen(["anvil", "--port", str(ANVIL_PORT), "--silent", "--chain-id", str(CHAIN)],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(40):
            if sh("cast", "chain-id", "--rpc-url", RPC, check=False):
                break
            time.sleep(0.5)
        print(f"anvil on {RPC} · chain id {CHAIN} (pretending to be Base Sepolia)\n")

        # --- the Reactive Network stand-in ------------------------------------------------------
        mock = deploy("test/mocks/MockSystem")
        sh("cast", "rpc", "anvil_setCode", SYSTEM, sh("cast", "code", mock, "--rpc-url", RPC), "--rpc-url", RPC)
        print(f"system contract    {SYSTEM}  (MockSystem etched, so onlySystem passes)")
        print(f"callback proxy     {PROXY}\n")

        # --- contracts ---------------------------------------------------------------------------
        usdc = deploy("token/TestAsset", "Mock USD Coin", "mUSDC", 6, DEPLOYER)
        weth = deploy("token/TestAsset", "Mock Wrapped Ether", "mWETH", 18, DEPLOYER)
        alpha = deploy("amm/PulsePool", usdc, weth, 30)
        beta = deploy("amm/PulsePool", usdc, weth, 30)
        reactive = deploy("reactive/PulseGuardReactive", DEPLOYER, value=int(0.1 * 1e18))
        guard = deploy("guard/PositionGuard", PROXY, reactive, weth, usdc, alpha, beta, value=int(0.01 * 1e18))
        print(f"PulseGuardReactive {reactive}")
        print(f"PositionGuard      {guard}")
        print(f"ALPHA pool         {alpha}")
        print(f"BETA pool          {beta}\n")

        # --- wiring ------------------------------------------------------------------------------
        deadline = int(time.time()) + 1800  # well inside the pool's one-hour ceiling
        send(usdc, "mint(address,uint256)", DEPLOYER, 1_000_000 * 10**6)
        send(weth, "mint(address,uint256)", DEPLOYER, 400 * 10**18)
        send(weth, "mint(address,uint256)", TRADER, 20 * 10**18)
        for token in (usdc, weth):
            send(token, "approve(address,uint256)", alpha, 2**256 - 1)
            send(token, "approve(address,uint256)", beta, 2**256 - 1)
        send(alpha, "addLiquidity(uint256,uint256,uint256,uint256)", 200_000 * 10**6, 80 * 10**18, 0, deadline)
        send(beta, "addLiquidity(uint256,uint256,uint256,uint256)", 200_000 * 10**6, 80 * 10**18, 0, deadline)
        for pool_addr in (alpha, beta):
            send(weth, "approve(address,uint256)", pool_addr, 2**256 - 1, key=TRADER_KEY)

        send(reactive, "addVenue(uint256,address,uint16,bool,uint256)", CHAIN, alpha, 30, "true", 10**12)
        send(reactive, "addVenue(uint256,address,uint16,bool,uint256)", CHAIN, beta, 30, "true", 10**12)
        send(reactive, "setDestination(uint256,address,uint16)", CHAIN, guard, 100)
        send(reactive, "setExecPool(address)", alpha)

        # the mirror is fed by logs only, so publish both venues' reserves the way the network would
        sync_topic = topic("Sync(uint256,uint256,uint256)")
        for pool in (alpha, beta):
            r0, r1 = words(call(pool, "getReserves()"))[:2]
            data = "0x" + word(r0) + word(r1) + word(int(time.time()))
            fire(reactive, CHAIN, pool, sync_topic, 0, data)

        # --- arm the stop ------------------------------------------------------------------------
        send(weth, "approve(address,uint256)", guard, POSITION * 10**18)
        send(guard, "fund(uint256)", POSITION * 10**18)
        # The user's own absolute floor, exactly as the deployment arms it: 88% of what the venue pays now.
        min_out_absolute = one(alpha, "quoteOut(address,uint256)", weth, POSITION * 10**18) * 88 // 100
        rule_tx = send(guard, "registerRule(uint256,uint256,uint16,uint256)",
                       POSITION * 10**18, STOP * 10**18, 150, min_out_absolute)
        fire(reactive, CHAIN, guard, topic("RuleRegistered(address,uint256,uint256,uint256,uint16,uint256,uint256)"),
             int(DEPLOYER, 16),
             "0x" + word(POSITION * 10**18) + word(STOP * 10**18) + word(1) + word(150)
             + word(min_out_absolute) + word(int(time.time())))
        print(f"rule armed at {STOP:,} USDC/WETH      tx {rule_tx}")
        print(f"mirrored rules            {one(reactive, 'rulesLength()')}")
        print(f"live price                {one(reactive, 'currentTriggerPrice()') / 1e18:,.2f} USDC/WETH")
        print()

        # --- 0. control: a single manipulated venue must not fire ---------------------------------
        # The execution venue itself is pushed just over 10% down, through the stop, while the second venue
        # still quotes the market - and, deliberately, not so far that the guard's own floors would have
        # refused the fill anyway. Otherwise "no callback" would prove nothing about corroboration.
        alpha_before = words(call(alpha, "getReserves()"))[:2]
        send(alpha, "swapExactIn(address,uint256,uint256,address,uint256)",
             weth, 5_300 * 10**15, 0, TRADER, deadline, key=TRADER_KEY)
        alpha_after = words(call(alpha, "getReserves()"))[:2]
        _publish_swap(reactive, alpha, weth, alpha_before, alpha_after)
        alpha_price = _price(alpha, weth, usdc)
        beta_price = _price(beta, weth, usdc)
        deviation = abs(beta_price - alpha_price) / alpha_price * 100
        would_pay = one(alpha, "quoteOut(address,uint256)", weth, POSITION * 10**18)
        print(f"control: ALPHA dumped 5.3 mWETH → {alpha_price:,.2f} vs BETA {beta_price:,.2f} "
              f"({deviation:.1f}% apart, under the {STOP:,} stop)")
        print(f"        the guard's own floors would have allowed the fill: the pool pays "
              f"{would_pay / 1e6:,.2f} mUSDC against an absolute floor of {min_out_absolute / 1e6:,.2f}")
        if would_pay < min_out_absolute:
            raise SystemExit("control is not discriminating: the guard's floor alone would have refused")
        print(f"        rule still armed: fires={one(reactive, 'fires()')} "
              f"requests={one(SYSTEM, 'requestsLength()')} (both must be 0)")
        if one(reactive, "fires()") != 0 or one(SYSTEM, "requestsLength()") != 0:
            raise SystemExit("control failed: a single dislocated venue fired the rule")
        _rebalance(reactive, alpha, beta, weth, usdc, deadline)
        print(f"        ALPHA bought back to {_price(alpha, weth, usdc):,.2f} so the trigger starts from two "
              f"healthy venues")

        # --- 1. the trade that moves the price ---------------------------------------------------
        r0_before, r1_before = words(call(alpha, "getReserves()"))[:2]
        swap_tx = send(alpha, "swapExactIn(address,uint256,uint256,address,uint256)",
                       weth, 3 * 10**18, 0, TRADER, deadline, key=TRADER_KEY)
        r0_after, r1_after = words(call(alpha, "getReserves()"))[:2]
        print(f"origin swap        tx {swap_tx}  (3 mWETH into ALPHA)")
        print(f"                   ALPHA {r0_before / 1e6:,.2f} / {r1_before / 1e18:,.2f} → "
              f"{r0_after / 1e6:,.2f} / {r1_after / 1e18:,.2f}")

        # --- 2. the network delivers the log -----------------------------------------------------
        # the log the pool actually emitted is forwarded verbatim (data and topics), as the relay does
        swap_receipt = json.loads(sh("cast", "receipt", swap_tx, "--rpc-url", RPC, "--json"))
        swap_topic_hex = topic_hex("Swap(address,address,uint256,uint256,uint256,uint256,uint256)")
        swap_log = next(entry for entry in swap_receipt["logs"] if entry["topics"][0] == swap_topic_hex)
        fire_tx = fire(reactive, CHAIN, alpha, int(swap_log["topics"][0], 16),
                       int(swap_log["topics"][1], 16), swap_log["data"])
        print(f"react()            tx {fire_tx}")
        print(f"live price         {one(reactive, 'currentTriggerPrice()') / 1e18:,.2f} USDC/WETH")
        print(f"protections fired  {one(reactive, 'fires()')}")

        if one(SYSTEM, "requestsLength()") == 0:
            raise SystemExit("no callback was requested — the rule did not fire")
        min_out = one(SYSTEM, "lastCallbackMinOut()")
        trigger = one(SYSTEM, "lastCallbackTriggerPrice()")
        recipient = "0x" + sh("cast", "to-hex", str(one(SYSTEM, "lastCallbackUser()")))[-40:]
        print(f"callback request   → protect({recipient})")
        print(f"                   minOut {min_out / 1e6:,.2f} mUSDC · trigger {trigger / 1e18:,.2f} USDC/WETH")

        # --- 3. the proxy delivers it -------------------------------------------------------------
        sh("cast", "rpc", "anvil_impersonateAccount", PROXY, "--rpc-url", RPC)
        sh("cast", "rpc", "anvil_setBalance", PROXY, hex(10**18), "--rpc-url", RPC)
        nonce = one(SYSTEM, "lastCallbackNonce()")
        decided_at = one(SYSTEM, "lastCallbackDecidedAt()")
        usdc_before = one(usdc, "balanceOf(address)", DEPLOYER)
        attempt_id = one(SYSTEM, "lastCallbackAttemptId()")
        observed_at = one(SYSTEM, "lastCallbackObservedAt()")
        protect_tx = send(guard, "protect(address,address,uint256,uint256,uint256,uint256,uint256,uint256)",
                          reactive, DEPLOYER, min_out, trigger, nonce, attempt_id, observed_at, decided_at,
                          frm=PROXY)
        print(f"protect()          tx {protect_tx}")

        # the guard reports back; the reactive side settles the rule through the same loop. The event is
        # read from the receipt of the protection itself, not re-typed by this script.
        protected_topic = topic("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)")
        protected_topic_hex = topic_hex("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)")
        receipt = json.loads(sh("cast", "receipt", protect_tx, "--rpc-url", RPC, "--json"))
        logs = [entry for entry in receipt["logs"] if entry["topics"][0] == protected_topic_hex]
        if not logs:
            failed = [entry for entry in receipt["logs"]
                      if entry["topics"][0] == topic_hex("RuleFailed(address,uint256,string,uint256,uint256)")]
            reason = ""
            if failed:
                words_ = words(failed[0]["data"])
                body = failed[0]["data"][2:]
                offset = words_[1] * 2
                length = int(body[offset:offset + 64], 16)
                reason = bytes.fromhex(body[offset + 64:offset + 64 + length * 2]).decode()
            raise SystemExit(f"protect() did not emit RuleProtected - nothing to settle ({reason})")
        event = logs[0]
        event_words = words(event["data"])
        amount_in, amount_out, event_trigger, event_min_out, event_nonce = event_words[:5]
        fire(reactive, CHAIN, guard, protected_topic, int(event["topics"][1], 16), event["data"])

        gained = one(usdc, "balanceOf(address)", DEPLOYER) - usdc_before
        if gained != amount_out:
            raise SystemExit(f"the owner received {gained} but the event reported {amount_out}")
        if amount_out < min_out:
            raise SystemExit(f"fill {amount_out} breached the requested floor {min_out}")
        print()

        usdc_after = one(usdc, "balanceOf(address)", DEPLOYER)
        rule = words(call(guard, "ruleOf(address)", DEPLOYER))
        print(f"mUSDC to the owner   +{(usdc_after - usdc_before) / 1e6:,.2f}")
        escrow = one(guard, "balance(address)", DEPLOYER)
        active, executed, attempts = bool(rule[6]), bool(rule[7]), rule[5]
        print(f"escrow left          {escrow / 1e18:,.2f} mWETH · rule active={active} · executed={executed} · "
              f"refused attempts={attempts}")
        if active or not executed:
            raise SystemExit("the rule did not settle as executed")
        print(f"event               RuleProtected(amountIn {amount_in / 1e18:,.2f}, amountOut {amount_out / 1e6:,.2f}, "
              f"minOut {event_min_out / 1e6:,.2f}, nonce {event_nonce}) from the receipt")
        if one(reactive, "rulesLength()") != 0:
            raise SystemExit("the settled rule did not free its mirror slot")
        print(f"WETH held by guard   {one(weth, 'balanceOf(address)', guard) / 1e18:,.2f}")
        # A settled rule frees its mirror slot, so the table is empty after the protection.
        print(f"mirrored rules left  {one(reactive, 'rulesLength()')}  (0 = the settled rule freed its slot)")
        print("\nthe whole loop works on a bare EVM: event → react() → callback → protection.")
    finally:
        anvil.terminate()


if __name__ == "__main__":
    main()
