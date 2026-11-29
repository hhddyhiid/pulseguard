# DoraHacks submission — the exact text for each field

Generated from the recorded run by `ops/fill_docs.py`. Do not edit a number here without changing the
record it comes from.

## Build page

**Name**
PulseGuard — a cross-chain stop-loss that refuses a manipulated price

**Brief description (the one-line card)**
Two Base Sepolia venues feed a Reactive Lasna contract that mirrors their reserves, prices the execution
venue, computes the exact minOut floor from those reserves and calls a guard that re-verifies the venue on
Base Sepolia before it sells. Recorded loop: 1.20 s end to end, plus a control
run that dumps 5 mWETH into the second venue (11.2% away, below the stop) and fires
nothing.

**Tags**
Reactive Network · DeFi · Base · Cross-chain · Solidity

**GitHub**
https://github.com/hhddyhiid/pulseguard

**Video (direct .mp4, served as video/mp4)**
https://check.amerb.com/pulseguard/pulseguard-demo-v3.mp4

(The same file also sits in the repository at `demo.mp4`; the DoraHacks form rejected the GitHub raw URL,
which GitHub serves as `application/octet-stream`, so the hosted copy is the one submitted.)

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Reactive **Lasna testnet** (chain 5318007):
`PulseGuardReactive` = 0x9189e59810b25ec585578f44dff5f11194fb646e

Base Sepolia (chain 84532):
`PositionGuard` = 0xA0922158ae46b6EEa013885f4ed41Bb1F6860325
`PulsePool` ALPHA (execution venue) = 0xDfB5Ae44a180b199Ac26CfE3D4646db048423889
`PulsePool` BETA (second venue) = 0x4C9eb4A7c51e6B981C344cb36fc0f3A3100c117F
`TestAsset` mUSDC = 0x1B994732791cCbD05FAfb051DA3656c41e103292
`TestAsset` mWETH = 0x82456e4B428faC804c368cfcCCbeb558e2abf632

**Transaction hashes showing the full loop, from origin event to callback**

Origin event (Base Sepolia, a 3 mWETH sell into ALPHA):
0xb896c0cefbc9de67419d08a89f468e7093b8ee21ee71d98dd786fe021b1e5e20
Reactive transaction (Lasna, `trigger(contract, log)` → `requestCallback`):
0xadc5ac244919c3c8393a505fd3fa7386224ec68857a3f7f349a2b9e5a0bc3996
Callback (Base Sepolia, callback proxy → `protect()`, the guard sells and pays the owner):
0x6f89b71637edef49caea0a5c8dbd0878504fb93b300acd221817413bb10c309c

**For Every Second Counts: what full-loop latency did you measure, and how?**

1.20 s from the origin trade to the payment, measured the one way that is
defensible on two chains: Base Sepolia block distance (6 blocks × 200 ms), cross-checked by the block-level millisecond timestamps of those two blocks (1200 ms apart).
The split is quoted at each chain's own block granularity — Base 200 ms, Lasna 1 s — so the halves do not
add up and are not meant to: origin → reactive falls inside one second
(0 s of clock skew between the two chains' block stamps) and the reactive leg
to the callback is 2 s at Lasna's second resolution.
`ops/latency.py` re-derives all three hashes from the chain — the Lasna transaction by the origin hash embedded
in its payload, the callback by the user and minOut in the guard's `RuleProtected` event — and writes
`evidence.json`; nothing in the figures is copied from notes.

**Was this your first time building with Reactive? Your first smart contract?**

First Reactive project. The reactive contract is not a relay: it mirrors reserves and rules, prices the venue,
computes the floor, runs a per-rule state machine and refuses payloads it cannot use.

**What was the hardest part of building with Reactive?**

Making the two chains agree. The first version let a callback queued for one rule version settle a rule the
user had re-armed, and it let a manipulated second venue decide a sale the guard then refused — in both cases
Base Sepolia and Lasna ended up with different beliefs about the same position. The fix was to put the version
in every event, measure a decision's age from the trigger rather than the order, judge the stop at the venue
that will fill it, and let the guard re-verify everything it can see on its own chain. `test/Integration.t.sol`
now runs both real contracts and lets their own events be the only channel.

**How did you hear about the buildathon?**

DoraHacks hackathon listing.

**Looking for teammates**

No.

## Video script

See `docs/DEMO_SCRIPT.md` (generated from the same record).
