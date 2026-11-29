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
`TestAsset` mWETH = 0xBBbE0902f207B5DAE0580c43578F4a8b55682F6D

**Transaction hashes showing the full loop, from origin event to callback**

Origin event (Base Sepolia, a 3 mWETH sell into ALPHA):
0xdb180701918f7acd2190cf7d4dc966c62e017ff41d79341e2c79e72410081d75
Reactive transaction (Lasna, `trigger(contract, log)` → `requestCallback`):
0x3d07cb22e4014fdb08263bc8734d99b6eb9ba6dc113a56afd753dd10b175021f
Callback (Base Sepolia, callback proxy → `protect()`, guard sells and pays the owner):
0x39593f5f1e59f99181d98b23841e9e7b9702490d62c0a285207492566b73fa20

**For Every Second Counts: what full-loop latency did you measure, and how?**

1.6 s from the origin trade to the position being protected. Measured from block timestamps of the
three transactions (origin block 65,103,220 → Lasna block 9,523,831, the same second → callback block
65,103,228), i.e. eight Base blocks at 200 ms ≈ 1.6 s, with Lasna's 1 s blocks making the reactive leg
sub-second. `ops/latency.py` re-derives the three hashes and the deltas from the chain and writes
`evidence.json`; nothing is estimated. The timestamps are whole seconds, so the honest resolution is
"same second to Reactive, about 1.6 s end to end".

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
