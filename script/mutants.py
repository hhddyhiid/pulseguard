
#!/usr/bin/env python3
"""Mutation testing for PulseGuard.

Each mutant is a single, meaningful change to one guard rule, one mirror rule or one piece of the pools'
arithmetic. A mutant is *killed* when the test suite fails with it in place; it *survives* (a hole in the
suite) when every test still passes. The script restores the source from git after every run, so it never
leaves the tree modified.

    python3 script/mutants.py                # every mutant, with a per-operator table
    python3 script/mutants.py --cat ARITH    # one operator class
    python3 script/mutants.py --only 7       # one mutant, verbose
    python3 script/mutants.py --list         # the catalogue, no compilation
    python3 script/mutants.py --from 1 --to 40   # a slice, so a slow machine can spread the sweep

The six operators are the ones a reviewer would expect, applied by hand rather than by a generic tool, so
every mutant names a decision the project actually makes:

    DELETE  a check the code performs is removed
    COND    a condition (or the branch it guards) is inverted or replaced
    CONST   a constant, a scale or a fixed value is changed
    BOUND   a >= / > / <= / < boundary moves by one
    ARITH   an arithmetic step is changed or dropped
    RETURN  a returned value is replaced by a different one

A compile error is reported as INVALID, never as killed: a mutant that does not build proves nothing.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
GUARD = "src/guard/PositionGuard.sol"
REACTIVE = "src/reactive/PulseGuardReactive.sol"
OPERATORS = ["DELETE", "COND", "CONST", "BOUND", "ARITH", "RETURN"]

# (id, file, operator, needle, replacement, what the mutation removes)
MUTANTS = [

    # =====================================================================================
    # PositionGuard.sol - the vault that holds the money
    # =====================================================================================
    # -- the delivery-time corroboration (this release) -------------------------------------------------------
    (900, 'src/guard/PositionGuard.sol', 'DELETE',
     'if (compAt == 0 || (block.timestamp > compAt && block.timestamp - compAt > COMPARISON_TTL)) {',
     'if (false) {', 'the comparison venue freshness window at delivery'),
    (901, 'src/guard/PositionGuard.sol', 'DELETE',
     'if (diff * BPS > execPrice * MAX_VENUE_DEVIATION_BPS) {',
     'if (false) {', 'the venue band re-checked at delivery'),
    (902, 'src/guard/PositionGuard.sol', 'DELETE',
     'if (bytes(lost).length != 0) {',
     'if (false) {', 'refusing the sale when corroboration is lost'),
    (903, 'src/guard/PositionGuard.sol', 'DELETE',
     'if (comparisonPool_ == address(0) || comparisonPool_ == pool_) revert InvalidComparisonPool(comparisonPool_);',
     'if (false) revert InvalidComparisonPool(comparisonPool_);', 'requiring a distinct comparison venue'),
    (904, 'src/guard/PositionGuard.sol', 'CONST', 'uint64 public constant COMPARISON_TTL = 300;',
     'uint64 public constant COMPARISON_TTL = 0;', 'the comparison window itself'),
    (905, 'src/amm/PulsePool.sol', 'DELETE', 'lastSyncAt = uint64(block.timestamp);\n        emit Swap(',
     'emit Swap(', "stamping the venue's publication time on a trade"),
    # -- DELETE ----------------------------------------------------------------------------------------------
    (1, 'src/guard/PositionGuard.sol', 'DELETE', 'if (rule_.minOutAbsolute > effectiveMinOut) effectiveMinOut = rule_.minOutAbsolute;',
     'if (false) effectiveMinOut = rule_.minOutAbsolute;', "the user's absolute floor"),
    (2, 'src/guard/PositionGuard.sol', 'DELETE', 'if (liveOut < rule_.minOutAbsolute) return "BELOW_USER_FLOOR";',
     'if (false) return "BELOW_USER_FLOOR";', 'refusing a fill under the absolute floor'),
    (3, 'src/guard/PositionGuard.sol', 'DELETE', 'if (spot > rule_.stopPrice) return "VENUE_ABOVE_STOP";',
     'if (false) return "VENUE_ABOVE_STOP";', 'the destination-side confirmation of the stop'),
    (4, 'src/guard/PositionGuard.sol', 'DELETE', 'if (triggerPrice_ > rule_.stopPrice) return "PRICE_ABOVE_STOP";',
     'if (false) return "PRICE_ABOVE_STOP";', 'refusing a quote above the stop'),
    (5, 'src/guard/PositionGuard.sol', 'DELETE', 'rule.lastAttempt = attemptId_;',
     'rule.lastAttempt = rule.lastAttempt;', 'recording the attempt'),
    (6, 'src/guard/PositionGuard.sol', 'DELETE', 'if (attemptId_ == 0 || attemptId_ > MAX_ATTEMPTS) {',
     'if (false) {', 'the attempt-id range'),
    (7, 'src/guard/PositionGuard.sol', 'DELETE', """if (rule_.attempts >= MAX_ATTEMPTS) {
                _endRule(user_, rule_, amountIn, "SWAP_REVERTED");""",
     """if (false) {
                _endRule(user_, rule_, amountIn, "SWAP_REVERTED");""", 'the bounded failure path after a reverted swap'),
    (8, 'src/guard/PositionGuard.sol', 'DELETE', """rule_.active = false;
        rule_.executed = true;""",
     'rule_.executed = true;', 'disarming the rule when it executes'),
    (9, 'src/guard/PositionGuard.sol', 'DELETE', 'if (block.timestamp > decidedAt_ && block.timestamp - decidedAt_ > CALLBACK_TTL) {',
     'if (false) {', 'the callback TTL'),
    (10, 'src/guard/PositionGuard.sol', 'DELETE', 'if (observedAt_ == 0 || (block.timestamp > observedAt_ && block.timestamp - observedAt_ > MAX_QUOTE_AGE)) {',
     'if (false) {', 'the quote-age check'),
    (11, 'src/guard/PositionGuard.sol', 'DELETE', 'if (decidedAt_ > block.timestamp + MAX_TRIGGER_SKEW) {',
     'if (false) {', 'the future-trigger check'),
    (12, 'src/guard/PositionGuard.sol', 'DELETE', """if (paused) revert Paused();

        Rule storage rule = rules[user_];""",
     'Rule storage rule = rules[user_];', 'the pause on the callback path'),
    (13, 'src/guard/PositionGuard.sol', 'DELETE', """    function fund(uint256 amount_) external nonReentrant {
        if (amount_ == 0) revert ZeroAmount();""",
     '    function fund(uint256 amount_) external nonReentrant {', 'guard: funding zero WETH'),
    (14, 'src/guard/PositionGuard.sol', 'DELETE', """        if (paused) revert Paused();
        if (amountWeth_ == 0) revert ZeroAmount();""",
     '        if (amountWeth_ == 0) revert ZeroAmount();', 'guard: a paused guard refusing a new rule'),
    (15, 'src/guard/PositionGuard.sol', 'DELETE', """        if (amountWeth_ == 0) revert ZeroAmount();
        if (amountWeth_ > MAX_POSITION_WEI) revert ZeroAmount();""",
     '        if (amountWeth_ > MAX_POSITION_WEI) revert ZeroAmount();', 'guard: arming a rule over zero WETH'),
    (16, 'src/guard/PositionGuard.sol', 'DELETE', """        if (amountWeth_ > MAX_POSITION_WEI) revert ZeroAmount();
        if (stopPrice_ == 0) revert InvalidStopPrice();""",
     '        if (stopPrice_ == 0) revert InvalidStopPrice();', 'guard: the position-size ceiling'),
    (17, 'src/guard/PositionGuard.sol', 'DELETE', """        if (stopPrice_ == 0) revert InvalidStopPrice();
        if (maxSlippageBps_ == 0""",
     '        if (maxSlippageBps_ == 0', 'guard: a zero stop price'),
    (18, 'src/guard/PositionGuard.sol', 'DELETE', '        if (maxSlippageBps_ == 0 || maxSlippageBps_ > MAX_USER_SLIPPAGE_BPS) revert InvalidSlippage();',
     '        if (false) revert InvalidSlippage();', 'guard: the accepted-slippage window'),
    (19, 'src/guard/PositionGuard.sol', 'DELETE', '        if (rule.active) revert RuleActive();',
     '        if (false) revert RuleActive();', 'guard: one live rule per user'),
    (20, 'src/guard/PositionGuard.sol', 'DELETE', '        if (activeRules >= MAX_ACTIVE_RULES) revert RuleCapReached();',
     '        if (false) revert RuleCapReached();', 'guard: the active-rule cap'),
    (21, 'src/guard/PositionGuard.sol', 'DELETE', """        uint256 free = freeBalance(msg.sender);
        if (free < amountWeth_) revert InsufficientBalance(amountWeth_, free);""",
     """        uint256 free = freeBalance(msg.sender);
        if (false) revert InsufficientBalance(amountWeth_, free);""", 'guard: arming above the free escrow'),
    (22, 'src/guard/PositionGuard.sol', 'DELETE', '        if (quoted == 0) revert UnpriceablePosition();',
     '        if (false) revert UnpriceablePosition();', 'guard: refusing a rule the venue prices at zero'),
    (23, 'src/guard/PositionGuard.sol', 'DELETE', '        if (minOutAbsolute_ > quoted) revert UnpriceablePosition();',
     '        if (false) revert UnpriceablePosition();', 'guard: an absolute floor the venue cannot pay'),
    (24, 'src/guard/PositionGuard.sol', 'DELETE', '        require(rule.active, "no active rule");',
     '        require(true, "no active rule");', 'guard: cancelling a rule that is not live'),
    (25, 'src/guard/PositionGuard.sol', 'DELETE', """        rule.active = false;
        rule.updatedAt = uint64(block.timestamp);
        activeRules -= 1;
        emit RuleCancelled(""",
     """        rule.updatedAt = uint64(block.timestamp);
        activeRules -= 1;
        emit RuleCancelled(""", 'guard: disarming the rule on cancel'),
    (26, 'src/guard/PositionGuard.sol', 'DELETE', """        activeRules -= 1;
        emit RuleCancelled(msg.sender, rule.amountWeth, rule.nonce, block.timestamp);""",
     '        emit RuleCancelled(msg.sender, rule.amountWeth, rule.nonce, block.timestamp);', 'guard: freeing the rule slot on cancel'),
    (27, 'src/guard/PositionGuard.sol', 'DELETE', '        if (rule.nonce == 0) revert NothingToSync();',
     '        if (false) revert NothingToSync();', 'guard: announcing a rule that never existed'),
    (28, 'src/guard/PositionGuard.sol', 'DELETE', '        if (!rule.active && balance[msg.sender] == 0) revert NothingToSync();',
     '        if (false) revert NothingToSync();', 'guard: announcing after the escrow is gone'),
    (29, 'src/guard/PositionGuard.sol', 'DELETE', '        if (last != 0 && block.timestamp < uint256(last) + SYNC_COOLDOWN) revert SyncTooSoon();',
     '        if (false) revert SyncTooSoon();', 'guard: the per-address sync cooldown'),
    (30, 'src/guard/PositionGuard.sol', 'DELETE', '        lastSyncAt[msg.sender] = uint64(block.timestamp);',
     '        lastSyncAt[msg.sender] = 0;', 'guard: recording a sync'),
    (31, 'src/guard/PositionGuard.sol', 'DELETE', """    function withdraw(uint256 amount_) external nonReentrant {
        if (amount_ == 0) revert ZeroAmount();""",
     '    function withdraw(uint256 amount_) external nonReentrant {', 'guard: withdrawing zero'),
    (32, 'src/guard/PositionGuard.sol', 'DELETE', """        if (rule.active && rule.amountWeth <= held) {
            return held - rule.amountWeth;
        }""",
     """        if (false) {
            return held - rule.amountWeth;
        }""", 'guard: escrow held by a live rule'),
    (33, 'src/guard/PositionGuard.sol', 'DELETE', """    ) external onlyServiceProvider onlyCallbackSender(reactive_) nonReentrant {
        if (paused) revert Paused();""",
     '    ) external onlyServiceProvider onlyCallbackSender(reactive_) nonReentrant {', 'guard: the pause on the callback path'),
    (34, 'src/guard/PositionGuard.sol', 'DELETE', """        Rule storage rule = rules[user_];
        if (!rule.active) {
            // The mirror was ahead of us""",
     """        Rule storage rule = rules[user_];
        if (false) {
            // The mirror was ahead of us""", 'guard: a callback for a rule that is not live'),
    (35, 'src/guard/PositionGuard.sol', 'DELETE', """        if (rule.nonce != nonce_) {
            // The user re-armed""",
     """        if (false) {
            // The user re-armed""", 'guard: the rule-version binding'),
    (36, 'src/guard/PositionGuard.sol', 'DELETE', '        if (attemptId_ == 0 || attemptId_ > MAX_ATTEMPTS) {',
     '        if (false) {', 'guard: the attempt-id range'),
    (37, 'src/guard/PositionGuard.sol', 'DELETE', '        if (decidedAt_ > block.timestamp + MAX_TRIGGER_SKEW) {',
     '        if (false) {', 'guard: a decision from the future'),
    (38, 'src/guard/PositionGuard.sol', 'DELETE', '        if (block.timestamp > decidedAt_ && block.timestamp - decidedAt_ > CALLBACK_TTL) {',
     '        if (false) {', 'guard: the callback TTL'),
    (39, 'src/guard/PositionGuard.sol', 'DELETE', '        if (observedAt_ > block.timestamp + MAX_TRIGGER_SKEW) {',
     '        if (false) {', 'guard: a price observation from the future'),
    (40, 'src/guard/PositionGuard.sol', 'DELETE', '        if (observedAt_ == 0 || (block.timestamp > observedAt_ && block.timestamp - observedAt_ > MAX_QUOTE_AGE)) {',
     '        if (false) {', 'guard: the quote-age check'),
    (41, 'src/guard/PositionGuard.sol', 'DELETE', '        rule.lastAttempt = attemptId_;',
     '        rule.lastAttempt = rule.lastAttempt;', 'guard: recording the attempt id'),
    (42, 'src/guard/PositionGuard.sol', 'DELETE', '        if (triggerPrice_ > rule_.stopPrice) return "PRICE_ABOVE_STOP";',
     '        if (false) return "PRICE_ABOVE_STOP";', 'guard: refusing a quote above the stop'),
    (43, 'src/guard/PositionGuard.sol', 'DELETE', """        address pool_ = pool;
        if (pool_ == address(0)) return "POOL_NOT_SET";""",
     '        address pool_ = pool;', 'guard: the unset-venue refusal'),
    (44, 'src/guard/PositionGuard.sol', 'DELETE', '        if (spot == type(uint256).max) return "VENUE_UNAVAILABLE";',
     '        if (false) return "VENUE_UNAVAILABLE";', 'guard: the unpriceable-venue refusal'),
    (45, 'src/guard/PositionGuard.sol', 'DELETE', '        if (spot > rule_.stopPrice) return "VENUE_ABOVE_STOP";',
     '        if (false) return "VENUE_ABOVE_STOP";', "guard: the venue's own confirmation of the stop"),
    (46, 'src/guard/PositionGuard.sol', 'DELETE', """        uint256 liveOut = IPulsePool(pool_).quoteOut(address(weth), rule_.amountWeth);
        if (liveOut == 0) return "NO_LIQUIDITY";""",
     """        uint256 liveOut = IPulsePool(pool_).quoteOut(address(weth), rule_.amountWeth);
        if (false) return "NO_LIQUIDITY";""", 'guard: the no-liquidity refusal'),
    (47, 'src/guard/PositionGuard.sol', 'DELETE', '        if (liveOut < rule_.minOutAbsolute) return "BELOW_USER_FLOOR";',
     '        if (false) return "BELOW_USER_FLOOR";', 'guard: the absolute floor at execution time'),
    (48, 'src/guard/PositionGuard.sol', 'DELETE', """        rule_.active = false;
        rule_.executed = true;
        rule_.updatedAt = uint64(block.timestamp);""",
     """        rule_.executed = true;
        rule_.updatedAt = uint64(block.timestamp);""", 'guard: disarming a rule that executed'),
    (49, 'src/guard/PositionGuard.sol', 'DELETE', """            rule_.active = true;
            rule_.executed = false;
            rule_.attempts += 1;""",
     """            rule_.executed = false;
            rule_.attempts += 1;""", 'guard: keeping the rule armed after a failed swap'),
    (50, 'src/guard/PositionGuard.sol', 'DELETE', """            rule_.attempts += 1;
            rule_.updatedAt = uint64(block.timestamp);
            if (rule_.attempts >= MAX_ATTEMPTS) {""",
     """            rule_.updatedAt = uint64(block.timestamp);
            if (rule_.attempts >= MAX_ATTEMPTS) {""", 'guard: counting a failed swap as an attempt'),
    (51, 'src/guard/PositionGuard.sol', 'DELETE', """            if (rule_.attempts >= MAX_ATTEMPTS) {
                _endRule(user_, rule_, amountIn, "SWAP_REVERTED");""",
     """            if (false) {
                _endRule(user_, rule_, amountIn, "SWAP_REVERTED");""", 'guard: the bounded failure path'),
    (52, 'src/guard/PositionGuard.sol', 'DELETE', """        balance[user_] -= amountIn;
        activeRules -= 1;""",
     '        balance[user_] -= amountIn;', 'guard: freeing the rule slot after a sale'),
    (53, 'src/guard/PositionGuard.sol', 'DELETE', '        if (!usdc.transfer(user_, amountOut)) revert TransferFailed();',
     '        if (false) revert TransferFailed();', 'guard: a failed payout reverting the sale'),
    (54, 'src/guard/PositionGuard.sol', 'DELETE', """        rule_.updatedAt = uint64(block.timestamp);
        activeRules -= 1;
        emit RuleFailed(""",
     """        rule_.updatedAt = uint64(block.timestamp);
        emit RuleFailed(""", 'guard: releasing the slot of an ended rule'),
    (55, 'src/guard/PositionGuard.sol', 'DELETE', '        if (wethReserve == 0 || usdcReserve == 0) return type(uint256).max;',
     '        if (false) return type(uint256).max;', 'guard: an empty venue is unpriced'),
    (56, 'src/guard/PositionGuard.sol', 'DELETE', '            if (rule.minOutAbsolute > userFloor_) userFloor_ = rule.minOutAbsolute;',
     '            if (false) userFloor_ = rule.minOutAbsolute;', 'guard: the preview floor carrying the absolute floor'),
    (57, 'src/guard/PositionGuard.sol', 'DELETE', """        if (
            !(
                (token0 == address(weth_) && token1 == address(usdc_))
                    || (token0 == address(usdc_) && token1 == address(weth_))
            )
        ) {
            revert PoolPairMismatch(token0, token1);
        }""",
     """        if (false) {
            revert PoolPairMismatch(token0, token1);
        }""", 'guard: binding the venue to this pair'),
    (58, 'src/guard/PositionGuard.sol', 'DELETE', """        uint8 usdcDecimals = usdc_.decimals();
        if (usdcDecimals > 18) revert ZeroAddress();""",
     '        uint8 usdcDecimals = usdc_.decimals();', 'guard: a USDC side with unusable decimals'),
    # -- COND ------------------------------------------------------------------------------------------------
    (59, 'src/guard/PositionGuard.sol', 'COND', """if (rule.nonce != nonce_) {
            // The user re-armed while this callback was in flight""",
     """if (rule.nonce > nonce_) {
            // The user re-armed while this callback was in flight""", 'the rule-version binding'),
    (60, 'src/guard/PositionGuard.sol', 'COND', '        if (depth == 0 || amountWeth_ > depth / 2) revert UnpriceablePosition();',
     '        if (depth == 0) revert UnpriceablePosition();', 'guard: the half-depth ceiling itself'),
    (61, 'src/guard/PositionGuard.sol', 'COND', """        rule.active = true;
        rule.executed = false;""",
     """        rule.active = false;
        rule.executed = false;""", 'guard: arming the rule'),
    (62, 'src/guard/PositionGuard.sol', 'COND', '        if (rule_.minOutAbsolute > effectiveMinOut) effectiveMinOut = rule_.minOutAbsolute;',
     '        if (rule_.minOutAbsolute < effectiveMinOut) effectiveMinOut = rule_.minOutAbsolute;', 'guard: the highest of the three floors'),
    (63, 'src/guard/PositionGuard.sol', 'COND', """    function _endRule(address user_, Rule storage rule_, uint256 amountIn_, string memory reason_) private {
        rule_.active = false;""",
     """    function _endRule(address user_, Rule storage rule_, uint256 amountIn_, string memory reason_) private {
        rule_.active = true;""", 'guard: a rule that ends is disarmed'),
    (64, 'src/guard/PositionGuard.sol', 'COND', '        bool wethIsToken0 = IPulsePool(pool_).token0() == address(weth);',
     '        bool wethIsToken0 = IPulsePool(pool_).token0() != address(weth);', 'guard: which side of the venue is WETH'),
    # -- CONST -----------------------------------------------------------------------------------------------
    (65, 'src/guard/PositionGuard.sol', 'CONST', """        rule.maxSlippageBps = maxSlippageBps_;
        rule.minOutAbsolute = minOutAbsolute_;""",
     """        rule.maxSlippageBps = 0;
        rule.minOutAbsolute = minOutAbsolute_;""", "guard: storing the user's tolerance"),
    (66, 'src/guard/PositionGuard.sol', 'CONST', """        rule.maxSlippageBps = maxSlippageBps_;
        rule.minOutAbsolute = minOutAbsolute_;""",
     """        rule.maxSlippageBps = maxSlippageBps_;
        rule.minOutAbsolute = 0;""", "guard: storing the user's absolute floor"),
    (67, 'src/guard/PositionGuard.sol', 'CONST', '        price_ = (usdcReserve * usdcScale * 1e18) / wethReserve;',
     '        price_ = (usdcReserve * usdcScale * 1e17) / wethReserve;', 'guard: the venue spot price scale'),
    (68, 'src/guard/PositionGuard.sol', 'CONST', '    uint16 public constant MAX_USER_SLIPPAGE_BPS = 2_000;',
     '    uint16 public constant MAX_USER_SLIPPAGE_BPS = 3_000;', 'guard: the slippage ceiling'),
    (69, 'src/guard/PositionGuard.sol', 'CONST', '    uint64 public constant CALLBACK_TTL = 300;',
     '    uint64 public constant CALLBACK_TTL = 600;', 'guard: the callback TTL'),
    (70, 'src/guard/PositionGuard.sol', 'CONST', '    uint64 public constant MAX_QUOTE_AGE = 3_600;',
     '    uint64 public constant MAX_QUOTE_AGE = 7_200;', 'guard: the quote-age window'),
    (71, 'src/guard/PositionGuard.sol', 'CONST', '    uint8 public constant MAX_ATTEMPTS = 5;',
     '    uint8 public constant MAX_ATTEMPTS = 6;', 'guard: the attempt budget'),
    (72, 'src/guard/PositionGuard.sol', 'CONST', '    uint256 public constant MAX_ACTIVE_RULES = 28;',
     '    uint256 public constant MAX_ACTIVE_RULES = 29;', 'guard: the active-rule cap'),
    (73, 'src/guard/PositionGuard.sol', 'CONST', '    uint64 public constant SYNC_COOLDOWN = 60;',
     '    uint64 public constant SYNC_COOLDOWN = 0;', 'guard: the sync cooldown'),
    # -- BOUND -----------------------------------------------------------------------------------------------
    (74, 'src/guard/PositionGuard.sol', 'BOUND', 'if (attemptId_ <= rule.lastAttempt) {',
     'if (false) {', 'duplicate-attempt rejection'),
    (75, 'src/guard/PositionGuard.sol', 'BOUND', 'if (free < amount_) revert InsufficientBalance(amount_, free);',
     'if (free + 1 < amount_) revert InsufficientBalance(amount_, free);', 'the exact withdrawal bound'),
    (76, 'src/guard/PositionGuard.sol', 'BOUND', '        if (free < amount_) revert InsufficientBalance(amount_, free);',
     '        if (free + 1 < amount_) revert InsufficientBalance(amount_, free);', 'guard: the exact withdrawal bound'),
    (77, 'src/guard/PositionGuard.sol', 'BOUND', '        if (attemptId_ == 0 || attemptId_ > MAX_ATTEMPTS) {',
     '        if (attemptId_ == 0 || attemptId_ >= MAX_ATTEMPTS) {', 'guard: the last attempt id the mirror may issue'),
    (78, 'src/guard/PositionGuard.sol', 'BOUND', '        if (attemptId_ <= rule.lastAttempt) {',
     '        if (attemptId_ < rule.lastAttempt) {', 'guard: a redelivered attempt id'),
    (79, 'src/guard/PositionGuard.sol', 'BOUND', '        if (liveOut < rule_.minOutAbsolute) return "BELOW_USER_FLOOR";',
     '        if (liveOut <= rule_.minOutAbsolute) return "BELOW_USER_FLOOR";', 'guard: a fill exactly at the absolute floor'),
    (80, 'src/guard/PositionGuard.sol', 'BOUND', """    function _refuseAttempt(address user_, Rule storage rule_, string memory reason_, uint256 attemptId_) private {
        rule_.attempts += 1;
        rule_.updatedAt = uint64(block.timestamp);
        if (rule_.attempts >= MAX_ATTEMPTS) {""",
     """    function _refuseAttempt(address user_, Rule storage rule_, string memory reason_, uint256 attemptId_) private {
        rule_.attempts += 1;
        rule_.updatedAt = uint64(block.timestamp);
        if (rule_.attempts > MAX_ATTEMPTS) {""", 'guard: the fifth refusal ending the rule'),
    # -- ARITH -----------------------------------------------------------------------------------------------
    (81, 'src/guard/PositionGuard.sol', 'ARITH', 'uint256 userFloor = (liveOut * (BPS - rule_.maxSlippageBps)) / BPS;',
     'uint256 userFloor = 0;', 'the quote-relative slippage floor'),
    (82, 'src/guard/PositionGuard.sol', 'ARITH', 'balance[user_] -= amountIn;',
     'balance[user_] = balance[user_];', "debiting the seller's escrow"),
    (83, 'src/guard/PositionGuard.sol', 'ARITH', 'if (depth == 0 || amountWeth_ > depth / 2) revert UnpriceablePosition();',
     'if (depth == 0 || amountWeth_ > depth * 2) revert UnpriceablePosition();', 'the depth limit on a position'),
    (84, 'src/guard/PositionGuard.sol', 'ARITH', '        if (depth == 0 || amountWeth_ > depth / 2) revert UnpriceablePosition();',
     '        if (depth == 0 || amountWeth_ > depth * 2) revert UnpriceablePosition();', 'guard: the depth limit on a position'),
    (85, 'src/guard/PositionGuard.sol', 'ARITH', """        rule.nonce += 1;
        rule.active = true;""",
     """        rule.nonce += 2;
        rule.active = true;""", 'guard: the rule version the mirror reads'),
    (86, 'src/guard/PositionGuard.sol', 'ARITH', """        activeRules += 1;

        emit RuleRegistered(""",
     """        activeRules += 2;

        emit RuleRegistered(""", 'guard: the active-rule counter'),
    (87, 'src/guard/PositionGuard.sol', 'ARITH', """        balance[msg.sender] -= amount_;
        if (!weth.transfer(msg.sender, amount_)) revert TransferFailed();""",
     """        balance[msg.sender] = balance[msg.sender];
        if (!weth.transfer(msg.sender, amount_)) revert TransferFailed();""", 'guard: debiting a withdrawal'),
    (88, 'src/guard/PositionGuard.sol', 'ARITH', '        uint256 userFloor = (liveOut * (BPS - rule_.maxSlippageBps)) / BPS;',
     '        uint256 userFloor = (liveOut * (BPS - rule_.maxSlippageBps)) / 1;', 'guard: the quote-relative slippage floor'),
    (89, 'src/guard/PositionGuard.sol', 'ARITH', """    function _refuseAttempt(address user_, Rule storage rule_, string memory reason_, uint256 attemptId_) private {
        rule_.attempts += 1;""",
     """    function _refuseAttempt(address user_, Rule storage rule_, string memory reason_, uint256 attemptId_) private {
        rule_.attempts += 2;""", 'guard: one refusal, one attempt'),
    # -- RETURN ----------------------------------------------------------------------------------------------
    (90, 'src/guard/PositionGuard.sol', 'RETURN', 'uint256 effectiveMinOut = minOut_ > userFloor ? minOut_ : userFloor;',
     'uint256 effectiveMinOut = minOut_;', 'raising the reactive floor to the local one'),
    (91, 'src/guard/PositionGuard.sol', 'RETURN', """        if (rule.active && rule.amountWeth <= held) {
            return held - rule.amountWeth;
        }""",
     """        if (true) {
            return held;
        }""", 'guard: free balance equals the escrow'),
    (92, 'src/guard/PositionGuard.sol', 'RETURN', '        uint256 effectiveMinOut = minOut_ > userFloor ? minOut_ : userFloor;',
     '        uint256 effectiveMinOut = minOut_;', 'guard: raising the reactive floor to the local one'),
    (93, 'src/guard/PositionGuard.sol', 'RETURN', '        return IPulsePool(pool).token0() == address(weth) ? reserve0 : reserve1;',
     '        return IPulsePool(pool).token0() == address(weth) ? reserve1 : reserve0;', 'guard: reading the WETH reserve'),

    # =====================================================================================
    # PulseGuardReactive.sol - the brain on Lasna
    # =====================================================================================
    # -- DELETE ----------------------------------------------------------------------------------------------
    (94, 'src/reactive/PulseGuardReactive.sol', 'DELETE', 'if (diff > band) {',
     'if (false) {', 'the anomaly veto'),
    (95, 'src/reactive/PulseGuardReactive.sol', 'DELETE', 'if (fresh == 0 || agreeing == 0) {',
     'if (false) {', 'the quorum requirement'),
    (96, 'src/reactive/PulseGuardReactive.sol', 'DELETE', 'if (nowTs > published && nowTs - published > MAX_QUOTE_AGE) return type(uint256).max;',
     'if (false) return type(uint256).max;', 'the freshness of a mirrored venue quote'),
    (97, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        require(slippageBps_ <= MAX_SLIPPAGE_BPS, "slippage");
        require(guard == address(0), "destination fixed"); // one shot, at deployment""",
     """        require(true, "slippage");
        require(guard == address(0), "destination fixed"); // one shot, at deployment""", 'reactive: the destination slippage ceiling'),
    (98, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(guard == address(0), "destination fixed"); // one shot, at deployment',
     '        require(true, "destination fixed"); // one shot, at deployment', 'reactive: the one-shot destination'),
    (99, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """    function setSlippage(uint16 slippageBps_) external onlyOwner {
        require(slippageBps_ <= MAX_SLIPPAGE_BPS, "slippage");""",
     """    function setSlippage(uint16 slippageBps_) external onlyOwner {
        require(true, "slippage");""", 'reactive: the slippage ceiling on the setter'),
    (100, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(gasLimit_ >= MIN_CALLBACK_GAS_LIMIT, "gas");',
     '        require(true, "gas");', 'reactive: the callback gas floor'),
    (101, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(!venues[pool_].registered, "registered");',
     '        require(true, "registered");', 'reactive: a venue registered twice'),
    (102, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(usdcScale_ > 0 && usdcScale_ <= 1e18, "scale");',
     '        require(true, "scale");', 'reactive: the USDC scale window'),
    (103, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(execPool != pool_, "exec venue");',
     '        require(true, "exec venue");', 'reactive: removing the execution venue'),
    (104, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(venues[pool_].chainId == destChainId, "wrong chain");',
     '        require(true, "wrong chain");', 'reactive: an execution venue on another chain'),
    (105, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(execPool == address(0), "exec venue fixed");',
     '        require(true, "exec venue fixed");', 'reactive: the one-shot execution venue'),
    (106, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        require(destChainId != 0, "destination first");',
     '        require(true, "destination first");', 'reactive: a venue committed before the destination'),
    (107, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """    function react(LogRecord memory log_) external onlySystem {
        if (paused) return;""",
     '    function react(LogRecord memory log_) external onlySystem {', 'reactive: doing nothing while paused'),
    (108, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (log_.blockNumber == venue.lastBlock && log_.logIndex <= venue.lastIndex) return false;',
     '        if (false) return false;', 'reactive: an already-applied log'),
    (109, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '            if (v0 > type(uint112).max || v1 > type(uint112).max) {',
     '            if (false) {', 'reactive: a V2 payload with set high bits'),
    (110, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (usdcReserve == 0 || wethReserve == 0) {',
     '        if (false) {', 'reactive: a venue with an empty side'),
    (111, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (usdcReserve > PulseMath.MAX_RESERVE || wethReserve > PulseMath.MAX_RESERVE) {',
     '        if (false) {', 'reactive: a reserve above the arithmetic ceiling'),
    (112, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '            if (published > venue.originTs) {',
     '            if (false) {', 'reactive: the same price republished later'),
    (113, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (originTs_ > block.timestamp + MAX_ORIGIN_SKEW || originTs_ > type(uint64).max) {',
     '        if (false) {', 'reactive: a wild origin timestamp'),
    (114, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (toleranceWord == 0 || toleranceWord > 2_000) {',
     '        if (false) {', 'reactive: an unusable tolerance in a registration'),
    (115, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (amountWeth == 0 || stopPrice == 0) {',
     '        if (false) {', 'reactive: a rule with no size or no stop'),
    (116, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (amountWeth > PulseMath.MAX_RESERVE) {',
     '        if (false) {', 'reactive: a rule too large to price'),
    (117, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        if (nonce == 0) {
            emit RuleRejected(user, "INVALID_RULE");""",
     """        if (false) {
            emit RuleRejected(user, "INVALID_RULE");""", 'reactive: a rule version of zero'),
    (118, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        if (nonce < rule.nonce) {
            emit RuleVersionMismatch(user, nonce, rule.nonce);""",
     """        if (false) {
            emit RuleVersionMismatch(user, nonce, rule.nonce);""", 'reactive: an older registration arriving late'),
    (119, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '            if (inTable[user]) return false;',
     '            if (false) return false;', 'reactive: a re-announcement of the tracked version'),
    (120, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '            if (rule.status != RuleStatus.None) {',
     '            if (false) {', 'reactive: reviving a settled version'),
    (121, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """            if (ruleUsers.length >= MAX_RULES) {
                _reclaimDeadSlots();""",
     """            if (false) {
                _reclaimDeadSlots();""", 'reactive: the rule-table cap'),
    (122, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '            bool retrying = rule.status == RuleStatus.Abandoning && rule.pendingUntil != type(uint64).max;',
     '            bool retrying = false;', "reactive: an abandoning rule's slot"),
    (123, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        if (rule.status == RuleStatus.Pending) {
            rule.status = RuleStatus.Armed;""",
     """        if (false) {
            rule.status = RuleStatus.Armed;""", 'reactive: re-arming after a refusal'),
    (124, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        if (nonce == 0) return;
""",
     """        if (nonce == 0 && false) return;
""", 'reactive: an end-of-rule event naming version zero'),
    (125, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        if (nonce < rule.nonce) {
            // A callback for an older rule version""",
     """        if (false) {
            // A callback for an older rule version""", 'reactive: a stale end-of-rule event'),
    (126, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (_word(log_.data, 3) != 14 || _word(log_.data, 4) != uint256(REASON_NO_ACTIVE_RULE)) return;',
     '        if (false) return;', 'reactive: the NO_ACTIVE_RULE reason'),
    (127, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (guard_ == address(0) || execPool_ == address(0)) return;',
     '        if (false) return;', 'reactive: no decision without a guard and a venue'),
    (128, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (referencePrice == type(uint256).max) return;',
     '        if (false) return;', 'reactive: no decision without a price'),
    (129, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (triggerPrice == type(uint256).max) return;',
     '        if (false) return;', 'reactive: no decision without corroboration'),
    (130, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        if (len == 0) return;

""",
     """        if (len == 0 && false) return;

""", 'reactive: an empty rule table'),
    (131, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '            if (ruleUsers.length != len_) break;',
     '            if (false) break;', 'reactive: stopping the walk when a slot is freed'),
    (132, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '                if (nowTs < rule.pendingUntil) continue; // a refused attempt waits out the cooldown',
     '                if (false) continue; // a refused attempt waits out the cooldown', 'reactive: the cooldown between attempts'),
    (133, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """                if (triggerPrice_ > rule.stopPrice) {
                    // Price recovered before the callback landed: re-arm instead of forcing the exit.""",
     """                if (false) {
                    // Price recovered before the callback landed: re-arm instead of forcing the exit.""", 'reactive: re-arming when the price recovers'),
    (134, 'src/reactive/PulseGuardReactive.sol', 'DELETE', """        rule_.attempts += 1;
        rule_.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;
        return false;""",
     """        rule_.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;
        return false;""", 'reactive: spending an attempt that could not be priced'),
    (135, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (sim_.weth + rule_.amountWeth > PulseMath.MAX_RESERVE) {',
     '        if (false) {', 'reactive: a sale that would fill the pool'),
    (136, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (expectedOut == 0) {',
     '        if (false) {', 'reactive: a quote with no depth behind it'),
    (137, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (nowTs > published && nowTs - published > MAX_QUOTE_AGE) return type(uint256).max;',
     '        if (false) return type(uint256).max;', 'reactive: a stale venue quote'),
    (138, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (published > nowTs && published - nowTs > MAX_ORIGIN_SKEW) return type(uint256).max;',
     '        if (false) return type(uint256).max;', 'reactive: a venue clock running ahead'),
    (139, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (venue_.usdcReserve == 0 || venue_.wethReserve == 0) return type(uint256).max;',
     '        if (false) return type(uint256).max;', 'reactive: an empty venue'),
    (140, 'src/reactive/PulseGuardReactive.sol', 'DELETE', '        if (report_) emit VenueAnomaly(pool, quote, referencePrice_);',
     '        if (false) emit VenueAnomaly(pool, quote, referencePrice_);', 'reactive: reporting the diverging venue'),
    # -- COND ------------------------------------------------------------------------------------------------
    (141, 'src/reactive/PulseGuardReactive.sol', 'COND', 'ok_ = false;',
     'ok_ = true;', 'marking a disagreeing venue as a block'),
    (142, 'src/reactive/PulseGuardReactive.sol', 'COND', '        if (topic0 == SYNC_TOPIC_0 || topic0 == SWAP_TOPIC_0 || topic0 == V2_SYNC_TOPIC_0) {',
     '        if (topic0 == SYNC_TOPIC_0 || topic0 == SWAP_TOPIC_0) {', 'reactive: the Uniswap-V2 sync shape'),
    (143, 'src/reactive/PulseGuardReactive.sol', 'COND', '            uint8 shape = topic0 == SWAP_TOPIC_0 ? 1 : (topic0 == V2_SYNC_TOPIC_0 ? 2 : 0);',
     '            uint8 shape = topic0 == SWAP_TOPIC_0 ? 2 : (topic0 == V2_SYNC_TOPIC_0 ? 1 : 0);', 'reactive: telling the three log shapes apart'),
    (144, 'src/reactive/PulseGuardReactive.sol', 'COND', '        if (log_.chainId != destChainId || log_.contractAddress != guard) return;',
     '        if (log_.chainId != destChainId && log_.contractAddress != guard) return;', 'reactive: a guard event from another chain'),
    (145, 'src/reactive/PulseGuardReactive.sol', 'COND', '        if (!venue.registered || venue.chainId != log_.chainId) return false;',
     '        if (!venue.registered) return false;', 'reactive: a venue log from another chain'),
    (146, 'src/reactive/PulseGuardReactive.sol', 'COND', '        uint256 usdcReserve = venue.usdcIsToken0 ? raw0 : raw1;',
     '        uint256 usdcReserve = venue.usdcIsToken0 ? raw1 : raw0;', 'reactive: which raw side is USDC'),
    (147, 'src/reactive/PulseGuardReactive.sol', 'COND', """        rule.status = RuleStatus.Armed;
        rule.pendingUntil = 0;""",
     """        rule.status = RuleStatus.Pending;
        rule.pendingUntil = 0;""", 'reactive: a mirrored rule is armed, not pending'),
    (148, 'src/reactive/PulseGuardReactive.sol', 'COND', '            bool live = rule.status == RuleStatus.Armed || rule.status == RuleStatus.Pending;',
     '            bool live = rule.status == RuleStatus.Armed;', "reactive: a pending rule's slot"),
    (149, 'src/reactive/PulseGuardReactive.sol', 'COND', '        if (nonce != rule.nonce || attemptId == 0 || attemptId != rule.attemptId) return;',
     '        if (nonce != rule.nonce || attemptId == 0) return;', 'reactive: an answer to an older attempt'),
    (150, 'src/reactive/PulseGuardReactive.sol', 'COND', '            if (nonce > rule.nonce || (nonce == rule.nonce && rule.status == RuleStatus.None)) {',
     '            if (nonce > rule.nonce) {', 'reactive: an untracked end-of-rule event'),
    (151, 'src/reactive/PulseGuardReactive.sol', 'COND', '        if (nonce == 0 || nonce != rule.nonce) return;',
     '        if (false) return;', 'reactive: an ignored callback for another version'),
    (152, 'src/reactive/PulseGuardReactive.sol', 'COND', '                if (triggerPrice_ > rule.stopPrice) continue;',
     '                if (triggerPrice_ < rule.stopPrice) continue;', 'reactive: a rule armed above the price'),
    (153, 'src/reactive/PulseGuardReactive.sol', 'COND', '        rule_.status = RuleStatus.Abandoning;',
     '        rule_.status = RuleStatus.Pending;', 'reactive: the abandoning window'),
    (154, 'src/reactive/PulseGuardReactive.sol', 'COND', '        if (acknowledgedPath) {',
     '        if (!acknowledgedPath) {', 'reactive: the acknowledged abandon path'),
    (155, 'src/reactive/PulseGuardReactive.sol', 'COND', '        uint256 bps = slippageBps < rule_.maxSlippageBps ? slippageBps : rule_.maxSlippageBps;',
     '        uint256 bps = slippageBps < rule_.maxSlippageBps ? rule_.maxSlippageBps : slippageBps;', 'reactive: the tighter of the two tolerances'),
    (156, 'src/reactive/PulseGuardReactive.sol', 'COND', '        rule_.status = RuleStatus.Pending;',
     '        rule_.status = RuleStatus.Armed;', 'reactive: the pending state after firing'),
    (157, 'src/reactive/PulseGuardReactive.sol', 'COND', '        if (fresh == 0 || agreeing == 0) {',
     '        if (fresh == 0) {', 'reactive: the agreeing vote requirement'),
    (158, 'src/reactive/PulseGuardReactive.sol', 'COND', '        corroborated_ = fresh_ >= 1 && agreeing_ >= 1 && disagreeing_ == 0;',
     '        corroborated_ = fresh_ >= 1 && agreeing_ >= 1;', 'reactive: the disagreeing venue in the status view'),
    # -- CONST -----------------------------------------------------------------------------------------------
    (159, 'src/reactive/PulseGuardReactive.sol', 'CONST', '        uint256 expected = shape == 2 ? 64 : (shape == 0 ? 96 : 160);',
     '        uint256 expected = shape == 2 ? 64 : (shape == 0 ? 128 : 160);', 'reactive: the Sync payload length'),
    (160, 'src/reactive/PulseGuardReactive.sol', 'CONST', '        if (log_.data.length != 192) {',
     '        if (log_.data.length != 191) {', 'reactive: the RuleRegistered payload length'),
    (161, 'src/reactive/PulseGuardReactive.sol', 'CONST', """        rule.attempts = 0;
        rule.attemptId = 0;
        rule.abandonTries = 0;""",
     """        rule.attempts = 1;
        rule.attemptId = 0;
        rule.abandonTries = 0;""", "reactive: a new version's fresh attempt budget"),
    (162, 'src/reactive/PulseGuardReactive.sol', 'CONST', """        rule.attemptId = 0;
        rule.abandonTries = 0;""",
     """        rule.attemptId = 3;
        rule.abandonTries = 0;""", "reactive: a new version's decision numbering"),
    (163, 'src/reactive/PulseGuardReactive.sol', 'CONST', '        rule.minOutAbsolute = minOutAbsolute;',
     '        rule.minOutAbsolute = 0;', "reactive: carrying the user's absolute floor"),
    (164, 'src/reactive/PulseGuardReactive.sol', 'CONST', '        rule.maxSlippageBps = maxSlippageBps;',
     '        rule.maxSlippageBps = 0;', "reactive: carrying the user's tolerance"),
    (165, 'src/reactive/PulseGuardReactive.sol', 'CONST', '        uint256 minimum = refused ? 192 : 160;',
     '        uint256 minimum = refused ? 160 : 192;', 'reactive: the two answer payload lengths'),
    (166, 'src/reactive/PulseGuardReactive.sol', 'CONST', """            rule.pendingUntil = uint64(block.timestamp) + RETRY_COOLDOWN;
            emit RuleSettled(user, RuleStatus.Armed, block.timestamp);""",
     """            rule.pendingUntil = 0;
            emit RuleSettled(user, RuleStatus.Armed, block.timestamp);""", 'reactive: the cooldown after a refusal'),
    (167, 'src/reactive/PulseGuardReactive.sol', 'CONST', '        uint256 expected = status == RuleStatus.Cancelled ? 96 : 224;',
     '        uint256 expected = status == RuleStatus.Cancelled ? 224 : 96;', 'reactive: the end-of-rule payload lengths'),
    (168, 'src/reactive/PulseGuardReactive.sol', 'CONST', '        uint256 word = status == RuleStatus.Cancelled ? 1 : 4;',
     '        uint256 word = status == RuleStatus.Cancelled ? 4 : 1;', 'reactive: which word carries the nonce'),
    (169, 'src/reactive/PulseGuardReactive.sol', 'CONST', '    uint256 public constant MAX_RULES = 32;',
     '    uint256 public constant MAX_RULES = 33;', 'reactive: the rule-table size'),
    (170, 'src/reactive/PulseGuardReactive.sol', 'CONST', '    uint256 public constant MAX_VENUES = 4;',
     '    uint256 public constant MAX_VENUES = 5;', 'reactive: the venue-table size'),
    (171, 'src/reactive/PulseGuardReactive.sol', 'CONST', '    uint64 public constant RETRY_COOLDOWN = 120;',
     '    uint64 public constant RETRY_COOLDOWN = 0;', 'reactive: the retry cooldown'),
    (172, 'src/reactive/PulseGuardReactive.sol', 'CONST', '    uint8 public constant MAX_DELIVERY_ATTEMPTS = 5;',
     '    uint8 public constant MAX_DELIVERY_ATTEMPTS = 6;', 'reactive: the delivery-attempt budget'),
    (173, 'src/reactive/PulseGuardReactive.sol', 'CONST', '    uint16 public constant MAX_VENUE_DEVIATION_BPS = 1_000;',
     '    uint16 public constant MAX_VENUE_DEVIATION_BPS = 2_000;', 'reactive: the venue-deviation band'),
    (174, 'src/reactive/PulseGuardReactive.sol', 'CONST', '    uint64 public constant MAX_ORIGIN_SKEW = 300;',
     '    uint64 public constant MAX_ORIGIN_SKEW = 0;', 'reactive: the tolerated origin-clock lead'),
    # -- BOUND -----------------------------------------------------------------------------------------------
    (175, 'src/reactive/PulseGuardReactive.sol', 'BOUND', '        require(venueList.length < MAX_VENUES, "venues");',
     '        require(venueList.length <= MAX_VENUES, "venues");', 'reactive: the venue cap'),
    (176, 'src/reactive/PulseGuardReactive.sol', 'BOUND', '        require(feeBps_ < PulseMath.BPS, "fee");',
     '        require(feeBps_ <= PulseMath.BPS, "fee");', 'reactive: a venue fee of 100%'),
    (177, 'src/reactive/PulseGuardReactive.sol', 'BOUND', '        if (log_.blockNumber < venue.lastBlock) return false;',
     '        if (log_.blockNumber <= venue.lastBlock) return false;', 'reactive: a late log rolling the mirror back'),
    (178, 'src/reactive/PulseGuardReactive.sol', 'BOUND', """        if (nonce > rule.nonce) {
            // A newer version ended""",
     """        if (nonce >= rule.nonce) {
            // A newer version ended""", 'reactive: a newer version ending while an older holds the slot'),
    (179, 'src/reactive/PulseGuardReactive.sol', 'BOUND', '            if (log_.data.length < 160) return (false, 0);',
     '            if (log_.data.length < 128) return (false, 0);', 'reactive: a truncated RuleFailed payload'),
    (180, 'src/reactive/PulseGuardReactive.sol', 'BOUND', '        for (uint256 i = 0; i < len_ && work < MAX_FIRES_PER_REACT; i++) {',
     '        for (uint256 i = 0; i < len_ && work <= MAX_FIRES_PER_REACT; i++) {', 'reactive: the per-reaction work budget'),
    (181, 'src/reactive/PulseGuardReactive.sol', 'BOUND', '        if (rule_.attempts >= MAX_DELIVERY_ATTEMPTS) {',
     '        if (rule_.attempts > MAX_DELIVERY_ATTEMPTS) {', 'reactive: the delivery-attempt budget'),
    (182, 'src/reactive/PulseGuardReactive.sol', 'BOUND', '        if (rule_.abandonTries >= MAX_ABANDON_TRIES) {',
     '        if (rule_.abandonTries > MAX_ABANDON_TRIES) {', 'reactive: the abandon-request budget'),
    (183, 'src/reactive/PulseGuardReactive.sol', 'BOUND', """        emit CallbackRejected(user_, tries, block.timestamp);
        if (tries >= MAX_ABANDON_TRIES) {""",
     """        emit CallbackRejected(user_, tries, block.timestamp);
        if (false) {""", 'reactive: giving up after the last abandon try'),
    # -- ARITH -----------------------------------------------------------------------------------------------
    (184, 'src/reactive/PulseGuardReactive.sol', 'ARITH', """                cursor = (index + 1) % len_;
                if (_attempt(user, rule, triggerPrice_, execPool_, sim_)) {
                    _simulateSale(execPool_, rule.amountWeth, sim_);
                    fired++;
                }
            } else if (rule.status == RuleStatus.Pending && nowTs >= rule.pendingUntil) {""",
     """                cursor = index % len_;
                if (_attempt(user, rule, triggerPrice_, execPool_, sim_)) {
                    _simulateSale(execPool_, rule.amountWeth, sim_);
                    fired++;
                }
            } else if (rule.status == RuleStatus.Pending && nowTs >= rule.pendingUntil) {""", 'reactive: the cursor advancing past a fired rule'),
    (185, 'src/reactive/PulseGuardReactive.sol', 'ARITH', '        rule_.abandonTries += 1;',
     '        rule_.abandonTries += 2;', 'reactive: one abandon request at a time'),
    (186, 'src/reactive/PulseGuardReactive.sol', 'ARITH', """        sim_.usdc = sim_.usdc > out ? sim_.usdc - out : 0;
        sim_.weth = sim_.weth + amountIn_;""",
     """        sim_.usdc = sim_.usdc > out ? sim_.usdc - out : 0;
        sim_.weth = sim_.weth;""", "reactive: simulating the second sale's depth"),
    (187, 'src/reactive/PulseGuardReactive.sol', 'ARITH', '        sim_.usdc = sim_.usdc > out ? sim_.usdc - out : 0;',
     '        sim_.usdc = sim_.usdc;', 'reactive: simulating the USDC that leaves the venue'),
    (188, 'src/reactive/PulseGuardReactive.sol', 'ARITH', '        uint256 attemptId = rule_.attempts + 1;',
     '        uint256 attemptId = rule_.attempts;', 'reactive: numbering a decision from one'),
    (189, 'src/reactive/PulseGuardReactive.sol', 'ARITH', '        fires += 1;',
     '        fires += 2;', 'reactive: the fire counter'),
    (190, 'src/reactive/PulseGuardReactive.sol', 'ARITH', '        uint256 band = (referencePrice_ * MAX_VENUE_DEVIATION_BPS) / PulseMath.BPS;',
     '        uint256 band = referencePrice_ * MAX_VENUE_DEVIATION_BPS;', 'reactive: the corroboration band'),
    # -- RETURN ----------------------------------------------------------------------------------------------
    (191, 'src/reactive/PulseGuardReactive.sol', 'RETURN', 'uint256 band = (referencePrice_ * MAX_VENUE_DEVIATION_BPS) / PulseMath.BPS;',
     'uint256 band = type(uint256).max;', 'the corroboration band'),
    (192, 'src/reactive/PulseGuardReactive.sol', 'RETURN', 'uint256 minOut = PulseMath.applySlippage(expectedOut, bps);',
     'uint256 minOut = 0;', 'the floor handed to the destination chain'),
    (193, 'src/reactive/PulseGuardReactive.sol', 'RETURN', """        venue.updatedAt = uint64(block.timestamp);
        venue.originTs = published;""",
     """        venue.updatedAt = uint64(block.timestamp);
        venue.originTs = 0;""", 'reactive: remembering when the venue published'),
    (194, 'src/reactive/PulseGuardReactive.sol', 'RETURN', '        if (originTs_ == 0) return 0;',
     '        if (originTs_ == 0) return uint64(block.timestamp);', 'reactive: a payload that carries no time'),
    (195, 'src/reactive/PulseGuardReactive.sol', 'RETURN', '        rules[user_].nonce = seen;',
     '        rules[user_].nonce = 0;', 'reactive: remembering the version of a removed rule'),
    (196, 'src/reactive/PulseGuardReactive.sol', 'RETURN', """        rule.status = RuleStatus.Cancelled;
        rule.pendingUntil = 0;
        emit RuleSettled(user, RuleStatus.Cancelled, block.timestamp);""",
     """        rule.status = RuleStatus.Done;
        rule.pendingUntil = 0;
        emit RuleSettled(user, RuleStatus.Cancelled, block.timestamp);""", 'reactive: recording the ignored callback as a cancellation'),
    (197, 'src/reactive/PulseGuardReactive.sol', 'RETURN', '            _observedAt(execPool_),',
     '            block.timestamp,', "reactive: carrying the price's own observation time"),
    (198, 'src/reactive/PulseGuardReactive.sol', 'RETURN', '        rule_.attempts = uint8(attemptId);',
     '        rule_.attempts = 1;', 'reactive: recording the attempt that was issued'),
    (199, 'src/reactive/PulseGuardReactive.sol', 'RETURN', '        lastMinOut = minOut;',
     '        lastMinOut = 0;', 'reactive: the telemetry floor'),
    (200, 'src/reactive/PulseGuardReactive.sol', 'RETURN', '                recipient: guard,',
     '                recipient: address(0),', 'reactive: addressing the callback to the guard'),

    # =====================================================================================
    # PulseMath.sol - the pool arithmetic
    # =====================================================================================
    # -- DELETE ----------------------------------------------------------------------------------------------
    (201, 'src/library/PulseMath.sol', 'DELETE', '        if (amountIn_ > MAX_RESERVE) revert ReserveTooLarge();',
     '        if (false) revert ReserveTooLarge();', 'math: an input above the reserve ceiling'),
    (202, 'src/library/PulseMath.sol', 'DELETE', '        if (usdcReserve_ == 0 || wethReserve_ == 0) revert ZeroReserve();',
     '        if (false) revert ZeroReserve();', 'math: pricing an empty reserve'),
    # -- CONST -----------------------------------------------------------------------------------------------
    (203, 'src/library/PulseMath.sol', 'CONST', '        price_ = (usdcReserve_ * usdcScale_ * 1e18) / wethReserve_;',
     '        price_ = (usdcReserve_ * usdcScale_ * 1e17) / wethReserve_;', 'math: the price scale'),
    # -- BOUND -----------------------------------------------------------------------------------------------
    (204, 'src/library/PulseMath.sol', 'BOUND', '        if (feeBps_ >= BPS) revert InvalidFee();',
     '        if (feeBps_ > BPS) revert InvalidFee();', 'math: a fee of exactly 100%'),
    (205, 'src/library/PulseMath.sol', 'BOUND', '        if (value_ < 4) return 1;',
     '        if (value_ < 2) return 1;', 'math: the small-value square root'),
    # -- ARITH -----------------------------------------------------------------------------------------------
    (206, 'src/library/PulseMath.sol', 'ARITH', '        uint256 inWithFee = amountIn_ * (BPS - feeBps_);',
     '        uint256 inWithFee = amountIn_ * BPS;', 'math: the fee taken from the input'),
    (207, 'src/library/PulseMath.sol', 'ARITH', '        out_ = (inWithFee * reserveOut_) / (reserveIn_ * BPS + inWithFee);',
     '        out_ = (inWithFee * reserveOut_) / (reserveIn_ + inWithFee);', 'math: the constant-product denominator'),
    # -- RETURN ----------------------------------------------------------------------------------------------
    (208, 'src/library/PulseMath.sol', 'RETURN', '        return (amount_ * (BPS - slippageBps_)) / BPS;',
     '        return amount_;', 'math: shrinking an amount by slippage'),

    # =====================================================================================
    # PulsePool.sol - the demo venue
    # =====================================================================================
    # -- DELETE ----------------------------------------------------------------------------------------------
    (209, 'src/amm/PulsePool.sol', 'DELETE', '        if (block.timestamp > deadline_) revert Expired(deadline_);',
     '        if (false) revert Expired(deadline_);', 'pool: the swap deadline'),
    (210, 'src/amm/PulsePool.sol', 'DELETE', '        if (deadline_ > block.timestamp + MAX_DEADLINE_WINDOW) revert DeadlineTooFar();',
     '        if (false) revert DeadlineTooFar();', 'pool: a deadline too far ahead'),
    (211, 'src/amm/PulsePool.sol', 'DELETE', '        if (amountOut_ == 0) revert ZeroOutput();',
     '        if (false) revert ZeroOutput();', 'pool: a swap with no output'),
    (212, 'src/amm/PulsePool.sol', 'DELETE', '        if (amount0 < min0_ || amount1 < min1_) revert SlippageExceeded(amount0, min0_);',
     '        if (false) revert SlippageExceeded(amount0, min0_);', 'pool: the minimum on a liquidity removal'),
    (213, 'src/amm/PulsePool.sol', 'DELETE', '        if (reserve0 > PulseMath.MAX_RESERVE || reserve1 > PulseMath.MAX_RESERVE) revert ReserveTooLarge();',
     '        if (false) revert ReserveTooLarge();', 'pool: liquidity above the reserve ceiling'),
    # -- COND ------------------------------------------------------------------------------------------------
    (214, 'src/amm/PulsePool.sol', 'COND', '        address tokenOut = tokenIn_ == token0 ? token1 : token0;',
     '        address tokenOut = tokenIn_ == token0 ? token0 : token1;', 'pool: which token a swap pays out'),
    # -- BOUND -----------------------------------------------------------------------------------------------
    (215, 'src/amm/PulsePool.sol', 'BOUND', '        if (amountOut_ < minOut_) revert SlippageExceeded(amountOut_, minOut_);',
     '        if (amountOut_ <= minOut_) revert SlippageExceeded(amountOut_, minOut_);', 'pool: a fill exactly at the minimum'),
    # -- ARITH -----------------------------------------------------------------------------------------------
    (216, 'src/amm/PulsePool.sol', 'ARITH', '        return a == 0 ? 0 : (a - 1) / b + 1;',
     '        return a == 0 ? 0 : (a - 1) / b;', 'pool: rounding a deposit up'),
    # -- RETURN ----------------------------------------------------------------------------------------------
    (217, 'src/amm/PulsePool.sol', 'RETURN', '        if (tokenIn_ == token0) return (reserve0, reserve1);',
     '        if (tokenIn_ == token0) return (reserve1, reserve0);', 'pool: which reserves a swap quotes'),

    # =====================================================================================
    # TestAsset.sol - the demo token
    # =====================================================================================
    # -- DELETE ----------------------------------------------------------------------------------------------
    (218, 'src/token/TestAsset.sol', 'DELETE', '            if (allowed < amount_) revert InsufficientAllowance(from_, allowed, amount_);',
     '            if (false) revert InsufficientAllowance(from_, allowed, amount_);', 'token: spending more than the allowance'),
    (219, 'src/token/TestAsset.sol', 'DELETE', '        if (balance < amount_) revert InsufficientBalance(from_, balance, amount_);',
     '        if (false) revert InsufficientBalance(from_, balance, amount_);', 'token: transferring more than the balance'),
    # -- ARITH -----------------------------------------------------------------------------------------------
    (220, 'src/token/TestAsset.sol', 'ARITH', '            allowance[from_][msg.sender] = allowed - amount_;',
     '            allowance[from_][msg.sender] = allowed;', 'token: debiting an allowance'),

]


def require_clean_tree():
    """Refuse to run on a dirty tree.

    The sweep works by editing a source file and then reverting it with `git checkout --`. On a tree with
    uncommitted work that revert would silently destroy the work instead of restoring it, so the script stops
    before touching anything.
    """
    dirty = subprocess.run(["git", "status", "--porcelain", "--", "src/"], cwd=ROOT,
                           capture_output=True, text=True).stdout.strip()
    if dirty:
        raise SystemExit("script/mutants.py edits and reverts src/ with git; commit or stash first:\n" + dirty)


def sh(cmd: str, timeout: int = 900) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, shell=True, cwd=ROOT, capture_output=True, text=True, timeout=timeout)


def files_touched() -> list[str]:
    return sorted({p for _, p, _, _, _, _ in MUTANTS})


def restore() -> None:
    subprocess.run(["git", "checkout", "--", *files_touched()], cwd=ROOT, check=False)


def run_suite() -> tuple[str, str]:
    env = dict(os.environ)
    env["FOUNDRY_PROFILE"] = "mutants"
    env["PATH"] = "/workspace/bin:" + env.get("PATH", "")
    p = subprocess.run("forge test", shell=True, cwd=ROOT, capture_output=True, text=True,
                       timeout=1800, env=env)
    out = p.stdout + p.stderr
    if "Compiler run failed" in out or "Error (" in out and "Compilation" in out:
        return "INVALID", out
    if p.returncode != 0 or " failed" in out:
        return "KILLED", out
    return "SURVIVED", out


def main() -> int:
    require_clean_tree()
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", type=int, default=None)
    ap.add_argument("--cat", choices=OPERATORS, default=None)
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--from", dest="first", type=int, default=None)
    ap.add_argument("--to", dest="last", type=int, default=None)
    ap.add_argument("--json", default=None)
    args = ap.parse_args()

    if args.list:
        for mid, path, op, needle, repl, what in MUTANTS:
            print(f"[{mid:3d}] {op:6s} {what}  ({path})")
        print(f"{len(MUTANTS)} mutants")
        return 0

    selected = [
        m for m in MUTANTS
        if args.only in (None, m[0])
        and (args.cat in (None, m[2]))
        and (args.first is None or m[0] >= args.first)
        and (args.last is None or m[0] <= args.last)
    ]
    results = []
    for mid, path, op, needle, repl, what in selected:
        src = (ROOT / path).read_text()
        if needle not in src:
            print(f"[{mid:3d}] SKIP   {what}: needle not found")
            results.append((mid, op, "SKIP", what))
            continue
        (ROOT / path).write_text(src.replace(needle, repl, 1))
        try:
            status, out = run_suite()
        finally:
            restore()
        tail = "" if status == "KILLED" else "\n" + "\n".join(out.strip().splitlines()[-6:])
        print(f"[{mid:3d}] {status:8s} {what}{tail}", flush=True)
        results.append((mid, op, status, what))

    killed = sum(1 for _, _, s, _ in results if s == "KILLED")
    survived = [r for r in results if r[2] == "SURVIVED"]
    invalid = [r for r in results if r[2] == "INVALID"]
    skipped = [r for r in results if r[2] == "SKIP"]
    print()
    print(f"mutants: {len(results)}  killed: {killed}  survived: {len(survived)}  "
          f"invalid: {len(invalid)}  skipped: {len(skipped)}")
    if survived:
        print("survivors (the suite does not notice these):")
        for mid, _, _, what in survived:
            print(f"  - #{mid} {what}")
    if args.json:
        pathlib.Path(args.json).write_text(json.dumps(
            [{"id": mid, "operator": op, "status": s, "mutant": what} for mid, op, s, what in results],
            indent=2))
    return 0 if not survived and not invalid and not skipped else 1


if __name__ == "__main__":
    sys.exit(main())
