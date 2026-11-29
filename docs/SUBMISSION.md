# Submission pack — what is ready and what is left

Everything in this folder is live on public testnets. The only thing still open is the entrant's own
act of registering and pressing **Submit Build** on DoraHacks, which the parent/guardian supervises
per DoraHacks' terms.

## Status on 2026-11-29 15:33 HKT

| Item | State | Where |
| --- | --- | --- |
| Contracts on Reactive Lasna | deployed | `PulseGuardReactive` `0x8722b89F71CAf7da7B059C205F5bBf190882EC4E` |
| Contracts on Base Sepolia | deployed | 2 venues, guard, 2 test assets — README §3 |
| Full loop (origin → reactive → callback) | executed and recorded | `evidence.json`, README §4 |
| End-to-end latency | ≈2 s (nine 200 ms Base blocks) | `evidence.json` |
| Control run (manipulated venue must not fire) | executed, `fires()` stayed 0 | `deployments.json` → `controls` |
| Tests | 72 passed / 0 failed | `forge test`, `TEST_REPORT.md` |
| Public repository | public, MIT | https://github.com/hhddyhiid/pulseguard |
| Demo video (< 3 min) | rendered from the real hashes | `demo.mp4` |
| Dashboard | static, reads public RPCs | `dashboard/index.html` |

## What the submission form asks for, and what to paste

DoraHacks → Reactive Omni Buildathon → **Submit Build** → track **Every Second Counts**.

1. **Repository link** — https://github.com/hhddyhiid/pulseguard (public, MIT, open source).
2. **Deployed contract addresses**
   - Lasna: `0x8722b89F71CAf7da7B059C205F5bBf190882EC4E`
   - Base Sepolia ALPHA: `0x60e6fD6cc2a2D40110737235E53Ca3a50cA025FB`
   - Base Sepolia BETA: `0x8E1B832aF231D24Fb9B77313974911229a82EB70`
   - Base Sepolia guard: `0x566a9f8A425B4395bf9885dD9daA5F55dB6ACe85`
   - Base Sepolia mUSDC / mWETH: `0x4933F147F652EDe344F04268a8BF2236308Db673` / `0xF2FA595E3eD1BDD170593EFcAC1F93d17BE194b0`
3. **Transaction hashes for the full loop**
   - origin: `0xdec6508a432c0d03caf59cdaf2b6809c64513e5ae267d4266d5af041b0c0abe8`
   - reactive: `0x03161791f5656e34d1e7783041e17f279db84a8b639cb8601c8b9373e77d813f`
   - callback: `0x78c305d0b29a2883379f77858496170c6bfcb9eb2954f929486fcff0475d2477`
4. **Demo video (under 3 minutes)** — `demo.mp4`.
5. **Description** — README §1–§2 (problem, why the reactive contract is not bolted on, measured latency).

## Steps that need the entrant

1. Log into the DoraHacks account — a minor account needs parental permission and direct supervision
   per DoraHacks' terms; this is a family decision.
2. Press **Register** on the hackathon page (if not already registered), then **Submit Build** with the
   items above.
3. Deadline: **2026-12-05 20:00 UTC = 2026-12-06 04:00 HKT**.

## Honest notes for whoever submits

* Everything ran on Base Sepolia with Reactive Lasna, the exact network the track asks for. The second
  venue is a second Base Sepolia pool (two DEXes quoting the same pair, which is the shape of the real
  problem); the contract supports venues on other chains through the same `addVenue(chainId, …)` call.
* The latency is the block-timestamp difference of three real transactions, at the 1-second resolution
  of those timestamps; the sub-second detail is that the reactive block shares the origin block's
  second and the callback landed nine Base blocks (≈1.8 s) later.
* The tokens are mintable test assets; there is no mainnet deployment and no real money anywhere.
* The Reactve contract's subscriptions are paid per execution: it must keep a REACT reserve. On Lasna
  the base fee is a flat 100 gwei, so a `react()` costs ~0.01–0.03 lREACT. Funding it is
  `depositTo(reactiveContract)` on the system contract (`0x8888…8888`) — a plain transfer to the
  contract raises its balance but does not settle debt, and any outstanding debt blocks execution.
  README §8 documents this because it is the one operational trap on this network.
* If asked "why not just a keeper": README §1 and §7 answer it, and `docs/ARCHITECTURE.md` has the
  failure-mode table (dead callback, stale mirror, slippage, debt) that a keeper would hide.
