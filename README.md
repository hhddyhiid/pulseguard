# PulseGuard — a cross-chain stop-loss that will not act on a single venue's price

[![tests](https://img.shields.io/badge/tests-159%20passing%20%C2%B7%20220%2F220%20mutants-2bd4a4)](#3-deployed-addresses)
[![CI](https://github.com/hhddyhiid/pulseguard/actions/workflows/pulseguard-test.yml/badge.svg)](https://github.com/hhddyhiid/pulseguard/actions/workflows/pulseguard-test.yml)
[![Sourcify](https://img.shields.io/badge/Sourcify-5%2F5%20deployed%20contracts-2bd4a4)](#3-deployed-addresses)
[![record](https://img.shields.io/badge/record-4%20payments%20%C2%B7%206%20rules-6ee7ff)](https://check.amerb.com/pulseguard/dashboard/)
[![licence](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

**Reactive Omni Buildathon · track: Every Second Counts · Base Sepolia ⇄ Reactive Lasna**

A stop-loss is a promise about *time*, and every version of it today is somebody's bot: a keeper you pay, a
server that holds your key, or a network that cannot see the chain where the price is actually formed.
PulseGuard moves the promise on-chain. Two price venues on Base Sepolia publish their reserves in their own
swap logs; a reactive contract on Lasna mirrors both venues and the user's armed rules, and when the venue the
position will be sold into prints through the stop, it computes the exact exit floor from reserves it mirrored
itself and asks a guard on Base Sepolia to sell.

The part that makes it more than a trigger is that **the chain holding the money does not trust the chain that
made the decision**, and **neither chain trusts a single venue's quote**:

* **Lasna decides, Base verifies.** `protect()` re-reads the venue's own reserves on Base Sepolia and refuses
  to sell unless the venue itself is at or below the user's stop *right now*, and unless the fill would clear
  both the user's slippage tolerance and an absolute floor the user set. A wrong (or compromised) reactive
  answer can waste gas or withhold a sale; it cannot sell a position whose stop was never crossed, and cannot
  sell below the price the user wrote down.
* **A sale needs a corroborated price, and corroboration is a quorum.** The trigger is the execution venue's
  own quote crossing the stop, and it only counts while **at least one other venue publishes a fresh quote of
  its own inside 10%**. Corroboration is a *band, not a second crossing*: the other venue does not have to be
  under the stop too - it has to show that the execution venue's price is still a market price rather than a
  number somebody pushed alone. A venue that has gone quiet is an absent vote, not consent, so a stale, absent
  or unpriceable second quote stops the sale; a fresh quote further than 10% away is reported as
  `VenueAnomaly` and blocks it the same way. Put the two together and a single pool pushed away from the market
  produces no callback at all - the recorded control run is exactly that - while a crossing both venues still
  agree on is what fires, which is the recorded payment.
* **One decision, one attempt.** Every callback carries a rule version, a monotonically increasing attempt id
  and the time the venue published the price it was computed from. Re-delivering the same decision - by a
  retrying proxy, a replay, or a bug - changes nothing and spends none of the user's five attempts, and a
  payload whose decision or price is already too old is discarded before its attempt number is even recorded.
* **A refusal does not take the protection away; a lost callback cannot hide.** A market refusal (the venue
  recovered, the fill would be under the user's floor) leaves the rule armed for the next crossing, after a
  cooldown so a broken pool cannot burn the whole budget in one second. A callback that produces no answer at
  all is retried; when a rule has spent its five attempts the mirror asks the guard to end it (`abandon`), and
  **keeps its own record until the guard's own end-of-rule event confirms it** - asking is not the same as
  being acknowledged, and a mirror that forgets a rule Base still holds is the deadlock this design exists to
  avoid. The user's `cancelRule()` on Base does not depend on that channel at all.
* **Late events cannot resurrect, evict or re-arm.** Every end-of-rule event names its version; a version
  newer than the one the mirror tracks is adopted and frees the slot, a version it has seen end cannot come
  back, and a re-announcement of the version it is already tracking changes nothing at all.

> In a hurry? [`docs/JUDGE_GUIDE.md`](docs/JUDGE_GUIDE.md) walks the three transactions in two minutes.
> Before trusting the badge? [`docs/SECURITY.md`](docs/SECURITY.md) lists every attack the design answers, the test
> and mutant that proves it, and the limits that remain.

## Judge it in three steps (under four minutes)

| | Step | What to open or run | What you should see |
| --- | --- | --- | --- |
| **1** | **The code at the address is this code** | [PositionGuard on Sourcify](https://repo.sourcify.dev/84532/0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4) · [the reactive contract](https://repo.sourcify.dev/5318007/0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539) · [all five, §3](#3-deployed-addresses) | 5 of 5 deployed contracts verified on 2026-12-03 — 3 exact matches (creation and runtime, metadata included) and 2 bytecode matches for the two test tokens; the address, the compiler settings and the source on one page |
| **2** | **Every rule is proved twice: by a test, then by breaking the code** | `git clone https://github.com/hhddyhiid/pulseguard && cd pulseguard`<br>`forge test -vv`<br>`python3 script/mutants.py` | **159 tests pass** (directed, 7 fuzzed properties, 5 handler-based invariants) and **220 single-point mutants, 220 killed, 0 survived** across six operators, one decision per mutant. A survivor, a skip or a compile error makes the script exit non-zero, and the CI badge above runs exactly these two commands |
| **3** | **The decision itself is interactive** | <https://check.amerb.com/pulseguard/dashboard/#sandbox> | §04 of the dashboard: drag the execution venue's price between 1,700 and 2,700 mUSDC/WETH. At or below the stop while the corroborating venue's quote is inside 10%, the sale is admitted; above the stop there is nothing to protect; outside the band — or with no fresh second quote at all — the quorum refuses (`VenueAnomaly` / `VenueUncorroborated`) instead of selling |

## Where each criterion is evidenced

| Criterion | What is on this deployment, and where to check it |
| --- | --- |
| **Execution** | **4 automatic payments** (4,522.27 + 3,585.79 + 5,738.15 + 2,894.30 = **16,740.50 mUSDC**) from **4 separate owners**, and **2 on-chain refusals**, each with its origin trade, its Lasna decision and its Base outcome linked in §4. The last payment was armed by a wallet created for this run with no relation to the deployer. The hosted dashboard replays each one step by step; the 114-second cut walks the fastest. |
| **Integration** | The reactive contract does the work no ordinary app can: it mirrors the venues' own `Swap`/`Sync` logs, requires a second venue's fresh quote inside 10%, computes the fill floor from reserves it read itself, numbers the attempt and requests the callback. There is no keeper, no oracle and no backend; remove Lasna and no sale happens. |
| **Usefulness** | A position leaves **0.80–1.20 s** after the venue prints through the stop, at or above the owner's slippage tolerance and absolute floor; a single venue pushed away from the market produces **no callback at all**. The same rule, replayed over **7 days of real Base mainnet WETH/USDC swaps** (162,553 swaps from two independent pools, [`docs/REPLAY.md`](docs/REPLAY.md)), exits a 2% stop 5.95 points better than holding through the window and never had to veto a real crossing. That is a stop-loss a real user could leave armed, not a demo that fires on anything. |
| **Craft** | **159 tests** (`forge test`: directed, fuzzed and invariant), **220 of 220 single-point mutants killed** (`script/mutants.py`, six operators, catalogue in `docs/MUTANTS.md`), `ops/verify_chain.py` (bare Python 3, every pinned receipt and the control's counterfactual), `ops/replay_market.py` (real mainnet prices through the same constants), `ops/cost.py` (gas from each receipt), a replayable dashboard generated from the same record, and documentation that states what the audit does not cover. |

```
Base Sepolia (200 ms blocks)         Reactive Lasna (1 s, instant finality)   Base Sepolia
────────────────────────────         ─────────────────────────────────────   ─────────────────
ALPHA pool: someone sells WETH       PulseGuardReactive                     PositionGuard
  → Swap/Sync logs          ─log─▶  mirrors reserves from every venue, ──▶   protect()
  → price falls through the stop     prices the execution venue,             re-reads the venue,
BETA pool: second venue     ─log─▶  requires another venue to agree,        checks the user's own
                                     computes minOut, numbers the attempt     floors, sells, pays
```

<!-- run:status:begin -->
## Status — the recorded runs on this deployment (6 rules, 6 crossings)

| | |
| --- | --- |
| Deployment | `0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539` (Reactive Lasna) ⇄ `0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4` (Base Sepolia); every address is in §3 |
| Rules armed on it | **6 rules across 5 accounts** — stops 2,400 / 2,450 / 2,380 / 2,470 mUSDC/WETH, tolerances 150 / 200 / 250 / 180 bps, plus one rule armed right now at 1,900 by the same operator after being paid. The guard keeps one live rule per account, so this is 5 separate accounts, not one rule armed 4 times; the mirror and the guard are the same pair throughout and nothing was re-deployed |
| Automatic payments | **4** — 4,522.27 mUSDC · 3,585.79 mUSDC · 5,738.15 mUSDC · 2,894.30 mUSDC, **16,740.50 mUSDC in total**, each paid to its own owner |
| End-to-end latency | **1.00 s / 1.20 s / 0.80 s / 1.00 s** from the origin trade to the payment (Base block-header `timestampMs`, origin block → callback block) |
| Refusals | **2** — control-single-venue · v4-floor-refusal; nothing was sold in either, and both are on chain |
| Tests | **159 passing** / 0 failing (`forge test`), including the adversarial ones |
<!-- run:status:end -->

The same loop was measured on the two earlier deployments too: six Base blocks, **1.20 s** (`docs/run4/`'s
predecessor, `docs/run3/`) and five blocks, **1.00 s** (`docs/run4/`). Six automatic payments across three
deployments - 1.20 s, 1.00 s, then 1.00 s, 1.20 s, 0.80 s and 1.00 s on this one - and the oldest deployment
needed no owner retry once its callback gas limit was 400,000. This deployment is the first one whose corroboration rule
is a real quorum (see §6), the first whose control was built so that the guard's own floors would have allowed
the fill it refused, and the first that carries a refusal the guard itself issued (`BELOW_USER_FLOOR`) instead
of a crossing that was never acted on.

<!-- run:outcomes:begin -->
### Every outcome on this deployment

Judge-facing history, because a headline number is only worth what its deployment's record is worth. 5
accounts armed 6 different rules against one guard and one reactive contract; 4 crossings were
paid automatically and 2 were refused on chain without selling anything, and one further rule is still
armed. Nothing here is a re-deployment dressed up as a repeat.

| Rule | Account | Stop | Size (mWETH) | Tolerance | Crossing | Origin · Base Sepolia | Decision · Lasna | Payment · Base Sepolia |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| v1-first-rule | `0xe924…6842` | 2,400 | 2.00 | 150 bps | **paid 4,522.27 mUSDC** at 2,322.41, 1.00 s | [`0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291`](https://base-sepolia.blockscout.com/tx/0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291) | [`0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36`](https://lasna.reactscan.net/tx/0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36) | [`0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786`](https://base-sepolia.blockscout.com/tx/0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786) |
| v2-warm-market | `0x2546…0640` | 2,450 | 1.50 | 200 bps | **paid 3,585.79 mUSDC** at 2,442.00, 1.20 s | [`0x60d7b06ed19f6d8710d5cb8f4d85f8bef8ac164b72b900535314d00c4d7baed2`](https://base-sepolia.blockscout.com/tx/0x60d7b06ed19f6d8710d5cb8f4d85f8bef8ac164b72b900535314d00c4d7baed2) | [`0x67dd7c98ee8dbfc143f338ffabfb42b6fd8433b271a5cf0369f24ca0b575d17e`](https://lasna.reactscan.net/tx/0x67dd7c98ee8dbfc143f338ffabfb42b6fd8433b271a5cf0369f24ca0b575d17e) | [`0xa12aa1b1f0ab3e35d4b68317d5e5aa2df062fa08757f6c22c59efa55cdd8a779`](https://base-sepolia.blockscout.com/tx/0xa12aa1b1f0ab3e35d4b68317d5e5aa2df062fa08757f6c22c59efa55cdd8a779) |
| v3-deeper-crash | `0x99b4…07f5` | 2,380 | 2.50 | 250 bps | **paid 5,738.15 mUSDC** at 2,372.00, 0.80 s | [`0xba50c8410085456150bff6cf6a4f0658d535fd3018743846c418f56fe54f7b43`](https://base-sepolia.blockscout.com/tx/0xba50c8410085456150bff6cf6a4f0658d535fd3018743846c418f56fe54f7b43) | [`0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189`](https://lasna.reactscan.net/tx/0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189) | [`0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c`](https://base-sepolia.blockscout.com/tx/0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c) |
| v5-fresh-operator | `0xcdcd…00e3` | 2,470 | 1.20 | 180 bps | **paid 2,894.30 mUSDC** at 2,455.00, 1.00 s | [`0x5795d05acf956f66bbaf6144e934e17060a385a2b2b0f1bad47b39c78c5b748a`](https://base-sepolia.blockscout.com/tx/0x5795d05acf956f66bbaf6144e934e17060a385a2b2b0f1bad47b39c78c5b748a) | [`0x76deaca53a73a02cb2535a49d2910349b8826a35d11c59fee3644959cede4d85`](https://lasna.reactscan.net/tx/0x76deaca53a73a02cb2535a49d2910349b8826a35d11c59fee3644959cede4d85) | [`0x96d97cafb810abdbdfa20905c9648e62c462b14bd79f361afc40b1b122a255e2`](https://base-sepolia.blockscout.com/tx/0x96d97cafb810abdbdfa20905c9648e62c462b14bd79f361afc40b1b122a255e2) |
| control-single-venue | `0xe924…6842` | — | — | — | **refused** — the execution venue was pushed out of the corroboration band; nothing sold | [`0x385bfee99f4014fe577ff82a40a07d83f56b50b64607a7592a64173fb9ce2646`](https://base-sepolia.blockscout.com/tx/0x385bfee99f4014fe577ff82a40a07d83f56b50b64607a7592a64173fb9ce2646) | [`0xb1355c08fc10d8cf698576785d7c67b250a0fb8e824fc6948872bbe1db88aee7`](https://lasna.reactscan.net/tx/0xb1355c08fc10d8cf698576785d7c67b250a0fb8e824fc6948872bbe1db88aee7) | — |
| v4-floor-refusal | `0x8aB7…4AA1` | 2,400 | 2.50 | 250 bps | **refused** — BELOW_USER_FLOOR; nothing sold | [`0x90349f34e44a7dd96b12de81b9aeca8b008e4e1c74aa9e70104243163c4700cb`](https://base-sepolia.blockscout.com/tx/0x90349f34e44a7dd96b12de81b9aeca8b008e4e1c74aa9e70104243163c4700cb) | [`0xefdb889b88cd73dba9564510a5fc3b07a0543023c286fe5a5372fac5925dfca5`](https://lasna.reactscan.net/tx/0xefdb889b88cd73dba9564510a5fc3b07a0543023c286fe5a5372fac5925dfca5) | [`0x7e84d1ef5f0c009a1be3b693b5f961b900e05c455f7a15460983889912f21ac5`](https://base-sepolia.blockscout.com/tx/0x7e84d1ef5f0c009a1be3b693b5f961b900e05c455f7a15460983889912f21ac5) |

The two refusals are the design's two different ways of saying no, and they are deliberately not the same
event. The **control** crossing is withheld *before* any callback: the execution venue is pushed out of the
corroboration band, so the mirror reports `VenueAnomaly` and asks Base for nothing - a single venue's price is
not a market. The **v4** crossing does reach the guard, and the guard refuses it itself (`BELOW_USER_FLOOR`):
the venue genuinely crashed, but it pays less than the floor that rule's owner wrote down, so nothing is sold,
the stop stays armed, and its owner cancels it afterwards. `ops/run_record.py` re-reads every hash above from
the node and checks the event each row rests on before this table is printed.
<!-- run:outcomes:end -->

### The same rule against real prices (7 days of Base mainnet)

A test-net price is a test-net price. The next question — would the rule survive a real market? — is answered
with data nobody made up: [`ops/replay_market.py`](ops/replay_market.py) reads **every `Swap` of two independent
Base mainnet WETH/USDC pools** (162,553 and 44,725 swaps in the 7 days to 2026-12-03), turns each into that
pool's own post-trade price from its `sqrtPriceX96`, and runs the deployed rule with the contracts' own
constants read out of the source. Full output and method: [`docs/REPLAY.md`](docs/REPLAY.md).

| Stop below the window's open | Exit | Lowest after the exit | Market over the window | Stop vs holding |
| ---: | ---: | ---: | ---: | ---: |
| 2.0% | 1,664.00 | −14.97% | 1,415 – 1,751 | **+5.95 pts** |
| 3.0% | 1,646.00 | −14.04% | 1,415 – 1,751 | +4.89 pts |
| 5.0% | 1,612.00 | −12.23% | 1,415 – 1,751 | +2.89 pts |

Across all 162,553 checks the two real venues were never more than **3.29%** apart and no swap fell outside the
10% band (36 had no fresh second quote). On two deep pools the quorum costs nothing; its value is the thin-pool
case the control run records, where one venue was pushed 13.66% away and the guard asked for nothing.

### What a protection costs

Every figure is `gasUsed` × `effectiveGasPrice` from the receipt of a transaction this deployment sent
([`docs/COST.md`](docs/COST.md), [`ops/cost.py`](ops/cost.py)):

| | Gas | Cost |
| --- | ---: | --- |
| Arming a rule (Base Sepolia) | 197,929 | 0.0000012 ETH at the 0.006 gwei these receipts paid |
| The protection callback (Base Sepolia) | 207,733 | same order; **0.31% of a 2 mWETH position** at a hypothetical 30 gwei |
| The decision (Reactive Lasna) | 250,492 | 0.025 lREACT, billed to the contract's reserve |
| Keeper · oracle · server | — | none |

### The three timestamps behind each payment — and the one leg that is not measurable

Every figure is read from the block headers themselves, not from an explorer page, and `ops/latency.py`
re-derives each leg by content (the Lasna transaction must embed the origin hash; the Base transaction must
carry the exact `protect(...)` payload Lasna asked for).

| Rule | Origin · Base Sepolia | Origin published (HKT) | Decision · Lasna | Lasna block time (HKT) | Payment · Base Sepolia | Payment published (HKT) | Origin → payment |
| --- | --- | --- | --- | --- | --- | --- | --- |
| v1-first-rule | block 65,208,154 · [`0x26f6…e291`](https://base-sepolia.blockscout.com/tx/0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291) | 2026-11-29 22:44:59.600 | block 9,543,237 · [`0x3d80…1b36`](https://lasna.reactscan.net/tx/0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36) | 22:44:58 | block 65,208,159 · [`0xfd7e…f786`](https://base-sepolia.blockscout.com/tx/0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786) | 22:45:00.600 | **1,000 ms** (5 blocks × 200 ms) |
| v2-warm-market | block 65,349,116 · [`0x60d7…aed2`](https://base-sepolia.blockscout.com/tx/0x60d7b06ed19f6d8710d5cb8f4d85f8bef8ac164b72b900535314d00c4d7baed2) | 2026-11-30 06:34:52.000 | block 9,569,251 · [`0x67dd…d17e`](https://lasna.reactscan.net/tx/0x67dd7c98ee8dbfc143f338ffabfb42b6fd8433b271a5cf0369f24ca0b575d17e) | 06:34:51 | block 65,349,122 · [`0xa12a…a779`](https://base-sepolia.blockscout.com/tx/0xa12aa1b1f0ab3e35d4b68317d5e5aa2df062fa08757f6c22c59efa55cdd8a779) | 06:34:53.200 | **1,200 ms** (6 blocks × 200 ms) |
| v3-deeper-crash | block 65,351,928 · [`0xba50…7b43`](https://base-sepolia.blockscout.com/tx/0xba50c8410085456150bff6cf6a4f0658d535fd3018743846c418f56fe54f7b43) | 2026-11-30 06:44:14.400 | block 9,569,762 · [`0xf873…d189`](https://lasna.reactscan.net/tx/0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189) | 06:44:13 | block 65,351,932 · [`0x20d1…f04c`](https://base-sepolia.blockscout.com/tx/0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c) | 06:44:15.200 | **800 ms** (4 blocks × 200 ms) |

**What the middle column is, and what it is not.** The origin and payment times are the two Base Sepolia block
headers' own `timestampMs` fields; the difference between them — 1,000 / 1,200 / 800 ms — is the only interval
this project claims, and the block distance (5 / 6 / 4 blocks at 200 ms) is recorded beside it as an independent
check. The Lasna column is that block's own header time, printed as the chain recorded it: it is second-granular
and it runs 1.0–1.6 s *behind* Base's clock, which is exactly why the relay leg (origin block → Lasna execution)
and the delivery leg (Lasna decision → payment block) are **not** subtracted here. Any per-hop figure derived
from these three stamps would be a story about clock skew, not about speed. The claim stays at what two
independent ledgers can prove: the position left 0.80–1.20 s after the venue published the price that crossed
the stop.

A chronological index of every deployment this repository has made — and how each interval was measured — is in
[`docs/RECORD.md`](docs/RECORD.md).

The history behind that table is the guard's own event log on Base Sepolia
([`PositionGuard` events](https://base-sepolia.blockscout.com/address/0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4?tab=logs))
and the reactive contract's log on Lasna
([`PulseGuardReactive` events](https://lasna.reactscan.net/address/0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539)):
`RuleRegistered` → `RuleProtected` is the whole life of a rule that fires; the two refusals in the table add
`RuleAttemptRefused` and `RuleCancelled`, and the control's `VenueAnomaly` sits on Lasna. Those are exactly the
events that should appear, and nothing else does.

### What went wrong during this run (and is in the record)

Between the control reaction and the origin trade the reactive contract's REACT reserve ran out: its debt at the
system contract went from 0 to **0.0129 lREACT**, and the network stops calling `react()` while a contract is in
debt. The owner's `depositTo(reactive)` of 0.25 lREACT
(`0x34cd950df19b075c1962fbc2a74c2faf0dcf88d27f51c3384952a048d2ecb378`) cleared it, and the run continued. Two
consequences are visible and stated here rather than hidden:

* the ALPHA restoration log was emitted while the mirror was in debt, so the mirror never applied it. The origin
  trade's own log carries the full post-trade reserves (2,322.41), so the decision that follows is
  well-founded on that log alone - but the mirror did not see the restored 2,499.53 in between;
* the deployment was seeded with 0.10 lREACT, which the control run alone was enough to exhaust. The same loop
  needs about 0.25 more: every log the network delivers is billed, and ordinary pool activity is enough to spend
  a shared balance.

This is an operational cost of Reactive, not a hidden retry: no owner transaction touches any rule after its
trade, and the payment above is the first protection callback in the record. A re-run would deposit before the
control, which is what `ops/deploy.py fund` is for.

The two rules recorded on 2026-11-30 ran into the same cost and are stated the same way: the second one exhausted
the 0.1698 lREACT the contract held (leaving 0.0136 lREACT of debt, which stops `react()` on the network), so the
contract was topped up twice - 0.06 lREACT from the deployment wallet and 0.42 lREACT bought through the official
faucet at 1 ETH → 100 lREACT. A full loop costs about 0.10–0.15 lREACT because every log the venue emits is
delivered and billed, and each protected rule needs a registration log, the venue's own `Swap`/`Sync` pair, the
decision and the guard's answer. That is the honest price of keeping the decisions on a shared reactive chain.

Every hash below is on a public explorer, and `ops/latency.py` re-derives the three of them from the chain: it
finds the Lasna transaction by the origin hash embedded in its payload, and the callback by the exact
`protect(...)` payload Lasna asked for (user, `minOut`, trigger price, rule nonce, attempt id, observation
time, decision time) plus the guard's own `RuleProtected` event. `ops/verify_chain.py` re-checks the recorded
numbers against the pinned receipts by hash, with no discovery window, and exits non-zero if any check in that
script disagrees. Its scope is stated at the top of the file and in §5: it audits the three transactions and
the control, not the deployment's whole history.

## 1. The problem

A price can recover between a stop trigger and its callback, and a price can be moved on purpose. Both are
measured here: the recorded run sells into a venue that is genuinely under the stop, and the control run shows
what happens when one pool is pushed down while the other still quotes the market - nothing does. Keeping that
promise today means trusting a middleman: a keeper network (paid, and it can be down, censored or
front-run), a bot on a VPS (it holds your key), or an automation network that only sees one chain. Reactive Omni
changes the shape of the problem - reactive contracts read another chain's logs and act inside the same
second - and PulseGuard is the natural use of that: **the signal comes from a venue, the money sits in a vault,
the brain is on another chain, and every side checks what it can see.**

## 2. What runs

| Contract | Chain | Job |
| --- | --- | --- |
| `PulsePool` **ALPHA** | Base Sepolia | The execution venue: a constant-product pool (x·y=k, 30 bps) that emits `Swap` with the post-trade reserves and `Sync` on every reserve change. The price feed, with no oracle to trust. |
| `PulsePool` **BETA** | Base Sepolia | A second venue for the same pair - the corroborating quote, and the venue the control run leaves alone while ALPHA is pushed away from it. |
| `PositionGuard` | Base Sepolia | Holds the user's escrowed WETH and the authoritative stop rule. Executes `protect()` only after its own verification, then reports `RuleProtected` / `RuleFailed` / `RuleAttemptRefused` / `RuleAttemptDiscarded` / `RuleCallbackIgnored` back to the reactive side. |
| `PulseGuardReactive` | Reactive Lasna | Subscribes to 2 venues × (`Sync`, V2 `Sync`, `Swap`) + 7 guard events (**13 subscriptions, 10 event signatures**). Mirrors reserves and rules, prices the venue, requires a corroborating venue, evaluates rules on every log, computes `minOut`, numbers and requests callbacks, retries, and ends exhausted rules by asking the guard and waiting for its confirmation. |
| `TestAsset` | Base Sepolia | 6-decimal mUSDC and 18-decimal mWETH, so the decimal normalisation is the real thing. |

### What the reactive contract does on every log (this is the work, not glue)

1. **Routes** by `topic0` and `chainId`; logs from anyone it did not subscribe to are dropped before any work.
2. **Mirrors reserves** from `Swap` / `Sync` payloads, normalising a 6-decimal leg and an 18-decimal leg onto
   one 1e18 footing, bounding reserves (`MAX_RESERVE`) so a hostile payload cannot overflow, accepting the
   Uniswap-V2 `Sync(uint112,uint112)` shape by decoding full words and rejecting high bits instead of
   reverting (a revert in `react()` is still billed), and bounding a venue's own timestamp before narrowing it
   to `uint64` so a wild value is dropped instead of wrapping. A venue that publishes **no** publication time
   (a plain V2 `Sync`) has its reserves mirrored but is **not priced**: a quote without a trustworthy time is
   exactly how a late delivery turns into a fresh price.
3. **Advances a watermark** per venue, so a late log cannot roll the mirror back; a venue that publishes zero
   or absurd reserves **loses its quote** rather than having the last good price carried forward; a quote
   nobody refreshed for an hour is not priced at all.
4. **Prices** the execution venue: `price = usdcReserve · 10¹² · 1e18 / wethReserve`, integer only.
5. **Requires corroboration as a quorum**: at least one *other* venue must publish a fresh quote inside 10%.
   A fresh venue outside the band is reported in `VenueAnomaly`; no fresh venue at all is reported in
   `VenueUncorroborated`. Either way **no rule is evaluated** for that log.
6. **Evaluates** the mirrored rule table with a rotating cursor, and counts every attempt it issues (not just
   the successful ones) against `MAX_FIRES_PER_REACT`, so a scheduler that refuses everything cannot make one
   reaction walk the whole table.
7. **Computes the exit**: `amountOut = f·in·R_out/(R_in + f·in)` on the execution venue's mirrored reserves,
   `minOut = amountOut·(1 − min(keeperSlippage, userTolerance))`. When several rules fire on one log, each
   floor is priced on the reserves the previous sale left behind.
8. **Numbers the attempt** (`attemptId = attempts + 1`), schedules the callback inside a `try/catch` so one
   rule's scheduling failure cannot unwind the reserve update or the other rules' callbacks, and records the
   origin chain's price-observation time separately from the decision time.
9. **Runs a bounded state machine** per rule: `Armed → Pending(cooldown) → Done | Failed`, with an
   `Abandoning` window when the attempt budget is spent. It re-arms if the price recovers before the callback
   lands, retries after the cooldown if no answer arrives, and after `MAX_DELIVERY_ATTEMPTS` (5) asks the guard
   to `abandon()` the rule - re-asking at most `MAX_ABANDON_TRIES` times and keeping the rule's record until
   the guard's own `RuleFailed` confirms it.

### What the guard verifies before it moves a token

| Check | Why |
| --- | --- |
| `onlyServiceProvider` + `onlyCallbackSender` | the call came through this chain's callback proxy **and** names our reactive contract |
| `rule.active`, `rule.nonce == nonce_` | the decision is about the rule that is live right now; a callback for a replaced rule is *ignored*, not treated as the end of the live one |
| `1 ≤ attemptId_ ≤ 5` | a decision number the mirror cannot have issued is discarded |
| `decidedAt ≤ now + 60 s`, `now ≤ decidedAt + 300 s` | the decision's age is measured from the trigger, never from when the order was placed - and all age checks run **before** the attempt is recorded, so a stale payload cannot consume a fresh one's number |
| `observedAt ≤ now + 60 s`, `now ≤ observedAt + 3600 s` | the *price* behind the decision is aged separately: a fast relay carrying an hour-old quote is still a stale quote |
| `attemptId_ > rule.lastAttempt` | one decision, one attempt: a re-delivered or replayed callback is discarded without touching the rule or spending an attempt |
| `triggerPrice ≤ stopPrice` | a quote above the user's stop is not a stop-loss trigger, whoever computed it |
| `venueSpotPrice() ≤ stopPrice` | **the venue itself**, read from its reserves on this chain, is at or below the stop now |
| `quoteOut(amount) ≥ rule.minOutAbsolute` | the user's own absolute payout floor: however the quote was produced, the guard will not fill below it |
| the fill floor is `max(minOut_, quoteOut(amount)·(1 − userTolerance), minOutAbsolute)` | the guard can only tighten the floor, never loosen it |
| payout outside the swap's `try` | a failed USDC transfer reverts the whole call, so no swapped token is stranded |

Two kinds of "no", and they are different:

* A **discarded** attempt (`RuleAttemptDiscarded`: duplicate, expired decision, stale price, out-of-range
  attempt id) costs the user nothing. The rule, its attempt budget and the escrow are exactly as they were.
* A **refused** attempt (`RuleAttemptRefused`, naming the rule version and the attempt) is a verdict about
  the world: the venue recovered, there is no liquidity, or the fill would be under the user's absolute
  floor. The rule stays armed and the mirror re-quotes from fresh reserves after a cooldown; the fifth one
  ends that version.

<!-- run:addresses:begin -->
## 3. Deployed addresses

**Reactive Lasna** (chain 5318007, lREACT)

| Contract | Address |
| --- | --- |
| `PulseGuardReactive` | `0xC5f7BCdC23679Eae68d3143D1BC804Fd7856B539` |

**Base Sepolia** (chain 84532)

| Contract | Address |
| --- | --- |
| `PositionGuard` | `0x28410EF20c46EC1F0095111e29e29E2fA67F5CA4` |
| `PulsePool` ALPHA (execution venue) | `0xF2c6455E74F1aA0B742ff26712D794736DCb4eF7` |
| `PulsePool` BETA (corroborating venue) | `0xD36fe7b165e09842A721Ab025a9259F39F22665a` |
| `TestAsset` mUSDC (6 dp) | `0xeaA65e257b6aCB9338e01FC1c4EF10D48BD52cDd` |
| `TestAsset` mWETH (18 dp) | `0x3b74A00D7698e0437c0bfC62B763fBB9D5Ca16Ed` |
<!-- run:addresses:end -->

<!-- run:loop:begin -->
## 4. The loops that were recorded

Each row below is three transactions tied together by content, not by proximity: the Lasna transaction embeds
the origin transaction's hash in the trigger it was given, and the Base transaction carries the exact
`protect(...)` arguments Lasna asked for (user, `minOut`, trigger price, rule nonce, attempt id, the price's
observation time and the decision time). Latency is the difference between the two Base block headers' own
`timestampMs` fields.

| Rule | Origin · Base Sepolia | Decision · Lasna | Payment · Base Sepolia | End to end |
| --- | --- | --- | --- | --- |
| v1-first-rule | [`0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291`](https://base-sepolia.blockscout.com/tx/0x26f651275b9a37ebf6b4277167af35fc562682bd8946d8f075deac7dfe04e291) (block 65208154) | [`0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36`](https://lasna.reactscan.net/tx/0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36) (block 9543237) | [`0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786`](https://base-sepolia.blockscout.com/tx/0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786) (block 65208159) | 1.00 s |
| v2-warm-market | [`0x60d7b06ed19f6d8710d5cb8f4d85f8bef8ac164b72b900535314d00c4d7baed2`](https://base-sepolia.blockscout.com/tx/0x60d7b06ed19f6d8710d5cb8f4d85f8bef8ac164b72b900535314d00c4d7baed2) (block 65349116) | [`0x67dd7c98ee8dbfc143f338ffabfb42b6fd8433b271a5cf0369f24ca0b575d17e`](https://lasna.reactscan.net/tx/0x67dd7c98ee8dbfc143f338ffabfb42b6fd8433b271a5cf0369f24ca0b575d17e) (block 9569251) | [`0xa12aa1b1f0ab3e35d4b68317d5e5aa2df062fa08757f6c22c59efa55cdd8a779`](https://base-sepolia.blockscout.com/tx/0xa12aa1b1f0ab3e35d4b68317d5e5aa2df062fa08757f6c22c59efa55cdd8a779) (block 65349122) | 1.20 s |
| v3-deeper-crash | [`0xba50c8410085456150bff6cf6a4f0658d535fd3018743846c418f56fe54f7b43`](https://base-sepolia.blockscout.com/tx/0xba50c8410085456150bff6cf6a4f0658d535fd3018743846c418f56fe54f7b43) (block 65351928) | [`0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189`](https://lasna.reactscan.net/tx/0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189) (block 9569762) | [`0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c`](https://base-sepolia.blockscout.com/tx/0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c) (block 65351932) | 0.80 s |
| v5-fresh-operator | [`0x5795d05acf956f66bbaf6144e934e17060a385a2b2b0f1bad47b39c78c5b748a`](https://base-sepolia.blockscout.com/tx/0x5795d05acf956f66bbaf6144e934e17060a385a2b2b0f1bad47b39c78c5b748a) (block 66936438) | [`0x76deaca53a73a02cb2535a49d2910349b8826a35d11c59fee3644959cede4d85`](https://lasna.reactscan.net/tx/0x76deaca53a73a02cb2535a49d2910349b8826a35d11c59fee3644959cede4d85) (block 9861606) | [`0x96d97cafb810abdbdfa20905c9648e62c462b14bd79f361afc40b1b122a255e2`](https://base-sepolia.blockscout.com/tx/0x96d97cafb810abdbdfa20905c9648e62c462b14bd79f361afc40b1b122a255e2) (block 66936443) | 1.00 s |

`evidence.json` holds the same loops in machine-readable form (block numbers, millisecond stamps, gas per leg,
the requested and delivered arguments, and the guard's decoded event), and `runs.json` adds the two refusals
with their own hashes.
<!-- run:loop:end -->

## 5. Reproduce it

```bash
./verify.sh                    # forge build + 159 tests + the whole loop on a local anvil chain
make verify                    # the same three steps, where make is available
python3 ops/verify_chain.py    # re-check the recorded transactions over plain RPC, no key needed
```

`./verify.sh` needs Foundry (`forge`, `cast`, `anvil`) and Python 3. `ops/verify_chain.py` needs **Python 3
alone**: it talks to the two public RPCs with `urllib`, and the event topics it filters on are pinned constants
in the file. Neither needs a wallet, a key or an account.

**What the audit covers, and what it does not.** `ops/verify_chain.py` checks the three pinned transactions,
each event bound to the contract that should have emitted it: receipt status and gas, the origin `Swap` numbers
from ALPHA, that the Lasna transaction embeds the origin hash and requested the exact payload, the eight
decision arguments, the sender substitution, every `RuleProtected` field (including the attempt id the event
now carries), the mUSDC transfer from the guard to the owner, the millisecond difference between the two Base
block headers (it fails if the record claims that measurement and the node will not publish both), the
control's anomaly receipt with its counterfactual recomputed from the swap log and the pool's own `feeBps()`,
and the restore transaction's status. It does **not** re-derive the deployment's whole history, its debt and
funding, or the proxy's upgrade authority: enumerating every rule and every historical counter is a job for the
guard's own event log, which is linked beside the outcome table rather than claimed by this script.

`./verify.sh` deploys the contracts on a local chain with the Reactive system contract mocked at `0x8888…8888`,
arms a stop, dislocates the execution venue (the same discriminating control: under the stop, out of the band,
and still above the owner's floor) and proves nothing fires, replays the pool's real `Swap` log into `react()`
exactly as the network would, delivers the callback from the proxy address, and asserts the outcome from the
protection's **own receipt** - owner paid, floor respected, mirror slot freed.

### A fresh deployment, start to finish

The published run's files are `deployments.json` and `evidence.json` in the repository root. A reviewer who
wants their own deployment starts from an empty manifest, in a separate checkout, and keeps the published
evidence untouched:

```bash
git clone https://github.com/hhddyhiid/pulseguard && cd pulseguard
cp .env.example .env.testnet       # a throwaway testnet key, funded from the Reactive faucet
./verify.sh                        # build + tests + the local loop, no testnet needed
python3 ops/deploy.py fresh        # archive deployments.json + evidence.json into docs/runN/, then clear them
python3 ops/deploy.py contracts    # deploy + wire both chains
python3 ops/deploy.py liquidity    # seed both venues at 2,500 USDC/WETH
python3 ops/deploy.py rule         # escrow 2 mWETH, arm the stop (stop 2,400, tolerance 150 bps, absolute floor 88%)
python3 ops/deploy.py sync         # wait until Lasna has priced both venues and mirrored the rule
python3 ops/deploy.py control      # dislocate ALPHA: must fire nothing, must emit VenueAnomaly
python3 ops/deploy.py trigger      # refresh BETA, then ALPHA's own quote crosses the stop: the origin event
python3 ops/latency.py             # tie the three legs together by their content, write evidence.json
python3 ops/verify_chain.py        # re-derive every number from the chain
python3 ops/fill_readme.py         # rewrite the run tables in this README from the record
cp deployments.json evidence.json dashboard/   # the dashboard reads the current manifest, not an archive
python3 ops/build_video.py         # render the demo video from deployments.json + evidence.json
python3 ops/fill_docs.py           # regenerate the judge guide and the submission copy from the record
```

`ops/deploy.py contracts` sets `callbackGasLimit = 400_000` with `setCallbackGasLimit` after deploying the
reactive contract, because **400,000 is what the recorded run used**; the contract's own default is 300,000,
and at that default a Base Sepolia delivery was observed to be dropped and had to be retried by hand (that
story is in `docs/run3/`). Each step that **returned** is cached in `deployments.json`, so a run that dies
between steps can be repeated without paying for what already landed; a step that died after it broadcast a
transaction may have landed anyway, so check that address on the explorer before retrying it.

Recording the video additionally needs `pip install -r requirements.txt` (Pillow + an ffmpeg build + edge-tts);
nothing else in the repository does.

## 6. What this is not (the honest limits)

* **Corroboration is not an oracle.** Requiring a fresh independent quote is much harder to fake than trusting
  one venue, but if both venues are pushed together the guard still only has the price it is told, plus the
  user's absolute floor. The floor is the backstop: a fill under it is refused even if every venue agrees. A
  production version would add a time-weighted reference and more venues, and the deviation band would be
  calibrated rather than chosen.
* **The guard re-checks the execution venue, not the second one.** Lasna requires a corroborating quote
  inside 10% before it requests anything, and Base re-reads the venue it is about to sell into plus the
  owner's floors; if the second venue diverged inside the sub-second delivery window, Base would not see it.
  Closing that gap needs the second quote to travel in the callback and be checked on Base, which is not in
  this deployment.
* **An exhausted rule ends on the next corroborated crossing, not on a timer.** If the market recovers and
  stays away from the stop, or the corroborating venue goes quiet, a rule that has spent its five attempts
  stays `Armed` with its escrow until a qualifying log arrives or its owner calls `cancelRule()`. The mirror
  charges no rent and does not expire rules by age.
* **A single venue that has genuinely crashed while the other has not** is indistinguishable from a
  manipulation, and PulseGuard's answer is to refuse to act - and a venue that stops publishing is an absent
  vote, so it cannot carry a sale either. That is a deliberate trade, and it means a real, single-venue crash
  is handled by the user's absolute floor and by re-arming, not by an automatic sale.
* **The mirrored rule table is a shared resource** (32 live rules; the guard caps itself at 28 so it fills
  first). A production version would charge rent per slot or give each user a derived slot; filling the table
  costs a griefer dust today.
* **A rule whose abandon request never reaches Base** keeps its record on Lasna (marked
  `RuleAbandonUnacknowledged` after three tries) and its escrow on Base. The mirror stops paying REACT for it
  and stops pretending it can act, but `cancelRule()` on Base is the release that does not depend on the
  callback channel - and until the user calls it, Base still shows the rule as active, which is exactly what
  the two chains should each say.
* **Latency is what the two ledgers can prove**: block distance on Base Sepolia's 200 ms blocks, measured from
  the node's own block-header `timestampMs` fields. The individual hop durations (relay, Lasna execution,
  delivery) are not observable from either chain and are not claimed.
* **Testnet assets are mintable by the deployer** and the venues are small; the point is the loop and the
  verification, not liquidity.
* **The callback proxy is trusted to say who called**, and that proxy is an upgradeable contract operated by
  Reactive Network. That trust is bounded but real: a compromised proxy cannot choose the venue, the price or
  the floor, and cannot make the guard sell a position whose stop was not crossed on Base - but it *can remove
  protection*, by delivering an `abandon()` for a live rule or a refusal that keeps the rule armed while its
  attempts are spent. Nothing on Base Sepolia can prove by itself that a payload was produced on Lasna; that
  proof is the proxy operator's, and it is stated here rather than papered over.
* **A permissionless guard event path remains**: `syncRule()` is now rate-limited per address (once a minute)
  and silent for an address that never registered, and the mirror ignores version 0, but a user with a real
  rule can still make Lasna process a re-announcement once a minute, and ordinary pool trades still produce
  the `Swap`/`Sync` logs the mirror is subscribed to. Cost isolation between users is a production concern.
* `docs/run1/`, `docs/run2/`, `docs/run3/` and `docs/run4/` keep the earlier runs, including the bugs they exposed (a
  stale-callback race, a packed private key, a terminal event the mirror could discard, an attempt budget a
  duplicated delivery could spend, a demo that trusted its own arithmetic) and what fixed them.

## 7. Layout

```
src/amm/PulsePool.sol                venue: x·y=k, emits Swap/Sync with reserves
src/guard/PositionGuard.sol          vault + the second opinion on the paying chain
src/reactive/PulseGuardReactive.sol  the brain: mirror, prices, rules, attempts, callbacks
src/library/PulseMath.sol            closed-form price and swap maths, bounded
src/reactive-lib/                    thin interfaces + AbstractReactive/AbstractCallback/Payer
test/                                159 tests (forge): directed, fuzz, invariants
script/mutants.py                   220 single-point mutants, applied one at a time, all killed
ops/                                 deploy, local demo, latency, chain audit, README fill, video, test report
dashboard/                           static page that reads both chains over public RPC, including the quorum sandbox
docs/                                architecture, judge guide, mutant catalogue, submission text, earlier runs
```

A read-only dashboard that queries both chains over public RPC is served at
https://check.amerb.com/pulseguard/dashboard/ (which replays every crossing) and the 114-second demo, built from
the same record, at https://check.amerb.com/pulseguard/pulseguard-demo-v7.mp4.

MIT licensed. No server, no key, no off-chain component runs anywhere.
