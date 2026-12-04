# Syn DAO: Pre-Audit Security Review for Olympix

## 1. Summary

- **Project:** Syn DAO (repository `kellycryptos/SynArc`, branch `main`, baseline commit `adf10cc`, contracts in `contracts/`)
- **Date:** 2026-12-04
- **Review level:** Manual security & adversarial review (Critical, High, Medium, Low, Informational) + Hardhat unit, regression, and Proof-of-Concept (PoC) tests. Slither and Foundry were not installed in the Windows review environment; all compilation and test verification was executed against the repository's native Hardhat toolchain. This is an internal pre-audit review and is not a substitute for the Olympix audit.
- **Solidity toolchain:** `solc` 0.8.24, optimizer enabled (`runs: 1`), `viaIR: true`, `evmVersion: "cancun"`, OpenZeppelin Contracts `^5.6.1`, Hardhat `^2.22.17` (`hardhat.config.ts`).
- **Scope:** The five production contracts below (`contracts/SynArcAgent.sol`, `contracts/SynArcCrowdfund.sol`, `contracts/SynArcGovernor.sol`, `contracts/SynArcToken.sol`, `contracts/SynArcTreasury.sol`). `CanteenUSDC.sol` and `MockUSDC.sol` are testnet/test scaffolding and were not modified (SHA-256 unchanged: `dcbbfa7956ab626c13dc01ea7608b74c87e9325f3378245e2c45835ba5f53938` and `8bdb0e5ba6605791d1338f5822638550e391aae506e3fd54d0fcb70bde39e09a`).
- **Scope restraint:** No new product features, no UI changes, and no governance/crowdfund breaking ABI redesigns were introduced. All 38 existing Hardhat tests continue to pass unchanged alongside 13 new pre-audit regression and PoC tests.

| File | SHA-256 before fixes (`adf10cc`) | SHA-256 after fixes |
|---|---|---|
| `contracts/SynArcAgent.sol` | `6b94f70e107c4d9cbc9dec1c05ee470d535598cf3c1adb0a3549090324566f5a` | `0283f5348c6fdba5a1cfede0952c6369b5694c17e746a40300d32f71fdec2fc9` |
| `contracts/SynArcCrowdfund.sol` | `5ef294f471b0ba9b68b681e50f20c0a21e7b9c6306384eed90ca7bd8d43fa991` | `4603a4a6b2db65bb06095e1297c26b140e3f57c4ac6b0c87243e707ee82417df` |
| `contracts/SynArcGovernor.sol` | `045c6eb8ae73342437fbb5d87183b90db266959f7d105df166dd378f84eab454` | `3b6d9000db54623b0b8793c27898f3418e25d43c5aea5138a5a426dfdddce304` |
| `contracts/SynArcToken.sol` | `a2b3707397745fe58cf02c1e09ec9d2472a3747da193a193a8a99bff4e9b71ae` | `a2b3707397745fe58cf02c1e09ec9d2472a3747da193a193a8a99bff4e9b71ae` (unchanged) |
| `contracts/SynArcTreasury.sol` | `364b172c5ea27aedbd6c1c414e3f870b6d2c113139ca77215fc1941c67f15dbf` | `f83029865bf72c5e5d0179b87b38c6c8ad14a3e85db53b4f3f70366103a5d2e1` |

**Behavior changes made by the fixes** (all existing external function signatures, event signatures, and Hardhat tests remain compatible):

- **Governor (`SynArcGovernor.sol`):** `execute(uint256)` is no longer `payable`, preventing accidental trapping of native ETH/ARC (F-05). The constructor rejects `address(0)` for `_token` and `_treasury` (F-39). `token`, `treasury`, and `executionDelay` are `immutable` with unchanged public getters (F-35).
- **Treasury (`SynArcTreasury.sol`):** Added `usdcReserved` and `eurcReserved` tracking on `_queueWithdrawal`, `executeWithdrawal`, and `cancelWithdrawal` so `syncBalance()` only credits surplus beyond `available + reserved` and cannot re-credit reserved funds (F-08). Added `GovernorUpdated` and `AgentAddressUpdated` events on `setGovernor` and `setAgentAddress` (F-11). The constructor rejects `address(0)` for `_usdcToken` and `_eurcToken` (F-12, F-13). `usdcToken` and `eurcToken` are `immutable` (F-35).
- **Agent (`SynArcAgent.sol`):** `fundCampaign` and `executeYieldStrategy` use `SafeERC20.forceApprove` to set the exact allowance and reset it to `0` after the call (F-16, F-17). `executeYieldStrategy` rejects zero or code-less `targetContract` and `address(0)` `token` (F-20), and reverts if the declared `token` balance decreases by more than `amount` (partial mitigation for F-15). The constructor rejects `address(0)` `_executor` (F-21).
- **Crowdfund (`SynArcCrowdfund.sol`):** The constructor rejects `address(0)` for `_creator`, `_recipient`, and `_usdcToken` (F-26). Constructor-fixed fields (`creator`, `recipient`, `usdcToken`, `goal`, `deadline`, `isAgent`) are `immutable` with unchanged public getters (F-35).

Line numbers in Section 2 refer to the `adf10cc` baseline source before fixes.

## 2. Findings

| ID | Severity | Title | File and line (`adf10cc`) | Status | Fix or decision needed |
|---|---|---|---|---|---|
| F-01 | Critical | No minimum voting duration: `votingDuration = 0` or `1` permits same-block / near-instant proposal voting before voters can respond | `SynArcGovernor.sol:128-172` | Open | Needs design decision: enforce minimum voting duration (and optional voting delay). |
| F-02 | High | No quorum: a proposal passes with a single dust vote (`1 wei`), and the 66% rule only measures cast votes (`for + against`) | `SynArcGovernor.sol:268-286` | Open | Needs design decision: minimum quorum against past total supply and abstention handling. |
| F-03 | Medium | No proposal threshold: any address with zero `sARC` voting power can create proposals | `SynArcGovernor.sol:128-145` | Open | Needs design decision: minimum voting power required to call `propose`. |
| F-04 | Medium | `cancel()` only allows canceling `Defeated` proposals; passed/queued proposals cannot be canceled during `executionDelay` | `SynArcGovernor.sol:242-249` | Open | Needs design decision: guardian/proposer/vote-based cancellation during `Queued`. |
| F-05 | Medium | `execute()` was `payable` without using or refunding `msg.value`, trapping sent native value | `SynArcGovernor.sol:228` | Fixed | Removed `payable` modifier from `execute(uint256)`. |
| F-06 | Medium | `setLargeWithdrawalThreshold` and `setLargeWithdrawalVotingThreshold` require `msg.sender == address(this)`, which has no execution path | `SynArcGovernor.sol:74-85, 228-240` | Open | Needs design decision: add governance call targets/actions or a timelocked admin setter. |
| F-07 | Medium | Governance cannot call `Treasury.withdrawEURC` or `Token.mint` (after `deploy.ts` transfers token ownership to Governor) | `SynArcGovernor.sol:228-240`, `SynArcTreasury.sol:799-804`, `SynArcToken.sol:19-21` | Open | Needs design decision: add typed proposal actions or keep EURC/minting owner-only. |
| F-08 | High | `syncBalance()` re-credited tokens held for queued withdrawals, allowing double-commitment and double-restoration on `cancelWithdrawal` | `SynArcTreasury.sol:456-478, 807-858` | Fixed | Added `usdcReserved` / `eurcReserved`; `syncBalance()` only credits `actual - (balance + reserved)`. |
| F-09 | High | Treasury owner can point `governor` to an EOA and use `withdraw()` instant-transfer branch (`owner()` / `agentAddress`), bypassing votes and the 24h queue; owner can also cancel governance payouts | `SynArcTreasury.sol:235-238, 782-788, 830-845` | Open | Needs design decision: remove instant branch, timelock `setGovernor`, and use a multisig owner. |
| F-10 | Medium | `renounceOwnership()` while paused permanently locks Treasury and Agent (`unpause()` is `onlyOwner`) | `SynArcTreasury.sol:29, 301-307`, `SynArcAgent.sol:50, 124-130` | Open | Needs design decision: disable `renounceOwnership()` or add guardian/governance unpause. |
| F-11 | Low | `setGovernor` and `setAgentAddress` emitted no dedicated update events (`setAgentAddress(address(0))` emitted nothing) | `SynArcTreasury.sol:235-246` | Fixed | Added `GovernorUpdated` and `AgentAddressUpdated` events. |
| F-12 | Low | Treasury constructor accepted `address(0)` for `_usdcToken` | `SynArcTreasury.sol:229-233` | Fixed | Constructor reverts on `_usdcToken == address(0)`. |
| F-13 | Low | Treasury constructor accepted `address(0)` for `_eurcToken`, causing `syncBalance()` to revert | `SynArcTreasury.sol:229-233, 853` | Fixed | Constructor reverts on `_eurcToken == address(0)`. |
| F-14 | Low | `setAgentAddress` accepts `address(0)` (while `setGovernor` already rejects `address(0)`) | `SynArcTreasury.sol:240-246` | Accepted risk | Owner-only; setting `agentAddress = address(0)` disables the legacy agent bypass. |
| F-15 | High | Executor can pass arbitrary calldata in `executeYieldStrategy` to move other ERC20s or grant approvals beyond `maxRebalanceAmount` | `SynArcAgent.sol:344-361` | Open (partially mitigated) | Partial fix bounds declared `token` balance decrease by `amount`; cross-token or `approve` calls remain possible without a target/selector allowlist. |
| F-16 | High | Residual ERC20 allowances to `campaign` and `targetContract` stayed open after `fundCampaign` and `executeYieldStrategy` | `SynArcAgent.sol:336, 354` | Fixed | `forceApprove` to exact `amount`, reset to `0` after external call. |
| F-17 | Medium | Raw `IERC20.approve` return value ignored in `fundCampaign` and `executeYieldStrategy` | `SynArcAgent.sol:336, 354` | Fixed | Replaced with `SafeERC20.forceApprove`. |
| F-18 | Medium | `maxRebalanceAmount` limits a single call, not cumulative spend over a time window | `SynArcAgent.sol:63, 334, 351` | Open | Needs design decision: add rolling/daily cumulative spend cap. |
| F-19 | High | Hardcoded `ERC8004_REGISTRY = 0x8004A818...BD9e` targets Arc Testnet and calls `registerAgent(address,string,string,string,string)` | `SynArcAgent.sol:54, 161-175` | Open | Needs verification of canonical Arc Mainnet registry address and ABI before calling `registerOnRegistry`. |
| F-20 | Low | `executeYieldStrategy` accepted zero or code-less `targetContract` (low-level `.call` returns `true` on EOAs) | `SynArcAgent.sol:344-358` | Fixed | Requires `targetContract != address(0) && targetContract.code.length > 0` and `token != address(0)`. |
| F-21 | Low | Agent constructor accepted `address(0)` `_executor`, whereas `setExecutor` rejects it | `SynArcAgent.sol:110-118` | Fixed | Constructor reverts on `_executor == address(0)`. |
| F-22 | Informational | `fallback() external payable {}` silently accepts arbitrary calls with unrecognized calldata | `SynArcAgent.sol:121` | Accepted risk | Does not expose funds; preserved for compatibility. |
| F-23 | Critical | Milestone approval is permitted during fundraising and is permanent: creator can contribute dust, approve all milestones, then withdraw once backers fund the goal | `SynArcCrowdfund.sol:102-134` | Open | Needs design decision: allow milestone voting only after `totalRaised >= goal` / funding close, with snapshot/electorate locking. |
| F-24 | High | Contributions above `goal` are accepted while milestone payouts total `goal`; surplus USDC is permanently locked | `SynArcCrowdfund.sol:87-100, 122-134` | Open | Needs design decision: cap contributions at `goal` or add pro-rata surplus refund. |
| F-25 | High | Once `goal` is reached, there is no expiry or refund path if milestones remain unapproved/abandoned or `recipient` cannot receive funds | `SynArcCrowdfund.sol:87-147` | Open | Needs design decision: resolution deadline + unspent escrow refund. |
| F-26 | Medium | Crowdfund constructor accepted `address(0)` for `_creator`, `_recipient`, or `_usdcToken` | `SynArcCrowdfund.sol:46-85` | Fixed | Constructor reverts on zero for all three addresses. |
| F-27 | Medium | `SynArcToken` owner can mint without cap and deployer receives full 15,000,000 `sARC` initial supply | `SynArcToken.sol:16, 19-21` | Open | Needs design decision: supply cap, vesting/distribution, multisig owner. |
| F-28 | Medium | Single-step `transferOwnership` on Token, Treasury, and Agent | `SynArcToken.sol:9`, `SynArcTreasury.sol:29`, `SynArcAgent.sol:50` | Open | Needs design decision (`Ownable2Step` would require updating `deploy.ts` if token ownership moves to Governor). |
| F-29 | Low | Block timestamp comparisons for timelocks, cooldowns, and voting windows | `SynArcAgent.sol`, `SynArcCrowdfund.sol`, `SynArcGovernor.sol`, `SynArcTreasury.sol` | Accepted risk | Standard multi-hour/day delays; minor block timestamp variance is immaterial. |
| F-35 | Informational | Constructor-assigned state variables can be `immutable` for gas efficiency | `SynArcGovernor.sol:30-35`, `SynArcTreasury.sol:50-51`, `SynArcCrowdfund.sol:19-24` | Fixed | Marked `immutable`; public getters unchanged. |
| F-37 | Low | Unbounded array returns (`getTransactions`, `getQueuedWithdrawals`, `getAllReleaseEntries`, `getMilestones`) | `SynArcTreasury.sol:868-882`, `SynArcAgent.sol:424-430`, `SynArcCrowdfund.sol:149-151` | Accepted risk | Read-only views; pagination would change ABIs. |
| F-38 | Medium | A contributor who votes on a milestone and then contributes more keeps their older smaller vote weight and cannot vote again | `SynArcCrowdfund.sol:93-114` | Open | Needs design decision together with F-23. |
| F-39 | Low | Governor constructor accepted `address(0)` for `_token` and `_treasury` | `SynArcGovernor.sol:67-71` | Fixed | Constructor reverts on zero `_token` or `_treasury`. |
| F-40 | Informational | Mix of revert strings (Governor, Agent, Crowdfund, legacy Treasury) and custom errors (Treasury Three-Way Match) | All 5 contracts | Accepted risk | Preserved to avoid breaking frontend/test revert matching. |
| F-41 | Medium | Passed Governor proposals never expire (`ProposalState.Expired` is declared in enum but never returned) | `SynArcGovernor.sol:8, 279-283` | Open | Needs design decision: add execution grace window returning `Expired`. |
| F-43 | High | **New (Three-Way Match):** `releaseMilestone` sets `proposalReleased[proposalId] = true` on the first milestone, and `_evaluateMatch` rejects any second milestone (`milestoneId = 2`) of the same `proposalId > 0` as `DuplicateRelease` | `SynArcTreasury.sol:555, 704-706` | Open | Needs design decision: scope `releaseMilestone` idempotency strictly by `releaseKey` (`proposalId, milestoneId, invoiceHash`) or separate milestone vs legacy `withdraw` locks. |
| F-44 | High | **New (Three-Way Match):** `releaseMilestone` is permissionless and accepts caller-supplied `aiConfidenceScore`; for any `Succeeded` Governor proposal `<= humanReviewThreshold`, any caller can bypass `Governor.execute()` and the 24h `withdrawalDelay` immediately using the public `deliverableURI` | `SynArcTreasury.sol:569-581, 609, 674-700` | Open | Needs design decision: restrict `releaseMilestone` callers or verify signed off-chain attestations on-chain and gate Governor proposals behind `executionDelay`/`withdrawalDelay`. |
| F-45 | Medium | **New (Three-Way Match):** If `registerOrder` sets `expectedDocumentHash = bytes32(0)`, `_evaluateMatch` accepts any non-zero `documentHash` | `SynArcTreasury.sol:310-333, 603` | Open | Needs design decision: disallow `expectedDocumentHash == bytes32(0)` in `registerOrder`. |
| F-46 | Medium | **New (Payee Cooldown):** Once `payeeChangeCooldown` elapses, `_evaluateMatch` and `_withdrawInternal` activate `pendingTarget` automatically without `confirmPayeeChange()`, `setPayeeChangeCooldown(0)` has no minimum floor, and `requestPayeeChange` overwrites prior pending changes | `SynArcTreasury.sol:296-299, 358-392, 590-595, 762-767` | Open | Needs design decision: require explicit `confirmPayeeChange()` and enforce a minimum cooldown floor. |
| F-47 | Medium | **New (Agent Auth):** `setAgentAddress` adds the new address to `authorizedAgents` without revoking the previous `agentAddress`, leaving rotated agent addresses authorized indefinitely | `SynArcTreasury.sol:240-246, 260-262` | Open | Needs design decision: revoke old `agentAddress` in `setAgentAddress` or decouple `authorizedAgents`. |
| F-48 | Medium | **New (Attestations):** `SynArcGovernor.propose` 6-arg overload inserts a hardcoded placeholder IPFS CID when `treasuryImpactValue > 0`; `isValidAttestationURI` accepts `ipfs://baf...` at length `>= 20` in Governor vs `>= 59` in Agent, and only checks URL prefixes (`https://` >= 12 chars) | `SynArcGovernor.sol:95-126, 175-185`, `SynArcAgent.sol:188-219` | Open | Needs design decision: deprecate 6-arg treasury `propose` fallback and align `isValidAttestationURI` validation. |
| F-49 | Low | **New (Queue & Deposits):** `cancelWithdrawal` does not clear `proposalReleased[proposalId]`, permanently blocking re-release after canceling a queued Governor withdrawal; `depositUSDC`/`depositEURC` assume non-fee-on-transfer tokens | `SynArcTreasury.sol:504-522, 755-758, 830-845` | Open | Needs design decision: store `proposalId` on `QueuedWithdrawal` and clear on cancel; measure balance delta on deposit if non-standard tokens are ever used. |

Totals: **42 findings evaluated on `adf10cc`** (Critical: 2, High: 10, Medium: 17, Low: 10, Informational: 3). Status: **12 Fixed**, **25 Open** (including 1 partially mitigated: F-15), **5 Accepted risk**.

## 3. Tests

**Exact command run** (from `synarc-dao/`):

```bash
npx hardhat test
```

**Result: 51 passing, 0 failing, 0 skipped.**

| Test file | Passed | Failed | Coverage |
|---|---|---|---|
| `test/AgentFunding.test.ts` | 1 | 0 | Governance proposal funding of agent operating treasury + `executeYieldStrategy` rebalance |
| `test/ForensicAuditor.test.ts` | 11 | 0 | Off-chain forensic schema validation & adversarial release-intent scenarios |
| `test/Governance.test.ts` | 11 | 0 | `SynArcToken`, `SynArcTreasury`, and `SynArcGovernor` voting, 66% supermajority, queueing, pause/cancel |
| `test/ThreeWayMatch.test.ts` | 15 | 0 | Document-anchored orders, Three-Way Match reverts, payee cooldown/override, human review valve, idempotency |
| `test/PreAuditSecurity.test.ts` | 13 | 0 | Regression tests for Fixed findings (`F-05`, `F-08`, `F-11`, `F-12`, `F-13`, `F-15` partial, `F-16`, `F-17`, `F-20`, `F-21`, `F-26`, `F-39`) and PoCs for Open findings (`F-01`, `F-02`, `F-03`, `F-09`, `F-23`, `F-24`, `F-43`, `F-44`) |
| **Total** | **51** | **0** | |

## 4. Open Decision Summary for Olympix Submission

Highest-priority items requiring an explicit architectural decision before mainnet lock / Olympix final remediation:
1. **F-01 / F-02 / F-03 / F-41 (`SynArcGovernor.sol`):** Enforce a minimum voting duration, supply-based quorum, minimum proposal threshold, and proposal expiry window.
2. **F-23 / F-24 / F-25 / F-38 (`SynArcCrowdfund.sol`):** Restrict milestone approval voting until after funding succeeds with a locked contributor electorate, cap or refund excess contributions above `goal`, and add a post-goal failure/expiry refund path.
3. **F-43 / F-44 (`SynArcTreasury.sol` Three-Way Match):** Separate per-milestone idempotency from whole-proposal locking (`proposalReleased`) so multi-milestone proposals work, and decide whether `releaseMilestone` should verify a signed attestation / restrict callers rather than trusting caller-supplied `aiConfidenceScore`.
4. **F-09 / F-15 / F-18 / F-19 / F-27 / F-28 (Privileges & Agent):** Timelock/multisig-gate `setGovernor` and token minting, remove the Treasury instant-withdraw branch, allowlist `executeYieldStrategy` targets/selectors with a cumulative cap, and confirm the Arc Mainnet ERC-8004 registry address and ABI.
