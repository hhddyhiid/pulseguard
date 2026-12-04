# The v2 record — delivery-time corroboration, on chain

Deployment **v2**, 2026-12-04. Base Sepolia (84532) ⇄ Reactive Lasna (5318007).
Every hash below is re-read from the node by `ops/run_record.py` / `ops/verify_chain.py`; nothing here is quoted
from a note.

## What this deployment adds over v1

v1 decided correctly and executed on Base — but the *second venue* was only consulted on Lasna. Between the
decision and the moment the money moved there was a chain crossing, and during it the corroborating quote could
go stale or stop agreeing, with nothing on the destination able to notice. Three independent reviewers named it.

v2 closes it in the contract that holds the funds:

| | v1 | v2 |
| --- | --- | --- |
| Who re-checks the second venue | the reactive mirror, before the callback | **the guard, on Base, at the moment of the sale** |
| Freshness of the witness | mirror's one-hour quote age | **`COMPARISON_TTL = 300 s` read from the pool itself** |
| Agreement | 10% band, on Lasna | 10% band, **re-measured on the destination** |
| When the witness is gone | the sale proceeded on the mirror's word | **`CORROBORATION_LOST`, nothing sold, rule stays armed** |

`PulsePool` now stamps `lastSyncAt` on every reserve change, so "when did this venue last quote" is answerable on
the chain that pays. The guard reads either shape: this pool's `lastSyncAt()`, or a real Uniswap V2 pair's third
reserve word (`blockTimestampLast`) — a venue that can answer neither is refused rather than trusted.

Tests: **167 passing, 0 failing** (`forge test`), 8 of them new for this feature, including a fuzz/invariant run
where the handler's time-warp republishes the witness and a directed test that walks refusal → retry → sale on
one rule version.

## Addresses

| Contract | Chain | Address | Verified |
| --- | --- | --- | --- |
| `PulseGuardReactive` | Lasna | `0x07c6db8ea22714b2d5ee7fcb0eed19cc1b240cd6` | Sourcify **exact match** |
| `PositionGuard` | Base Sepolia | `0x0a9e3Ce20C4c839e52217869fAB95D8E19Cc1330` | Sourcify **exact match** · Blockscout |
| `PulsePool` ALPHA (execution) | Base Sepolia | `0x06eF45976A98F943370CAa3ECD997ebc3e3d0ba2` | Sourcify **exact match** · Blockscout |
| `PulsePool` BETA (witness) | Base Sepolia | `0xDa98452b24DDdA3978d5370C4cbcADf0C86a399e` | Sourcify **exact match** · Blockscout |
| `TestAsset` mUSDC | Base Sepolia | `0x20A510b083727E3b49ac2114247ffE429DB6e940` | Sourcify **exact match** · Blockscout |
| `TestAsset` mWETH | Base Sepolia | `0xb1A1bb0FA94976dc0D49e7930157471Fd218F51d` | Sourcify **exact match** · Blockscout |

Deployment transactions: reactive `0xa139c566a04f98ccf07e3228a858f4d7f87fd4e988e025c75b43b1cfee56919c`
(5,173,391 gas — Lasna's flat 100 gwei puts a `forge create` EIP-1559 envelope over the node's 1 ETH per-tx cap,
so `ops/deploy.py` sends a legacy transaction with an explicit limit). The five Base contracts are plain
`forge create`; every address is in `deployments.json`.

v1 is kept, not deleted: `docs/run5/` holds its manifest and evidence, and the dashboard still links it as the
previous deployment.

## Every outcome on v2

| # | What | Owner | Result | Transaction |
| --- | --- | --- | --- | --- |
| 1 | **`CORROBORATION_LOST(COMPARISON_STALE)`** | `0xe924…6842` | refused at delivery, **1 s** after the crash; nothing sold, rule kept | `0x23664f12f0031f4307b2bbbef9ae6e350c0224f8e16e6a6804b0a7fa59b15ed9` (Base block 67,081,739) |
| 2 | **the same rule version protected** | `0xe924…6842` | **2.00 mWETH → 4,522.99 mUSDC** @ 2,322.80, attempt **2**, 128 s after the refusal | `0x9fa9240db0e1a7eb19799761e5af9661b57ca722ea36946ec050f2c08063fad4` (Base block 67,082,400) |
| 3 | **a delivery that failed** | `0x1886…64AC` | the relayer forwarded ~72k of a 250k gas budget, `protect()` ran out of gas, the proxy emitted `CallbackFailure`, the guard emitted nothing | `0xdb39c04646b8be87b960e46a454c200067edb48abb12c0f3b337088783a13ef4` |
| 4 | **the retry, paid** | `0x1886…64AC` | **1.50 mWETH → 3,585.77 mUSDC** @ 2,442.00, attempt **2** | `0x763af787c9333ee94dd002b64ceb788f16a2b9045cd930d29fa1f05155f4d4a9` (Base block 67,089,390) |
| 5 | **a fresh operator, paid on attempt 1** | `0xb9e8…c3d8` | **1.00 mWETH → 2,354.15 mUSDC** @ 2,390.00, **1.20 s** end to end | `0xbada66fb7f087dab542251ad02083d5145c886134241f77f7c2e12617adb1a34` (Base block 67,092,972) |
| 6 | **a rule left armed** | `0x3177…D4Ed` | stop 2,380 · 2.50 mWETH · 250 bps — until row 10 spent it | arm `0x020aefecd09b5be566d2ecabc9849b80e9feca2073082b0ab1e9fb8cd049977e` |
| 7 | **a brand-new owner, refused at delivery** | `0x4cE9…C7c4` | armed at 2,460 with 1.60 mWETH; the venue crossed the stop while BETA was **364 s** quiet, and the delivered callback was refused **1 s** after the crossing | `0x5a8e12707f02b1b75f17cd220e0fb99f32b5e7cdecc35a270355e8bb4bf51e44` (Base block 67,183,959) |
| 8 | **the same owner, refused again** | `0x4cE9…C7c4` | attempt 2 refused the same way (ALPHA 2,435.76 / BETA 2,490.67); nothing sold, rule armed | `0xc7200903e99a363fd6dea327769ee015f7e513518485b55b4e289a72ecd46721` (Base block 67,189,812) |
| 9 | **the retry lands and is paid** | `0x4cE9…C7c4` | **1.60 mWETH → 3,810.56 mUSDC** @ 2,438.76, attempt **3**, **1.00 s** after the BETA quote that re-evaluated it; escrow untouched through both refusals | `0x166930e00f275a3ee0ecd01e4ca70012232c287077efcaa5c58c8490eb32089d` (Base block 67,190,979) |
| 10 | **the same log swept the armed rule** | `0x3177…D4Ed` | **2.50 mWETH → 5,667.91 mUSDC** @ 2,342.54, attempt 1 — priced against the depth the previous sale left | `0x1a0460bd1e93193cf2755821cc5c846f17caf0c111d69c11e5818469db755d63` (Base block 67,190,986) |
| 11 | **a rule left armed, again** | `0xc4B9…41bf` | stop 1,950 · 1.20 mWETH · 200 bps, armed and never fired | arm `0x10685b2d73a57ee92cd1af8217d842e00fe377340891f2358d523181cba5a814` |

Totals: **5 automatic payments, 19,941.38 mUSDC, 5 owners** (two of them wallets generated for this deployment
with no history on either chain), **4 refusals on chain**, **1 rule still armed**, all on one guard and one
reactive contract, with nothing re-deployed in between.

Rows 1–6 were the first round (2026-12-04 03:30–04:30 UTC); rows 7–11 are the closing round later the same day,
and they are the cut the demo video shows.

## The closing round, and the one thing that was not automatic

The fifth owner was armed at 2,460 while the execution venue was at 2,500 and BETA had been left quiet. A 1 mWETH
sale pushed ALPHA to 2,438.76 — through the stop, 2.2% below BETA, so the *price* was never the question. The
destination refused the delivered callback because the witness was 364 s old against `COMPARISON_TTL = 300`.

The network's Base→Lasna log delivery then stalled for about 25 minutes (Base Sepolia's relayer delivered no
`react()` to any contract in that window; the same stall would have hidden any later trade). Attempt 2 was
therefore asked for by the contract's own `poke()` — the owner-only retry path written for exactly this case, "a
lost or failed callback" — and it was refused the same way, because the witness on Base was still outside its
window. When BETA republished a dust quote, the network's relayer delivered that log itself (sender
`0x038e…6b82`) and attempt 3 sold 3,810.56 mUSDC in one second. That same reaction also walked the rule table and
paid the rule armed since the morning, priced against the depth the first sale left.

So: two of the eleven rows were requested by hand (`poke()`), one refusal and two payments were network-delivered
on their own, and the contract's own checks — corroboration freshness, the 10% band, the owner's floors, the
attempt numbering — ran unchanged in every one. `docs/RUN-V2.md` says it here rather than letting a reader
discover it from the sender address.

## The loop that matters, argued from the receipts

1. BETA's last publication was left to age to **330 s** — inside the mirror's one-hour window, outside the
   guard's five-minute one.
2. A 3 mWETH sale pushed ALPHA to 2,322.80, through the 2,400 stop. `PulseGuardReactive` mirrored it, corroborated
   it against BETA (still "fresh" to Lasna), priced the floor at 4,477.76 mUSDC and requested the callback:
   Lasna transaction `0x0e9e467b2fa28be377d27e388ec2bf030b0c5fcad13ab042af27a346c0b4d52b`.
3. The guard received it **one second later** and asked BETA again. `lastSyncAt` was 330 s old.
   `CORROBORATION_LOST(COMPARISON_STALE, ALPHA 2,322.795, BETA 2,500.00, nonce 1, attempt 1)` — no sale, escrow
   untouched, `attempts` 1 of 5.
4. A 0.02 mWETH dust trade republished BETA. After the mirror's 120 s retry cooldown the next numbered decision
   landed and sold the same rule version at 4,522.99 mUSDC.

Refusal and recovery are the same rule version, on chain, 128 s apart. That is the whole of what reviewers asked
for, demonstrated rather than asserted.

## The delivery that failed, kept in the record

Lowering the callback gas limit from 400,000 to 250,000 to save REACT looked like a rounding-error optimisation.
It was not: the relayer sized the destination transaction from that limit and forwarded about 72k gas, and
`protect()` — which now reads two venues, both timestamps and two quotes before it can decide — ran out of gas
inside the destination. The proxy caught it and emitted `CallbackFailure`; the guard produced no event at all.

`cast run 0xdb39c04646b8be87b960e46a454c200067edb48abb12c0f3b337088783a13ef4 --rpc-url https://sepolia.base.org`
prints the exact frame: `protect(...) → [OutOfGas]`. The limit was restored to 400,000 and the *next* attempt
protected the rule. The failed attempt is listed in `runs.json` as `delivery-out-of-gas` rather than quietly
dropped: an operational failure that the retry absorbed is part of the honest record of what a cross-chain
callback needs.

## What v2 does not do

- **No mainnet money.** Base mainnet ETH and Reactive mainnet REACT would be a real cost; the deployment is on
  test nets, and `ops/replay_market.py` is what answers "would this work on real prices" instead.
- **No independent third-party user.** The fresh wallet is independent of the deployer but was funded by it (gas
  only). A stranger arming a rule with their own funds is still the missing proof of adoption.
- **No new video.** `demo.mp4` walks the v1 deployment; the flow it shows is unchanged, the addresses are not.

## Reproduce

```bash
git clone https://github.com/hhddyhiid/pulseguard && cd pulseguard
forge test                                   # 167 passing
python3 ops/verify_chain.py                  # every pinned receipt, no key, bare Python 3
python3 ops/replay_market.py fetch --days 7 && python3 ops/replay_market.py run --days 7
./verify.sh                                  # the whole loop on a local chain, refusal path included
```
