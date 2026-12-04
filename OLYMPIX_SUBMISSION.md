# Syn DAO: Pre-Audit Security Review for Olympix

## 1. Summary

- **Project:** Syn DAO (repository `kellycryptos/SynArc`, contracts in `contracts/`)
- **Date:** 2026-12-04
- **Review level:** max (Critical, High, Medium, Low), plus Slither static analysis and Foundry unit tests. This is a best-effort internal review. It is not a substitute for the Olympix audit.
- **Code reviewed:** `main` at commit `adf10cc3e7cedcb775c433ae166f57b50fd9462e` ("before"). Fixes are in commit `197e6a08b784b25162cbebae01a508d29512539a` ("after") on branch `olympix-fixes`.
- **Diff of the fixes:** https://github.com/kellycryptos/SynArc/compare/adf10cc3e7cedcb775c433ae166f57b50fd9462e...197e6a08b784b25162cbebae01a508d29512539a
- **Solidity compiler:** solc 0.8.28 for this review (sandbox compiler), `viaIR` on, EVM `cancun`, optimizer runs 1, OpenZeppelin Contracts 5.1.0. The project's Hardhat config builds with solc 0.8.24, `viaIR`, `cancun`, optimizer runs 1, and `package.json` asks for OpenZeppelin `^5.6.1`. Re-run the tests under the exact Hardhat toolchain before the audit (see F-36). With runs = 1, `SynArcTreasury` runtime size after the fixes is 22,304 bytes (limit 24,576).
- **Scope:** the five production contracts below. `CanteenUSDC.sol` and `MockUSDC.sol` are testnet scaffolding and were not reviewed (hashes `dcbbfa79...f53938` and `8bdb0e5b...39e09a`, unchanged). The flattened files in `verification/` were not reviewed and are not updated by these fixes.
- **Not done (as requested):** no new features, no redesign, no deployment, no UI.

| File | SHA-256 before the review (`adf10cc`) | SHA-256 after the fixes (`197e6a0`) |
|---|---|---|
| `contracts/SynArcAgent.sol` | `6b94f70e107c4d9cbc9dec1c05ee470d535598cf3c1adb0a3549090324566f5a` | `58b53d283592c6ef504c12f7dc226803c1c18292aca2f153844b9234c3d84698` |
| `contracts/SynArcCrowdfund.sol` | `5ef294f471b0ba9b68b681e50f20c0a21e7b9c6306384eed90ca7bd8d43fa991` | `a327ebc1677bf8d90f458135375af0b810e731f23279faf1a65d76ed52375ef6` |
| `contracts/SynArcGovernor.sol` | `045c6eb8ae73342437fbb5d87183b90db266959f7d105df166dd378f84eab454` | `d27a223afc629f82d84692e1212514a055b0ca6477980437570a0a8b6205dbf4` |
| `contracts/SynArcToken.sol` | `a2b3707397745fe58cf02c1e09ec9d2472a3747da193a193a8a99bff4e9b71ae` | `a2b3707397745fe58cf02c1e09ec9d2472a3747da193a193a8a99bff4e9b71ae` (unchanged) |
| `contracts/SynArcTreasury.sol` | `364b172c5ea27aedbd6c1c414e3f870b6d2c113139ca77215fc1941c67f15dbf` | `358589f009b5e061e3b4ed2f6959aad4927354f3bf9167096ebb029429d9d47c` |

**Behavior changes made by the fixes** (everything else is unchanged; external function names and signatures, existing events, errors and struct layouts are the same):

- **Governor:** `execute()` is no longer `payable`, so a call that sends native value now reverts instead of trapping it (F-05). The constructor rejects a zero token or treasury address (F-39).
- **Treasury:** `syncBalance()` no longer re-credits tokens reserved for queued withdrawals. New public getters `usdcReserved` and `eurcReserved` (F-08). New events `GovernorUpdated` and `AgentAddressUpdated` (F-11). The constructor rejects a zero USDC or EURC address (F-12, F-13). A registered order can be paid only once: new public mapping `releasedOrders`, keyed by proposal and milestone, so changing the invoice hash no longer pays an order with proposal ID 0 a second time (F-42).
- **Agent:** allowances to the campaign or strategy target are set exactly and reset to zero after each call (F-16, F-17). `executeYieldStrategy` now reverts if the target is zero or has no code (F-20), or if the declared token's balance fell by more than `amount` (partial mitigation for F-15). The constructor rejects a zero executor (F-21).
- **Crowdfund:** the constructor rejects a zero creator, recipient or USDC address (F-26).
- **Gas only:** settings fixed at deployment are `immutable` in Governor, Treasury and Crowdfund. Public getters are unchanged (F-35).
- **Tried and reverted:** a "target cannot be the token" rule on `executeYieldStrategy`. The project's own `test/AgentFunding.test.ts` and `lib/agent/cctp-executor.ts` use the USDC contract as both target and token, so that rule changed intended behavior.

Method: two independent reviews (rule-corpus review and functional/adversary review) at max level, run twice (on `adf10cc`, and again after the fixes), plus Slither before and after, plus Foundry tests. Finding IDs were assigned after the first review and first Slither run. F-59 and F-60 were added by the second review round and F-62 by the final Slither run. Line numbers in section 2 refer to the source before the fixes (`adf10cc`), except F-62, which refers to the fixed source. An earlier review of an older snapshot of this repository (September 2026, before the attestation, Three-Way Match and idempotency work) is superseded by this one.

## 2. Findings

Severity is the reviewers' judgment; where the two reviewers disagreed, the lower rating is used.

| ID | Severity | Source | Title | File and line | Status | Fix or reason still open |
|---|---|---|---|---|---|---|
| F-01 | Critical | review | No minimum voting duration: a proposal with `votingDuration = 0` can be created and voted on in one transaction | `SynArcGovernor.sol:128-158` | Open | Needs a decision: minimum duration and optional voting delay. |
| F-02 | High | review | No quorum: any positive vote count passes; the 66% rule only measures votes cast | `SynArcGovernor.sol:251-287` | Open | Needs a decision: quorum size against past total supply, and how abstentions count. |
| F-03 | Medium | review | No proposal threshold: any address, even with no sARC, can create proposals | `SynArcGovernor.sol:128-158` | Open | Needs a decision: minimum voting power to propose. |
| F-04 | Medium | review | No way to cancel a malicious proposal that has passed, during the execution delay | `SynArcGovernor.sol:242-249, 251-287` | Open | Needs a decision: who may cancel (guardian, proposer, or a vote). |
| F-05 | Medium | review + Slither | `execute()` is `payable` but never uses or returns native value (Slither `locked-ether`) | `SynArcGovernor.sol:228` | Fixed | Removed `payable`. |
| F-06 | Medium | review | Governor config setters require `msg.sender == address(this)` but nothing ever calls them | `SynArcGovernor.sol:74-86` | Open | Needs a decision: typed proposal actions for the setters, or a separate timelocked authority. |
| F-07 | Medium | review | Governance cannot reach `Treasury.withdrawEURC` or the Treasury's governor-only admin setters, and cannot call `Token.mint` after token ownership is handed to the Governor | `SynArcGovernor.sol:228-240`, `SynArcTreasury.sol:248-258, 799-805`, `SynArcToken.sol:19-21` | Open | Needs a decision: add proposal actions for these, or keep them owner-only. |
| F-08 | High | review | `syncBalance()` re-credits tokens reserved for queued withdrawals, so reserved funds can be committed twice; cancel after sync double-restores | `SynArcTreasury.sol:847-858` (also 456-478, 807-845) | Fixed | Added `usdcReserved` / `eurcReserved`; sync credits only `actual - (available + reserved)`. |
| F-09 | High | review | Treasury owner can set the governor to any address and use the governed `withdraw` to pay the owner or agent instantly, bypassing the vote and the 24h queue; owner can also cancel governance-approved payouts | `SynArcTreasury.sol:235-238, 748-789, 830-845` | Open | Needs a decision: remove the instant branch and delay governor changes, and move the owner to a multisig. |
| F-10 | Medium | review | `renounceOwnership()` while paused permanently freezes the Treasury and the Agent (only the owner can unpause) | `SynArcTreasury.sol:301-307`, `SynArcAgent.sol:124-131` | Open | Needs a decision: disable renounce, or add a reachable recovery path. |
| F-11 | Low | review + Slither | `setGovernor` and `setAgentAddress` emit no dedicated events | `SynArcTreasury.sol:235-246` | Fixed | Added `GovernorUpdated` and `AgentAddressUpdated`. |
| F-12 | Low | Slither | Treasury constructor accepts a zero USDC address | `SynArcTreasury.sol:229` | Fixed | Constructor reverts on zero. |
| F-13 | Low | Slither | Treasury constructor accepts a zero EURC address; with zero EURC, `syncBalance()` reverts and USDC sync stops too | `SynArcTreasury.sol:229` | Fixed | Constructor reverts on zero. All existing scripts and tests pass a real EURC address. |
| F-14 | Low | Slither | `setAgentAddress` accepts zero | `SynArcTreasury.sol:240` | Accepted risk | Owner-only. Zero is a valid way to clear the agent. |
| F-15 | High | review | Executor can use arbitrary calldata in `executeYieldStrategy` to move funds beyond `maxRebalanceAmount` and around the owner-only withdrawal queue, including `approve(attacker, max)` on the token itself (functional reviewer rated it Critical) | `SynArcAgent.sol:344-361` | Open | Partly mitigated: spend of the declared token is now bounded by `amount`. Another token, or an `approve` on the token, is still possible. Needs a decision: allowlist of targets and selectors. |
| F-16 | High | review | Allowances to campaign and strategy targets stay open after use | `SynArcAgent.sol:328-361` | Fixed | `forceApprove` to the exact amount, reset to 0 after the call. |
| F-17 | Medium | Slither | `approve` return value ignored (`unused-return`) | `SynArcAgent.sol:328-361` | Fixed | Replaced with `SafeERC20.forceApprove`. |
| F-18 | Medium | review | `maxRebalanceAmount` caps one call, not total spend; repeated calls move any amount | `SynArcAgent.sol:63, 344-361` | Open | Needs a decision: cumulative cap per time window. |
| F-19 | High | review | Hardcoded ERC-8004 registry address has no code on Arc mainnet (5042), and the testnet registry has no `registerAgent(address,string,string,string,string)` function (it has `register(...)`), so `registerOnRegistry` cannot succeed | `SynArcAgent.sol:54, 161-175` | Open | Needs a decision: correct address and interface for the target chain. Checked against explorer data only; not run against a live registry. |
| F-20 | Low | Slither | `executeYieldStrategy` accepts a zero or code-less target (the low-level call "succeeds") | `SynArcAgent.sol:344-361` | Fixed | Requires target nonzero with code. |
| F-21 | Low | Slither | Agent constructor accepts a zero executor (`setExecutor` already rejects it) | `SynArcAgent.sol:110-118` | Fixed | Constructor reverts on zero executor. |
| F-22 | Informational | review | Payable `fallback()` silently accepts any call with any calldata | `SynArcAgent.sol:120-121` | Accepted risk | Harmless to funds. Mistaken calls succeed silently. |
| F-23 | High | review | Milestone approval is allowed during fundraising and is permanent; a creator can contribute dust, approve every milestone, then withdraw once others fund the goal | `SynArcCrowdfund.sol:102-134` | Open | Needs a decision: voting only after funding closes, with a fixed electorate. |
| F-24 | High | review | Contributions above the goal are accepted but milestone payouts total exactly the goal; surplus is locked forever (reviewers rated Medium and Critical) | `SynArcCrowdfund.sol:87-100, 122-147` | Open | Needs a decision: reject or cap excess, or add a surplus refund. |
| F-25 | High | review | After the goal is reached there is no refund or expiry; unapproved or abandoned milestones, or an unpayable recipient, lock escrow permanently | `SynArcCrowdfund.sol:46-85, 122-147` | Open | Needs a decision: resolution deadline, refund of unspent escrow, recipient recovery. |
| F-26 | Medium | review + Slither | Crowdfund constructor accepts zero creator, recipient or USDC address; a zero recipient strands a funded campaign | `SynArcCrowdfund.sol:46-85` | Fixed | Constructor reverts on zero for all three. |
| F-27 | Medium | review | Token owner can mint without limit and the deployer holds the full 15,000,000 initial supply (governance concentration) | `SynArcToken.sol:16, 19-21` | Open | Needs a decision: supply cap, distribution or vesting plan, multisig owner. |
| F-28 | Medium | review | Single-step `transferOwnership` on Token, Treasury and Agent; a typo loses control | `SynArcToken.sol:9`, `SynArcTreasury.sol:29`, `SynArcAgent.sol:50` | Open | `Ownable2Step` would break the deploy flow that hands the token to the Governor (which cannot accept). Needs a decision. |
| F-29 | Low | Slither | `timestamp` comparisons (delays, deadlines, cooldowns) | Agent, Crowdfund, Governor, Treasury (13 functions) | Accepted risk | Deliberate time-based delays; seconds-level drift is not material. |
| F-30 | Low | Slither | `reentrancy-events`: event emitted after an external call | `SynArcAgent.sol:161-175, 221-267`, `SynArcGovernor.sol:228-240` | False positive | No state change after the calls; callees are the configured registry, Governor or Treasury. |
| F-31 | Informational | Slither | Low-level `call` in `executeYieldStrategy` and native `executeWithdrawal` | `SynArcAgent.sol:344-361, 391-408` | Accepted risk | Intended design (arbitrary strategy call, native payout). See F-15. |
| F-32 | Informational | Slither | Parameter names with a leading underscore (`naming-convention`) | 7 setters across Agent, Governor, Treasury | Accepted risk | Style only. |
| F-33 | Informational | Slither | `missing-inheritance`: Governor and Crowdfund do not inherit the Agent's local interfaces | `SynArcGovernor.sol:7`, `SynArcCrowdfund.sol:8` | Accepted risk | Interfaces are used only for typed calls. |
| F-34 | Informational | Slither | `too-many-digits` on `15000000 * 10 ** decimals()` | `SynArcToken.sol:16` | False positive | Readable constant expression. |
| F-35 | Informational | Slither | State variables set only in the constructor could be `immutable` | Governor 30, 31, 35; Treasury 50, 51; Crowdfund 19-24 | Fixed | Made `immutable`. Getters unchanged. |
| F-36 | Informational | review | Build config: `forge` with its default config fails with "stack too deep" (needs `viaIR`, as the Hardhat config already sets); this review used solc 0.8.28 and OpenZeppelin 5.1.0, not the project's 0.8.24 and `^5.6.1` | `hardhat.config.ts:23-35`, `foundry.toml` | Accepted risk | Matches the project's own Hardhat build. Re-run the tests under the Hardhat toolchain before submission. |
| F-37 | Low | review | Unbounded views and arrays (`getTransactions`, `getQueuedWithdrawals`, `getAllReleaseEntries`, `getMilestones`) and ever-growing `transactions` / `allReleaseEntries` | `SynArcTreasury.sol:868-885`, `SynArcAgent.sol:424-431`, `SynArcCrowdfund.sol:149-151` | Accepted risk | Only read functions are affected, but large histories can exceed RPC limits. Pagination would change the ABI. |
| F-38 | Medium | review | A contributor who votes on a milestone and then contributes more keeps the old (smaller) vote weight and cannot vote again | `SynArcCrowdfund.sol:93-114` | Open | Decide together with F-23. |
| F-39 | Low | review | Governor constructor accepts a zero token or treasury (both now immutable, so unfixable after deploy). Zero execution delay left as is | `SynArcGovernor.sol:67-72` | Fixed | Constructor reverts on zero token or treasury. |
| F-40 | Informational | review | Revert reasons are strings in most paths and custom errors in the new Treasury release engine | all five contracts | Accepted risk | Switching changes revert data that the frontend or scripts may parse. |
| F-41 | Medium | review | A passed proposal stays executable forever (no expiry or grace period) | `SynArcGovernor.sol:251-287` | Open | Needs a decision: execution window and an `Expired` state. |
| F-42 | High | review | `releaseMilestone` can pay the same registered order again and again when `proposalId == 0`, by changing the caller-supplied `invoiceHash` | `SynArcTreasury.sol:543-616, 674-731` (555) | Fixed | New `releasedOrders[keccak(proposalId, milestoneId)]`, checked in `_evaluateMatch` and set in `releaseMilestone`. |
| F-43 | High | review | After the first milestone of a proposal is paid, `proposalReleased` blocks every other milestone of that proposal; the governed legacy withdrawal shares the same flag | `SynArcTreasury.sol:555, 705` | Open | Needs a decision: per-milestone consumption and a proposal budget, coordinated with the legacy withdrawal. |
| F-44 | High | review | `releaseMilestone` is permissionless and trusts a caller-supplied confidence score and invoice hash; the expected document hash is public; an order with a zero expected hash accepts any non-zero hash | `SynArcTreasury.sol:543-616, 674-731` | Open | Needs a decision: require an authorized attester or a signed verdict. |
| F-45 | High | review | Governor execution (`withdraw` to `_withdrawInternal`) skips the Three-Way Match and the human-review gate and invents the document and invoice hashes | `SynArcTreasury.sol:734-789`, `SynArcGovernor.sol:228-240` | Open | Needs a decision: route governed payments through the same checks, or define an explicit governed exception. |
| F-46 | Medium | review | The current payee can call `requestPayeeChange` repeatedly (even to itself) and restart the cooldown, blocking releases and governed withdrawals | `SynArcTreasury.sol:358-377` | Open | Needs a decision: reject no-op or replacement requests while one is pending; add cancellation. |
| F-47 | Medium | review | Agent revocation is ineffective: `isAuthorizedAgent` still accepts `agentAddress` after `setAuthorizedAgent(..., false)`, and a replaced agent stays authorized | `SynArcTreasury.sol:240-262` | Open | Needs a decision: one authoritative role store. |
| F-48 | Medium | review | A queued governed withdrawal ignores later payee changes and cooldowns (the queue entry has no proposal ID) | `SynArcTreasury.sol:748-789, 807-827` | Open | Needs a decision: revalidate the payee at execution or cancel affected queue entries. |
| F-49 | Medium | review | The owner can instantly raise the human-review threshold, lower the confidence floor, set the payee cooldown to zero, or override a payee | `SynArcTreasury.sol:284-299, 394-405` | Open | Needs a decision: timelock and safety bounds for these settings. |
| F-50 | Low | review | `simulateRelease` ignores the caller, so it reports "human approval required" even where an authorized reviewer's real release succeeds | `SynArcTreasury.sol:619-672` | Open | Needs a decision: add a caller parameter (ABI change) or document the behavior. |
| F-51 | Medium | review | The 6-argument `propose` overload accepts funded proposals and silently stores one fixed default deliverable URI, which defeats the attestation requirement; legacy Treasury withdrawals also use a fixed URI | `SynArcGovernor.sol:175-186`, `SynArcTreasury.sol:744-746, 792-805` | Open | Needs a decision: restrict the legacy overload to non-funded proposals. |
| F-52 | Low | review | Attestation URI validators are weak and inconsistent: Governor accepts very short CIDv1 and non-hex `cctp:0x` references; Agent is stricter | `SynArcGovernor.sol:95-125`, `SynArcAgent.sol:188-219` | Open | Needs a decision: one shared, precise validator. |
| F-53 | Informational | review | Two different interfaces named `ISynArcGovernor` (in `SynArcAgent.sol` and `SynArcTreasury.sol`) collide when both files are imported together and make artifact names ambiguous | `SynArcAgent.sol:20-39`, `SynArcTreasury.sol:11-20` | Open | Rename one interface (no ABI change). Tests use named imports to avoid the collision. |
| F-54 | Low | review | While the Treasury's governor is an EOA (the state after construction), `simulateRelease` and `releaseMilestone` revert with empty data for an unregistered order with a non-zero proposal ID, because `try/catch` does not catch the failed decode | `SynArcTreasury.sol:335-355, 543-616` | Accepted risk | Only affects the window before `setGovernor` is called. |
| F-55 | Medium | Slither | `incorrect-equality` on `bytes(uri).length == 0` | `SynArcGovernor.sol:332-336` | False positive | Empty-string check, not a balance or timestamp comparison. |
| F-56 | Low | Slither | `events-maths`: `withdrawUSDC` / `withdrawEURC` change a variable without a dedicated event | `SynArcTreasury.sol:792-805` | False positive | `WithdrawalQueued` is emitted by `_queueWithdrawal`. |
| F-57 | Informational | Slither | High cyclomatic complexity in `releaseMilestone` | `SynArcTreasury.sol:674-731` | Accepted risk | Readability only. |
| F-58 | Low | review | If the owner cancels a queued governed withdrawal, `proposalReleased` stays true, so that proposal can never be queued again | `SynArcTreasury.sol:756-757, 830-845` | Accepted risk | Emergency cancel is intended; a new proposal is needed. |
| F-59 | Medium | review | A Succeeded proposal also qualifies as an order for the public `releaseMilestone`, which pays at once (up to the review threshold), skipping the 24h withdrawal queue and cancel window; the later `execute` then reverts as a duplicate | `SynArcTreasury.sol:543-616 (584-594), 674-731` | Open | Needs a decision: separate milestone orders from governed proposals. |
| F-60 | Medium | review | The 7-argument Agent `submitDAOProposal` overload always sends an empty deliverable URI, so it cannot submit funded proposals | `SynArcAgent.sol:270-293` | Open | Needs a decision: retire the overload or make it non-funding only. |
| F-61 | Medium | Slither | `unused-return`: only `target` is used from the tuple returned by `getProposalExecutionData` | `SynArcTreasury.sol:335-355` | False positive | The other values are not needed there. |
| F-62 | High (Slither rating) | Slither | `reentrancy-balance` on `executeYieldStrategy`: the balance read before the call is compared after it | `SynArcAgent.sol:346-369` (fixed source) | False positive | The comparison is the intended spend bound and the function is `nonReentrant`. Introduced by the F-15 mitigation. |

Totals: 62 findings. By severity: Critical 1, High 14, Medium 22, Low 15, Informational 10. By status: Fixed 13, Open 31, Accepted risk 12, False positive 6.

## 3. Tests

**Exact command run** (all six suites, repository layout, from the `SynArc` folder):

    forge test

`foundry.toml` in the repository sets `via_ir = true`, `evm_version = "cancun"`, `optimizer_runs = 1` (these mirror the Hardhat build). To run it: `npm install`, then `git clone https://github.com/foundry-rs/forge-std foundry-lib/forge-std`, then `forge test`. The same tests were also run in the review sandbox with `FOUNDRY_VIA_IR=true FOUNDRY_EVM_VERSION=cancun FOUNDRY_OPTIMIZER_RUNS=1 forge test --match-path 'contracts/test/SynArc*'` and gave the same result.

**Result: 136 passed, 0 failed, 0 skipped.** Fuzz tests run 256 cases each.

| Test file | Passed | Failed | Finding IDs covered (number of tests) |
|---|---|---|---|
| `test-foundry/SynArcGovernor.t.sol` | 25 | 0 | F-01 (1), F-02 (1), F-03 (1), F-04 (1), F-05 (2), F-06 (2), F-07 (2), F-35 (1), F-39 (2), F-41 (1), F-51 (1), F-52 (2), baseline (8) |
| `test-foundry/SynArcTreasury.t.sol` | 50 | 0 | F-08 (9, including 1 fuzz), F-09 (2), F-10 (1), F-11 (2), F-12 (1), F-13 (1), F-28 (1), F-35 (2), F-42 (3), F-43 (1), F-44 (2), F-45 (1), F-46 (1), F-47 (2), F-48 (2), F-49 (1), F-50 (2), F-54 (1), F-58 (1), F-59 (1), baseline (13). Two suites: `SynArcTreasuryTest` (44) and `SynArcTreasuryGovernedTest` (6, uses a real Governor) |
| `test-foundry/SynArcAgent.t.sol` | 32 | 0 | F-10 (1), F-15 (7), F-16 (4), F-17 (2), F-18 (1), F-19 (1), F-20 (2), F-21 (2), F-22 (1), F-28 (1), F-60 (1), baseline (9) |
| `test-foundry/SynArcCrowdfund.t.sol` | 20 | 0 | F-23 (1), F-24 (2, including 1 fuzz), F-25 (2, including 1 fuzz), F-26 (12), F-35 (2), F-38 (1) |
| `test-foundry/SynArcToken.t.sol` | 9 | 0 | F-27 (3, including 1 fuzz), F-28 (2), baseline (4) |
| `test-foundry/SynArcMocks.sol` | n/a | n/a | Shared test-only mocks (6-decimal ERC20, USDT-style token with no return value, partial-allowance targets) |
| **Total** | **136** | **0** | |

How to read the tests:

- **Fixed findings** (F-05, F-08, F-11, F-12, F-13, F-16, F-17, F-20, F-21, F-26, F-35, F-39, F-42, and the mitigation part of F-15) have regression tests that assert the fixed behavior, plus normal-path tests.
- **Open findings** have proof-of-concept tests named `test_FXX_..._documentsOpenIssue`. They pass today because the issue still reproduces. When a finding is fixed later, its test is expected to fail and should be rewritten to assert the new behavior. This includes `test_F15_crossTokenBypassStillPossible_documentsOpenIssue` and `test_F15_approveOnTokenCreatesThirdPartyAllowance_documentsOpenIssue`.
- **Baseline tests** are named `test_F00_...`. They cover normal behavior and revert paths that are not tied to a finding (they protect against regressions in the existing features).
- **No tests** exist for F-14, F-29, F-30, F-31, F-32, F-33, F-34, F-36, F-37, F-40, F-53, F-55, F-56, F-57, F-61 and F-62 (accepted, false positive, style only, or not testable in isolation).
- **Not covered:** the real ERC-8004 registry on a live chain (F-19 is tested only against "no registry code"); real USDC, CCTP and Iris behavior; the project's Hardhat tests in `test/` were not run by this review.

## 4. Open items

Every finding not marked Fixed. "Decision" is what you need to choose before the Olympix audit.

### Open (31)

| ID | Risk in plain language | Decision needed |
|---|---|---|
| F-01 | Someone with even a tiny amount of delegated voting power can create a proposal that closes instantly and vote on it before anyone can respond. | Minimum voting period (and whether to add a voting delay). Highest priority with F-02. |
| F-02 | A proposal passes if one person votes yes and nobody else votes. The 66% rule for large withdrawals only counts votes actually cast. | Quorum size, based on total supply at the vote snapshot, and how abstentions count. |
| F-03 | Anyone, including addresses with no tokens, can flood the proposal list. | Minimum sARC (voting power) needed to propose. |
| F-04 | Once a malicious proposal has passed, nobody can stop it during the waiting period. | Who gets a cancel power (guardian, proposer, or a vote). |
| F-06 | The two Governor settings (large-withdrawal threshold and percentage) can never be changed after deployment. | Add proposal actions that call these setters, or leave them fixed. |
| F-07 | The Governor cannot withdraw EURC from the Treasury, cannot change Treasury roles, and cannot mint sARC after the deploy script gives it token ownership. | Add governance actions for these, or keep them owner-only (and stop transferring token ownership to the Governor). |
| F-09 | The Treasury owner (one key today) can point the governor to their own address and take all available USDC at once, skipping the vote and the 24h delay. The owner can also cancel any approved payout. | Remove the instant-pay branch and delay governor changes, and put the owner behind a multisig. |
| F-10 | If the owner gives up ownership while the contract is paused, it stays paused forever. | Disable renouncing, or define a recovery path. |
| F-15 | The agent's hot wallet is meant to be limited to 50 USDC per call, but a crafted call can still move other tokens or grant an allowance on the token itself. The fix applied bounds only the declared token's spend. | Restrict strategies to an allowlist of targets and function selectors. |
| F-18 | The 50 USDC limit applies per call, not per day, so a compromised executor can drain the agent in many small calls. | A cumulative cap per time window, and who can change it. |
| F-19 | Agent self-registration will fail: the hardcoded registry address has no contract on Arc mainnet, and the testnet registry does not have the function the agent calls. | The correct registry address and interface for Arc mainnet. |
| F-23 | A campaign creator can approve all milestones with a dust contribution before real backers arrive, then collect everything the backers fund. | Milestone voting only after funding closes, with a fixed voter set. |
| F-24 | Money contributed above the goal can never be withdrawn or refunded. | Reject or cap contributions at the goal, or add a surplus refund. |
| F-25 | If a funded campaign stalls, is rejected, or has an unpayable recipient, backers cannot get unspent money back. | A resolution deadline with pro-rata refund of unspent escrow, and a way to replace a bad recipient. |
| F-27 | The token owner can mint any amount to themselves and win every vote. The deployer holds all 15,000,000 sARC at the start. | Supply cap, distribution or vesting plan, and a multisig owner. |
| F-28 | Ownership moves in one step; a mistyped address loses the contract for good. | Whether to use a two-step transfer. It requires changing the deploy flow, since the Governor cannot accept ownership. |
| F-38 | A backer who votes and then adds more money cannot use the extra weight. | Decide together with F-23. |
| F-41 | A passed proposal can be executed years later, whatever the treasury looks like by then. | An execution window, after which it expires. |
| F-43 | After one milestone of a proposal is paid, the other milestones of that proposal cannot be paid by the release engine. | Per-milestone tracking with a proposal budget, and how it works with the governed withdrawal. |
| F-44 | Anyone can trigger a milestone payment by copying the public document hash and sending a made-up confidence score and invoice hash. The payee and amount are fixed, but the payment can happen before anyone has actually reviewed the work. | Who may attest (authorized agent or signed verdict), and whether a zero document hash is allowed. |
| F-45 | Payments approved through the Governor skip the Three-Way Match and the human-review limit. | Whether governed payments must pass the same checks, or are an explicit exception. |
| F-46 | A payee can keep restarting the 48h waiting period and so block its own payment or anyone's release for that proposal. | Reject changes while one is pending, and add a cancel. |
| F-47 | Removing an agent's permission, or replacing the agent, does not actually remove the old permission. | One role list that revocation and rotation really change. |
| F-48 | A payment already queued still goes to the old payee even if the payee is changed afterwards. | Re-check the payee at execution, or cancel affected queued payments. |
| F-49 | The owner can instantly weaken the safety limits (review threshold, confidence floor, cooldown) or redirect a payee. | Timelock and minimum safe values for these settings. |
| F-50 | The dry-run function can say "human approval required" when an authorized reviewer could release the payment. | Add a caller parameter (changes the ABI) or document the limitation. |
| F-51 | Any funded proposal created through the old 6-argument form gets the same fixed document reference, so the "attach your own deliverable" rule can be bypassed. | Restrict the old form to proposals without treasury impact. |
| F-52 | The document-reference checks accept some malformed references, and the Governor and Agent disagree on what is valid. | One shared, precise validator. |
| F-53 | Two different interfaces share the name `ISynArcGovernor`, which can confuse builds, verification and tooling. | Rename one (no behavior change). |
| F-59 | A passed proposal can be paid immediately through the milestone release function (up to the review threshold), skipping the 24h wait and the chance to cancel. Then the normal `execute` fails. | Keep milestone orders and governed proposals separate. |
| F-60 | Agents using the old 7-argument proposal call cannot submit funding proposals any more. | Retire the old overload or make it non-funding only. |

### Accepted risk (12)

| ID | Risk in plain language | Decision needed |
|---|---|---|
| F-14 | The owner can set the agent address to zero. | Confirm acceptable (owner-only, repairable). |
| F-22 | Mistaken calls to the Agent with unknown function data succeed silently. | Confirm acceptable. |
| F-29 | Delays and deadlines use block timestamps. | Confirm acceptable. |
| F-31 | The agent uses a raw low-level call by design. | Confirm; risk is tracked in F-15. |
| F-32 | Parameter names start with an underscore. | None (style). |
| F-33 | Interfaces are duplicated instead of inherited. | None (style). |
| F-36 | The review used a different compiler (0.8.28) and OpenZeppelin (5.1.0) than the project's Hardhat build (0.8.24, `^5.6.1`). Results may differ in small ways. | Re-run the tests under the Hardhat toolchain, or confirm the compiler to give Olympix. |
| F-37 | Read functions that return full lists can become too large for RPC nodes over time. | Confirm acceptable, or add pagination (ABI change). |
| F-40 | Revert messages are a mix of text strings and custom errors. | Confirm acceptable (switching changes revert data the frontend may read). |
| F-54 | Before the governor is set to a contract, a dry run or release for an unregistered order reverts instead of returning a clear status. | Confirm acceptable (only before setup). |
| F-57 | The release function is long and complex. | None (readability). |
| F-58 | If the owner cancels a governed payout, that proposal can never be paid again; a new proposal is needed. | Confirm acceptable (emergency cancel is intended). |

### False positive (6)

| ID | Why it is not a risk | Decision needed |
|---|---|---|
| F-30 | Events are emitted after calls to trusted contracts; no state is written afterwards. | None. |
| F-34 | The flagged number is a readable constant expression. | None. |
| F-55 | The flagged comparison checks for an empty string, not a balance. | None. |
| F-56 | The queued-withdrawal event is emitted by the shared helper. | None. |
| F-61 | Only one value of the returned tuple is needed. | None. |
| F-62 | The balance comparison is intentional and the function is `nonReentrant`. | None. |

## 5. Audit Provenance

The tables below are copied exactly as each reviewer produced them. Round 1 ran on the original source (`adf10cc`). Round 2 ran on the source after the fixes (`197e6a0`), which is the code whose hashes are in section 1.

**Round 1 (original source)**

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 25 | no-corpus-rule, mixed-internal-balance-and-address-this-balance, governance-staking-reward-same-token-accounting, deposited-assets-stuck-in-withdrawal, inconsistent-authorization-requirements-across-function-paths, inconsistent-authorization-across-operation-types, approve-then-call-must-reset-residual-allowance, governance-quorum-snapshot-timestamp-consistency, timelock-restart-griefing-unbounded-delay, incorrect-logical-operators, revoked-authorization-bypass, documentation-vs-implementation-beyond-parameters, instant-critical-parameter-change-without-delay-or-timelock, missing-withdrawal-mechanism-for-deposited-funds, insufficient-constructor-parameter-validation, single-step-ownership-transfer-vulnerability, ownership-renouncement-without-alternative-access-control-verification, inconsistent-input-validation-across-function-variants, incomplete-data-format-validation, emit-events-access-control |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 16 | — |

**Round 2 (after fixes)**

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 24 | inconsistent-authorization-requirements-across-function-paths, sensitive-mutator-missing-explicit-access-control, no-corpus-rule, governance-quorum-snapshot-timestamp-consistency, missing-withdrawal-mechanism-for-deposited-funds, incorrect-logical-operators, governance-queued-proposal-expiry-or-grace, simulation-function-missing-business-logic-validation |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 23 | — |
