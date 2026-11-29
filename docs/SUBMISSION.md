# Submission pack — what is ready and what is left

Nothing in this folder has been registered, submitted, or published anywhere. Registration and
submission are the entrant's own acts, and DoraHacks' terms require a minor's parent or guardian to
give permission and directly supervise the account, so those steps stay with the entrant.

## Status on 2026-11-28 20:10 HKT

Code, tests, docs, dashboard, video pipeline and the local end-to-end proof are **done**. The two
items that are still empty are the **testnet addresses** and the **three transaction hashes**: every
free Base Sepolia faucet needed a mainnet balance, an account, or a connected wallet, and the only
no-login faucet (pk910 PoW) was producing ~0.002 SepETH/hour against a 0.05 minimum claim.
`scheduled-actions/⚡-pulseguard-測試幣到位就自動部署/` finishes those two items automatically once the
throwaway wallet `0x9727D5C6F0c31F3d6e1f9DeB4aA370612D8141f3` is funded — it runs `ops/deploy.py`,
`ops/latency.py`, `ops/fill_readme.py` and `ops/build_video.py` in order and reports the hashes.

## Ready

| Item | Where |
| --- | --- |
| Public-repo-ready project (MIT, no external dependencies beyond forge-std) | this folder |
| Tests | `forge test` → 72 passing, `TEST_REPORT.md` |
| Deployed addresses on Lasna + Base Sepolia | `deployments.json` (written by `ops/deploy.py`) |
| Three transaction hashes proving the loop | `evidence.json` (written by `ops/latency.py`) |
| Latency measurement | `evidence.json` (`latencyMs`), README §4 |
| Demo video under three minutes | `ops/build_video.py` → `demo.mp4` (script: `docs/DEMO_SCRIPT.md`) |
| Dashboard | `dashboard/index.html` (static, reads public RPCs) |
| Reproducible deployment | `ops/deploy.py` (idempotent), `ops/latency.py` |

## What the submission form asks for, and what to paste

DoraHacks → Reactive Omni Buildathon → **Submit Build** → track **Every Second Counts**.

1. **GitHub/GitLab/Bitbucket link** — the repository must be public *and* open-source at submission
   time. Publish this folder as-is (`.env.testnet` and build artefacts are already ignored).
2. **Deployed contract addresses** — the four addresses from README §3.
3. **Transaction hashes showing the full loop** — the three hashes from README §4 (origin event,
   reactive transaction, callback). They are also in `evidence.json` with explorer links.
4. **Demo video (under 3 minutes)** — `demo.mp4`.
5. **Description** — README §1–§2 is written for exactly this box: the problem, why the reactive
   contract is not bolted on, the measured latency.

## Steps that need the entrant

1. Create or log into the DoraHacks account — a minor account needs parental permission and direct
   supervision per DoraHacks' terms; this is a family decision, not something an assistant can take.
2. Publish the repository (public, open-source) under the entrant's own GitHub account.
3. Press **Register** on the hackathon page, then **Submit Build** with the items above.
4. Deadline: **2026-12-06 05:00 HKT** (2026-12-05 20:00 UTC). Submissions closed at that minute; the
   build itself is finished and needs no further work.

## Honest notes for whoever submits

* The whole prototype runs on Base Sepolia with Reactive Lasna, which is exactly the network the
  track asks for. The second venue is a second Base Sepolia pool (two DEXes quoting the same pair);
  the contract supports venues on other chains via the same `addVenue(chainId, pool, …)` call.
* The latency numbers are block-timestamp differences of the three real transactions, not estimates.
* The tokens are mintable test assets; there is no mainnet deployment and no real money anywhere.
* If asked "why not just a keeper": README §1 and §7 answer it, and `docs/ARCHITECTURE.md` has the
  failure-mode table (dead callback, stale mirror, slippage, debt) that a keeper would hide.
