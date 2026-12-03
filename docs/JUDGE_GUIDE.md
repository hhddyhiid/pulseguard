# A judge's two-minute path through PulseGuard

Everything here is on public testnets and needs no wallet, no key, no setup. Every number in this file is
generated from `deployments.json` and `evidence.json` by `ops/fill_docs.py`. The three transactions below are
re-checked field by field by `python3 ops/verify_chain.py`, which exits non-zero if any of the checks in that
script disagrees with the record; what that script covers - and what it does not - is listed at the end.

## 0. The whole record on this deployment (20 s)

One guard, one reactive contract, never re-deployed: **3 rules paid automatically, 13,846.21 mUSDC in total**, and **2 crossings that moved nothing**. The walkthrough below opens the fastest payment; this table is everything else on the same pair of contracts.

| Rule | Stop | Size | Outcome | Evidence |
| --- | --- | --- | --- | --- |
| v1-first-rule | 2,400 | 2.00 mWETH | **paid 4,522.27 mUSDC** at 2,322.41, 1.00 s | [decide](https://lasna.reactscan.net/tx/0x3d8081f6e589cd2ade2b3cfd758c1f332180ba97e457f8bbc1074c54554d1b36) · [pay](https://base-sepolia.blockscout.com/tx/0xfd7eecce579f5a2ab85d350646bcef43186f5fd652ed1ae3b5bfa325c8aaf786) |
| v2-warm-market | 2,450 | 1.50 mWETH | **paid 3,585.79 mUSDC** at 2,442.00, 1.20 s | [decide](https://lasna.reactscan.net/tx/0x67dd7c98ee8dbfc143f338ffabfb42b6fd8433b271a5cf0369f24ca0b575d17e) · [pay](https://base-sepolia.blockscout.com/tx/0xa12aa1b1f0ab3e35d4b68317d5e5aa2df062fa08757f6c22c59efa55cdd8a779) |
| v3-deeper-crash | 2,380 | 2.50 mWETH | **paid 5,738.15 mUSDC** at 2,372.00, 0.80 s | [decide](https://lasna.reactscan.net/tx/0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189) · [pay](https://base-sepolia.blockscout.com/tx/0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c) |
| control-single-venue | — | — | **no callback · `VenueAnomaly` on Lasna**, nothing sold | [decide](https://lasna.reactscan.net/tx/0xb1355c08fc10d8cf698576785d7c67b250a0fb8e824fc6948872bbe1db88aee7) |
| v4-floor-refusal | 2,400 | 2.50 mWETH | **refused · `BELOW_USER_FLOOR`**, nothing sold | [decide](https://lasna.reactscan.net/tx/0xefdb889b88cd73dba9564510a5fc3b07a0543023c286fe5a5372fac5925dfca5) · [refuse](https://base-sepolia.blockscout.com/tx/0x7e84d1ef5f0c009a1be3b693b5f961b900e05c455f7a15460983889912f21ac5) |

**What the four official criteria can check here.** *Execution*: the three payments and two refusals above, each with its own origin, decision and outcome transaction. *Integration*: the decision is made by the Lasna contract from the venues' own swap logs — no keeper, no oracle, no backend; delete the reactive half and no sale happens. *Usefulness*: a position leaves 0.80-1.20 s after the venue prints through the stop, at or above the owner's slippage and absolute floors. *Craft*: 159 tests (directed, fuzz and handler-based invariants), 220 of 220 single-point mutants killed across six operators (`docs/MUTANTS.md` has the catalogue), a bare-Python audit (`ops/verify_chain.py`), a replayable dashboard and a 114-second cut (Sourcify, the suite, the mutant sweep and the sandbox dragged by hand), all generated from the same record.

## 1. Look at the loop that ran (30 s)

| Step | What to look for | Link |
| --- | --- | --- |
| Origin event | `swapExactIn` on the ALPHA pool; the venue's quote crosses the armed stop of 2,380 | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0xba50c8410085456150bff6cf6a4f0658d535fd3018743846c418f56fe54f7b43) |
| Reactive | the Lasna transaction that consumed that log: its input embeds the origin hash, and `ProtectionRequested` is emitted in it | [Reactscan tx](https://lasna.reactscan.net/tx/0xf873c3a85aa8d3b1c8f38394d23706757b15ac97baa2b2a1104e65eee236d189) |
| Callback | `deliverCallback` from the proxy: the guard re-reads the venue, sells the escrowed position and pays the owner | [Base Sepolia tx](https://base-sepolia.blockscout.com/tx/0x20d19ffc404393bbe9f75c02d57c6401a13801195acef75805826f10e113f04c) |

Blocks 65351928 -> Lasna 9569762 -> 65351932:
**4 Base blocks of 200 ms, 0.80 s** from the trade to the payment. Timing: 800 ms, read from the two Base block headers' own `timestampMs` fields (1795992254400 -> 1795992255200).
The individual hops are not observable from the two ledgers and are not claimed.

The guard's own event in the callback transaction is the record: `amountIn` 2.50 mWETH,
`amountOut` 5,738.15 mUSDC, `minOut` 5,680.77 mUSDC,
`triggerPrice` 2,372.00, `nonce` 1, `attemptId` 1
(the event carries the attempt id, and so does the calldata that produced it).

Of the eight `protect(...)` arguments, seven are byte-identical to the payload Lasna asked for. The eighth,
`sender`, is the zero word in the request: the callback proxy replaces it with the reactive contract's own
address, and the guard checks that address before doing anything. That is the one field the two chains do not
agree on, and it is stated here rather than glossed as "identical, field by field".

## 2. Check that it is selective, not "anything fires" (20 s)

The control run pushed the *execution* venue - the pool the position would be sold into - to
2,199.39, 13.7% of its own price away from the second venue and
**below** the 2,380 stop. It was deliberately not pushed so far that the guard would have refused anyway:
at that price the pool would have paid 4,285.41 mUSDC against the owner's floor of
4,280.12, so the *only* thing that withheld the sale was corroboration.
That is what a manipulated pool looks like, and the answer was no callback at all: `fires()`
stayed at 0 before and 0 after the round trip, and the reactive contract emitted
`VenueAnomaly` - the event names the venue whose quote was compared, with that quote and the execution
venue's price - in the Lasna transaction that consumed the dislocation
(0xb1355c08fc10d8cf698576785d7c67b250a0fb8e824fc6948872bbe1db88aee7). The rule stayed armed throughout and nothing was sold.
`ops/verify_chain.py` also checks that the anomaly transaction contains no `ProtectionRequested`.

## 3. Confirm the mirror is real state, not a pass-through (20 s)

Read the reactive contract on Lasna (any explorer, or `cast` - the numbers below are live reads, so unlike the
audit script this part needs Foundry on PATH):

```
venuesLength()          -> 2
venueAt(0).usdcReserve, .wethReserve   -> the reserves it last read from the origin logs
rulesLength()           -> 0     (the settled rule freed its slot)
currentTriggerPrice()   -> the execution venue's own mirrored quote, or 0 when it is stale
fires()                 -> 4
```

The price the rule was judged on is arithmetic over reserves the mirror read itself; the `minOut` in the
callback payload was computed from those reserves at fire time; the rule table is empty because the
protection settled it. The dashboard renders a zero quote as "quote unavailable or expired" rather than as a
price of 0.00.

## 4. Read the code in the order the work happens (40 s)

1. `src/reactive/PulseGuardReactive.sol` - `react()` dispatch, the reserve mirror (decimals, bounds,
   watermark, invalidated quotes, bounded timestamps, and no price at all without the venue's own publication
   time), the corroboration quorum, the rule table with a rotating cursor, the floor
   `amountOut = f·in·R_out/(R_in + f·in)` with the curve re-priced between fires, the numbered attempts, the
   isolated scheduler call, and the `Abandoning` state that keeps a rule on the books until Base confirms it.
2. `src/guard/PositionGuard.sol` - escrow, the two authentication modifiers, then the checks that make the
   paying chain the authority: rule version, attempt id, decision age *and* price age, the venue's own spot
   price, the user's slippage tolerance and absolute floor, atomic payout.
3. `src/amm/PulsePool.sol` - the venue; every trade emits `Swap` carrying the post-trade reserves.
4. `test/` - 159 tests, including `test/Integration.t.sol`, which runs both real contracts and lets
   their own events be the only channel between them (cancel, re-arm, a late callback, a dislocated venue).

The user's absolute floor on this deployment was **5,234.07 mUSDC** for the whole position: below it the
guard refuses the fill however the quote was produced (`RuleAttemptRefused(..., "BELOW_USER_FLOOR")`).

## 5. Reproduce it (optional)

```bash
./verify.sh                    # build + 159 tests + the whole loop on a local chain, including the control
python3 ops/verify_chain.py    # re-derive the recorded numbers from the chain
```

A live dashboard that reads both chains over public RPC: https://check.amerb.com/pulseguard/dashboard/

`./verify.sh` needs Foundry (for `forge` and `anvil`) and Python 3. `ops/verify_chain.py` needs **Python 3
alone** - it talks to the two public RPCs with `urllib`, and the event topics it filters on are pinned
constants in the file. Neither needs a wallet, a key or an account.

**What the audit checks, and what it does not.** It checks the three pinned transactions, each event bound to
the contract that should have emitted it: receipt status and gas, the origin `Swap` numbers from the ALPHA pool,
that the Lasna transaction embeds the origin hash and requested the exact payload, the eight decision
arguments, the sender substitution, the `RuleProtected` fields (including the attempt id), the mUSDC transfer
from the guard to the owner, the millisecond difference between the two Base block headers (and it fails
outright if the record claims that measurement and the node will not publish both), the control's anomaly
receipt with its counterfactual recomputed from the swap log and the pool's own `feeBps()`, and the restore
transaction's status.

What it does **not** do: re-derive the deployment's whole rule history, the reactive contract's debt and
funding, the callback proxy's upgrade authority, or whether the compiled source equals the deployed runtime
bytes. Those are read from the guard's event log, the system contract's storage and a local build; the README's
outcome table links the history, and `forge inspect` answers the last one.

## What we are least sure about (stated, not hidden)

* The 10% corroboration band and the venue fee are demo choices, not research results. Requiring at least one
  independent fresh quote is much harder to fake than trusting one venue, but it is not an oracle; the user's
  absolute floor is the backstop, and a production version would add a time-weighted reference and more venues.
* A genuine single-venue crash looks like a manipulation to this design, and the answer is to refuse to act -
  and a venue that stops publishing altogether is an absent vote, so it cannot carry a sale either. That is
  deliberate, and it is why the absolute floor exists.
* Latency is block distance on 200 ms blocks, measured from the node's own header stamps. The split between
  relay, Lasna execution and delivery is not observable from either chain and is not claimed.
* The mirrored rule table is a shared resource (32 rules, guard capped at 28); a griefer can fill it with
  dust. Production would charge rent per slot.
* The callback proxy is trusted to say who called, and that proxy is upgradeable and operated by Reactive
  Network. That trust is real and bounded, not eliminated: a compromised proxy cannot choose the venue or move
  funds below the user's floors, but it *can* remove protection - by delivering an `abandon()` for a live rule,
  or a refusal that keeps the rule armed while spending its attempts. Nothing on Base can prove by itself that
  a payload was produced on Lasna; that proof is the proxy operator's, and it is stated here rather than
  papered over.
* A rule whose abandon request never reaches Base keeps its record on Lasna (marked unacknowledged) and its
  escrow on Base; `cancelRule()` on Base is the release that does not depend on the callback channel.
