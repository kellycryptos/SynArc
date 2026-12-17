# Olympix BugPoCer Lite Scan — Response & Remediation Tracker

- **Repository:** `kellycryptos/SynArc`
- **Baseline Scanned:** `olympix-fixes` @ `0adb218` (08 Dec 2026)
- **Remediation Branch:** `main` (working tree ready for commit; all contracts compiled cleanly under Spurious Dragon 24,576-byte limit and `verification/*` regenerated)
- **Scope:** 41 distinct issues across 111 findings (**6 High**, **15 Medium**, **20 Low**)

---

## Summary of Fixes Already Landed / Still Open

| Category | Total Issues | Fixed | Mitigated / Design Decision | Open |
|---|---:|---:|---:|---:|
| **High** | 6 | 6 | 0 | 0 |
| **Medium** | 15 | 15 | 0 | 0 |
| **Low** | 20 | 18 | 2 (`5.3.7`, `5.3.8`) | 0 |
| **Total** | **41** | **39** | **2** | **0** |

### Verification Snapshot (Post-Remediation)
- **Hardhat Test Suite (`npx hardhat test`):** **54 passing, 0 failing, 0 skipped** across `AgentFunding.test.ts`, `ForensicSentinel.test.ts`, `Governance.test.ts`, `PreAuditSecurity.test.ts`, and `ThreeWayMatch.test.ts`.
- **Deployed Bytecode Sizes (`solc 0.8.24`, `viaIR: true`, `runs: 1`, `cancun`):** `SynArcTreasury` = **24,003 bytes**, `SynArcGovernor` = **12,370 bytes**, `SynArcCrowdfund` = **7,337 bytes**, `SynArcAgent` = **15,329 bytes**, `SynArcToken` = **8,255 bytes** (all below 24,576-byte mainnet limit).
- **Production App Build (`npm run build`):** Passed Next.js 16.2.6 TypeScript check and static/dynamic route build (`65/65` static pages).
- **Flattened Verification Sources:** Regenerated all 5 `verification/*_flat.sol` artifacts (`SynArcTreasury_flat.sol`, `SynArcGovernor_flat.sol`, `SynArcCrowdfund_flat.sol`, `SynArcToken_flat.sol`, `SynArcAgent_flat.sol`) plus `verification/standard_json_input.json`.

### Pre-Audit Hardening Already Landed (`197e6a0` / `c208996`)
- **`SynArcGovernor.sol`:** Removed `payable` from `execute(uint256)` (F-05); rejected `address(0)` in constructor (F-39); marked `token`, `treasury`, `executionDelay` `immutable` (F-35).
- **`SynArcTreasury.sol`:** Added `usdcReserved` / `eurcReserved` queue accounting in `syncBalance()` (F-08); added `GovernorUpdated` & `AgentAddressUpdated` events (F-11); rejected `address(0)` in constructor (F-12, F-13); ported and epoch-scoped `releasedOrders[orderKey]` (F-42).
- **`SynArcAgent.sol`:** Switched `fundCampaign` and `executeYieldStrategy` to `SafeERC20.forceApprove` + post-call `0` reset (F-16, F-17); rejected zero/code-less `targetContract` and zero `token` / `_executor` (F-20, F-21); bounded post-call `token` spend (F-15).
- **`SynArcCrowdfund.sol`:** Rejected `address(0)` for `_creator`, `_recipient`, `_usdcToken` (F-26); marked constructor-fixed fields `immutable` (F-35).

---

## High Severity (6 Issues / 10 Findings)

### 5.1.1. Crowdfund approval latched against early totalRaised (2 sites)
- **Severity:** High
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Gated `approveMilestone(uint256)` on `totalRaised >= goal` (`"Goal not reached"`) and `block.timestamp <= deadline + MILESTONE_RESOLUTION_WINDOW`, excluded `creator` and `recipient` from contributing/voting, and evaluated approvals against final `totalRaised`.
- **Reference:** `contracts/SynArcCrowdfund.sol` (`approveMilestone`, `contribute`), `test/PreAuditSecurity.test.ts`

### 5.1.2. Governor state() has no quorum (2 sites)
- **Severity:** High
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Enforced a 4% quorum (`quorumNumerator = 4`, 4% of `token.getPastTotalSupply(p.snapshotBlock)` counting `forVotes + againstVotes + abstainVotes`) in `SynArcGovernor.state()`.
- **Reference:** `contracts/SynArcGovernor.sol` (`state`, `quorumNumerator`, `setGovernanceParameters`), `test/PreAuditSecurity.test.ts`

### 5.1.3. Governor fallback in _evaluateMatch skips withdrawal queue (6 sites)
- **Severity:** High
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Removed the Governor-proposal fallback from `SynArcTreasury._evaluateMatch`. `releaseMilestone` now settles exclusively explicitly registered orders (`registerOrder`), keeping Governor proposals strictly on the `Governor.execute()` -> `_withdrawInternal` -> `_queueWithdrawal` timelocked path.
- **Reference:** `contracts/SynArcTreasury.sol` (`_evaluateMatch`, `releaseMilestone`, `_withdrawInternal`), `test/PreAuditSecurity.test.ts`

### 5.1.4. Proposal-wide payee record overrides per-order recipients (11 sites)
- **Severity:** High
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Scoped payee change tracking to `(governorEpoch, proposalId, milestoneId)` (`orderPayees[_scopedOrderKey(...)]`) via `requestOrderPayeeChange` / `confirmOrderPayeeChange` / `overrideOrderPayeeChange` (with `requestPayeeChange` resolving milestone 1/0 safely), authorized only governor, owner, or the order's own `currentTarget`, and required explicit `confirm*` before applying `pendingTarget`.
- **Reference:** `contracts/SynArcTreasury.sol` (`orderPayees`, `_resolveOrderPayee`, `requestOrderPayeeChange`, `confirmOrderPayeeChange`, `overrideOrderPayeeChange`, `_evaluateMatch`, `_withdrawInternal`), `test/PreAuditSecurity.test.ts`

### 5.1.5. No voting delay before proposal snapshot (2 sites)
- **Severity:** High
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added configurable `votingDelay = 1 hours` and `votingDelayBlocks = 5` (bounded by `MIN_VOTING_DELAY = 60`, `MAX_VOTING_DELAY = 7 days`) in `SynArcGovernor` so `startTime` and `snapshotBlock` are strictly in the future relative to proposal creation (`ProposalState.Pending` until both pass).
- **Reference:** `contracts/SynArcGovernor.sol` (`_createProposal`, `propose`, `proposeAction`, `state`, `setGovernanceParameters`), `test/PreAuditSecurity.test.ts`

### 5.1.6. No minimum voting duration in Governor.propose (3 sites)
- **Severity:** High
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Enforced `MIN_VOTING_DURATION = 1 hours` and `MAX_VOTING_DURATION = 30 days` in `SynArcGovernor._createProposal` (affecting `propose` and `proposeAction`) and mirrored the bounds in `SynArcAgent.submitDAOProposal`.
- **Reference:** `contracts/SynArcGovernor.sol` (`_createProposal`, `MIN_VOTING_DURATION`, `MAX_VOTING_DURATION`), `contracts/SynArcAgent.sol` (`submitDAOProposal`), `test/PreAuditSecurity.test.ts`

---

## Medium Severity (15 Issues / 46 Findings)

### 5.2.1. Proposal-wide release flag blocks later milestones (5 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Removed `proposalReleased[proposalId]` checks and writes from `releaseMilestone` / `_evaluateMatch`; registered-order releases now enforce epoch-scoped `releasedOrders[orderKey]` and `executedReleases[releaseKey]` so multi-milestone orders under one `proposalId` release independently.
- **Reference:** `contracts/SynArcTreasury.sol` (`_evaluateMatch`, `releaseMilestone`, `_withdrawInternal`), `test/PreAuditSecurity.test.ts`

### 5.2.2. Flat treasury lacks per-order guard; proposalId 0 replay (6 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Ported `releasedOrders[orderKey]` (`F-42`) with epoch scoping into `contracts/SynArcTreasury.sol` on `main` and regenerated all `verification/*_flat.sol` artifacts and `verification/standard_json_input.json`.
- **Reference:** `contracts/SynArcTreasury.sol` (`_evaluateMatch`, `releaseMilestone`), `verification/SynArcTreasury_flat.sol`

### 5.2.3. Over-goal crowdfund contributions permanently locked (3 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Reverts in `SynArcCrowdfund.contribute` when `totalRaised + amount > goal` (`"Contribution exceeds goal"`), ensuring total funded escrow matches the sum of milestone payouts.
- **Reference:** `contracts/SynArcCrowdfund.sol` (`contribute`), `test/PreAuditSecurity.test.ts`

### 5.2.4. Governor.execute can only call treasury.withdraw (4 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added typed `proposeAction(...)` and `Address.functionCall` execution in `SynArcGovernor.execute()`, restricted to target contracts `address(this)`, `address(treasury)`, or `address(token)` (supporting `Treasury.withdrawEURC`, `Governor.setLargeWithdrawalThreshold`, `Governor.setLargeWithdrawalVotingThreshold`, `Governor.setGovernanceParameters`, and `Token.acceptOwnership`).
- **Reference:** `contracts/SynArcGovernor.sol` (`proposeAction`, `execute`, `setGovernanceParameters`, `setLargeWithdrawalThreshold`, `setLargeWithdrawalVotingThreshold`), `contracts/SynArcTreasury.sol` (`withdrawEURC`), `test/PreAuditSecurity.test.ts`

### 5.2.5. No exit for unapproved milestones after goal reached (2 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added `MILESTONE_RESOLUTION_WINDOW = 30 days`, `claimUnapprovedMilestoneRefund(uint256 index)` for proportional contributor refunds on unapproved milestones once `deadline + MILESTONE_RESOLUTION_WINDOW` elapses, plus `totalWithdrawn` / `totalRefunded` accounting.
- **Reference:** `contracts/SynArcCrowdfund.sol` (`claimUnapprovedMilestoneRefund`, `withdrawMilestone`, `claimRefund`), `test/PreAuditSecurity.test.ts`

### 5.2.6. Unauthenticated attestation inputs in releaseMilestone (9 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Restricted under-cap `releaseMilestone` execution strictly to `isAuthorizedAgent(msg.sender) || isAuthorizedReviewer(msg.sender)`, removing arbitrary third-party callers (`Unauthorized()`).
- **Reference:** `contracts/SynArcTreasury.sol` (`releaseMilestone`, `_simulateReleaseFor`), `test/PreAuditSecurity.test.ts`, `test/ThreeWayMatch.test.ts`

### 5.2.7. Milestone vote weight frozen at first vote (2 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Replaced per-voter boolean with incremental `milestoneVoterWeight[index][msg.sender]` delta tracking in `approveMilestone(uint256)`, paired with goal gating (`5.1.1`) so later contributions increment voting power properly.
- **Reference:** `contracts/SynArcCrowdfund.sol` (`approveMilestone`, `milestoneVoterWeight`), `test/PreAuditSecurity.test.ts`

### 5.2.8. Creator Self Funded Approval Recycles Contribution (1 site)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Blocked `creator` and `recipient` in both `contribute()` (`"Creator or recipient cannot contribute"`) and `approveMilestone()` (`"Creator or recipient cannot approve"`).
- **Reference:** `contracts/SynArcCrowdfund.sol` (`contribute`, `approveMilestone`), `test/PreAuditSecurity.test.ts`

### 5.2.9. executeYieldStrategy unconstrained target and spend (4 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added owner-managed `allowedTokens`, `allowedStrategyTargets`, and `allowedStrategySelectors` allowlists in `SynArcAgent.executeYieldStrategy`, explicitly forbidden ERC20 `transfer`/`approve`/`transferFrom`/`increaseAllowance` selectors and allowlisted token contracts as targets, and enforced rolling 24h cumulative spend caps.
- **Reference:** `contracts/SynArcAgent.sol` (`executeYieldStrategy`, `setAllowedToken`, `setAllowedStrategy`), `test/AgentFunding.test.ts`, `test/PreAuditSecurity.test.ts`

### 5.2.10. Governor Sourced Receipt Hash Is Public Proposal Uri (1 site)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Removed Governor fallback in `SynArcTreasury._evaluateMatch` (requiring `registerOrder` with an explicit non-zero `expectedDocumentHash`) and rejected `treasuryImpactValue > 0` in the 6-arg `SynArcGovernor.propose` overload.
- **Reference:** `contracts/SynArcTreasury.sol` (`_evaluateMatch`, `registerOrder`), `contracts/SynArcGovernor.sol` (`propose`)

### 5.2.11. Per-proposal supermajority bypassed by splitting (3 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added rolling 24-hour (`IMPACT_WINDOW = 1 days`) `windowTreasuryImpact` and `proposalCumulativeImpact` tracking in `SynArcGovernor` so split proposals exceeding `largeWithdrawalThreshold` cumulatively still trigger the 66% `largeWithdrawalVotingThreshold`.
- **Reference:** `contracts/SynArcGovernor.sol` (`_createProposal`, `state`), `test/PreAuditSecurity.test.ts`

### 5.2.12. Proposal Id Namespace Not Scoped To Governor (1 site)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added `governorEpoch` (incremented on every Governor update) in `SynArcTreasury` and scoped registered orders (`orderEpoch`), release idempotency (`releasedOrderEpoch`, `executedReleaseEpoch`, `proposalReleasedEpoch`), and payee records (`_scopedOrderKey`) by epoch for `proposalId > 0`.
- **Reference:** `contracts/SynArcTreasury.sol` (`_applyGovernor`, `registerOrder`, `_evaluateMatch`, `releaseMilestone`, `_withdrawInternal`), `test/PreAuditSecurity.test.ts`

### 5.2.13. Sync Recredits Queued Withdrawal Funds (1 site)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Enforced `usdcReserved` / `eurcReserved` accounting in `SynArcTreasury.syncBalance()`, regenerated `verification/SynArcTreasury_flat.sol`, and verified via `F-08` regression tests.
- **Reference:** `contracts/SynArcTreasury.sol` (`syncBalance`, `_queueWithdrawal`, `executeWithdrawal`, `cancelWithdrawal`), `verification/SynArcTreasury_flat.sol`, `test/PreAuditSecurity.test.ts`

### 5.2.14. Single treasury owner key bypasses governance (3 sites)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Timelocked live `setGovernor` transitions behind `GOVERNOR_CHANGE_DELAY = 48 hours` + `confirmGovernorChange()`, removed `owner()` from the instant payout path in `_withdrawInternal` (forcing `proposalId > 0` or non-agent payouts through 24h `_queueWithdrawal`), and switched `SynArcTreasury` to `Ownable2Step` (note: mainnet operational handoff to Safe multisig / `TimelockController` happens via `transferOwnership` + `acceptOwnership` at deployment).
- **Reference:** `contracts/SynArcTreasury.sol` (`setGovernor`, `confirmGovernorChange`, `_withdrawInternal`, `releaseMilestone`), `test/PreAuditSecurity.test.ts`

### 5.2.15. Unvalidated Campaign Target And Goal Overfunding (1 site)
- **Severity:** Medium
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Gated `SynArcAgent.fundCampaign` on `allowedCampaigns[campaign]` and `allowedTokens[token]`, verified `usdcToken`, deadline (`block.timestamp <= deadline`), remaining goal capacity (`totalRaised + amount <= goal`), and cumulative spend cap.
- **Reference:** `contracts/SynArcAgent.sol` (`fundCampaign`, `setAllowedCampaign`), `test/PreAuditSecurity.test.ts`

---

## Low Severity (20 Issues / 55 Findings)

### 5.3.1. Missing Proposal Threshold (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Enforced `proposalThreshold = 1000 * 10**18` against `token.getPastVotes(msg.sender, block.number - 1)` in `SynArcGovernor._createProposal` (configurable via `setGovernanceParameters`).
- **Reference:** `contracts/SynArcGovernor.sol` (`_createProposal`, `proposalThreshold`, `setGovernanceParameters`), `test/PreAuditSecurity.test.ts`

### 5.3.2. 6-arg propose stamps default URI on funded proposals (2 sites)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Rejected funded calls (`treasuryImpactValue > 0`) on the 6-arg `propose(...)` overload (`"Governor: funded proposals require deliverableURI"`), requiring explicit deliverable URIs.
- **Reference:** `contracts/SynArcGovernor.sol` (`propose`)

### 5.3.3. Queued withdrawals not linked to their proposal (9 sites)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Linked `queuedProposalId`, `queuedGovernorEpoch`, and `queuedReleaseKey` to queued withdrawals; `executeWithdrawal` re-resolves active payees/cooldowns and marks release entries executed only upon transfer; `cancelWithdrawal` clears `proposalReleased` / `executedReleases` idempotency.
- **Reference:** `contracts/SynArcTreasury.sol` (`_withdrawInternal`, `_queueWithdrawal`, `executeWithdrawal`, `cancelWithdrawal`, `_recordReleaseEntry`)

### 5.3.4. Dry Run Diverges From Release Path (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Aligned `_simulateReleaseFor` check ordering with `releaseMilestone` (`paused()`, human review before caller check, caller authorization check) and exposed `simulateReleaseFor(caller, ...)` alongside `simulateRelease(...)`.
- **Reference:** `contracts/SynArcTreasury.sol` (`_simulateReleaseFor`, `simulateRelease`, `simulateReleaseFor`, `releaseMilestone`)

### 5.3.5. Hardcoded Registry Address And Interface Unusable (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Replaced the hardcoded `ERC8004_REGISTRY` constant with configurable storage `erc8004Registry`, added `setERC8004Registry`, preserved `ERC8004_REGISTRY()` view compatibility, and verified registry contract code existence in `registerOnRegistry`.
- **Reference:** `contracts/SynArcAgent.sol` (`erc8004Registry`, `ERC8004_REGISTRY`, `setERC8004Registry`, `registerOnRegistry`), `test/PreAuditSecurity.test.ts`

### 5.3.6. Inherited renounceOwnership strands Treasury and Agent (4 sites)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Disabled `renounceOwnership()` with revert overrides across `SynArcTreasury`, `SynArcAgent`, and `SynArcToken`.
- **Reference:** `contracts/SynArcTreasury.sol`, `contracts/SynArcAgent.sol`, `contracts/SynArcToken.sol`, `test/PreAuditSecurity.test.ts`

### 5.3.7. Instant agent/owner branch skips withdrawal timelock (3 sites)
- **Severity:** Low
- **Verdict:** Design decision
- **Status:** Accepted risk
- **Action:** Removed `owner()` from instant withdrawals (now queued under `5.2.14`) and restricted `_withdrawInternal`'s instant branch strictly to `proposalId == 0 && effectiveRecipient == agentAddress && amount <= humanReviewThreshold` for bounded 50 USDC operating top-ups.
- **Reference:** `contracts/SynArcTreasury.sol` (`_withdrawInternal`), `test/PreAuditSecurity.test.ts`

### 5.3.8. No Veto During Execution Delay (1 site)
- **Severity:** Low
- **Verdict:** Design decision
- **Status:** Accepted risk
- **Action:** Enabled proposer-only cancellation while `Pending` (during `votingDelay`) and permissionless cancellation when `Defeated` in `SynArcGovernor.cancel()`, intentionally avoiding unilateral veto censorship after community votes lock in `Queued` / `Succeeded`.
- **Reference:** `contracts/SynArcGovernor.sol` (`cancel`, `state`)

### 5.3.9. Stale Authorization On Agent Rotation (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Revoked `authorizedAgents[oldAgent]` and emitted `AgentAuthorizationUpdated(oldAgent, false)` inside `SynArcTreasury.setAgentAddress`.
- **Reference:** `contracts/SynArcTreasury.sol` (`setAgentAddress`)

### 5.3.10. Succeeded proposals never expire (2 sites)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added `PROPOSAL_EXPIRATION_GRACE = 14 days` so `SynArcGovernor.state()` returns `ProposalState.Expired` after `p.endTime + executionDelay + PROPOSAL_EXPIRATION_GRACE`.
- **Reference:** `contracts/SynArcGovernor.sol` (`state`, `PROPOSAL_EXPIRATION_GRACE`)

### 5.3.11. Uncapped owner mint controls quorumless governance (4 sites)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added `MAX_SUPPLY = 100_000_000 * 10**18` cap in `SynArcToken.mint()`, combined with Governor quorum (`5.1.2`), voting delay (`5.1.5`), and `Ownable2Step` handoff in `scripts/deploy.ts`.
- **Reference:** `contracts/SynArcToken.sol` (`MAX_SUPPLY`, `mint`), `scripts/deploy.ts`

### 5.3.12. Zero expected document hash acts as receipt wildcard (2 sites)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Rejected `expectedDocumentHash == bytes32(0)` in `registerOrder` and removed zero-hash wildcard matching in `_evaluateMatch`.
- **Reference:** `contracts/SynArcTreasury.sol` (`registerOrder`, `_evaluateMatch`)

### 5.3.13. Human Approval Not Bound To Payee Amount Or Document (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Bound `humanApproved[releaseKey]` via `humanApprovalNonce[releaseKey] >= orderModificationNonce[sOrderKey]`, incrementing `orderModificationNonce` whenever an order is overwritten or payee changes are requested/confirmed/overridden (while preserving `approveReleaseHuman(bytes32)` ABI).
- **Reference:** `contracts/SynArcTreasury.sol` (`approveReleaseHuman`, `registerOrder`, `_savePayee`, `_evaluateMatch`)

### 5.3.14. Non Cumulative Rebalance Cap Bypass (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added `dailySpendLimit = 250 * 10**6` with rolling 24h `periodCumulativeSpend` and `periodProposalImpact` across `submitDAOProposal`, `fundCampaign`, and `executeYieldStrategy`, plus `trustedGovernor` pinning in `submitDAOProposal`.
- **Reference:** `contracts/SynArcAgent.sol` (`submitDAOProposal`, `fundCampaign`, `executeYieldStrategy`, `setDailySpendLimit`, `setTrustedGovernor`)

### 5.3.15. One Step Ownership Transfer No Acceptance (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Inherited `Ownable2Step` across `SynArcTreasury`, `SynArcAgent`, and `SynArcToken`, and updated `scripts/deploy.ts` for two-step `acceptOwnership()` handoff via `Governor.proposeAction`.
- **Reference:** `contracts/SynArcTreasury.sol`, `contracts/SynArcAgent.sol`, `contracts/SynArcToken.sol`, `scripts/deploy.ts`, `test/PreAuditSecurity.test.ts`

### 5.3.16. Unbounded Timelock Parameters Break Governed Payouts (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Bounded `setWithdrawalDelay` to `86400..30 days` and `setPayeeChangeCooldown` to `48 hours..14 days`.
- **Reference:** `contracts/SynArcTreasury.sol` (`setWithdrawalDelay`, `setPayeeChangeCooldown`)

### 5.3.17. Unilateral Owner Cancel Of Dao Approved Payout (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Blocked non-governor `cancelWithdrawal` calls after `q.executionTime` (`TimelockNotExpired()`), limiting owner emergency cancellations strictly to pre-expiry and preserving governance control post-timelock.
- **Reference:** `contracts/SynArcTreasury.sol` (`cancelWithdrawal`), `test/Governance.test.ts`

### 5.3.18. Untracked Token Transfers Unrecoverable (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Added `SynArcCrowdfund.rescueExcessTokens(address token, address to)` allowing recovery of non-escrow tokens or excess `usdcToken` above active locked campaign commitments (`totalRaised - totalWithdrawn - totalRefunded`).
- **Reference:** `contracts/SynArcCrowdfund.sol` (`rescueExcessTokens`)

### 5.3.19. Weak Attestation Uri Validation (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Hardened and aligned `isValidAttestationURI` across `SynArcGovernor` and `SynArcAgent` to validate base58 CIDv0 (46 chars, `Qm...`), base32 CIDv1 (`bafy...`, length `>= 59`), `0x`-prefixed 64-hex hashes, and allowlisted HTTPS endpoints (`https://iris-api.circle.com/`, `https://iris-api-sandbox.circle.com/`, `https://gateway.pinata.cloud/ipfs/`).
- **Reference:** `contracts/SynArcGovernor.sol` (`isValidAttestationURI`), `contracts/SynArcAgent.sol` (`isValidAttestationURI`)

### 5.3.20. Token Agnostic Raw Unit Rebalance Cap (1 site)
- **Severity:** Low
- **Verdict:** True positive
- **Status:** Fixed
- **Action:** Enforced token allowlisting (`allowedTokens`), per-token transaction caps (`tokenPerTxCap`), and decimal-normalized 6-decimal spend accounting (`_normalizeTo6Decimals`) in `SynArcAgent`.
- **Reference:** `contracts/SynArcAgent.sol` (`_enforceTokenSpend`, `_normalizeTo6Decimals`, `executeYieldStrategy`, `fundCampaign`), `test/PreAuditSecurity.test.ts`
