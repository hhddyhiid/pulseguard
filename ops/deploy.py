#!/usr/bin/env python3
"""PulseGuard deployment orchestrator.

The three networks are wired in the only order that satisfies the dependency cycle
(reactive contract -> destination contracts -> reactive configuration -> liquidity):

    Lasna (Reactive Network, 5318007)
      |  PulseGuardReactive
      v
    Base Sepolia (84532)  PulsePool ALPHA + PositionGuard  (execution venue, 200ms blocks)
      |
    Base Sepolia (84532)  PulsePool BETA                 (second price venue)

Every step is idempotent: whatever already landed is cached in deployments.json and skipped,
so a run that dies half way can simply be repeated.

Usage:
    python3 ops/deploy.py check          # balances + config sanity
    python3 ops/deploy.py contracts      # deploy + wire everything
    python3 ops/deploy.py liquidity      # seed both venues (after subscriptions exist)
    python3 ops/deploy.py rule           # fund the demo user and arm a stop rule
    python3 ops/deploy.py trigger        # dump WETH into ALPHA: the origin event
    python3 ops/deploy.py status         # read back the whole system
"""

import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STATE_PATH = os.path.join(ROOT, "deployments.json")
ENV_PATH = os.path.join(ROOT, ".env.testnet")

RPC = {
    "base": "https://sepolia.base.org",
    "eth": "https://ethereum-sepolia-rpc.publicnode.com",
    "lasna": "https://lasna-rpc.rnk.dev/",
}
CHAIN = {"base": 84532, "eth": 11155111, "lasna": 5318007}
CALLBACK_PROXY = {
    # Callback proxies published by Reactive Network for each destination chain.
    "base": "0x476F44b11F5C942c58f4c8E3d0300E5710743585",
    "eth": "0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4",
}
REACTIVE_FAUCET = {
    "base": "0x2afaFD298b23b62760711756088F75B7409f5967",
    "eth": "0x9b9BB25f1A81078C544C829c5EB7822d747Cf434",
}
SYSTEM = "0x8888888888888888888888888888888888888888"

USDC = 6
WETH = 18
E18 = 10**18
# The recorded run's callback gas limit. Matches docs/ARCHITECTURE.md; the contract default is 300,000.
CALLBACK_GAS_LIMIT = 400_000


# ---------------------------------------------------------------------------------------------
# plumbing
# ---------------------------------------------------------------------------------------------


def load_env():
    env = {}
    with open(ENV_PATH) as handle:
        for line in handle:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            env[key.strip()] = value.strip()
    return env


ENV = load_env()
KEY = ENV["PRIVATE_KEY"]
ADDRESS = ENV["ADDRESS"]


def redact(text):
    """Never let a failure surface echo the deployment key back into a log or a screenshot."""
    return text.replace(KEY, "0x<redacted>") if KEY else text


def run(*args, check=True):
    result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True)
    if check and result.returncode != 0:
        raise SystemExit(f"command failed: {redact(' '.join(args))}\n{redact(result.stdout)}\n{redact(result.stderr)}")
    return result


def parse_json(out):
    """forge/cast may print human text around a pretty-printed JSON object; take the object."""
    start = out.find("{")
    if start < 0:
        raise SystemExit(f"no JSON in command output:\n{out}")
    return json.loads(out[start:])


def cast_call(chain, target, signature, *args, json_out=False):
    extra = ["--json"] if json_out else []
    out = run("cast", "call", target, signature, *[str(a) for a in args], "--rpc-url", RPC[chain], *extra).stdout.strip()
    return out


def dec(value):
    """cast prints hex, but some versions print decimals; accept both."""
    if isinstance(value, str):
        value = value.split()[0] if value else "0x0"
        return int(value, 16) if value.startswith("0x") else int(value)
    return int(value)


def cast_send(chain, target, signature, *args, value=None, confirm=True):
    cmd = ["cast", "send", target, signature, *[str(a) for a in args]]
    if value:
        cmd += ["--value", str(value)]
    cmd += ["--private-key", KEY, "--rpc-url", RPC[chain], "--json"]
    payload = parse_json(run(*cmd).stdout)
    if confirm:
        wait_receipt(chain, payload["transactionHash"])
    return payload["transactionHash"]


def wait_receipt(chain, tx_hash, timeout=180):
    deadline = time.time() + timeout
    while time.time() < deadline:
        out = run("cast", "receipt", tx_hash, "--rpc-url", RPC[chain], "--json", check=False).stdout.strip()
        if out:
            try:
                receipt = parse_json(out)
            except (SystemExit, json.JSONDecodeError):
                receipt = None
            if receipt and receipt.get("status") in (1, "0x1", True):
                return receipt
            if receipt and receipt.get("status") in (0, "0x0", False):
                raise SystemExit(f"transaction reverted: {tx_hash}")
        time.sleep(2)
    raise SystemExit(f"receipt timeout: {tx_hash}")


def deploy(chain, contract, *ctor_args, value=None):
    cmd = [
        "forge",
        "create",
        "--rpc-url",
        RPC[chain],
        "--private-key",
        KEY,
        "--broadcast",
        "--json",
        f"src/{contract}.sol:{contract.split('/')[-1]}",
    ]
    # `--value` first: older forge versions read everything after `--constructor-args` as an argument.
    if value is not None:
        cmd += ["--value", str(value)]
    if ctor_args:
        cmd += ["--constructor-args", *[str(a) for a in ctor_args]]
    multiplier = os.environ.get("GAS_MULTIPLIER")
    if multiplier:
        cmd += ["--gas-estimate-multiplier", multiplier]
    # A node charges the *gas limit*, not the gas used, when it checks that the sender can afford the
    # transaction. forge's default limit is generous; on a chain with a flat 100 gwei price that buffer is
    # itself unaffordable, so an explicit limit can be passed.
    gas_limit = os.environ.get("DEPLOY_GAS_LIMIT")
    if gas_limit:
        cmd += ["--gas-limit", gas_limit]
    # The node charges the balance against gas limit * maxFeePerGas, and forge derives a maxFee of about
    # twice the base fee unless told otherwise: on a chain with a flat 100 gwei price that doubles the
    # deposit a deployment needs. Pinning the price makes the check match what will actually be paid.
    gas_price = os.environ.get("DEPLOY_GAS_PRICE")
    if gas_price:
        cmd += ["--gas-price", gas_price]
    payload = parse_json(run(*cmd).stdout)
    address = payload.get("deployedTo") or payload.get("contractAddress")
    return address, payload.get("transactionHash")


def load_state():
    if os.path.exists(STATE_PATH):
        with open(STATE_PATH) as handle:
            return json.load(handle)
    return {}


def save_state(state):
    with open(STATE_PATH, "w") as handle:
        json.dump(state, handle, indent=2, sort_keys=True)
    print(f"state -> {STATE_PATH}")


def step(state, key, fn):
    """Runs fn() once; the result is cached under `key` in deployments.json."""
    if key in state:
        print(f"[skip] {key}: {state[key]}")
        return state[key]
    value = fn()
    state[key] = value
    save_state(state)
    print(f"[done] {key}: {value}")
    return value


def deadline(seconds=1800):
    return int(time.time()) + seconds


def short_addr(address):
    return address[:6] + "…" + address[-4:] if address else "—"


# ---------------------------------------------------------------------------------------------
# commands
# ---------------------------------------------------------------------------------------------


def cmd_check():
    print(f"deployer            {ADDRESS}")
    for chain in ("eth", "base", "lasna"):
        balance = run("cast", "balance", ADDRESS, "--rpc-url", RPC[chain]).stdout.strip()
        symbol = {"eth": "SepoliaETH", "base": "BaseETH", "lasna": "lREACT"}[chain]
        human = int(balance) / E18
        print(f"{chain:<20}{human:>14.6f} {symbol}")
    state = load_state()
    print(json.dumps(state, indent=2))


def cmd_contracts():
    state = load_state()
    state["user"] = ADDRESS

    # 1. Reactive Network: the brain. Deployed first because the guard needs its address.
    # Seed value: Lasna's base fee is a flat 100 gwei, so the deploy transaction itself costs
    # ~3.23M gas (~0.323 lREACT) and everything left over is the contract's balance for paying
    # the system contract each time `react()` runs. Keep the seed modest and top the contract up
    # with a plain transfer (it inherits a payable `receive()`) if the reserve runs low.
    seed = float(os.environ.get("REACTIVE_SEED", "0.12"))
    reactive = step(
        state,
        "reactive",
        lambda: deploy("lasna", "reactive/PulseGuardReactive", ADDRESS, value=int(seed * E18))[0],
    )

    # 2. Base Sepolia: assets + execution venue.
    usdc = step(state, "base_usdc", lambda: deploy("base", "token/TestAsset", "Mock USD Coin", "mUSDC", USDC, ADDRESS)[0])
    weth = step(state, "base_weth", lambda: deploy("base", "token/TestAsset", "Mock Wrapped Ether", "mWETH", WETH, ADDRESS)[0])
    alpha = step(state, "alpha_pool", lambda: deploy("base", "amm/PulsePool", usdc, weth, 30)[0])

    # 3. Base Sepolia again: the second venue, the same pair on a different pool. This is the shape of
    #    the real problem (two DEXes on one chain quoting the same pair), and it keeps the whole
    #    prototype on Base Sepolia as the track requires.
    beta = step(state, "beta_pool", lambda: deploy("base", "amm/PulsePool", usdc, weth, 30)[0])

    # 4. Subscribe the reactive contract to both venues (subscriptions live in the node).
    if "venue_alpha" not in state:
        tx = cast_send("lasna", reactive, "addVenue(uint256,address,uint16,bool,uint256)", CHAIN["base"], alpha, 30, "true", 10**12)
        state["venue_alpha"] = tx
        save_state(state)
        print(f"[done] venue_alpha: {tx}")
    if "venue_beta" not in state:
        tx = cast_send("lasna", reactive, "addVenue(uint256,address,uint16,bool,uint256)", CHAIN["base"], beta, 30, "true", 10**12)
        state["venue_beta"] = tx
        save_state(state)
        print(f"[done] venue_beta: {tx}")

    # 5. Guard on Base Sepolia, authorised to accept callbacks only from our reactive contract.
    guard = step(
        state,
        "guard",
        lambda: deploy(
            "base",
            "guard/PositionGuard",
            CALLBACK_PROXY["base"],
            reactive,
            weth,
            usdc,
            alpha,
            value=int(float(os.environ.get("GUARD_SEED", "0.00015")) * E18),
        )[0],
    )

    # The guard was deployed already bound to ALPHA (immutable, pair-checked): there is no owner call
    # that can repoint the address allowed to spend escrowed funds.

    # 7. Point the reactive contract at the guard and the execution venue.
    if "destination" not in state:
        tx = cast_send("lasna", reactive, "setDestination(uint256,address,uint16)", CHAIN["base"], guard, 100)
        state["destination"] = tx
        save_state(state)
        print(f"[done] destination: {tx}")
    if "exec_pool" not in state:
        tx = cast_send("lasna", reactive, "setExecPool(address)", alpha)
        state["exec_pool"] = tx
        save_state(state)
        print(f"[done] exec_pool: {tx}")

    # 6. The callback gas limit the recorded run used. The contract's own default is 300,000; a fresh
    #    deployment has to set this explicitly or it will not reproduce the run the evidence describes.
    if "callback_gas_limit" not in state:
        tx = cast_send("lasna", reactive, "setCallbackGasLimit(uint64)", CALLBACK_GAS_LIMIT)
        state["callback_gas_limit"] = tx
        save_state(state)
        print(f"[done] callback_gas_limit: {tx} ({CALLBACK_GAS_LIMIT} gas)")

    # 7. The guard is bound to its venue immutably; make the deployment prove the two chains agree.
    guard_pool = cast_call("base", guard, "pool()").lower()[-40:]
    if guard_pool != alpha.lower()[-40:]:
        raise SystemExit(f"guard sells into {guard_pool}, the reactive side executes on {alpha} - refusing")
    if state.get("callback_gas_limit"):
        mirrored = dec(cast_call("lasna", reactive, "callbackGasLimit()"))
        if mirrored != CALLBACK_GAS_LIMIT:
            raise SystemExit(f"reactive callback gas limit is {mirrored}, expected {CALLBACK_GAS_LIMIT}")
    print(f"[ok] guard.pool() == ALPHA, callback gas limit {CALLBACK_GAS_LIMIT}")

    print("\nwired:")
    print(json.dumps(state, indent=2))


def cmd_liquidity():
    state = load_state()

    # ALPHA: 200,000 mUSDC + 80 mWETH -> 2,500 USDC per WETH
    if "alpha_liquidity" not in state:
        cast_send("base", state["base_usdc"], "mint(address,uint256)", ADDRESS, 1_000_000 * 10**USDC)
        cast_send("base", state["base_weth"], "mint(address,uint256)", ADDRESS, 400 * E18)
        cast_send("base", state["base_usdc"], "approve(address,uint256)", state["alpha_pool"], 2**256 - 1)
        cast_send("base", state["base_weth"], "approve(address,uint256)", state["alpha_pool"], 2**256 - 1)
        tx = cast_send(
            "base", state["alpha_pool"], "addLiquidity(uint256,uint256,uint256,uint256)",
            200_000 * 10**USDC, 80 * E18, 0, deadline(),
        )
        state["alpha_liquidity"] = tx
        save_state(state)
        print(f"[done] alpha_liquidity: {tx}")

    # BETA: same depth so both venues quote the same price until somebody trades
    if "beta_liquidity" not in state:
        cast_send("base", state["base_usdc"], "approve(address,uint256)", state["beta_pool"], 2**256 - 1)
        cast_send("base", state["base_weth"], "approve(address,uint256)", state["beta_pool"], 2**256 - 1)
        tx = cast_send(
            "base", state["beta_pool"], "addLiquidity(uint256,uint256,uint256,uint256)",
            200_000 * 10**USDC, 80 * E18, 0, deadline(),
        )
        state["beta_liquidity"] = tx
        save_state(state)
        print(f"[done] beta_liquidity: {tx}")


def cmd_rule():
    state = load_state()
    position = int(float(os.environ.get("RULE_WETH", "2")) * E18)
    stop_price = int(float(os.environ.get("RULE_STOP", "2400")) * E18)
    slippage_bps = int(os.environ.get("RULE_SLIPPAGE", "150"))
    # The user's own absolute floor: 88% of what the venue pays at arming time. This is the number that
    # answers a manipulated venue - the guard refuses a fill below it however the quote was produced.
    quoted = dec(cast_call("base", state["alpha_pool"], "quoteOut(address,uint256)", state["base_weth"], position))
    min_out_absolute = int(os.environ.get("RULE_MIN_OUT_ABS", str(quoted * 88 // 100)))

    if "position_funded" not in state:
        cast_send("base", state["base_weth"], "mint(address,uint256)", ADDRESS, 10 * E18)
        cast_send("base", state["base_weth"], "approve(address,uint256)", state["guard"], position)
        tx = cast_send("base", state["guard"], "fund(uint256)", position)
        state["position_funded"] = tx
        save_state(state)
        print(f"[done] position_funded: {tx}")

    if "rule" not in state:
        tx = cast_send(
            "base", state["guard"], "registerRule(uint256,uint256,uint16,uint256)",
            position, stop_price, slippage_bps, min_out_absolute
        )
        state["rule"] = tx
        state["rule_amount_weth"] = position
        state["rule_stop_price"] = stop_price
        state["rule_slippage_bps"] = slippage_bps
        state["rule_min_out_absolute"] = min_out_absolute
        save_state(state)
        print(f"[done] rule armed (stop {stop_price / E18:,.0f} USDC/WETH, tolerance {slippage_bps} bps, "
              f"absolute floor {min_out_absolute / 10**USDC:,.2f} mUSDC): {tx}")


def rpc_logs(chain, address, topic0, from_block, to_block, topic1=None):
    """eth_getLogs on a public RPC, returned as raw entries."""
    import urllib.request

    params = {"address": address, "topics": [topic0] + ([topic1] if topic1 else []),
              "fromBlock": hex(from_block), "toBlock": hex(to_block)}
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "eth_getLogs", "params": [params]}).encode()
    request = urllib.request.Request(RPC[chain], data=body,
                                     headers={"Content-Type": "application/json",
                                              "User-Agent": "pulseguard-deploy/1.0"})
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = json.loads(response.read())
    if "error" in payload:
        return []
    return payload.get("result") or []


def topic0(signature):
    return run("cast", "keccak", signature).stdout.strip()


def tx_embeds(reactive_tx, origin_tx):
    """The Lasna transaction must carry the origin log; a counter alone is not evidence."""
    import urllib.request

    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "eth_getTransactionByHash",
                       "params": [reactive_tx]}).encode()
    request = urllib.request.Request(RPC["lasna"], data=body,
                                     headers={"Content-Type": "application/json",
                                              "User-Agent": "pulseguard-deploy/1.0"})
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = json.loads(response.read())
    return origin_tx[2:].lower() in ((payload.get("result") or {}).get("input") or "").lower()


def latest_block(chain):
    return dec(run("cast", "block-number", "--rpc-url", RPC[chain]).stdout)


def words(raw_hex):
    """Split an ABI-encoded return value into its 32-byte words."""
    body = raw_hex[2:] if raw_hex.startswith("0x") else raw_hex
    return [int(body[i:i + 64], 16) for i in range(0, len(body), 64)]


def wait_mirror(state, timeout=240):
    """Wait until the reactive side has actually consumed the Base Sepolia logs.

    Lasna is a separate chain: the venue reserves and the armed rule only exist in the reactive
    mirror after the system contract has replayed the origin logs into `react()`. Firing the
    origin trade before that would produce no callback at all, so every trigger waits here.
    """
    deadline_at = time.time() + timeout
    while time.time() < deadline_at:
        venues = dec(cast_call("lasna", state["reactive"], "venuesLength()"))
        exec_pool = cast_call("lasna", state["reactive"], "execPool()").lower()[-40:]
        mirrored = 0
        prices = []
        exec_mirrored = False
        for i in range(venues):
            w = words(cast_call("lasna", state["reactive"], "venueAt(uint256)", i, json_out=True))
            # Venue { chainId, pool, feeBps, usdcScale, usdcIsToken0, registered, usdcReserve, wethReserve,
            #         updatedAt, originTs, lastBlock, lastIndex }
            if len(w) >= 10 and w[6] > 0 and w[9] > 0:
                mirrored += 1
                prices.append(w[6])
                if len(w) >= 2 and ("%x" % w[1])[-40:] == exec_pool.lstrip("0"):
                    exec_mirrored = True
        rules = dec(cast_call("lasna", state["reactive"], "rulesLength()"))
        status = None
        if rules:
            w = words(cast_call("lasna", state["reactive"], "ruleAt(uint256)", 0, json_out=True))
            if len(w) >= 7:
                status = w[5]  # Rule { user, amountWeth, stopPrice, nonce, slippage, status, pendingUntil }
        print(f"  mirror: venues={venues} with reserve={mirrored} rules={rules} status={status}")
        # Every registered venue must have a *priced* quote (reserves and the venue's own publication time):
        # after this release a venue with no timestamp is mirrored but not priced, and a sale needs at least one
        # fresh comparison venue to corroborate it. Waiting for the execution venue alone would let the trigger
        # run against a stale comparison and produce no callback at all.
        if exec_mirrored and mirrored >= venues and rules >= 1 and status == 1:
            print("  mirror warm: reserves and armed rule are visible on Lasna")
            return True
        time.sleep(6)
    print("  mirror not warm in time - check the reactive contract balance and the subscription")
    return False


def cmd_fund():
    """Put REACT into the reactive contract's reserves (clears debt first, then credits reserves)."""
    state = load_state()
    amount = float(sys.argv[2]) if len(sys.argv) > 2 else 0.1
    tx = cast_send(
        "lasna", "0x8888888888888888888888888888888888888888", "depositTo(address)", state["reactive"],
        value=int(amount * E18),
    )
    print(f"depositTo({state['reactive']}) {amount} lREACT: {tx}")
    debt = dec(cast_call("lasna", "0x8888888888888888888888888888888888888888", "debt(address)", state["reactive"]))
    reserves = dec(cast_call("lasna", "0x8888888888888888888888888888888888888888", "reserves(address)", state["reactive"]))
    print(f"debt {debt / 1e18:.6f}  reserves {reserves / 1e18:.6f}")


def cmd_sync():
    state = load_state()
    ok = wait_mirror(state)
    print(json.dumps(state, indent=2))
    if not ok:
        raise SystemExit(2)


def cmd_trigger():
    state = load_state()
    debt = dec(cast_call("lasna", "0x8888888888888888888888888888888888888888", "debt(address)", state["reactive"]))
    if debt > 0:
        raise SystemExit(
            f"refusing to fire: the reactive contract is in debt ({debt / 1e18:.6f} lREACT) and the network "
            "will not call react(). Run `python3 ops/deploy.py fund` first."
        )
    if not wait_mirror(state):
        raise SystemExit("refusing to fire: the reactive mirror is not warm (fund the contract, then retry)")
    # The trigger needs *both* venues fresh: a sale is only corroborated by a quote that is inside its own
    # freshness window, and BETA was last touched when the liquidity was seeded. A dust trade refreshes it
    # without moving the market, so the run measures the crossing rather than the age of a mirror.
    refresh = int(float(os.environ.get("TRIGGER_REFRESH_BETA_WETH", "0.02")) * E18)
    if refresh > 0:
        tx = cast_send("base", state["beta_pool"], "swapExactIn(address,uint256,uint256,address,uint256)",
                       state["base_weth"], refresh, 0, ADDRESS, deadline())
        print(f"BETA refreshed: {tx} ({refresh / E18:.3f} mWETH)")
        if not wait_mirror(state):
            raise SystemExit("refusing to fire: the refreshed BETA quote is not on Lasna yet")

    # One venue trades down; the other stays at the market. The execution venue's quote crosses the stop and
    # the two endpoints stay inside the 10% band, which is what a real crossing looks like.
    beta_in = int(float(os.environ.get("TRIGGER_WETH_BETA", "0")) * E18)
    if beta_in > 0:
        beta_tx = cast_send("base", state["beta_pool"], "swapExactIn(address,uint256,uint256,address,uint256)",
                            state["base_weth"], beta_in, 0, ADDRESS, deadline())
        state.setdefault("triggers", []).append(beta_tx)
        save_state(state)
        print(f"BETA down:   {beta_tx}")
        time.sleep(4)

    amount_in = int(float(os.environ.get("TRIGGER_WETH", "3")) * E18)  # ALPHA itself crosses the stop
    tx = cast_send("base", state["alpha_pool"], "swapExactIn(address,uint256,uint256,address,uint256)",
                   state["base_weth"], amount_in, 0, ADDRESS, deadline())
    state.setdefault("triggers", []).append(tx)
    save_state(state)
    print(f"origin swap: {tx}  (ALPHA's own quote crosses the stop)")
    print("watch the reactive leg: python3 ops/latency.py")


def _pool_reserves(state, key):
    """(usdc_raw, weth_raw) of a pool, in the tokens' own units (mUSDC is 6dp, mWETH 18dp).

    The pool sorts its two tokens by address, so the order is read from the pool rather than assumed.
    """
    w = words(cast_call("base", state[key], "getReserves()"))
    if len(w) < 2:
        return (0, 0)
    token0 = "0x" + cast_call("base", state[key], "token0()")[-40:]
    if token0.lower() == state["base_usdc"].lower():
        return (w[0], w[1])
    return (w[1], w[0])


def _pool_price(state, key):
    """mUSDC per mWETH, scaled to 1e18 like the reactive contract's view (6dp vs 18dp normalised)."""
    usdc_raw, weth_raw = _pool_reserves(state, key)
    if weth_raw == 0:
        return 0
    return usdc_raw * 10**12 * E18 // weth_raw


def cmd_control():
    """Control run: a single dislocated venue must not fire the rule.

    The *execution* venue - the one the position would be sold into - is pushed more than the allowed
    deviation away from the second venue and through the user's stop. That is what a manipulated pool looks
    like from the reactive side, and the answer has to be "report it, do not sell into it": the mirror emits
    `VenueAnomaly` and requests no callback at all, so the rule stays armed and nothing is sold. If the check
    were missing, the cheapest quote (the dislocated one) would be under the stop and would fire.
    The venue is then bought back so the recorded trigger starts from two healthy pools.
    """
    state = load_state()
    if not wait_mirror(state):
        raise SystemExit("refusing the control run: the armed rule is not visible on Lasna yet")

    stop_price = int(state.get("rule_stop_price") or 2_400 * E18)
    fires_before = dec(cast_call("lasna", state["reactive"], "fires()"))
    alpha_before = _pool_price(state, "alpha_pool")
    beta_before = _pool_price(state, "beta_pool")
    position = int(state.get("rule_amount_weth") or int(float(os.environ.get("RULE_WETH", "2")) * E18))

    existing = os.environ.get("CONTROL_TX")
    if existing:
        # the dislocation is already on chain (a resumed run); its transaction is the evidence
        tx = existing
    else:
        tx = cast_send(
            "base", state["alpha_pool"], "swapExactIn(address,uint256,uint256,address,uint256)",
            state["base_weth"], int(float(os.environ.get("CONTROL_WETH", "5.3")) * E18), 0, ADDRESS, deadline(),
        )
        state.setdefault("controls", []).append({"step": "alpha dislocation", "tx": tx})
        save_state(state)
    time.sleep(8)

    alpha_after = _pool_price(state, "alpha_pool")
    fires_after = dec(cast_call("lasna", state["reactive"], "fires()"))
    deviation_bps = abs(beta_before - alpha_after) * 10_000 // alpha_after if alpha_after else 0

    # What the guard would have paid at this price, and what its own floors demand. This is what makes the
    # control a control: at this price the venue is under the stop *and* still above the user's floors, so the
    # only reason no sale happened is the corroboration rule, not a floor the guard would have enforced anyway.
    would_pay = dec(cast_call("base", state["alpha_pool"], "quoteOut(address,uint256)", state["base_weth"], position))
    bps = int(state.get("rule_slippage_bps") or 150)
    absolute = int(state.get("rule_min_out_absolute") or 0)
    effective_floor = max(would_pay * (10_000 - bps) // 10_000, absolute)

    print(f"ALPHA dislocation: {tx}")
    print(f"  ALPHA {alpha_before / E18:,.2f} -> {alpha_after / E18:,.2f}   BETA {beta_before / E18:,.2f}   "
          f"stop {stop_price / E18:,.0f}")
    print(f"  deviation {deviation_bps / 100:.2f}% (of ALPHA)  below stop: {alpha_after < stop_price}")
    print(f"  the guard's own floors would have filled: pool pays {would_pay / 1e6:,.2f} mUSDC "
          f"vs floor {effective_floor / 1e6:,.2f}")
    print(f"  fires before={fires_before} after={fires_after} (must be equal)")
    if not (deviation_bps > 1_000 and alpha_after < stop_price):
        raise SystemExit("control is not discriminating: the venue is not both out of band and under the stop")
    if would_pay < effective_floor:
        raise SystemExit(
            "control is not discriminating: the price is so low that the guard's own floors would have "
            "refused the fill, so 'no callback' would not isolate the corroboration rule"
        )
    if fires_after != fires_before:
        raise SystemExit("the control run fired: the corroboration check is not holding")

    control = {
        "step": "alpha dislocation",
        "tx": tx,
        "pool": state["alpha_pool"],
        "amountWeth": position,
        "feeBps": 30,
        "wouldPay": would_pay,
        "effectiveFloor": effective_floor,
        "alphaPrice": alpha_after,
        "betaPrice": beta_before,
        "stopPrice": stop_price,
        "deviationBps": deviation_bps,
        "deviationDenominator": "ALPHA (the execution venue), as the contract measures it",
        "guardWouldFill": would_pay >= effective_floor,
        "firesBefore": fires_before,
        "firesAfter": fires_after,
        "resolved": "no callback",
    }

    # The proof the check ran is the reactive contract's own VenueAnomaly about ALPHA, inside the Lasna
    # transaction that consumed the dislocation - not an inference from a counter.
    # `VenueAnomaly(pool, price, referencePrice)`: `pool` is the venue whose quote was compared against the
    # execution venue's, `price` is that quote and `referencePrice` is the execution venue's own. Either pool
    # can be the one reported, depending on which side of the disagreement the mirror priced first.
    anomaly_topic = topic0("VenueAnomaly(address,uint256,uint256)")
    head = latest_block("lasna")
    anomaly = None
    for named in ("beta_pool", "alpha_pool"):
        entries = rpc_logs("lasna", state["reactive"], anomaly_topic, max(1, head - 400), head,
                           topic1="0x" + state[named][2:].rjust(64, "0").lower())
        for entry in reversed(entries):
            if tx_embeds(entry["transactionHash"], tx):
                words_ = words(entry["data"])
                anomaly = {"tx": entry["transactionHash"], "block": int(entry["blockNumber"], 16),
                           "namedPool": state[named],
                           "price": words_[0] if words_ else 0,
                           "referencePrice": words_[1] if len(words_) > 1 else 0,
                           "originTx": tx}
                break
        if anomaly:
            break
    if anomaly is None:
        raise SystemExit("control failed: no VenueAnomaly on Lasna was produced by this control trade")
    print(f"  VenueAnomaly on Lasna: {anomaly['tx']} ({short_addr(anomaly['namedPool'])} quotes "
          f"{anomaly['price'] / E18:,.2f}, ALPHA is the reference at {anomaly['referencePrice'] / E18:,.2f})")

    _restore_pool(state, "alpha_pool", "beta_pool")
    alpha_restored = _pool_price(state, "alpha_pool")
    fires_final = dec(cast_call("lasna", state["reactive"], "fires()"))
    print(f"ALPHA restored to {alpha_restored / E18:,.2f} vs BETA {_pool_price(state, 'beta_pool') / E18:,.2f}")
    print(f"fires after the round trip: {fires_final} (must still be {fires_before})")
    if fires_final != fires_before:
        raise SystemExit("the control run fired something: the corroboration check is not holding")
    control["alphaRestored"] = alpha_restored
    control["firesFinal"] = fires_final
    control["anomaly"] = anomaly
    state.setdefault("controlRuns", []).append(control)
    save_state(state)


def _restore_pool(state, key, reference_key):
    """Bring `key`'s price back to `reference_key`'s raw ratio (x*y=k, so one swap each way)."""
    from math import isqrt

    for _ in range(4):
        price = _pool_price(state, key)
        ref = _pool_price(state, reference_key)
        if price == 0 or ref == 0 or (ref * 98 // 100 <= price <= ref * 102 // 100):
            break
        usdc_reserve, weth_reserve = _pool_reserves(state, key)
        ref_usdc, ref_weth = _pool_reserves(state, reference_key)
        if not ref_weth or not weth_reserve:
            break
        k = usdc_reserve * weth_reserve
        ratio = ref_usdc * 10**18 // ref_weth  # USDC per WETH in the two tokens' own units
        target_usdc = isqrt(k * ratio // 10**18)
        if target_usdc == 0:
            break

        if target_usdc > usdc_reserve:
            # the pool is too cheap: pay mUSDC in
            delta = target_usdc - usdc_reserve
            wallet = dec(cast_call("base", state["base_usdc"], "balanceOf(address)", ADDRESS))
            token, amount = state["base_usdc"], min(delta, wallet // 2)
            label = "mUSDC"
        else:
            # the pool is too expensive: sell mWETH into it until the ratio is back
            delta = usdc_reserve - target_usdc
            amount = max(1, delta * weth_reserve // (usdc_reserve + delta) + 1)
            wallet = dec(cast_call("base", state["base_weth"], "balanceOf(address)", ADDRESS))
            token, amount = state["base_weth"], min(amount, wallet // 2)
            label = "mWETH"
        if amount <= 0:
            break
        cast_send("base", state["base_usdc"], "approve(address,uint256)", state[key], 2**256 - 1)
        cast_send("base", state["base_weth"], "approve(address,uint256)", state[key], 2**256 - 1)
        tx = cast_send("base", state[key], "swapExactIn(address,uint256,uint256,address,uint256)",
                       token, amount, 0, ADDRESS, deadline())
        state.setdefault("controls", []).append({"step": f"{key} rebalance", "tx": tx})
        save_state(state)
        print(f"{key} rebalance with {amount:,} {label}: {tx}")
        time.sleep(6)


def cmd_restore():
    state = load_state()
    _restore_pool(state, "beta_pool", "alpha_pool")
    _restore_pool(state, "alpha_pool", "beta_pool")
    print(f"BETA now quotes {_pool_price(state, 'beta_pool') / 1e18:,.2f} vs ALPHA {_pool_price(state, 'alpha_pool') / 1e18:,.2f}")
    print(f"fires: {dec(cast_call('lasna', state['reactive'], 'fires()'))}")


def cmd_status():
    state = load_state()
    print(json.dumps(state, indent=2))
    if state.get("reactive"):
        print("\n--- reactive (Lasna) ---")
        print("venues        ", dec(cast_call("lasna", state["reactive"], "venuesLength()")))
        print("rules         ", dec(cast_call("lasna", state["reactive"], "rulesLength()")))
        print("fires         ", dec(cast_call("lasna", state["reactive"], "fires()")))
        print("trigger price ", f"{dec(cast_call('lasna', state['reactive'], 'currentTriggerPrice()')) / 1e18:,.2f} USDC/WETH (raw ALPHA quote)")
        w = words(cast_call("lasna", state["reactive"], "corroborationStatus()", json_out=True))
        if len(w) >= 5:
            print("corroboration ", f"ALPHA {w[0] / 1e18:,.2f} · fresh other venues {w[1]} · agreeing {w[2]} · "
                                    f"disagreeing {w[3]} · corroborated {bool(w[4])}")
        print("exec pool     ", cast_call("lasna", state["reactive"], "execPool()"))
        print("guard         ", cast_call("lasna", state["reactive"], "guard()"))
    if state.get("alpha_pool"):
        print("\n--- ALPHA pool (Base Sepolia) ---")
        print("reserves      ", cast_call("base", state["alpha_pool"], "getReserves()"))
    if state.get("beta_pool"):
        print("\n--- BETA pool (Base Sepolia) ---")
        print("reserves      ", cast_call("base", state["beta_pool"], "getReserves()"))
    if state.get("guard"):
        print("\n--- guard (Base Sepolia) ---")
        print("rule          ", cast_call("base", state["guard"], "ruleOf(address)", ADDRESS))
        print("escrow        ", cast_call("base", state["guard"], "balance(address)", ADDRESS))
        print("spot          ", f"{dec(cast_call('base', state['guard'], 'venueSpotPrice()')) / E18:,.2f} USDC/WETH")
        print("active rules  ", dec(cast_call("base", state["guard"], "activeRules()")))


def cmd_fresh():
    """Archive the current manifest and evidence, then start a clean deployment from an empty state.

    A reviewer following the README starts here: the published run stays in docs/runN/ (never overwritten),
    and everything from this point is a new deployment with its own addresses and its own evidence.
    """
    import shutil

    run_dir = os.path.join(ROOT, "docs")
    index = 1
    while os.path.isdir(os.path.join(run_dir, f"run{index}")):
        index += 1
    target = os.path.join(run_dir, f"run{index}")
    os.makedirs(target, exist_ok=True)
    for name in ("deployments.json", "evidence.json"):
        path = os.path.join(ROOT, name)
        if os.path.exists(path):
            shutil.copy2(path, os.path.join(target, name))
    print(f"archived deployments.json and evidence.json -> docs/run{index}/")
    for name in ("deployments.json", "evidence.json"):
        path = os.path.join(ROOT, name)
        if os.path.exists(path):
            os.remove(path)
    print("state cleared: the next `contracts` run deploys everything from scratch")


COMMANDS = {
    "check": cmd_check,
    "fresh": cmd_fresh,
    "sync": cmd_sync,
    "fund": cmd_fund,
    "contracts": cmd_contracts,
    "liquidity": cmd_liquidity,
    "rule": cmd_rule,
    "trigger": cmd_trigger,
    "control": cmd_control,
    "restore": cmd_restore,
    "status": cmd_status,
}

if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        print(__doc__)
        raise SystemExit(1)
    COMMANDS[sys.argv[1]]()
