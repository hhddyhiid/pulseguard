# DoraHacks submission - the text for each field

Generated from the recorded run by `ops/fill_docs.py`; regenerate instead of editing a number by hand.

## Build page

**Name**
PulseGuard - a cross-chain stop-loss that will not act on one venue's price

**Brief description (the one-line card)**
Two Base Sepolia venues feed a Reactive Lasna contract that mirrors their reserves, requires the venues to
agree before a stop can fire, computes the exact minOut floor and calls a guard that re-verifies the venue and
the user's own floors on Base Sepolia before it sells. Recorded loop: 1.20 s / 1.00 s / 2.40 s across 5 payments from 5 separate owners on the same deployment, measured from the two Base block headers' own timestampMs fields of each loop. 4 crossings were refused with nothing sold - 3 of them because the corroborating venue had gone quiet past the guard's 300 s window - and the rule survived every refusal.

**Tags (as set on the Build page)**
Crypto / Web3 · DeFi · Base · Reactive

**GitHub**
https://github.com/hhddyhiid/pulseguard

**Video (direct .mp4, served as video/mp4)**
https://check.amerb.com/pulseguard/pulseguard-demo-v8.mp4

## Organizer questions

**Deployed contract addresses, and which network (Reactive mainnet or Lasna)?**

Reactive **Lasna testnet** (chain 5318007):
`PulseGuardReactive` = 0x07c6db8ea22714b2d5ee7fcb0eed19cc1b240cd6

Base Sepolia (chain 84532):
`PositionGuard` = 0x0a9e3Ce20C4c839e52217869fAB95D8E19Cc1330
`PulsePool` ALPHA (execution venue) = 0x06eF45976A98F943370CAa3ECD997ebc3e3d0ba2
`PulsePool` BETA (corroborating venue) = 0xDa98452b24DDdA3978d5370C4cbcADf0C86a399e
`TestAsset` mUSDC = 0x20A510b083727E3b49ac2114247ffE429DB6e940
`TestAsset` mWETH = 0xb1A1bb0FA94976dc0D49e7930157471Fd218F51d

**Transaction hashes showing the full loop, from origin event to callback**

Rule v2c-fresh-operator - stop 2,400, 1.00 mWETH, 150 bps - paid 2,354.15 mUSDC at 2,390.00 in 1.20 s:
  origin  (Base Sepolia, block 67092966): 0xcbd73e4237be182146ab527e3d1b878618b7202bd917e345f2462fcb5e9467b6
  reactive (Lasna, block 9890380): 0xd8ca260f683a6ebf38641de64489ddffd38550019915e4010cfe1ea1692fffed
  callback (Base Sepolia, block 67092972): 0xbada66fb7f087dab542251ad02083d5145c886134241f77f7c2e12617adb1a34
  arm     (Base Sepolia): 0x7a29e74c954ebb85e0eeebc2ebf85964c76eddb7cddfbfbc623c9e0ca330da99

Rule v2-deployer-attempt2 - stop 2,400, 2.00 mWETH, 150 bps - paid 4,522.99 mUSDC at 2,322.80 in 1.00 s:
  origin  (Base Sepolia, block 67082395): 0x45d0a3fef4e8ea43bb3fc5b8ea26c7d8827619d7c3d951ad95e23cfff7f07997
  reactive (Lasna, block 9888443): 0x76b0ab14c722e5487949236c5b059a757ab6b58123bfd5696b30f89ff24e08bc
  callback (Base Sepolia, block 67082400): 0x9fa9240db0e1a7eb19799761e5af9661b57ca722ea36946ec050f2c08063fad4
  arm     (Base Sepolia): 0x7a29e74c954ebb85e0eeebc2ebf85964c76eddb7cddfbfbc623c9e0ca330da99

Rule v2a-retry-after-delivery-failure - stop 2,400, 1.50 mWETH, 150 bps - paid 3,585.77 mUSDC at 2,442.00 in 600.00 s:
  origin  (Base Sepolia, block 67086389): 0x32ca404759e77827d498f9d5f852ca85e897e1e0dc16da795d8dff9c17cb4c3a
  reactive (Lasna, block 9889724): 0x64ba13c9b1e62538d866465d9734e18f3ccc4adf0eb8b08aed0159418d4e75b5
  callback (Base Sepolia, block 67089390): 0x763af787c9333ee94dd002b64ceb788f16a2b9045cd930d29fa1f05155f4d4a9
  arm     (Base Sepolia): 0x7a29e74c954ebb85e0eeebc2ebf85964c76eddb7cddfbfbc623c9e0ca330da99

Rule v2d-new-owner-attempt3 - stop 2,460, 1.60 mWETH, 120 bps - paid 3,810.56 mUSDC at 2,438.76 in 1.00 s:
  origin  (Base Sepolia, block 67190974): 0xfc4ecf432bf57f347b8ca30dc303618df4da32bd1317afc41e64bad237db008a
  reactive (Lasna, block 9908167): 0x41001769f93d2351797a68be643b44dd3b5f999d17a7970df44602dc9bec5e88
  callback (Base Sepolia, block 67190979): 0x166930e00f275a3ee0ecd01e4ca70012232c287077efcaa5c58c8490eb32089d
  arm     (Base Sepolia): 0xf25703301d756b7e0d0b53d3a91673d9efd048b2dd61a996cb45b5dd4eba8105

Rule v2b-armed-rule-swept-in - stop 2,380, 2.50 mWETH, 250 bps - paid 5,667.91 mUSDC at 2,342.54 in 2.40 s:
  origin  (Base Sepolia, block 67190974): 0xfc4ecf432bf57f347b8ca30dc303618df4da32bd1317afc41e64bad237db008a
  reactive (Lasna, block 9908167): 0x41001769f93d2351797a68be643b44dd3b5f999d17a7970df44602dc9bec5e88
  callback (Base Sepolia, block 67190986): 0x1a0460bd1e93193cf2755821cc5c846f17caf0c111d69c11e5818469db755d63
  arm     (Base Sepolia): 0x020aefecd09b5be566d2ecabc9849b80e9feca2073082b0ab1e9fb8cd049977e

Refusal corroboration-lost - nothing sold: the witness went quiet between the decision and the delivery
  origin  (Base Sepolia): 0xe72c6f8ce59d92a672278397b06b88685bb9c0f97fd1a291b03fb60890cb4d8c
  reactive (Lasna): 0x0e9e467b2fa28be377d27e388ec2bf030b0c5fcad13ab042af27a346c0b4d52b
  refusal (Base Sepolia): 0x23664f12f0031f4307b2bbbef9ae6e350c0224f8e16e6a6804b0a7fa59b15ed9

Refusal delivery-out-of-gas - nothing sold: the relayer's gas budget was too small for the destination work
  origin  (Base Sepolia): 0x32ca404759e77827d498f9d5f852ca85e897e1e0dc16da795d8dff9c17cb4c3a
  reactive (Lasna): 0xa207699fa03087fa30b4d1647e226e430b8197d281b8b47ee3c69ccd7d3b0a63
  refusal (Base Sepolia): 0xdb39c04646b8be87b960e46a454c200067edb48abb12c0f3b337088783a13ef4

Refusal corroboration-lost-new-owner-1 - nothing sold: the witness had been quiet for 364 s when the callback landed
  origin  (Base Sepolia): 0x147eecd7cd91b2eef40547892f972878d240abfb48fd2b2954679d9a3816ddd5
  reactive (Lasna): 0x88ef274845a838ecfafec1e722acc578a8aa356b62f5ffa77a081068895459c6
  refusal (Base Sepolia): 0x5a8e12707f02b1b75f17cd220e0fb99f32b5e7cdecc35a270355e8bb4bf51e44

Refusal corroboration-lost-new-owner-2 - nothing sold: the same refusal on the next numbered attempt
  origin  (Base Sepolia): None
  reactive (Lasna): 0xbe9a97d2474b806c3a5e7e2c484fba250b63f6391fff808e34163ed91748ba22
  refusal (Base Sepolia): 0xc7200903e99a363fd6dea327769ee015f7e513518485b55b4e289a72ecd46721

**For Every Second Counts: what full-loop latency did you measure, and how?**

1.20 s / 1.00 s / 2.40 s across 5 payments from 5 separate owners on the same deployment, measured from the two Base block headers' own timestampMs fields of each loop. 4 crossings were refused with nothing sold - 3 of them because the corroborating venue had gone quiet past the guard's 300 s window - and the rule survived every refusal. The two Base blocks are the measurement's whole basis: `ops/verify_chain.py` reads those headers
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
