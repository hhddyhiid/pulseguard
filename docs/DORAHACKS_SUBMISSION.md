# DoraHacks submission - the text for each field

Generated from the recorded run by `ops/fill_docs.py`; regenerate instead of editing a number by hand.

## Build page

**Name**
PulseGuard - a cross-chain stop-loss that will not act on one venue's price

**Brief description (the one-line card)**
Two Base Sepolia venues feed a Reactive Lasna contract that mirrors their reserves, requires the venues to
agree before a stop can fire, computes the exact minOut floor and calls a guard that re-verifies the venue and
the user's own floors on Base Sepolia before it sells. Recorded loop: 1.00 s from the origin trade to the payment, measured from the two Base block headers' own timestampMs fields (1795963499600 -> 1795963500600, 5 blocks). Control: one venue pushed
13.7% away from the other (of its own price), through the stop and still above the owner's floor - no callback, no sale.

**Tags (as set on the Build page)**
Crypto / Web3 · DeFi · Base · Reactive

**GitHub**
https://github.com/hhddyhiid/pulseguard

**Video (direct .mp4, served as video/mp4)**
https://check.amerb.com/pulseguard/pulseguard-demo-v5.mp4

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

Origin event (Base Sepolia, a 3 mWETH sell into ALPHA: the quote moves to
2,322.41 USDC/WETH, under the 2,400 stop):
0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291
Reactive transaction (Lasna: mirrors the reserves, requires the second venue to agree, computes minOut and
requests the callback):
0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36
Callback (Base Sepolia: callback proxy -> `protect()`, the guard re-reads the venue and its floors, sells and
pays the owner):
0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786

**For Every Second Counts: what full-loop latency did you measure, and how?**

1.00 s from the origin trade to the payment, measured from the two Base block headers' own timestampMs fields (1795963499600 -> 1795963500600, 5 blocks). The two Base blocks are the measurement's whole basis: `ops/verify_chain.py` reads those headers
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
