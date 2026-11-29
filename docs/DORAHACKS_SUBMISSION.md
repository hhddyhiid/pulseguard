# DoraHacks submission - the text for each field

Generated from the recorded run by `ops/fill_docs.py`; regenerate instead of editing a number by hand.

## Build page

**Name**
PulseGuard - a cross-chain stop-loss that will not act on one venue's price

**Brief description (the one-line card)**
Two Base Sepolia venues feed a Reactive Lasna contract that mirrors their reserves, requires the venues to
agree before a stop can fire, computes the exact minOut floor and calls a guard that re-verifies the venue and
the user's own floors on Base Sepolia before it sells. Recorded loop: 1.00 s from the origin trade to the payment, measured from the two Base block headers' own timestampMs fields (1795958181400 -> 1795958182400, 5 blocks). Control: one venue pushed
13.4% through the stop while the other still quotes the market - no callback, no sale.

**Tags**
Reactive Network · DeFi · Base · Cross-chain · Solidity

**GitHub**
https://github.com/hhddyhiid/pulseguard

**Video (direct .mp4, served as video/mp4)**
https://check.amerb.com/pulseguard/pulseguard-demo-v4.mp4

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Reactive **Lasna testnet** (chain 5318007):
`PulseGuardReactive` = 0x59Dd132926877171388786c1D52dbaa5f2D9661C

Base Sepolia (chain 84532):
`PositionGuard` = 0x6d8B71194950dBeE26518AD5FCF754D52a3B4509
`PulsePool` ALPHA (execution venue) = 0xAd112b78A9A84d3cC288e5507E5c4F97942f079a
`PulsePool` BETA (corroborating venue) = 0xB9e932Ac5e847814954775F040062627127A9303
`TestAsset` mUSDC = 0xE98CBfc3007e6C89186517c95973b72475222c71
`TestAsset` mWETH = 0x4033C928c2D9Bd1Ffb24Add5235A9e116eeC1Cb4

**Transaction hashes showing the full loop, from origin event to callback**

Origin event (Base Sepolia, a 3 mWETH sell into ALPHA: the quote moves to
2,322.36 USDC/WETH, under the 2,400 stop):
0xcb88fbb19217e6376c669c0b866856ffef671a7acdaa46f15c45a658fdd17720
Reactive transaction (Lasna: mirrors the reserves, requires the second venue to agree, computes minOut and
requests the callback):
0x010b44517c930fd2dffb6592c374fa3e2945d1ab9bf43b2cfafbb59f09dfddfb
Callback (Base Sepolia: callback proxy -> `protect()`, the guard re-reads the venue and its floors, sells and
pays the owner):
0x9628043c17de9a9e6aa87a7abbbdf277c9a7f039a0f1a86085133bf8947ff9df

**For Every Second Counts: what full-loop latency did you measure, and how?**

1.00 s from the origin trade to the payment, measured from the two Base block headers' own timestampMs fields (1795958181400 -> 1795958182400, 5 blocks). The two Base blocks are the measurement's whole basis: `ops/verify_chain.py` reads those headers
again and asserts the millisecond difference equals the recorded one. The individual hops - relay, Lasna
execution, delivery - cannot be separated from either ledger, so they are not quoted.

**Was this your first time building with Reactive? Your first smart contract?**

First Reactive project. The reactive contract is not a relay: it mirrors reserves and rules, corroborates
prices across venues, numbers every attempt, runs a per-rule state machine with a bounded attempt budget, and
refuses payloads it cannot use.

**What was the hardest part of building with Reactive?**

Making the two chains agree, and keeping them agreeing under hostile input. Seven concrete failures were found
by running adversarial reviews against the deployed code, and each is now a test: a terminal event for a newer
rule version that the mirror discarded (so a dead rule could keep a slot and a late registration could revive
it); an attempt budget that a duplicated delivery could spend in one go; a retry path that depended on a fresh
log, so an unpriceable rule could hold a position's escrow for ever; a retry that stamped a new time on an old
quote; one rule's scheduling failure unwinding every other rule in the same reaction; a one-shot configuration
order that could permanently bind a venue on the wrong chain; and a trigger that obeyed a single venue's
dislocated price. Every fix is paired with the test that would have caught it - see `TEST_REPORT.md`.

**How did you hear about the buildathon?**

DoraHacks hackathon listing.

**Looking for teammates**

No.

## Video script

See `docs/DEMO_SCRIPT.md` (generated from the same record).
