# The mutation catalogue — 220 changes, 220 killed, 0 survived

The sweep asks one question: if a single decision in the source were wrong, would anything notice? Each entry
below is one hand-written, single-point change to a guard rule, a mirror rule or a piece of the pools'
arithmetic. `python3 script/mutants.py` applies it, runs the whole suite (`FOUNDRY_PROFILE=mutants`), restores
the file from git, and repeats. A mutant that no test notices is a hole in the suite: the script reports it as
a survivor and exits non-zero. A mutant that fails to compile is reported as invalid, never as killed.

Recorded 2026-12-03 on this repository: **220 mutants, 220 killed, 0 survived, 0 invalid, 0 skipped.**
The machine-readable record is [`mutants-report.json`](../mutants-report.json).

## What each operator does

| Operator | Count | The change it makes |
| --- | ---: | --- |
| `DELETE` | 114 | removes a check the code performs (the check becomes `if (false)`, or the statement is dropped) |
| `COND` | 25 | inverts a comparison or swaps the branch it guards |
| `CONST` | 26 | changes a constant, a scale or a fixed value |
| `BOUND` | 19 | moves a `>=`/`>`/`<=`/`<` boundary by one |
| `ARITH` | 20 | changes or drops an arithmetic step |
| `RETURN` | 16 | replaces a returned value with a different one |

## By file

| File | Mutants |
| --- | ---: |
| `src/guard/PositionGuard.sol` | 93 |
| `src/reactive/PulseGuardReactive.sol` | 107 |
| `src/library/PulseMath.sol` | 8 |
| `src/amm/PulsePool.sol` | 9 |
| `src/token/TestAsset.sol` | 3 |

## The catalogue

| # | Operator | File | What the mutant breaks | Result |
| ---: | --- | --- | --- | --- |
| 1 | `DELETE` | PositionGuard | the user's absolute floor | killed |
| 2 | `DELETE` | PositionGuard | refusing a fill under the absolute floor | killed |
| 3 | `DELETE` | PositionGuard | the destination-side confirmation of the stop | killed |
| 4 | `DELETE` | PositionGuard | refusing a quote above the stop | killed |
| 5 | `DELETE` | PositionGuard | recording the attempt | killed |
| 6 | `DELETE` | PositionGuard | the attempt-id range | killed |
| 7 | `DELETE` | PositionGuard | the bounded failure path after a reverted swap | killed |
| 8 | `DELETE` | PositionGuard | disarming the rule when it executes | killed |
| 9 | `DELETE` | PositionGuard | the callback TTL | killed |
| 10 | `DELETE` | PositionGuard | the quote-age check | killed |
| 11 | `DELETE` | PositionGuard | the future-trigger check | killed |
| 12 | `DELETE` | PositionGuard | the pause on the callback path | killed |
| 13 | `DELETE` | PositionGuard | guard: funding zero WETH | killed |
| 14 | `DELETE` | PositionGuard | guard: a paused guard refusing a new rule | killed |
| 15 | `DELETE` | PositionGuard | guard: arming a rule over zero WETH | killed |
| 16 | `DELETE` | PositionGuard | guard: the position-size ceiling | killed |
| 17 | `DELETE` | PositionGuard | guard: a zero stop price | killed |
| 18 | `DELETE` | PositionGuard | guard: the accepted-slippage window | killed |
| 19 | `DELETE` | PositionGuard | guard: one live rule per user | killed |
| 20 | `DELETE` | PositionGuard | guard: the active-rule cap | killed |
| 21 | `DELETE` | PositionGuard | guard: arming above the free escrow | killed |
| 22 | `DELETE` | PositionGuard | guard: refusing a rule the venue prices at zero | killed |
| 23 | `DELETE` | PositionGuard | guard: an absolute floor the venue cannot pay | killed |
| 24 | `DELETE` | PositionGuard | guard: cancelling a rule that is not live | killed |
| 25 | `DELETE` | PositionGuard | guard: disarming the rule on cancel | killed |
| 26 | `DELETE` | PositionGuard | guard: freeing the rule slot on cancel | killed |
| 27 | `DELETE` | PositionGuard | guard: announcing a rule that never existed | killed |
| 28 | `DELETE` | PositionGuard | guard: announcing after the escrow is gone | killed |
| 29 | `DELETE` | PositionGuard | guard: the per-address sync cooldown | killed |
| 30 | `DELETE` | PositionGuard | guard: recording a sync | killed |
| 31 | `DELETE` | PositionGuard | guard: withdrawing zero | killed |
| 32 | `DELETE` | PositionGuard | guard: escrow held by a live rule | killed |
| 33 | `DELETE` | PositionGuard | guard: the pause on the callback path | killed |
| 34 | `DELETE` | PositionGuard | guard: a callback for a rule that is not live | killed |
| 35 | `DELETE` | PositionGuard | guard: the rule-version binding | killed |
| 36 | `DELETE` | PositionGuard | guard: the attempt-id range | killed |
| 37 | `DELETE` | PositionGuard | guard: a decision from the future | killed |
| 38 | `DELETE` | PositionGuard | guard: the callback TTL | killed |
| 39 | `DELETE` | PositionGuard | guard: a price observation from the future | killed |
| 40 | `DELETE` | PositionGuard | guard: the quote-age check | killed |
| 41 | `DELETE` | PositionGuard | guard: recording the attempt id | killed |
| 42 | `DELETE` | PositionGuard | guard: refusing a quote above the stop | killed |
| 43 | `DELETE` | PositionGuard | guard: the unset-venue refusal | killed |
| 44 | `DELETE` | PositionGuard | guard: the unpriceable-venue refusal | killed |
| 45 | `DELETE` | PositionGuard | guard: the venue's own confirmation of the stop | killed |
| 46 | `DELETE` | PositionGuard | guard: the no-liquidity refusal | killed |
| 47 | `DELETE` | PositionGuard | guard: the absolute floor at execution time | killed |
| 48 | `DELETE` | PositionGuard | guard: disarming a rule that executed | killed |
| 49 | `DELETE` | PositionGuard | guard: keeping the rule armed after a failed swap | killed |
| 50 | `DELETE` | PositionGuard | guard: counting a failed swap as an attempt | killed |
| 51 | `DELETE` | PositionGuard | guard: the bounded failure path | killed |
| 52 | `DELETE` | PositionGuard | guard: freeing the rule slot after a sale | killed |
| 53 | `DELETE` | PositionGuard | guard: a failed payout reverting the sale | killed |
| 54 | `DELETE` | PositionGuard | guard: releasing the slot of an ended rule | killed |
| 55 | `DELETE` | PositionGuard | guard: an empty venue is unpriced | killed |
| 56 | `DELETE` | PositionGuard | guard: the preview floor carrying the absolute floor | killed |
| 57 | `DELETE` | PositionGuard | guard: binding the venue to this pair | killed |
| 58 | `DELETE` | PositionGuard | guard: a USDC side with unusable decimals | killed |
| 59 | `COND` | PositionGuard | the rule-version binding | killed |
| 60 | `COND` | PositionGuard | guard: the half-depth ceiling itself | killed |
| 61 | `COND` | PositionGuard | guard: arming the rule | killed |
| 62 | `COND` | PositionGuard | guard: the highest of the three floors | killed |
| 63 | `COND` | PositionGuard | guard: a rule that ends is disarmed | killed |
| 64 | `COND` | PositionGuard | guard: which side of the venue is WETH | killed |
| 65 | `CONST` | PositionGuard | guard: storing the user's tolerance | killed |
| 66 | `CONST` | PositionGuard | guard: storing the user's absolute floor | killed |
| 67 | `CONST` | PositionGuard | guard: the venue spot price scale | killed |
| 68 | `CONST` | PositionGuard | guard: the slippage ceiling | killed |
| 69 | `CONST` | PositionGuard | guard: the callback TTL | killed |
| 70 | `CONST` | PositionGuard | guard: the quote-age window | killed |
| 71 | `CONST` | PositionGuard | guard: the attempt budget | killed |
| 72 | `CONST` | PositionGuard | guard: the active-rule cap | killed |
| 73 | `CONST` | PositionGuard | guard: the sync cooldown | killed |
| 74 | `BOUND` | PositionGuard | duplicate-attempt rejection | killed |
| 75 | `BOUND` | PositionGuard | the exact withdrawal bound | killed |
| 76 | `BOUND` | PositionGuard | guard: the exact withdrawal bound | killed |
| 77 | `BOUND` | PositionGuard | guard: the last attempt id the mirror may issue | killed |
| 78 | `BOUND` | PositionGuard | guard: a redelivered attempt id | killed |
| 79 | `BOUND` | PositionGuard | guard: a fill exactly at the absolute floor | killed |
| 80 | `BOUND` | PositionGuard | guard: the fifth refusal ending the rule | killed |
| 81 | `ARITH` | PositionGuard | the quote-relative slippage floor | killed |
| 82 | `ARITH` | PositionGuard | debiting the seller's escrow | killed |
| 83 | `ARITH` | PositionGuard | the depth limit on a position | killed |
| 84 | `ARITH` | PositionGuard | guard: the depth limit on a position | killed |
| 85 | `ARITH` | PositionGuard | guard: the rule version the mirror reads | killed |
| 86 | `ARITH` | PositionGuard | guard: the active-rule counter | killed |
| 87 | `ARITH` | PositionGuard | guard: debiting a withdrawal | killed |
| 88 | `ARITH` | PositionGuard | guard: the quote-relative slippage floor | killed |
| 89 | `ARITH` | PositionGuard | guard: one refusal, one attempt | killed |
| 90 | `RETURN` | PositionGuard | raising the reactive floor to the local one | killed |
| 91 | `RETURN` | PositionGuard | guard: free balance equals the escrow | killed |
| 92 | `RETURN` | PositionGuard | guard: raising the reactive floor to the local one | killed |
| 93 | `RETURN` | PositionGuard | guard: reading the WETH reserve | killed |
| 94 | `DELETE` | PulseGuardReactive | the anomaly veto | killed |
| 95 | `DELETE` | PulseGuardReactive | the quorum requirement | killed |
| 96 | `DELETE` | PulseGuardReactive | the freshness of a mirrored venue quote | killed |
| 97 | `DELETE` | PulseGuardReactive | reactive: the destination slippage ceiling | killed |
| 98 | `DELETE` | PulseGuardReactive | reactive: the one-shot destination | killed |
| 99 | `DELETE` | PulseGuardReactive | reactive: the slippage ceiling on the setter | killed |
| 100 | `DELETE` | PulseGuardReactive | reactive: the callback gas floor | killed |
| 101 | `DELETE` | PulseGuardReactive | reactive: a venue registered twice | killed |
| 102 | `DELETE` | PulseGuardReactive | reactive: the USDC scale window | killed |
| 103 | `DELETE` | PulseGuardReactive | reactive: removing the execution venue | killed |
| 104 | `DELETE` | PulseGuardReactive | reactive: an execution venue on another chain | killed |
| 105 | `DELETE` | PulseGuardReactive | reactive: the one-shot execution venue | killed |
| 106 | `DELETE` | PulseGuardReactive | reactive: a venue committed before the destination | killed |
| 107 | `DELETE` | PulseGuardReactive | reactive: doing nothing while paused | killed |
| 108 | `DELETE` | PulseGuardReactive | reactive: an already-applied log | killed |
| 109 | `DELETE` | PulseGuardReactive | reactive: a V2 payload with set high bits | killed |
| 110 | `DELETE` | PulseGuardReactive | reactive: a venue with an empty side | killed |
| 111 | `DELETE` | PulseGuardReactive | reactive: a reserve above the arithmetic ceiling | killed |
| 112 | `DELETE` | PulseGuardReactive | reactive: the same price republished later | killed |
| 113 | `DELETE` | PulseGuardReactive | reactive: a wild origin timestamp | killed |
| 114 | `DELETE` | PulseGuardReactive | reactive: an unusable tolerance in a registration | killed |
| 115 | `DELETE` | PulseGuardReactive | reactive: a rule with no size or no stop | killed |
| 116 | `DELETE` | PulseGuardReactive | reactive: a rule too large to price | killed |
| 117 | `DELETE` | PulseGuardReactive | reactive: a rule version of zero | killed |
| 118 | `DELETE` | PulseGuardReactive | reactive: an older registration arriving late | killed |
| 119 | `DELETE` | PulseGuardReactive | reactive: a re-announcement of the tracked version | killed |
| 120 | `DELETE` | PulseGuardReactive | reactive: reviving a settled version | killed |
| 121 | `DELETE` | PulseGuardReactive | reactive: the rule-table cap | killed |
| 122 | `DELETE` | PulseGuardReactive | reactive: an abandoning rule's slot | killed |
| 123 | `DELETE` | PulseGuardReactive | reactive: re-arming after a refusal | killed |
| 124 | `DELETE` | PulseGuardReactive | reactive: an end-of-rule event naming version zero | killed |
| 125 | `DELETE` | PulseGuardReactive | reactive: a stale end-of-rule event | killed |
| 126 | `DELETE` | PulseGuardReactive | reactive: the NO_ACTIVE_RULE reason | killed |
| 127 | `DELETE` | PulseGuardReactive | reactive: no decision without a guard and a venue | killed |
| 128 | `DELETE` | PulseGuardReactive | reactive: no decision without a price | killed |
| 129 | `DELETE` | PulseGuardReactive | reactive: no decision without corroboration | killed |
| 130 | `DELETE` | PulseGuardReactive | reactive: an empty rule table | killed |
| 131 | `DELETE` | PulseGuardReactive | reactive: stopping the walk when a slot is freed | killed |
| 132 | `DELETE` | PulseGuardReactive | reactive: the cooldown between attempts | killed |
| 133 | `DELETE` | PulseGuardReactive | reactive: re-arming when the price recovers | killed |
| 134 | `DELETE` | PulseGuardReactive | reactive: spending an attempt that could not be priced | killed |
| 135 | `DELETE` | PulseGuardReactive | reactive: a sale that would fill the pool | killed |
| 136 | `DELETE` | PulseGuardReactive | reactive: a quote with no depth behind it | killed |
| 137 | `DELETE` | PulseGuardReactive | reactive: a stale venue quote | killed |
| 138 | `DELETE` | PulseGuardReactive | reactive: a venue clock running ahead | killed |
| 139 | `DELETE` | PulseGuardReactive | reactive: an empty venue | killed |
| 140 | `DELETE` | PulseGuardReactive | reactive: reporting the diverging venue | killed |
| 141 | `COND` | PulseGuardReactive | marking a disagreeing venue as a block | killed |
| 142 | `COND` | PulseGuardReactive | reactive: the Uniswap-V2 sync shape | killed |
| 143 | `COND` | PulseGuardReactive | reactive: telling the three log shapes apart | killed |
| 144 | `COND` | PulseGuardReactive | reactive: a guard event from another chain | killed |
| 145 | `COND` | PulseGuardReactive | reactive: a venue log from another chain | killed |
| 146 | `COND` | PulseGuardReactive | reactive: which raw side is USDC | killed |
| 147 | `COND` | PulseGuardReactive | reactive: a mirrored rule is armed, not pending | killed |
| 148 | `COND` | PulseGuardReactive | reactive: a pending rule's slot | killed |
| 149 | `COND` | PulseGuardReactive | reactive: an answer to an older attempt | killed |
| 150 | `COND` | PulseGuardReactive | reactive: an untracked end-of-rule event | killed |
| 151 | `COND` | PulseGuardReactive | reactive: an ignored callback for another version | killed |
| 152 | `COND` | PulseGuardReactive | reactive: a rule armed above the price | killed |
| 153 | `COND` | PulseGuardReactive | reactive: the abandoning window | killed |
| 154 | `COND` | PulseGuardReactive | reactive: the acknowledged abandon path | killed |
| 155 | `COND` | PulseGuardReactive | reactive: the tighter of the two tolerances | killed |
| 156 | `COND` | PulseGuardReactive | reactive: the pending state after firing | killed |
| 157 | `COND` | PulseGuardReactive | reactive: the agreeing vote requirement | killed |
| 158 | `COND` | PulseGuardReactive | reactive: the disagreeing venue in the status view | killed |
| 159 | `CONST` | PulseGuardReactive | reactive: the Sync payload length | killed |
| 160 | `CONST` | PulseGuardReactive | reactive: the RuleRegistered payload length | killed |
| 161 | `CONST` | PulseGuardReactive | reactive: a new version's fresh attempt budget | killed |
| 162 | `CONST` | PulseGuardReactive | reactive: a new version's decision numbering | killed |
| 163 | `CONST` | PulseGuardReactive | reactive: carrying the user's absolute floor | killed |
| 164 | `CONST` | PulseGuardReactive | reactive: carrying the user's tolerance | killed |
| 165 | `CONST` | PulseGuardReactive | reactive: the two answer payload lengths | killed |
| 166 | `CONST` | PulseGuardReactive | reactive: the cooldown after a refusal | killed |
| 167 | `CONST` | PulseGuardReactive | reactive: the end-of-rule payload lengths | killed |
| 168 | `CONST` | PulseGuardReactive | reactive: which word carries the nonce | killed |
| 169 | `CONST` | PulseGuardReactive | reactive: the rule-table size | killed |
| 170 | `CONST` | PulseGuardReactive | reactive: the venue-table size | killed |
| 171 | `CONST` | PulseGuardReactive | reactive: the retry cooldown | killed |
| 172 | `CONST` | PulseGuardReactive | reactive: the delivery-attempt budget | killed |
| 173 | `CONST` | PulseGuardReactive | reactive: the venue-deviation band | killed |
| 174 | `CONST` | PulseGuardReactive | reactive: the tolerated origin-clock lead | killed |
| 175 | `BOUND` | PulseGuardReactive | reactive: the venue cap | killed |
| 176 | `BOUND` | PulseGuardReactive | reactive: a venue fee of 100% | killed |
| 177 | `BOUND` | PulseGuardReactive | reactive: a late log rolling the mirror back | killed |
| 178 | `BOUND` | PulseGuardReactive | reactive: a newer version ending while an older holds the slot | killed |
| 179 | `BOUND` | PulseGuardReactive | reactive: a truncated RuleFailed payload | killed |
| 180 | `BOUND` | PulseGuardReactive | reactive: the per-reaction work budget | killed |
| 181 | `BOUND` | PulseGuardReactive | reactive: the delivery-attempt budget | killed |
| 182 | `BOUND` | PulseGuardReactive | reactive: the abandon-request budget | killed |
| 183 | `BOUND` | PulseGuardReactive | reactive: giving up after the last abandon try | killed |
| 184 | `ARITH` | PulseGuardReactive | reactive: the cursor advancing past a fired rule | killed |
| 185 | `ARITH` | PulseGuardReactive | reactive: one abandon request at a time | killed |
| 186 | `ARITH` | PulseGuardReactive | reactive: simulating the second sale's depth | killed |
| 187 | `ARITH` | PulseGuardReactive | reactive: simulating the USDC that leaves the venue | killed |
| 188 | `ARITH` | PulseGuardReactive | reactive: numbering a decision from one | killed |
| 189 | `ARITH` | PulseGuardReactive | reactive: the fire counter | killed |
| 190 | `ARITH` | PulseGuardReactive | reactive: the corroboration band | killed |
| 191 | `RETURN` | PulseGuardReactive | the corroboration band | killed |
| 192 | `RETURN` | PulseGuardReactive | the floor handed to the destination chain | killed |
| 193 | `RETURN` | PulseGuardReactive | reactive: remembering when the venue published | killed |
| 194 | `RETURN` | PulseGuardReactive | reactive: a payload that carries no time | killed |
| 195 | `RETURN` | PulseGuardReactive | reactive: remembering the version of a removed rule | killed |
| 196 | `RETURN` | PulseGuardReactive | reactive: recording the ignored callback as a cancellation | killed |
| 197 | `RETURN` | PulseGuardReactive | reactive: carrying the price's own observation time | killed |
| 198 | `RETURN` | PulseGuardReactive | reactive: recording the attempt that was issued | killed |
| 199 | `RETURN` | PulseGuardReactive | reactive: the telemetry floor | killed |
| 200 | `RETURN` | PulseGuardReactive | reactive: addressing the callback to the guard | killed |
| 201 | `DELETE` | PulseMath | math: an input above the reserve ceiling | killed |
| 202 | `DELETE` | PulseMath | math: pricing an empty reserve | killed |
| 203 | `CONST` | PulseMath | math: the price scale | killed |
| 204 | `BOUND` | PulseMath | math: a fee of exactly 100% | killed |
| 205 | `BOUND` | PulseMath | math: the small-value square root | killed |
| 206 | `ARITH` | PulseMath | math: the fee taken from the input | killed |
| 207 | `ARITH` | PulseMath | math: the constant-product denominator | killed |
| 208 | `RETURN` | PulseMath | math: shrinking an amount by slippage | killed |
| 209 | `DELETE` | PulsePool | pool: the swap deadline | killed |
| 210 | `DELETE` | PulsePool | pool: a deadline too far ahead | killed |
| 211 | `DELETE` | PulsePool | pool: a swap with no output | killed |
| 212 | `DELETE` | PulsePool | pool: the minimum on a liquidity removal | killed |
| 213 | `DELETE` | PulsePool | pool: liquidity above the reserve ceiling | killed |
| 214 | `COND` | PulsePool | pool: which token a swap pays out | killed |
| 215 | `BOUND` | PulsePool | pool: a fill exactly at the minimum | killed |
| 216 | `ARITH` | PulsePool | pool: rounding a deposit up | killed |
| 217 | `RETURN` | PulsePool | pool: which reserves a swap quotes | killed |
| 218 | `DELETE` | TestAsset | token: spending more than the allowance | killed |
| 219 | `DELETE` | TestAsset | token: transferring more than the balance | killed |
| 220 | `ARITH` | TestAsset | token: debiting an allowance | killed |

## How to read a row

`#` is the id `script/mutants.py --only` takes. The description names the decision, not the diff, because the
point of the sweep is the decision: if the sentence does not matter to the product, the mutant should not be in
the list. Every row was killed by the unchanged suite — no test was written for a mutant, and no mutant was
kept because a test happened to match it.
