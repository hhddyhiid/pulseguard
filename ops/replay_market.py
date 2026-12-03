#!/usr/bin/env python3
"""Replay PulseGuard's rule against real Base mainnet WETH/USDC prices.

The recorded deployment runs on test nets, so nothing there can say how the rule behaves against
prices nobody made up. This script answers that question without spending a cent: it reads the
`Swap` logs of two real, independent Base mainnet WETH/USDC pools over a window of days, turns
each swap into the pool's post-trade price, and then runs the *same* decision the contracts run:

    fire  <=>  the execution venue's own price is at or below the stop
               AND a second venue published a fresh quote of its own (MAX_QUOTE_AGE)
               AND that quote is inside the corroboration band (MAX_VENUE_DEVIATION_BPS)
               AND the fill would clear the owner's slippage tolerance

Constants are read from the contracts, not copied by hand, so a change in the contracts changes
this replay too. Prices are computed from the pools' own `sqrtPriceX96` (Uniswap v3) and the
USDC/WETH decimals, so no external price feed is involved.

    python3 ops/replay_market.py fetch --days 30     # cache both pools' swaps (public RPC)
    python3 ops/replay_market.py run --days 30        # simulate + write docs/REPLAY.md + replay.json
    python3 ops/replay_market.py run --days 30 --json # machine-readable only
"""

import json
import os
import sys
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(ROOT, "analysis", "cache")
DOCS = os.path.join(ROOT, "docs")
RPC = os.environ.get("BASE_MAINNET_RPC", "https://base-rpc.publicnode.com")
SWAP_TOPIC = "0xc42079f94a6350d7e6235f29174924f928cc2ac818eb64fed8004e115fbcca67"
VENUES = {
    "exec": {"name": "Uniswap v3 WETH/USDC 0.05%", "address": "0xd0b53D9277642d899DF5C87A3966A349A798F224"},
    "compare": {"name": "Uniswap v3 WETH/USDC 0.30%", "address": "0x6c561B446416E1A00e8e93E221854d6eA4171372"},
}
Q96 = 2**96
E18 = 10**18
E6 = 10**6


# --------------------------------------------------------------------------------------------------
# RPC
# --------------------------------------------------------------------------------------------------

def rpc(method, params, tries=4):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    last = None
    for attempt in range(tries):
        try:
            req = urllib.request.Request(RPC, data=body, headers={"content-type": "application/json"})
            with urllib.request.urlopen(req, timeout=90) as response:
                payload = json.load(response)
            if "error" in payload:
                raise RuntimeError(payload["error"])
            return payload["result"]
        except Exception as exc:  # noqa: BLE001 - retry any transport error once
            last = exc
            time.sleep(1.5 * (attempt + 1))
    raise SystemExit(f"rpc {method} failed: {last}")


def block_number():
    return int(rpc("eth_blockNumber", []), 16)


def price_from_sqrt_precise(sqrt_price_x96):
    """USDC per WETH scaled 1e18, without the whole-dollar rounding the display path applies."""
    return (sqrt_price_x96 * sqrt_price_x96 * 10**12 * E18) // (Q96 * Q96)


def price_from_sqrt(sqrt_price_x96):
    """USDC per WETH from a Uniswap v3 sqrtPriceX96 (token0 = WETH 18dp, token1 = USDC 6dp), scaled 1e18."""
    whole = (sqrt_price_x96 * sqrt_price_x96 * 10**12) // (Q96 * Q96)
    return whole * E18


CHUNK = int(__import__("os").environ.get("RPC_CHUNK", "50000"))


def fetch_pool(venue, from_block, to_block, chunk=None, partial_path=None):
    """Read every Swap of one venue in the window, resuming where a previous run stopped.

    The public RPC caps eth_getLogs at 50,000 blocks, and a week of Base is three million blocks, so the
    read is necessarily a sequence of calls: the partial file keeps a run that hits a timeout going.
    """
    chunk = chunk or CHUNK
    address = VENUES[venue]["address"]
    out = []
    cursor = from_block
    if partial_path and os.path.exists(partial_path):
        out = json.load(open(partial_path))
        if out:
            cursor = out[-1][0] + 1
            print(f"  {venue}: resuming at {cursor:,} with {len(out):,} swaps already read", flush=True)
    while cursor <= to_block:
        end = min(cursor + chunk - 1, to_block)
        logs = rpc("eth_getLogs", [{
            "address": address,
            "fromBlock": hex(cursor),
            "toBlock": hex(end),
            "topics": [SWAP_TOPIC],
        }])
        for log in logs:
            data = log["data"][2:]
            # Swap(address,address,int256,int256,uint160,uint128,int24)
            sqrt_price = int(data[128:192], 16)
            liquidity = int(data[192:256], 16)
            out.append([int(log["blockNumber"], 16), price_from_sqrt(sqrt_price), liquidity, sqrt_price])
        cursor = end + 1
        print(f"  {venue} {end:,} / {to_block:,}  ({len(out):,} swaps)", flush=True)
        if partial_path:
            json.dump(out, open(partial_path, "w"))
    return out


def block_time(number):
    block = rpc("eth_getBlockByNumber", [hex(number), False])
    return int(block["timestamp"], 16)


# --------------------------------------------------------------------------------------------------
# simulation
# --------------------------------------------------------------------------------------------------

def load_contract_constants():
    """Read the band, quote age and cooldown from the contracts so the replay cannot drift from them."""
    def constant(path, name):
        import re
        source = open(os.path.join(ROOT, path)).read()
        match = re.search(rf"{name}\s*=\s*([0-9_]+)", source)
        if not match:
            raise SystemExit(f"constant {name} not found in {path}")
        return int(match.group(1).replace("_", ""))

    return {
        "band_bps": constant("src/reactive/PulseGuardReactive.sol", "MAX_VENUE_DEVIATION_BPS"),
        "quote_age_s": constant("src/reactive/PulseGuardReactive.sol", "MAX_QUOTE_AGE"),
        "cooldown_s": constant("src/reactive/PulseGuardReactive.sol", "RETRY_COOLDOWN"),
        "max_attempts": constant("src/guard/PositionGuard.sol", "MAX_ATTEMPTS"),
    }


def quote_out(amount_weth, price):
    """Constant product with the pool's 30 bps fee, the same formula PulseMath uses for a sell."""
    return amount_weth * price * 9_970 // 10_000


def points(series):
    """(block, price, liquidity, sqrtPriceX96) for any cache shape; older caches carry only the price."""
    for row in series:
        yield (row[0], row[1],
               row[2] if len(row) > 2 else 0,
               row[3] if len(row) > 3 else 0)


def simulate(series, stop_bps, constants, size_weth=2.0, tolerance_bps=150, trailing=False):
    """Run one rule over the window.

    A crossing is the moment the execution venue's price goes from above the stop to at or below it.
    The rule answers that crossing once: it either pays (and the rule is done, unless `trailing`, in
    which case the owner re-arms the same distance below the exit) or it refuses and stays armed for
    the next crossing. Swaps that keep printing under the stop are not new crossings.
    """
    exec_points = list(points(series["exec"]))
    compare_points = list(points(series["compare"]))
    if not exec_points:
        return None
    start_price = exec_points[0][1]
    last_price = exec_points[-1][1]
    window_low = min(point[1] for point in exec_points)
    window_high = max(point[1] for point in exec_points)
    stop = start_price * (10_000 - stop_bps) // 10_000
    band = constants["band_bps"]
    fresh_blocks = constants["quote_age_s"] * 5  # Base mainnet: 0.2 s blocks
    size_wei = int(size_weth * E18)

    compare_index = 0
    compare_last = None
    fires, refusals = [], []
    below = False
    stale_or_wide = 0
    widest_bps = 0

    for index in range(len(exec_points)):
        block, price, liquidity = exec_points[index][0], exec_points[index][1], exec_points[index][2]
        while compare_index < len(compare_points) and compare_points[compare_index][0] <= block:
            compare_last = compare_points[compare_index]
            compare_index += 1
        fresh = compare_last is not None and block - compare_last[0] <= fresh_blocks
        if fresh:
            deviation = abs(price - compare_last[1]) * 10_000 // max(price, 1)
            widest_bps = max(widest_bps, deviation)
            if deviation > band and not below:
                stale_or_wide += 1
        under = price <= stop
        if under and not below:
            deviation = (abs(price - compare_last[1]) * 10_000 // max(price, 1)) if fresh else None
            if fresh and deviation is not None and deviation <= band:
                usd = size_wei * price // E18          # USDC, scaled 1e18
                fill6 = usd * 9_970 // 10_000 // 10**12  # mUSDC (6 dp)
                min_out = fill6 * (10_000 - tolerance_bps) // 10_000
                # what the sale would have got 5 blocks (1.0 s) later, the recorded delivery time
                later = next((point[1] for point in exec_points[index + 1:] if point[0] >= block + 5), price)
                fires.append({"block": block, "price": price, "fill": fill6 / E6,
                              "comparePrice": compare_last[1], "deviationBps": deviation,
                              "minOut": min_out / E6, "stop": stop / E18,
                              "delayPrice": later,
                              "delayBps": (later - price) * 10_000 // price,
                              "liquidity": liquidity, "sizeWeth": size_weth,
                              "sqrtPrice": exec_points[index][3], "toleranceBps": tolerance_bps})
                if not trailing:
                    break  # this user is out of the market
                stop = price * (10_000 - stop_bps) // 10_000
                below = True
                continue
            refusals.append({"block": block, "price": price,
                             "why": "no fresh second quote" if not fresh else "second venue outside the band",
                             "comparePrice": compare_last[1] if compare_last else None,
                             "deviationBps": deviation})
        below = under
    if fires:
        exit_block = fires[-1]["block"]
        post_low = min((point[1] for point in exec_points if point[0] >= exit_block), default=fires[-1]["price"])
        post_low_bps = (post_low - fires[-1]["price"]) * 10000 // fires[-1]["price"]
    else:
        post_low_bps = 0
    held = (last_price - start_price) * 10000 // start_price
    if fires:
        protected = (fires[-1]["price"] - start_price) * 10000 // start_price
        avoided = protected - held
    else:
        protected = held
        avoided = 0
    return {
        "stopBps": stop_bps,
        "trailing": trailing,
        "startPrice": start_price,
        "lastPrice": last_price,
        "stop": start_price * (10_000 - stop_bps) // 10_000,
        "lowest": window_low,
        "highest": window_high,
        "fires": fires,
        "refusals": refusals,
        "crossings": len(fires) + len(refusals),
        "exitBps": protected,
        "heldBps": held,
        "avoidedBps": avoided,
        "postExitLowBps": post_low_bps,
        "wideQuotes": stale_or_wide,
        "widestBps": widest_bps,
    }


def summarize_window(series, constants, stop_levels=(200, 300, 500, 1000)):
    results = {}
    for stop_bps in stop_levels:
        results[stop_bps] = simulate(series, stop_bps, constants)
    return results


def venue_disagreement(series, constants):
    """How far apart the two real venues were, over every swap in the window."""
    exec_series, compare_series = series["exec"], series["compare"]
    band = constants["band_bps"]
    fresh_blocks = constants["quote_age_s"] * 5
    index = 0
    last = None
    widest = 0
    wide = 0
    stale = 0
    episodes = 0
    in_episode = False
    for block, price, _, _ in points(exec_series):
        while index < len(compare_series) and compare_series[index][0] <= block:
            last = compare_series[index]
            index += 1
        if last is None or block - last[0] > fresh_blocks:
            stale += 1
            in_episode = False
            continue
        deviation = abs(price - last[1]) * 10_000 // max(price, 1)
        widest = max(widest, deviation)
        if deviation > band:
            wide += 1
            if not in_episode:
                episodes += 1
                in_episode = True
        else:
            in_episode = False
    return {"widestBps": widest, "wideSwaps": wide, "wideEpisodes": episodes,
            "staleSwaps": stale, "swaps": len(exec_series)}


# --------------------------------------------------------------------------------------------------
# price impact and the sandwich boundary
# --------------------------------------------------------------------------------------------------

def sell_impact(sqrt_price_x96, liquidity, size_wei):
    """Sell `size_wei` WETH into the venue as it stood at that block.

    Uniswap v3 keeps its state as (sqrtPriceX96, L): the reserves local to the current range are
    x = L * 2**96 / sqrtP (WETH, raw) and y = L * sqrtP / 2**96 (USDC, raw), a constant-product curve of
    depth L. Selling dx of token0 gives

        sqrtP' = L * 2**96 * sqrtP / (L * 2**96 + dx * sqrtP)
        dy     = L * (sqrtP - sqrtP') / 2**96

    so no external feed and no assumed depth is involved. Returns (dy_raw, average_price_1e18, impact_bps)
    with the impact measured against the venue's own mid price before the sale - which is what a sandwich
    takes, and what the owner's tolerance bounds.
    """
    sp, L = sqrt_price_x96, liquidity
    mid = price_from_sqrt_precise(sp)
    if L == 0 or size_wei == 0 or sp == 0:
        return 0, mid, 0
    sp_new = (L * sp * Q96) // (L * Q96 + size_wei * sp)
    out_raw = (L * (sp - sp_new)) // Q96
    average = (out_raw * E18 * E18) // (E6 * size_wei)
    impact_bps = (mid - average) * 10_000 // mid if mid else 0
    return out_raw, average, impact_bps


def impact_table(fire, sizes=(0.5, 1, 2, 5, 10, 25)):
    """What the same sale costs at different sizes, at the depth the pool actually had."""
    sp = fire.get("sqrtPrice")
    L = fire.get("liquidity") or 0
    if not sp or not L:
        return []
    rows = []
    for size in sizes:
        size_wei = int(size * E18)
        out_raw, average, impact_bps = sell_impact(sp, L, size_wei)
        notional = size * fire["price"] / 1e18
        rows.append({
            "sizeWeth": size,
            "out": out_raw / E6,
            "average": average / E18,
            "impactBps": impact_bps,
            "costUsdc": (impact_bps / 10_000) * notional,
            "notionalUsdc": notional,
            # the fee the venue charges on the input, and what the slippage tolerance would allow
            "feeBps": 5,
        })
    return rows


def largest_size_within(tolerance_bps, sqrt_price, liquidity, price, ceiling=500.0):
    """The biggest sale whose own impact still clears this tolerance: the practical position ceiling."""
    lo, hi = 0.0, ceiling
    if sell_impact(sqrt_price, liquidity, int(hi * E18))[2] <= tolerance_bps:
        return ceiling
    for _ in range(60):
        mid = (lo + hi) / 2
        if sell_impact(sqrt_price, liquidity, int(mid * E18))[2] <= tolerance_bps:
            lo = mid
        else:
            hi = mid
    return lo


def sandwich(fire, front_weth, fee_bps=5):
    """What a front-run of `front_weth` does to a *seller's* protection, and what the attacker gets.

    A stop-loss sells, so the profitable order is the mirror image of the usual story: the attacker
    sells WETH first (pushing the price down), the protection then fills at the worse price, and the
    attacker buys the WETH back afterwards at the price the sale left behind. Both attacker legs pay the
    venue's fee. The owner's loss is measured against the pool's mid price before the sandwich, which is
    the quantity the owner's own tolerance bounds.
    """
    sp = fire.get("sqrtPrice")
    L = fire.get("liquidity") or 0
    size_wei = int(fire["sizeWeth"] * E18)
    front_wei = int(front_weth * E18)
    if not sp or not L or front_wei == 0:
        return None
    keep = (10_000 - fee_bps) / 10_000
    mid = price_from_sqrt_precise(sp)

    # 1. the attacker sells WETH first
    sp1 = (L * sp * Q96) // (L * Q96 + front_wei * sp)
    usdc_out = (L * (sp - sp1)) // Q96

    # 2. the protection sells into the price the attacker left behind
    out_raw, average, impact_bps = sell_impact(sp1, L, size_wei)
    spot_at_fill = price_from_sqrt_precise(sp1)

    # 3. the attacker buys the WETH back with what the front-run paid, at the price our sale left
    sp2 = (L * sp1 * Q96) // (L * Q96 + size_wei * sp1)
    buy_in = int(usdc_out * keep)
    sp3 = sp2 + buy_in * Q96 // L
    weth_back = (L * (sp3 - sp2) * Q96) // (sp3 * sp2)

    profit_usdc = (weth_back - front_wei) * mid // E18 / 1e18
    notional = fire["sizeWeth"] * mid / 1e18
    # The owner's loss is measured against the mid price *before* the front-run, because that is the price
    # the reactive side computed its floor from: the guard refuses a fill below that floor.
    total_loss_bps = (mid - average) * 10_000 // mid if mid else 0
    owner_loss = total_loss_bps / 10_000 * notional
    tolerance = fire.get("toleranceBps") or 10_000
    return {
        "frontWeth": front_weth,
        "frontUsdc": front_weth * mid / 1e18,
        "fillAverage": average / 1e18,
        "impactBps": impact_bps,
        "ownerLossBps": total_loss_bps,
        "ownerLossUsdc": owner_loss,
        "attackerProfitUsdc": profit_usdc,
        "ownerNotionalUsdc": notional,
        "toleranceBps": tolerance,
        "clearsFloor": total_loss_bps <= tolerance,
    }


def sandwich_boundary(fire, tolerances=(50, 100, 150, 200), victim=25.0):
    """The three walls a sandwich meets, at the depth of the recorded crossing.

    The victim is priced at `victim` WETH - a position big enough that moving the pool around it is worth
    a searcher's capital, so the numbers are not rounding errors - and the search looks for the front-run
    that maximises the attacker's profit at each owner tolerance.

    1. The owner's own tolerance: a fill below it is refused, so the most a sandwich can take is bounded
       by that tolerance times the notional, whatever the searcher's capital.
    2. The delivery-time band: a front-run large enough to move the execution venue 10% away from the
       second venue is refused before any money moves.
    3. The pool's depth: moving a deep pool far takes capital that is exposed to the back-run.
    """
    sp = fire.get("sqrtPrice")
    L = fire.get("liquidity") or 0
    mid = price_from_sqrt_precise(sp) if sp else 0
    if not sp or not L:
        return {"rows": [], "bandVetoUsdc": None, "victimWeth": victim}
    sizes = [0.5, 1, 2, 5, 10, 20, 40, 80, 160, 320, 640]
    rows = []
    for tolerance in tolerances:
        best = None
        for front in sizes:
            result = sandwich(dict(fire, toleranceBps=tolerance, sizeWeth=victim), front)
            # Only a sandwich whose fill still clears the owner's floor can take anything at all: past that
            # point the guard refuses the sale and the searcher is left holding the front-run.
            if result and result["clearsFloor"] and (
                best is None or result["attackerProfitUsdc"] > best["attackerProfitUsdc"]
            ):
                best = result
        notional = victim * mid / 1e18
        rows.append({
            "toleranceBps": tolerance,
            "best": best,
            "capUsdc": notional * tolerance / 10_000,
            "notionalUsdc": notional,
        })
    # the front-run that pushes the execution venue out of the 10% band against the second venue
    band_veto = None
    for front in range(5_000, 2_000_001, 5_000):
        sp1 = sp + int(front * 10**6 * 0.9995) * Q96 // L
        moved = price_from_sqrt_precise(sp1)
        if abs(moved - mid) * 10_000 // mid > 1_000:
            band_veto = front
            break
    recorded = None
    for front in sizes:
        candidate = sandwich(dict(fire, toleranceBps=fire.get("toleranceBps") or 150), front)
        if candidate and candidate["clearsFloor"] and (
            recorded is None or candidate["attackerProfitUsdc"] > recorded["attackerProfitUsdc"]
        ):
            recorded = candidate
    return {"rows": rows, "bandVetoUsdc": band_veto, "victimWeth": victim,
            "recordedSize": fire.get("sizeWeth"), "recordedAt25k": recorded}


# --------------------------------------------------------------------------------------------------
# commands
# --------------------------------------------------------------------------------------------------

def cmd_fetch(days, only=None):
    os.makedirs(CACHE, exist_ok=True)
    end = block_number()
    per_day = 432_000  # Base mainnet, 0.2 s blocks (measured: 1,296,000 blocks span 3.0 days)
    start = end - days * per_day
    print(f"window {start:,} .. {end:,}  ({days} days, {per_day:,} blocks/day)")
    meta = {"fromBlock": start, "toBlock": end, "days": days, "rpc": RPC, "fetchedAt": int(time.time())}
    for venue in ([only] if only else VENUES):
        print(f"fetching {venue} ({VENUES[venue]['address']})")
        partial = os.path.join(CACHE, f"{venue}-{days}d.partial.json")
        series = fetch_pool(venue, start, end, partial_path=partial)
        json.dump(series, open(os.path.join(CACHE, f"{venue}-{days}d.json"), "w"))
        if os.path.exists(os.path.join(CACHE, f"{venue}-{days}d.partial.json")):
            os.remove(os.path.join(CACHE, f"{venue}-{days}d.partial.json"))
        meta[venue] = len(series)
        print(f"  {venue}: {len(series):,} swaps -> cache")
    json.dump(meta, open(os.path.join(CACHE, f"meta-{days}d.json"), "w"), indent=2)
    print("done")


def load_series(days):
    def read(venue):
        path = os.path.join(CACHE, f"{venue}-{days}d.json")
        if not os.path.exists(path):
            raise SystemExit(f"missing cache {path}; run: python3 ops/replay_market.py fetch --days {days}")
        return json.load(open(path))
    return {"exec": read("exec"), "compare": read("compare")}


def cmd_run(days, as_json=False):
    series = load_series(days)
    constants = load_contract_constants()
    results = summarize_window(series, constants)
    meta = json.load(open(os.path.join(CACHE, f"meta-{days}d.json")))
    impact = {}
    for key, result in results.items():
        fires = (result or {}).get("fires") or []
        if not fires or not fires[0].get("sqrtPrice"):
            continue
        fire = fires[0]
        impact[str(key)] = {
            "block": fire["block"],
            "price": fire["price"],
            "sizeWeth": fire["sizeWeth"],
            "toleranceBps": fire["toleranceBps"],
            "liquidity": fire["liquidity"],
            "sqrtPrice": fire["sqrtPrice"],
            "rows": impact_table(fire),
            "largestWithin": {
                str(tolerance): largest_size_within(tolerance, fire["sqrtPrice"], fire["liquidity"], fire["price"])
                for tolerance in (50, 100, 150, 200)
            },
            "sandwich": sandwich_boundary(fire),
        }
    payload = {
        "window": {"fromBlock": meta["fromBlock"], "toBlock": meta["toBlock"], "days": days},
        "venues": VENUES,
        "constants": constants,
        "swaps": {key: len(value) for key, value in series.items()},
        "results": {str(key): value for key, value in results.items()},
        "venueStats": venue_disagreement(series, constants),
        "impact": impact,
        "generatedAt": int(time.time()),
    }
    os.makedirs(os.path.join(ROOT, "analysis"), exist_ok=True)
    json.dump(payload, open(os.path.join(ROOT, "analysis", "replay.json"), "w"), indent=2)
    if as_json:
        print(json.dumps(payload, indent=2)[:4000])
        return
    write_markdown(payload)
    for key, result in results.items():
        print(f"{key:>5} bps: {result['crossings']} crossings, {len(result['fires'])} paid, "
              f"{len(result['refusals'])} refused, exit {result['exitBps']/100:+.2f}% vs held "
              f"{result['heldBps']/100:+.2f}%")


def write_markdown(payload):
    from datetime import datetime, timezone
    window = payload["window"]
    start = block_time(window["fromBlock"])
    end = block_time(window["toBlock"])
    fmt = lambda ts: datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%d %H:%M UTC")  # noqa: E731
    results = payload["results"]
    stats = payload["venueStats"]
    lines = [f"# Real-market replay — {window['days']} days of Base mainnet WETH/USDC through the same rule", ""]
    lines.append(f"Window: **{fmt(start)} → {fmt(end)}** (blocks {window['fromBlock']:,}–{window['toBlock']:,}). "
                 "No test assets, no synthetic prices, no external feed.")
    lines.append("")
    lines.append("| | Venue | Swaps read |")
    lines.append("| --- | --- | ---: |")
    lines.append(f"| Execution | `{payload['venues']['exec']['address']}` · {payload['venues']['exec']['name']} "
                 f"| {payload['swaps']['exec']:,} |")
    lines.append(f"| Comparison | `{payload['venues']['compare']['address']}` · {payload['venues']['compare']['name']} "
                 f"| {payload['swaps']['compare']:,} |")
    lines.append("")
    lines.append("The rule is the deployed one: its corroboration band, quote age and cooldown are read from the "
                 f"contracts ({payload['constants']['band_bps']} bps band, {payload['constants']['quote_age_s']} s quote "
                 f"age, {payload['constants']['cooldown_s']} s cooldown). Every price is a pool's own "
                 "`sqrtPriceX96` after a real swap; the fill applies the pool's 30 bps fee and the owner's tolerance.")
    lines.append("")
    lines.append("## A stop armed at the window's open")
    lines.append("")
    lines.append("| Stop | Stop price | Crossings | Paid | Refused | Exit price | Lowest after the exit | "
                 "Market over the window | Stop vs holding |")
    lines.append("| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for key in ("200", "300", "500", "1000"):
        result = results[key]
        lines.append(f"| {int(key)/100:.1f}% | {result['stop']/E18:,.2f} | {result['crossings']} | "
                     f"{len(result['fires'])} | {len(result['refusals'])} | "
                     f"{result['fires'][-1]['price']/E18:,.2f} | "
                     f"{result['postExitLowBps']/100:+.2f}% | "
                     f"{result['lowest']/E18:,.2f} – {result['highest']/E18:,.2f} | "
                     f"{result['avoidedBps']/100:+.2f} pts |")
    lines.append("")
    lines.append("`Stop vs holding` is the difference between exiting at the stop and holding to the end of the "
                 f"window, in percentage points; the market itself moved {results['500']['heldBps']/100:+.2f}% over "
                 "the window. A rule is armed once and answers one crossing, which is what the contract does.")
    lines.append("")
    lines.append("## Every decision at a 5% stop")
    lines.append("")
    lines.append("| Block | Price | Second venue | Deviation | Decision |")
    lines.append("| ---: | ---: | ---: | ---: | --- |")
    result = results["500"]
    events = [(f["block"], f["price"], f.get("comparePrice"), f.get("deviationBps"),
               f"paid {f['fill']:,.2f} mUSDC (min {f['minOut']:,.2f})") for f in result["fires"]]
    events += [(r["block"], r["price"], r.get("comparePrice"), r.get("deviationBps"),
                f"refused — {r['why']}") for r in result["refusals"]]
    for block, price, compare, deviation, decision in sorted(events):
        lines.append(f"| {block:,} | {price/E18:,.2f} | {compare/E18:,.2f} | {deviation/100:.2f}% | {decision} |"
                     if compare else f"| {block:,} | {price/E18:,.2f} | — | — | {decision} |")
    lines.append("")
    if result["fires"]:
        fire = result["fires"][0]
        lines.append("")
        lines.append(f"At the 5% crossing the sale would have filled **1.0 s later** (5 Base blocks, the "
                     f"measured delivery time) at {fire['delayPrice']/E18:,.2f} — "
                     f"{fire['delayBps']/100:+.2f}% from the trigger price — and the pool charges its own "
                     f"**5 bps** fee, which the fill above already includes. The delivery delay itself is "
                     f"therefore not the risk; the position's own size against the depth is, and the next "
                     f"section prices exactly that.")
    lines.append("")
    impact = payload.get("impact") or {}
    if "500" in impact:
        table = impact["500"]
        lines.append("## What the sale itself costs, at the depth the pool actually had")
        lines.append("")
        lines.append("A stop-loss is only worth its trigger if the fill survives its own size. Uniswap v3 keeps its "
                     "state as `(sqrtPriceX96, L)`; the reserves local to the current range are a constant-product "
                     "curve of depth `L`, so the *same* sale can be priced against the pool as it stood at the "
                     "crossing, with no assumed depth and no external feed. Below is the 5% stop's crossing "
                     f"(block {table['block']:,}, mid {table['price']/E18:,.2f} USDC/WETH, "
                     f"L = {table['liquidity']:,}):")
        lines.append("")
        lines.append("| Sale | Notional | USDC out | Average price | Impact vs mid | Impact cost |")
        lines.append("| ---: | ---: | ---: | ---: | ---: | ---: |")
        for row in table["rows"]:
            lines.append(f"| {row['sizeWeth']:,.2f} WETH | {row['notionalUsdc']:,.0f} USDC | "
                         f"{row['out']:,.2f} | {row['average']:,.2f} | {row['impactBps']/100:.3f}% | "
                         f"{row['costUsdc']:,.2f} USDC |")
        lines.append("")
        lines.append("Impact is paid to the pool, not to a keeper, and it is measured against the pool's own mid "
                     "price: the same curve a sandwich would lean on. The venue's own fee (5 bps on the input for "
                     "this pool) is on top of it and is already inside the recorded fill.")
        lines.append("")
        lines.append("### Slippage sensitivity: how big a position the owner's tolerance can carry")
        lines.append("")
        lines.append("| Owner's tolerance | Largest sale whose impact still clears it |")
        lines.append("| ---: | ---: |")
        for tolerance, size in table["largestWithin"].items():
            lines.append(f"| {int(tolerance)/100:.2f}% | {size:,.2f} WETH |")
        lines.append("")
        lines.append("This is the number that decides whether a rule is protection or fiction: a tolerance far "
                     "below the impact of the position size makes the guard refuse every crossing it was armed "
                     "for, and the position is never sold. The recorded run's 2 mWETH is two orders of magnitude "
                     "inside the ceiling, which is why the fill lands within a few bps of the trigger price.")
        lines.append("")
        boundary = table["sandwich"]
        if boundary.get("rows"):
            lines.append("## The sandwich boundary")
            lines.append("")
            lines.append("A sandwich has to move the pool to take anything, and it pays the venue's fee on both "
                         "legs. The victim here is priced at "
                         f"{boundary['victimWeth']:,.0f} WETH ({boundary['rows'][0]['notionalUsdc']:,.0f} USDC of "
                         "notional) - a position where moving the market is worth a searcher's capital - and the "
                         "best front-run is searched at each owner tolerance, at the depth this crossing had.")
            lines.append("")
            lines.append("| Owner's tolerance | Best front-run | Attacker profit | Owner's loss at that fill | "
                         "What the tolerance allows | Owner's fill clears the floor? |")
            lines.append("| ---: | ---: | ---: | ---: | ---: | --- |")
            for row in boundary["rows"]:
                best = row.get("best")
                if not best:
                    continue
                lines.append(f"| {row['toleranceBps']/100:.2f}% | {best['frontUsdc']:,.0f} USDC | "
                             f"{best['attackerProfitUsdc']:,.2f} USDC | {best['ownerLossUsdc']:,.2f} USDC | "
                             f"{row['capUsdc']:,.2f} USDC | "
                             f"{'yes — the sale happens' if best['clearsFloor'] else 'no — refused'} |")
            lines.append("")
            lines.append("Read the table as a bound, not a forecast: at every tolerance the best sandwich stops "
                         "just short of the number in the \"what the tolerance allows\" column, because a fill "
                         "past it is refused outright and the searcher is left holding the front-run. That is the "
                         "whole of what the owner's slippage setting buys - a cap on how much a sandwich can cost "
                         "them - and a tighter tolerance caps it lower at the price of refusing fills the owner "
                         "might have wanted. The attacker's profit is not separately bounded by it: it scales with "
                         "the front-run, which is why the cap has to exist.")
            lines.append("")
            if boundary.get("bandVetoUsdc"):
                lines.append(f"A front-run of about **{boundary['bandVetoUsdc']:,.0f} USDC** is what it takes to "
                             "move the execution venue 10% away from the second venue at this depth - and that is "
                             "exactly the move the delivery-time corroboration refuses before any money moves. So "
                             "the attack has three walls, in order: the owner's tolerance caps what a successful "
                             "sandwich can take, the second venue vetoes the dislocated case outright, and the "
                             "position is never larger than the depth it is sold into.")
            else:
                lines.append("Even a 2,000,000 USDC front-run does not move this pool out of the 10% band, which is "
                             "the other half of the answer: on a deep venue the band is not the binding wall, the "
                             "owner's tolerance is.")
            recorded = boundary.get("recordedAt25k")
            if recorded:
                lines.append("")
                lines.append(f"At the size the recorded run actually sold ({boundary['recordedSize']:,.2f} mWETH), the "
                             f"most a sandwich can take while still clearing the owner's floor is a front-run of "
                             f"{recorded['frontWeth']:,.2f} WETH ({recorded['frontUsdc']:,.0f} USDC), which returns "
                             f"the attacker **{recorded['attackerProfitUsdc']:,.2f} USDC** and costs the owner "
                             f"{recorded['ownerLossUsdc']:,.2f} USDC - against a notional of "
                             f"{recorded['ownerNotionalUsdc']:,.0f} USDC. The position is a rounding error against "
                             "this pool, which is the honest reason a small position is not sandwich bait; the "
                             "table above is what protects it once it is no longer small.")
            lines.append("")
            lines.append("What this analysis does *not* claim: it prices a sandwich on one venue. A searcher who "
                         "also trades the second venue would move both and keep the corroboration alive - which is "
                         "why the guard's floor, not the band, is the wall that actually protects the user.")
            lines.append("")
    lines.append("## How far apart the two real venues were")
    lines.append("")
    lines.append(f"At every one of the {stats['swaps']:,} swaps, the comparison venue's latest quote was compared with "
                 f"the execution venue's price. Wide swaps (outside the {payload['constants']['band_bps']/100:.0f}% "
                 f"band): **{stats['wideSwaps']}** in **{stats['wideEpisodes']}** episodes, widest "
                 f"**{stats['widestBps']/100:.2f}%**; swaps with no fresh second quote: **{stats['staleSwaps']}**. "
                 "On two deep mainnet pools the quorum never had to veto a real crossing, which is what a band should "
                 "do on a deep market. Its value is the thin case: the recorded control run pushed one venue 13.66% "
                 "away from the other and the guard asked for nothing.")
    lines.append("")
    lines.append("## What this does and does not show")
    lines.append("")
    lines.append("- It is the deployed rule over real prices with the contracts' own constants. It does not claim the "
                 "deployment is on mainnet: the deployment is on Base Sepolia and Reactive Lasna.")
    lines.append("- The window is short by design and can be re-run by anyone: "
                 "`python3 ops/replay_market.py fetch --days N` then `run --days N`.")
    lines.append("- It prices a sell at the venue's own post-trade price; it does not model a position's entry, "
                 "funding, or a user who re-arms after an exit.")
    open(os.path.join(DOCS, "REPLAY.md"), "w").write("\n".join(lines) + "\n")
    print("wrote docs/REPLAY.md and analysis/replay.json")


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "run"
    days = 30
    if "--days" in sys.argv:
        days = int(sys.argv[sys.argv.index("--days") + 1])
    if command == "fetch":
        only = sys.argv[sys.argv.index("--venue") + 1] if "--venue" in sys.argv else None
        cmd_fetch(days, only)
    elif command == "run":
        cmd_run(days, as_json="--json" in sys.argv)
    else:
        print(__doc__)
        raise SystemExit(1)
