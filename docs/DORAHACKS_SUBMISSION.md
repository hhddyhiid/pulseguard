# What is on DoraHacks Build 52451 (saved 2026-12-04, not submitted)

This file mirrors the text currently saved on the Build page. Edit it here first, then paste the same text into
the page — the page's editor collapses paragraph breaks, so the body below is written as one block with `||`
section separators rather than as headings.

## Name

PulseGuard — a cross-chain stop-loss that will not act on one venue's price

## Brief description (231 of 256 characters)

Two Base venues feed a Lasna contract, and the guard on Base re-reads the second venue at delivery. v2: 3 positions paid in 1.00/1.20 s (10,462.92 mUSDC), one CORROBORATION_LOST refusal recovered on attempt 2, one rule still armed.

## Body

PulseGuard — a cross-chain stop-loss that will not act on one venue's price. Reactive Omni Buildathon, track "Every Second Counts". Base Sepolia (the money) ⇄ Reactive Lasna (the decision). Deployment v2, 4 Dec 2026: every address and hash below was re-read from public RPC, and ops/verify_chain.py re-checks them with nothing but Python 3.

|| ADDRESSES: PositionGuard, holds the money (Base Sepolia 84532) 0x0a9e3Ce20C4c839e52217869fAB95D8E19Cc1330 · PulseGuardReactive, makes the decision (Reactive Lasna 5318007) 0x07c6db8ea22714b2d5ee7fcb0eed19cc1b240cd6 · execution venue ALPHA 0x06eF45976A98F943370CAa3ECD997ebc3e3d0ba2 · comparison venue BETA 0xDa98452b24DDdA3978d5370C4cbcADf0C86a399e · mUSDC 0x20A510b083727E3b49ac2114247ffE429DB6e940, mWETH 0xb1A1bb0FA94976dc0D49e7930157471Fd218F51d · hosted dashboard, reads both chains live: https://check.amerb.com/pulseguard/dashboard/ · all six deployed contracts are exact-match verified on Sourcify.

|| WHAT v2 CHANGES, AND WHY: three reviewers said the same thing about v1 — corroboration was decided on Lasna, and by the time the callback landed on Base the witnessing quote could be stale or gone, with nothing on the destination able to notice. v2 moves that check into the contract that holds the funds. PulsePool now stamps lastSyncAt on every reserve change, so "when did this venue last quote" is answerable on Base (a real Uniswap V2 pair answers through the third reserve word). PositionGuard takes a second immutable comparison pool and, inside protect(), asks both venues again: the witness must have published inside COMPARISON_TTL = 300 s, and the two venues must still sit inside the same 10% band, re-measured there. Otherwise the sale is refused with CORROBORATION_LOST — escrow untouched, rule still armed, one attempt spent, the next numbered decision free to try again.

|| THE RECORD ON v2 (one guard, one reactive contract, nothing re-deployed between runs): 3 rules paid automatically · 2 refusals on chain · 1 rule still armed · 10,462.92 mUSDC paid · 3 separate owners. The refusal this release exists for — CORROBORATION_LOST(COMPARISON_STALE), owner 0xe924…6842, refused at delivery one second after the crash, nothing sold: 0x23664f12f0031f4307b2bbbef9ae6e350c0224f8e16e6a6804b0a7fa59b15ed9 (Base block 67,081,739). The same rule version protected 128 s later: 2.00 mWETH → 4,522.99 mUSDC at 2,322.80, attempt 2: 0x9fa9240db0e1a7eb19799761e5af9661b57ca722ea36946ec050f2c08063fad4. 1.50 mWETH → 3,585.77 mUSDC at 2,442.00 for 0x1886…64AC, paid on attempt 2 after one delivery died in the relayer's gas budget: 0x763af787c9333ee94dd002b64ceb788f16a2b9045cd930d29fa1f05155f4d4a9. 1.00 mWETH → 2,354.15 mUSDC at 2,390.00, 1.20 s end to end, for 0xb9e8…c3d8 — a wallet generated for this round with no history on either chain: 0xbada66fb7f087dab542251ad02083d5145c886134241f77f7c2e12617adb1a34. One rule left armed at stop 2,380 by 0x3177…D4Ed, never fired: arm 0x020aefecd09b5be566d2ecabc9849b80e9feca2073082b0ab1e9fb8cd049977e.

|| WHY THAT REFUSAL IS THE WHOLE POINT: BETA's last publication was left to age to 330 s — inside the mirror's one-hour window, outside the guard's five-minute one. A 3 mWETH sale pushed ALPHA to 2,322.80, through the 2,400 stop; Lasna mirrored it, corroborated it against BETA, priced the floor at 4,477.76 mUSDC and requested the callback (Lasna tx 0x0e9e467b2fa28be377d27e388ec2bf030b0c5fcad13ab042af27a346c0b4d52b). The guard received it one second later, asked BETA again, found the quote 330 s old, and refused. A dust trade republished BETA, the mirror waited out its retry cooldown, and attempt 2 sold the same rule version. Refusal and recovery, both on chain, 128 s apart.

|| THE DESTINATION IS NOT A PASS-THROUGH: the guard re-reads the venue itself and checks the rule version, the attempt id, the age of the decision and of the price behind it, its own quote fetches, the user's slippage floor and the user's absolute floor; a payout outside the swap's try reverts the whole call so nothing is stranded. A rule version and an attempt id travel in every callback, so a duplicate or a replayed delivery cannot settle the live rule. A callback that produces no answer is retried; five spent attempts end the version on both chains, and the mirror keeps its record until the guard's own end-of-rule event confirms it.

|| ONE CALLBACK THAT FAILED, KEPT IN THE RECORD: lowering the callback gas limit to 250,000 to save REACT looked free. It was not — the relayer sized the destination transaction from it, forwarded about 72k gas, protect() ran out of gas inside the destination, the proxy emitted CallbackFailure and the guard produced no event. `cast run` prints the frame. The limit went back to 400,000 and the next attempt protected the rule; the failed attempt stays in runs.json as delivery-out-of-gas instead of being quietly dropped.

|| VERIFY IT YOURSELF: ./verify.sh builds, runs 167 tests and replays the whole loop (refusal path included) on a local anvil chain. `python3 ops/verify_chain.py` needs Python 3 alone and re-checks every pinned receipt, the delivered payload argument for argument, the payout and the millisecond gap between the two Base blocks — no key, no library. `python3 ops/replay_market.py run --days 7` runs the same rule over 7 days of real Base mainnet WETH/USDC swaps (173,693 of them): a 2% stop exits 1.78 points better than holding, the two venues never disagreed by more than 3.29%, and at a 1.5% tolerance the best sandwich front-run is 63,993 USDC for the attacker's 318.63 against the owner's 455.95 of the 599.94 the tolerance allows. `forge test` → 167 passing; `script/mutants.py` → 226 single-point mutants, all killed, a survivor fails CI; all six contracts exact-match on Sourcify.

|| THE FOUR CRITERIA, ONE LINE EACH: Execution — 3 payments and 2 refusals on chain, each with its origin trade, its Lasna decision and its Base outcome linked; 1.00 s and 1.20 s measured from the two Base block headers. Integration — the decision is made on Reactive Lasna from the venues' own swap logs, no keeper, no oracle, no backend; delete the reactive half and nothing sells. Usefulness — a position leaves 1.00–1.20 s after the price crosses, at or above the owner's own floors, and a witness that has gone quiet or disagrees stops the sale on the destination, not just on the mirror. Craft — 167 tests, a bare-Python chain audit, a replay that prices real depth and MEV, six Sourcify exact matches, a dashboard that reads both chains live and replays every crossing, and a mutant sweep wired into CI.

|| WHAT v2 DOES NOT DO: no mainnet money — Base mainnet ETH and Reactive mainnet REACT would be a real cost, so the deployment is on test nets and ops/replay_market.py answers "would this work on real prices" instead. No independent third-party user — the fresh wallet is independent of the deployer but was funded by it for gas. No new video — the cut in the video field walks the v1 deployment; the flow is unchanged, the addresses are not. An exhausted rule ends on the next corroborated crossing rather than on a timer; rule slots carry no rent; the callback proxy is Reactive Network's and is trusted to say who called. docs/RUN-V2.md is the full record; docs/run5/ keeps v1 as history.

## Links on the page (unchanged)

- https://github.com/hhddyhiid/pulseguard
- https://check.amerb.com/pulseguard/pulseguard-demo-v7.mp4
- https://check.amerb.com/pulseguard/dashboard/
