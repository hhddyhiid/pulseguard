# DoraHacks submission - the text for each field

Generated from the recorded run by `ops/fill_docs.py`; regenerate instead of editing a number by hand.

## Build page

**Name**
PulseGuard - a cross-chain stop-loss that will not act on one venue's price

**Brief description (the one-line card)**
Two Base Sepolia venues feed a Reactive Lasna contract that mirrors their reserves, requires the venues to
agree before a stop can fire, computes the exact minOut floor and calls a guard that re-verifies the venue and
the user's own floors on Base Sepolia before it sells. Recorded loop: 1.00 s / 1.20 s / 0.80 s across 3 separate rules on the same deployment, measured from the two Base block headers' own timestampMs fields of each loop. Control: one venue pushed
13.7% away from the other (of its own price), through the stop and still above the owner's floor - no callback, no sale.

**Tags (as set on the Build page)**
Crypto / Web3 · DeFi · Base · Reactive

**GitHub**
https://github.com/hhddyhiid/pulseguard

**Video (direct .mp4, served as video/mp4)**
https://check.amerb.com/pulseguard/pulseguard-demo-v6.mp4

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Reactive **Lasna testnet** (chain 5318007):
`PulseGuardReactive` = 0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539

Base Sepolia (chain 84532):
`PositionGuard` = 0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4
`PulsePool` ALPHA (execution venue) = 0xF2c6455E74F1aA0B742ff26712D794736DCb4eF7
`PulsePool` BETA (corroborating venue) = 0xD36fe7b165e09842A721Ab025a9259F39F22665a
`TestAsset` mUSDC = 0xeaA65e257b6aCB9338e01FC1c4EF10D48BD52cDd
`TestAsset` mWETH = 0x3b74A00D7698e0437c0bfC62B763fBB9D5Ca16Ed

**Transaction hashes showing the full loop, from origin event to callback**

Rule v1-first-rule - stop 2,400, 2.00 mWETH, 150 bps - paid 4,522.27 mUSDC at 2,322.41 in 1.00 s:
  origin  (Base Sepolia, block 65208154): 0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291
  reactive (Lasna, block 9543237): 0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36
  callback (Base Sepolia, block 65208159): 0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786
  arm     (Base Sepolia): 0x51189d3c03d9a24a1d235060282b9c5703ed5d23ebd83cce59257c31d667b9e5

Rule v2-warm-market - stop 2,450, 1.50 mWETH, 200 bps - paid 3,585.79 mUSDC at 2,442.00 in 1.20 s:
  origin  (Base Sepolia, block 65349116): 0x60d7b06ed19f6d8710d5cb8f4d85f8bef8ac164b72b900535314d00c4d7baed2
  reactive (Lasna, block 9569251): 0x67dd7c98ee8dbfc143f338ffabfb42b6fd8433b271a5cf0369f24ca0b575d17e
  callback (Base Sepolia, block 65349122): 0xa12aa1b1f0ab3e35d4b68317d5e5aa2df062fa08757f6c22c59efa55cdd8a779
  arm     (Base Sepolia): 0x46d5add4ffeceb63fd664636a1eff73f43b50146e6beda3a958c693c1b5e930b

Rule v3-deeper-crash - stop 2,380, 2.50 mWETH, 250 bps - paid 5,738.15 mUSDC at 2,372.00 in 0.80 s:
  origin  (Base Sepolia, block 65351928): 0xba50c8410085456150bff6cf6a4f0658d535fd3018743846c418f56fe54f7b43
  reactive (Lasna, block 9569762): 0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189
  callback (Base Sepolia, block 65351932): 0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c
  arm     (Base Sepolia): 0x4e3cb21dbae91aa1258c65247523f8e194f248a5fcbabbe10327f185f436a9a9

Refusal control-single-venue - nothing sold: single-venue dislocation — VenueAnomaly on Lasna, no callback was requested
  origin  (Base Sepolia): 0x385bfee99f4014fe577ff82a40a07d83f56b50b64607a7592a64173fb9ce2646
  reactive (Lasna): 0xb1355c08fc10d8cf698576785d7c67b250a0fb8e824fc6948872bbe1db88aee7

Refusal v4-floor-refusal - nothing sold: BELOW_USER_FLOOR — nothing sold, the stop stayed armed
  origin  (Base Sepolia): 0x90349f34e44a7dd96b12de81b9aeca8b008e4e1c74aa9e70104243163c4700cb
  reactive (Lasna): 0xefdb889b88cd73dba9564510a5fc3b07a0543023c286fe5a5372fac5925dfca5
  refusal (Base Sepolia): 0x7e84d1ef5f0c009a1be3b693b5f961b900e05c455f7a15460983889912f21ac5
  cancel  (Base Sepolia): 0x6f5689db2727bfb25a25a09329cf1ae107dbd0748117e794f9537a9366db5560

**For Every Second Counts: what full-loop latency did you measure, and how?**

1.00 s / 1.20 s / 0.80 s across 3 separate rules on the same deployment, measured from the two Base block headers' own timestampMs fields of each loop. The two Base blocks are the measurement's whole basis: `ops/verify_chain.py` reads those headers
again and asserts the millisecond difference equals the recorded one. The individual hops - relay, Lasna
execution, delivery - cannot be separated from either ledger, so they are not quoted.

**Was this your first time building with Reactive? Your first smart contract?**

This was my first Reactive project, and it is also the first set of contracts I have deployed. The reactive
contract is not a relay: it mirrors reserves and rules, requires a second venue to corroborate a price,
numbers every attempt, runs a per-rule state machine with a bounded attempt budget, and refuses payloads it
cannot use.

**What was the hardest part of building with Reactive?**

Making the two chains agree, and keeping them agreeing under hostile input. Four failures that only careful
adversarial reading found, each now a test:

1. the trigger obeyed the execution venue alone whenever the second venue's quote had gone stale - the title of
   the project was not what the code did (fixed by requiring a fresh corroborating quote, and treating a quiet
   venue as an absent vote rather than consent);
2. the mirror deleted its own record of a rule the moment it *asked* Base to abandon it, so a lost request left
   Base holding the escrow while Lasna had forgotten the rule (fixed with an `Abandoning` state that waits for
   Base's own end-of-rule event, and bounded retries);
3. re-announcing a rule version reset its cooldown and could issue a second numbered request while the first
   was in flight, and a replacement version inherited the old attempt budget (fixed: same-version
   re-announcement is a no-op, a newer version starts at zero);
4. `syncRule()` let any address with no position make the shared reactive chain pay to process guard events
   (fixed: nothing is emitted for an address that never registered, and at most one re-announcement a minute).

Earlier rounds fixed a terminal event for a newer rule version being discarded, a duplicated delivery spending
the whole attempt budget, a retry path that an unpriceable rule could hold escrow behind for ever, a retry that
stamped a new time on an old quote, and one rule's scheduling failure unwinding every other rule in the same
reaction. Every fix is paired with the test that would have caught it - see `TEST_REPORT.md`.

**How did you hear about the buildathon?**

DoraHacks hackathon listing.

**Looking for teammates**

No.

## Video script

See `docs/DEMO_SCRIPT.md` (generated from the same record).
