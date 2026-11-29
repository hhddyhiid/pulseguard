# Submission pack — what is ready and what is left

Everything in this folder is live on public testnets. The only thing still open is the entrant's own
act of registering and pressing **Submit Build** on DoraHacks, which the parent/guardian supervises
per DoraHacks' terms.

## Status on 2026-11-29 15:33 HKT

| Item | State | Where |
| --- | --- | --- |
| Contracts on Reactive Lasna | deployed | `PulseGuardReactive` `0x64e11badE4132fF383539Ea3472c0AfC6e2531aB` |
| Contracts on Base Sepolia | deployed | 2 venues, guard, 2 test assets — README §3 |
| Full loop (origin → reactive → callback) | executed and recorded | `evidence.json`, README §4 |
| End-to-end latency | 0.6 s (three 200 ms Base blocks) | `evidence.json` |
| Control run (manipulated venue must not fire) | executed, `fires()` stayed 0 | `deployments.json` → `controls` |
| Tests | 72 passed / 0 failed | `forge test`, `TEST_REPORT.md` |
| Public repository | public, MIT | https://github.com/hhddyhiid/pulseguard |
| Demo video (< 3 min) | rendered from the real hashes | `demo.mp4` |
| Dashboard | static, reads public RPCs | `dashboard/index.html` |

## What the submission form asks for, and what to paste

DoraHacks → Reactive Omni Buildathon → **Submit Build** → track **Every Second Counts**.

1. **Repository link** — https://github.com/hhddyhiid/pulseguard (public, MIT, open source).
2. **Deployed contract addresses**
   - Lasna: `0x64e11badE4132fF383539Ea3472c0AfC6e2531aB`
   - Base Sepolia ALPHA: `0x0B9D73549DCfBa123ff7F13C360687Fb5f79b8D8`
   - Base Sepolia BETA: `0x0aC07B3A2ebeBc6D8FA6429eDE6D3ceDC5D5c3a4`
   - Base Sepolia guard: `0x8361Fa3043472Eb0539cEe07cf4a4f577eA94a54`
   - Base Sepolia mUSDC / mWETH: `0x9d614AfdD75434E29bfF6cc18DFa84757416F521` / `0xBBbE0902f207B5DAE0580c43578F4a8b55682F6D`
3. **Transaction hashes for the full loop**
   - origin: `0xd16ff96420c7e2df79a419ba4cf08d2a2d89183935756139c0471ec32327e895`
   - reactive: `0x6e828f8f9b1d6287c324ac70def5d4af482cecf506363c5333d2a54ceeeca213`
   - callback: `0xe073d562395fa9f959dd68f251687bc05e3d025c9b78ccab9db3d796c5b9b372`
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
  second and the callback landed three Base blocks (≈1.8 s) later.
* The tokens are mintable test assets; there is no mainnet deployment and no real money anywhere.
* The Reactve contract's subscriptions are paid per execution: it must keep a REACT reserve. On Lasna
  the base fee is a flat 100 gwei, so a `react()` costs ~0.01–0.03 lREACT. Funding it is
  `depositTo(reactiveContract)` on the system contract (`0x8888…8888`) — a plain transfer to the
  contract raises its balance but does not settle debt, and any outstanding debt blocks execution.
  README §8 documents this because it is the one operational trap on this network.
* If asked "why not just a keeper": README §1 and §7 answer it, and `docs/ARCHITECTURE.md` has the
  failure-mode table (dead callback, stale mirror, slippage, debt) that a keeper would hide.
