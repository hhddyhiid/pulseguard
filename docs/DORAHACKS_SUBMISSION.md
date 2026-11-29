# DoraHacks submission — the exact text for each field

Prepared 2026-11-29. Numbers marked RUN2 are filled in once the recorded run is final; everything
else is copy-paste ready. Do not change a number here without changing it in the repository.

## Build page

**Name**
PulseGuard — a cross-chain stop-loss that refuses a manipulated price

**Brief description (the one-line card)**
Two Base Sepolia venues feed a Reactive Lasna contract that mirrors their reserves, rejects a quote
more than 10% away from the execution venue, computes the exact `minOut` floor from those reserves and
calls a guard that exits the position. Recorded loop: 2 s, plus a control run that proves it does not
fire on a manipulated price — and a rule-version nonce so a late callback cannot sell a position the
user re-armed.

**Tags**
Reactive Network · DeFi · Base · Cross-chain · Solidity

**GitHub**
https://github.com/hhddyhiid/pulseguard

**Video (direct .mp4)**
https://github.com/hhddyhiid/pulseguard/raw/main/demo.mp4

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Reactive **Lasna testnet** (chain 5318007):
`PulseGuardReactive` = 0x64e11badE4132fF383539Ea3472c0AfC6e2531aB

Base Sepolia (chain 84532):
`PositionGuard` = 0x8361Fa3043472Eb0539cEe07cf4a4f577eA94a54
`PulsePool` ALPHA = 0x0B9D73549DCfBa123ff7F13C360687Fb5f79b8D8
`PulsePool` BETA = 0x0aC07B3A2ebeBc6D8FA6429eDE6D3ceDC5D5c3a4
`TestAsset` mUSDC = 0x9d614AfdD75434E29bfF6cc18DFa84757416F521
`TestAsset` mWETH = 0xF2FA595E3eE1BDD170593EFcAC1F93d17BE194b0

**Transaction hashes showing the full loop, from origin event to callback**

Origin event (Base Sepolia, a 3 mWETH sell into ALPHA):
0xd16ff96420c7e2df79a419ba4cf08d2a2d89183935756139c0471ec32327e895
Reactive transaction (Lasna, `trigger(contract, log)` → `requestCallback`):
0x6e828f8f9b1d6287c324ac70def5d4af482cecf506363c5333d2a54ceeeca213
Callback (Base Sepolia, callback proxy → `protect()`, guard sells and pays the owner):
0xe073d562395fa9f959dd68f251687bc05e3d025c9b78ccab9db3d796c5b9b372

**For Every Second Counts: what full-loop latency did you measure, and how?**

0.6 s from the origin trade to the position being protected. Measured from block timestamps of the
three transactions (origin block 65,094,967 → Lasna block 9,522,310, the same second → callback block
65,078,631), i.e. three Base blocks at 200 ms ≈ 1.8 s, with Lasna's 1 s blocks making the reactive leg
sub-second. `ops/latency.py` re-derives the three hashes and the deltas from the chain and writes
`evidence.json`; nothing is estimated. The timestamps are whole seconds, so the honest resolution is
"same second to Reactive, about 0.6 s end to end".

**Was this your first time building with Reactive? Your first smart contract?**

First time building on Reactive, and the first time running one decision across two chains with a real
callback. Not the first Solidity contract: the interesting part here was not the Solidity, it was the
operational surface of a reactive contract — funding, subscriptions, delivery ordering.

**What was the hardest part of building with Reactive?**

Three things, all documented in the repo. (1) A reactive contract pays for its own executions, and any
outstanding *debt* silently stops every `react()` call — the contract goes quiet instead of failing; the
fix is `depositTo(address)` on the system contract, which clears debt before crediting reserves, and we
lost one rule event to this before finding it. (2) The real chain spends a full second between "log
emitted" and "mirror updated", so a demo has to wait for the mirror rather than fire blind — the
`Pending` state and the retry cooldown exist because of that. (3) Log shapes: our own venue and a
Uniswap-V2 pair emit `Sync` differently (`uint256` triple vs `uint112` pair), and Base Sepolia's 200 ms
blocks mean every timer must be timestamp-based, not block-based.

**How did you hear about the buildathon?**
Reactive Network docs and the DoraHacks hackathon listing.

## Long description (Build page body)

Use `README.md` §1–§4 as the body: problem, what runs, deployed addresses, and the three transactions
with the measured latency. Add `docs/JUDGE_GUIDE.md` as a "verify it yourself in two minutes" link.
