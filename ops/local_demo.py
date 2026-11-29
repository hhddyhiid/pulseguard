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
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SYSTEM = "0x8888888888888888888888888888888888888888"
PROXY = "0x476F44b11F5C942c58f4c8E3d0300E5710743585"  # the Base Sepolia callback proxy
RPC = "http://127.0.0.1:8699"
ANVIL_PORT = 8699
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
    if args:
        cmd += ["--constructor-args", *[str(a) for a in args]]
    if value:
        cmd += ["--value", str(value)]
    payload = parse(sh(*cmd))
    return payload.get("deployedTo") or payload.get("contractAddress")


def send(to, sig, *args, key=DEPLOYER_KEY, frm=None, check=True):
    cmd = ["cast", "send", to, sig, *[str(a) for a in args], "--rpc-url", RPC, "--json"]
    cmd += (["--from", frm, "--unlocked"] if frm else ["--private-key", key])
    return parse(sh(*cmd, check=check)).get("transactionHash")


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
    return int(sh("cast", "keccak", signature), 16)


def fire(reactive, chain, origin, topic0, topic1, data):
    return send(SYSTEM, "fire(address,uint256,address,uint256,uint256,bytes,uint256)",
                reactive, chain, origin, topic0, topic1, data, 0)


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
        guard = deploy("guard/PositionGuard", PROXY, reactive, weth, usdc, value=int(0.01 * 1e18))
        print(f"PulseGuardReactive {reactive}")
        print(f"PositionGuard      {guard}")
        print(f"ALPHA pool         {alpha}")
        print(f"BETA pool          {beta}\n")

        # --- wiring ------------------------------------------------------------------------------
        deadline = int(time.time()) + 3600
        send(usdc, "mint(address,uint256)", DEPLOYER, 1_000_000 * 10**6)
        send(weth, "mint(address,uint256)", DEPLOYER, 400 * 10**18)
        send(weth, "mint(address,uint256)", TRADER, 20 * 10**18)
        for token in (usdc, weth):
            send(token, "approve(address,uint256)", alpha, 2**256 - 1)
            send(token, "approve(address,uint256)", beta, 2**256 - 1)
        send(alpha, "addLiquidity(uint256,uint256,uint256,uint256)", 200_000 * 10**6, 80 * 10**18, 0, deadline)
        send(beta, "addLiquidity(uint256,uint256,uint256,uint256)", 200_000 * 10**6, 80 * 10**18, 0, deadline)
        send(weth, "approve(address,uint256)", alpha, 2**256 - 1, key=TRADER_KEY)

        send(reactive, "addVenue(uint256,address,uint16,bool,uint256)", CHAIN, alpha, 30, "true", 10**12)
        send(reactive, "addVenue(uint256,address,uint16,bool,uint256)", CHAIN, beta, 30, "true", 10**12)
        send(reactive, "setDestination(uint256,address,uint16)", CHAIN, guard, 100)
        send(reactive, "setExecPool(address)", alpha)
        send(guard, "setPool(address)", alpha)

        # the mirror is fed by logs only, so publish both venues' reserves the way the network would
        sync_topic = topic("Sync(uint256,uint256,uint256)")
        for pool in (alpha, beta):
            r0, r1 = words(call(pool, "getReserves()"))[:2]
            data = "0x" + word(r0) + word(r1) + word(int(time.time()))
            fire(reactive, CHAIN, pool, sync_topic, 0, data)

        # --- arm the stop ------------------------------------------------------------------------
        send(weth, "approve(address,uint256)", guard, POSITION * 10**18)
        send(guard, "fund(uint256)", POSITION * 10**18)
        rule_tx = send(guard, "registerRule(uint256,uint256)", POSITION * 10**18, STOP * 10**18)
        fire(reactive, CHAIN, guard, topic("RuleRegistered(address,uint256,uint256,uint256,uint256)"), int(DEPLOYER, 16),
             "0x" + word(POSITION * 10**18) + word(STOP * 10**18) + word(1) + word(int(time.time())))
        print(f"rule armed at {STOP:,} USDC/WETH      tx {rule_tx}")
        print(f"mirrored rules            {one(reactive, 'rulesLength()')}")
        print(f"live price                {one(reactive, 'currentTriggerPrice()') / 1e18:,.2f} USDC/WETH")
        usdc_before = one(usdc, "balanceOf(address)", DEPLOYER)
        print()

        # --- 1. the trade that moves the price ---------------------------------------------------
        r0_before, r1_before = words(call(alpha, "getReserves()"))[:2]
        swap_tx = send(alpha, "swapExactIn(address,uint256,uint256,address,uint256)",
                       weth, 3 * 10**18, 0, TRADER, deadline, key=TRADER_KEY)
        r0_after, r1_after = words(call(alpha, "getReserves()"))[:2]
        swap_topic = topic("Swap(address,address,uint256,uint256,uint256,uint256,uint256)")
        # the exact payload the pool emitted: (amountIn, amountOut, reserve0, reserve1, timestamp)
        swap_data = "0x" + word(r1_after - r1_before) + word(r0_before - r0_after) \
            + word(r0_after) + word(r1_after) + word(int(time.time()))
        print(f"origin swap        tx {swap_tx}  (3 mWETH into ALPHA)")
        print(f"                   ALPHA {r0_before / 1e6:,.2f} / {r1_before / 1e18:,.2f} → "
              f"{r0_after / 1e6:,.2f} / {r1_after / 1e18:,.2f}")

        # --- 2. the network delivers the log -----------------------------------------------------
        fire_tx = fire(reactive, CHAIN, alpha, swap_topic, int(TRADER, 16), swap_data)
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
        protect_tx = send(guard, "protect(address,address,uint256,uint256,uint256)",
                          reactive, DEPLOYER, min_out, trigger, nonce, frm=PROXY)
        print(f"protect()          tx {protect_tx}")

        # the guard reports back; the reactive side settles the rule through the same loop
        protected_topic = topic("RuleProtected(address,uint256,uint256,uint256,uint256,uint256,uint256)")
        gained = one(usdc, "balanceOf(address)", DEPLOYER) - usdc_before
        fire(reactive, CHAIN, guard, protected_topic, int(DEPLOYER, 16),
             "0x" + word(POSITION * 10**18) + word(gained) + word(trigger) + word(min_out) + word(nonce)
             + word(int(time.time())))
        print()

        usdc_after = one(usdc, "balanceOf(address)", DEPLOYER)
        rule = words(call(guard, "ruleOf(address)", DEPLOYER))
        print(f"mUSDC to the owner   +{(usdc_after - usdc_before) / 1e6:,.2f}")
        escrow = one(guard, "balance(address)", DEPLOYER)
        print(f"escrow left          {escrow / 1e18:,.2f} mWETH · rule active={bool(rule[3])} · executed={bool(rule[4])}")
        print(f"WETH held by guard   {one(weth, 'balanceOf(address)', guard) / 1e18:,.2f}")
        # A settled rule frees its mirror slot, so the table is empty after the protection.
        print(f"mirrored rules left  {one(reactive, 'rulesLength()')}  (0 = the settled rule freed its slot)")
        print("\nthe whole loop works on a bare EVM: event → react() → callback → protection.")
    finally:
        anvil.terminate()


if __name__ == "__main__":
    main()
