# Reproducing this submission from a clean machine

Every command below was run on 2026-12-04 08:52 HKT on a machine that had never seen the repository, from an
empty directory, with nothing but `git`, Foundry (`forge`, `cast`, `anvil`) and Python 3 installed. The full
outputs are committed beside this file so a reviewer can diff their own run against them:

- [`docs/reproduce/verify-84a6563.log`](reproduce/verify-84a6563.log) — build, the suite, and the whole local loop
- [`docs/reproduce/verify-chain-84a6563.log`](reproduce/verify-chain-84a6563.log) — the on-chain audit

Commit reproduced: **`84a6563`**.

## 1. Clone

```console
$ git clone https://github.com/hhddyhiid/pulseguard.git && cd pulseguard
$ git log --oneline -1
84a6563 v2: the guard re-reads the second venue at delivery, and refuses on it
```

## 2. The suite and the local loop, with no network at all

```console
$ ./verify.sh
```

What it does, in order: `forge build`; `forge test`; then it starts an `anvil` chain, deploys the two venues, both
tokens, the guard and the reactive contract, mocks Reactive Network's system contract at `0x8888…8888`, arms a
rule, crashes the execution venue through the owner's stop, replays the venue's real `Swap` log into `react()` the
way the network would, delivers the callback from the proxy address, and reads the outcome out of the protection's
own receipt. Then it runs the control — a 13.7% dislocation that is through the stop and still above the owner's
floor — and checks that nothing fires.

Result of this run:

```console
Ran 7 test suites in 43.74s (87.58s CPU time): 167 tests passed, 0 failed, 0 skipped (167 total tests)

callback request   → protect(0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266)
                   minOut 4,477.05 mUSDC · trigger 2,322.41 USDC/WETH
protect()          tx 0x5afb3ac7cc27a079948a5a166b8187a065171f0ab543eeea70007e302cf7c2cd
mUSDC to the owner   +4,522.27
escrow left          0.00 mWETH · rule active=False · executed=True · refused attempts=0
event               RuleProtected(amountIn 2.00, amountOut 4,522.27, minOut 4,477.05, nonce 1) from the receipt
WETH held by guard   0.00
mirrored rules left  0  (0 = the settled rule freed its slot)

the whole loop works on a bare EVM: event → react() → callback → protection.
== verify: contracts build, tests pass, the local loop protects a position, and the control fires nothing
```

Exit code 0. The compiler emits a handful of lint notes (an immutable that could be `SCREAMING_SNAKE_CASE`, a test
function that could be `view`); none is an error and none is suppressed.

## 3. The on-chain record, with no key and no library

```console
$ python3 ops/verify_chain.py
```

It needs Python 3 alone: it talks to the two public RPCs with `urllib` and filters on pinned event topics. It
re-derives the origin swap, the Lasna transaction (which must embed the origin hash and request the exact
callback payload), the delivery, every `RuleProtected` field including the attempt id, the mUSDC transfer to the
owner, and the millisecond difference between the two Base block headers — and fails if the record and the chain
disagree.

Result of this run: **51 checks `[ok]`, 0 mismatches, exit code 0**, ending with

```console
All checks in this script match the record.
Not checked here: the historical fires() counter, the deployment's whole rule history, the reactive contract's
debt and funding, the callback proxy's upgrade authority, and whether the compiled source equals the deployed
runtime bytes.
```

## 4. The market replay (needs network, no key)

```console
$ python3 ops/replay_market.py fetch --days 7    # 173,693 + 46,198 swaps, cached under analysis/
$ python3 ops/replay_market.py run --days 7
```

`fetch` needs a public RPC and takes a few minutes; it writes about 32 MB of raw swaps to `analysis/cache/`,
which is **not** committed. `run` therefore stops with `missing cache …; run: python3 ops/replay_market.py fetch
--days 7` if you have not fetched — that is the one command line in this file that needs the network before it
works. `analysis/replay.json` (the tables this produced) *is* committed, so you can read the result without
running anything. `docs/REPLAY.md` holds the tables: the stop's outcome against holding, the sale's own price
impact at the pool's real Uniswap-v3 depth, and the sandwich boundary.

## 5. The mutant sweep (needs network for `forge`'s toolchain only)

```console
$ python3 script/mutants.py
```

226 single-point mutants, six operators, one decision per mutant; a survivor, a skip or a compile error exits
non-zero. It reverts `src/` with `git checkout` between mutants, so it refuses to start on a tree with uncommitted
changes in `src/` — a guard added after the sweep ate uncommitted work during this release.

## What nobody can reproduce from here

The two chains' own behaviour is not reproducible, only checkable: Reactive Lasna's ~1 s blocks, the relayer's gas
budget for a callback, and Base Sepolia's 200 ms blocks. §2 models them; §3 checks what they produced.
