// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

contract SynArcTreasury is Ownable2Step, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    // --- Custom Errors (Failure is Loud: Revert with auditable diagnostic params) ---
    error OrderNotFound(uint256 proposalId, uint256 milestoneId);
    error OrderNotApproved(uint256 proposalId);
    error DocumentReceiptMismatch(bytes32 expected, bytes32 actual);
    error AmountMismatch(uint256 expected, uint256 actual);
    error PayeeMismatch(address expected, address actual);
    error PayeeCooldownActive(address pendingTarget, uint256 cooldownExpiry);
    error DuplicateRelease(bytes32 releaseKey);
    error LowConfidenceScore(uint8 score, uint8 requiredScore);
    error HumanApprovalRequired(bytes32 releaseKey, uint256 amount, uint256 threshold);
    error InsufficientTreasuryBalance(uint256 available, uint256 required);
    error InvalidRecipient();
    error InvalidAmount();
    error CooldownNotExpired(uint256 currentTimestamp, uint256 requiredTimestamp);
    error NoPendingPayeeChange(uint256 proposalId);
    error Unauthorized();
    error BadParam();
    error TimelockNotExpired();
    error AlreadyReleased();

    // --- Contract State ---
    address public governor;
    address public pendingGovernor;
    uint256 public governorChangeExpiry;
    uint256 public governorEpoch = 1;
    uint256 private constant GOVERNOR_CHANGE_DELAY = 48 hours;
    uint256 private constant MAX_WITHDRAWAL_DELAY = 30 days;
    uint256 private constant MIN_PAYEE_COOLDOWN = 48 hours;
    uint256 private constant MAX_PAYEE_COOLDOWN = 14 days;
    string private constant DEFAULT_URI = "ipfs://QmPgvwkpDNgHSTx3V7NrLwCrQbppN39Zpji6o3TwbtVuiU";

    address public immutable usdcToken;
    address public immutable eurcToken;
    address public agentAddress;

    uint256 public usdcBalance;
    uint256 public eurcBalance;
    uint256 public usdcReserved;
    uint256 public eurcReserved;

    // Safety & Governance Thresholds
    uint256 public humanReviewThreshold = 50 * 10**6; // 50 USDC default
    uint8 public minConfidenceScore = 80;             // 80% default minimum AI attestation confidence
    uint256 public payeeChangeCooldown = 2 days;       // 48h cooldown on payout recipient updates

    // Role authorizations for release valve
    mapping(address => bool) public authorizedAgents;
    mapping(address => bool) public authorizedHumanReviewers;

    event AgentAuthorizationUpdated(address indexed agent, bool authorized);
    event HumanReviewerUpdated(address indexed reviewer, bool authorized);
    event AgentReleaseCapUpdated(uint256 oldCap, uint256 newCap);
    event GovernorUpdated(address indexed oldGovernor, address indexed newGovernor);
    event GovernorChangeRequested(address indexed currentGovernor, address indexed pendingGovernor, uint256 effectiveTime);
    event AgentAddressUpdated(address indexed oldAgent, address indexed newAgent);

    // --- Data Structures ---
    struct OrderTerms {
        uint256 proposalId;
        uint256 milestoneId;
        address recipient;
        uint256 amount;
        bytes32 expectedDocumentHash;
        string deliverableURI;
        bool exists;
    }

    struct ReleaseEntry {
        uint256 proposalId;
        uint256 milestoneId;
        bytes32 documentHash;
        bytes32 invoiceHash;
        address recipient;
        uint256 amount;
        uint256 timestamp;
        bool executed;
    }

    struct PayeeRecord {
        address currentTarget;
        address pendingTarget;
        uint256 cooldownExpiry;
        bool hasPendingChange;
    }

    struct SimulationResult {
        bool canRelease;
        bool isDuplicate;
        bool orderMatches;
        bool receiptMatches;
        bool invoiceMatches;
        bool payeeMatches;
        bool payeeCooldownActive;
        bool requiresHumanApproval;
        bool sufficientBalance;
        string statusMessage;
        uint256 returnCode; // 200 = Success, 201 = Human Review Required, 400+ = Error
    }

    struct Transaction {
        string txType; // "Inflow" or "Outflow"
        address party;
        uint256 amount;
        string tokenSymbol; // "USDC" or "EURC"
        string description;
        uint256 timestamp;
        string deliverableURI;
    }

    struct QueuedWithdrawal {
        uint256 id;
        address recipient;
        uint256 amount;
        address token;
        string tokenSymbol;
        string description;
        uint256 executionTime;
        bool executed;
        bool canceled;
        string deliverableURI;
    }

    // --- Storage Mappings ---
    Transaction[] public transactions;
    
    // Explicit document release registry (orderKey = keccak256(proposalId, milestoneId))
    mapping(bytes32 => OrderTerms) public registeredOrders;
    mapping(bytes32 => uint256) private orderEpoch;

    // Idempotency guards (epoch-scoped for governor rotation safety)
    mapping(bytes32 => bool) public releasedOrders;
    mapping(bytes32 => uint256) private releasedOrderEpoch;
    mapping(bytes32 => bool) public executedReleases; // releaseKey = keccak256(proposalId, milestoneId, invoiceHash)
    mapping(bytes32 => uint256) private executedReleaseEpoch;
    mapping(uint256 => bool) public proposalReleased; // Legacy proposal idempotency guard (governed withdraw)
    mapping(uint256 => uint256) private proposalReleasedEpoch;

    // Document entries
    mapping(bytes32 => ReleaseEntry) public releaseEntries;
    ReleaseEntry[] public allReleaseEntries;
    mapping(bytes32 => uint256) private releaseEntryIndex; // 1-based index into allReleaseEntries

    // Payee substitution defense (scoped per (epoch, proposalId, milestoneId))
    mapping(bytes32 => PayeeRecord) public orderPayees;

    // Human/Multisig approval gate (bound to order modification nonce)
    mapping(bytes32 => bool) public humanApproved;
    uint256 public stateNonce = 1;
    mapping(bytes32 => uint256) private humanApprovalNonce;
    mapping(bytes32 => uint256) private orderModificationNonce;

    // Withdrawal Queue mapping and proposal linkage
    mapping(uint256 => QueuedWithdrawal) public queuedWithdrawals;
    mapping(uint256 => uint256) private queuedProposalId;
    mapping(uint256 => uint256) private queuedGovernorEpoch;
    mapping(uint256 => bytes32) private queuedReleaseKey;
    uint256 public withdrawalCount;
    uint256 public withdrawalDelay = 86400; // 24 hours delay default

    // --- Events ---
    event DepositUSDC(address indexed depositor, uint256 amount, uint256 timestamp);
    event DepositEURC(address indexed depositor, uint256 amount, uint256 timestamp);
    event WithdrawalUSDC(address indexed recipient, uint256 amount, uint256 timestamp);
    event WithdrawalEURC(address indexed recipient, uint256 amount, uint256 timestamp);

    event Inflow(address indexed sender, uint256 amount, string tokenSymbol, string description, uint256 timestamp);
    event Outflow(address indexed recipient, uint256 amount, string tokenSymbol, string description, uint256 timestamp, string deliverableURI);

    event OrderRegistered(
        uint256 indexed proposalId,
        uint256 indexed milestoneId,
        address indexed recipient,
        uint256 amount,
        bytes32 expectedDocumentHash
    );

    event ThreeWayMatchSuccess(
        bytes32 indexed releaseKey,
        uint256 indexed proposalId,
        uint256 indexed milestoneId,
        bytes32 documentHash,
        bytes32 invoiceHash,
        address recipient,
        uint256 amount
    );

    event PayeeChangeRequested(
        uint256 indexed proposalId,
        address indexed oldTarget,
        address indexed newTarget,
        uint256 cooldownExpiry
    );

    event PayeeChangeConfirmed(
        uint256 indexed proposalId,
        address indexed oldTarget,
        address indexed newTarget
    );

    event HumanApprovalGranted(bytes32 indexed releaseKey, address indexed approver);
    event HumanReviewThresholdUpdated(uint256 oldThreshold, uint256 newThreshold);
    event MinConfidenceScoreUpdated(uint8 oldScore, uint8 newScore);
    event PayeeChangeCooldownUpdated(uint256 oldCooldown, uint256 newCooldown);

    event WithdrawalQueued(
        uint256 indexed id,
        address indexed recipient,
        uint256 amount,
        address token,
        string tokenSymbol,
        uint256 executionTime
    );
    event WithdrawalExecuted(uint256 indexed id, address indexed recipient, uint256 amount, address token);
    event WithdrawalCanceled(uint256 indexed id);
    event WithdrawalDelayUpdated(uint256 oldDelay, uint256 newDelay);

    // --- Modifiers ---
    function _onlyGovernor() internal view {
        if (msg.sender != governor) revert Unauthorized();
    }

    function _onlyGovernorOrOwner() internal view {
        if (msg.sender != governor && msg.sender != owner()) revert Unauthorized();
    }

    modifier onlyGovernor() {
        _onlyGovernor();
        _;
    }

    modifier onlyGovernorOrOwner() {
        _onlyGovernorOrOwner();
        _;
    }

    constructor(address _usdcToken, address _eurcToken) Ownable(msg.sender) {
        if (_usdcToken == address(0) || _eurcToken == address(0)) revert BadParam();
        governor = msg.sender;
        usdcToken = _usdcToken;
        eurcToken = _eurcToken;
    }

    function renounceOwnership() public pure override {
        revert Unauthorized();
    }

    function _activeEpoch(uint256 proposalId) internal view returns (uint256) {
        return proposalId == 0 ? 0 : governorEpoch;
    }

    function _scopedOrderKey(uint256 epoch, uint256 proposalId, uint256 milestoneId) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(epoch, proposalId, milestoneId));
    }

    function _applyGovernor(address newGovernor) internal {
        address oldGovernor = governor;
        governor = newGovernor;
        pendingGovernor = address(0);
        governorChangeExpiry = 0;
        governorEpoch++;
        emit GovernorUpdated(oldGovernor, newGovernor);
    }

    function setGovernor(address _governor) external onlyOwner {
        if (_governor == address(0)) revert BadParam();
        if (governor == owner() || governor.code.length == 0) {
            _applyGovernor(_governor);
        } else {
            pendingGovernor = _governor;
            governorChangeExpiry = block.timestamp + GOVERNOR_CHANGE_DELAY;
            emit GovernorChangeRequested(governor, _governor, governorChangeExpiry);
        }
    }

    function confirmGovernorChange() external onlyOwner {
        if (pendingGovernor == address(0)) revert BadParam();
        if (block.timestamp < governorChangeExpiry) revert TimelockNotExpired();
        _applyGovernor(pendingGovernor);
    }

    function setAgentAddress(address _agentAddress) external onlyOwner {
        address oldAgent = agentAddress;
        if (oldAgent != address(0) && oldAgent != _agentAddress && authorizedAgents[oldAgent]) {
            authorizedAgents[oldAgent] = false;
            emit AgentAuthorizationUpdated(oldAgent, false);
        }
        agentAddress = _agentAddress;
        emit AgentAddressUpdated(oldAgent, _agentAddress);
        if (_agentAddress != address(0)) {
            authorizedAgents[_agentAddress] = true;
            emit AgentAuthorizationUpdated(_agentAddress, true);
        }
    }

    function setAuthorizedAgent(address agent, bool authorized) external onlyGovernorOrOwner {
        if (agent == address(0)) revert BadParam();
        authorizedAgents[agent] = authorized;
        emit AgentAuthorizationUpdated(agent, authorized);
    }

    function setAuthorizedHumanReviewer(address reviewer, bool authorized) external onlyGovernorOrOwner {
        if (reviewer == address(0)) revert BadParam();
        authorizedHumanReviewers[reviewer] = authorized;
        emit HumanReviewerUpdated(reviewer, authorized);
    }

    function isAuthorizedAgent(address account) public view returns (bool) {
        return account == agentAddress || authorizedAgents[account];
    }

    function isAuthorizedReviewer(address account) public view returns (bool) {
        return account == governor || account == owner() || authorizedHumanReviewers[account];
    }

    function agentReleaseCap() external view returns (uint256) {
        return humanReviewThreshold;
    }

    function setAgentReleaseCap(uint256 newCap) external onlyGovernorOrOwner {
        _setThreshold(newCap);
    }

    function setWithdrawalDelay(uint256 newDelay) external onlyGovernorOrOwner {
        if (newDelay < 86400 || newDelay > MAX_WITHDRAWAL_DELAY) revert BadParam();
        emit WithdrawalDelayUpdated(withdrawalDelay, newDelay);
        withdrawalDelay = newDelay;
    }

    function setHumanReviewThreshold(uint256 newThreshold) external onlyGovernorOrOwner {
        _setThreshold(newThreshold);
    }

    function _setThreshold(uint256 newThreshold) internal {
        emit HumanReviewThresholdUpdated(humanReviewThreshold, newThreshold);
        emit AgentReleaseCapUpdated(humanReviewThreshold, newThreshold);
        humanReviewThreshold = newThreshold;
    }

    function setMinConfidenceScore(uint8 newScore) external onlyGovernorOrOwner {
        if (newScore > 100) revert BadParam();
        emit MinConfidenceScoreUpdated(minConfidenceScore, newScore);
        minConfidenceScore = newScore;
    }

    function setPayeeChangeCooldown(uint256 newCooldown) external onlyGovernorOrOwner {
        if (newCooldown < MIN_PAYEE_COOLDOWN || newCooldown > MAX_PAYEE_COOLDOWN) revert BadParam();
        emit PayeeChangeCooldownUpdated(payeeChangeCooldown, newCooldown);
        payeeChangeCooldown = newCooldown;
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // --- Order Registration (Document is the Entry) ---
    function registerOrder(
        uint256 proposalId,
        uint256 milestoneId,
        address recipient,
        uint256 amount,
        bytes32 expectedDocumentHash,
        string calldata deliverableURI
    ) external onlyGovernorOrOwner {
        if (recipient == address(0)) revert InvalidRecipient();
        if (amount == 0) revert InvalidAmount();
        if (expectedDocumentHash == bytes32(0)) revert BadParam();

        uint256 epoch = _activeEpoch(proposalId);
        bytes32 orderKey = keccak256(abi.encodePacked(proposalId, milestoneId));
        if (releasedOrderEpoch[orderKey] == epoch && releasedOrders[orderKey]) revert AlreadyReleased();

        bytes32 sOrderKey = _scopedOrderKey(epoch, proposalId, milestoneId);
        registeredOrders[orderKey] = OrderTerms({
            proposalId: proposalId,
            milestoneId: milestoneId,
            recipient: recipient,
            amount: amount,
            expectedDocumentHash: expectedDocumentHash,
            deliverableURI: deliverableURI,
            exists: true
        });
        orderEpoch[orderKey] = epoch;
        orderModificationNonce[sOrderKey] = ++stateNonce;

        emit OrderRegistered(proposalId, milestoneId, recipient, amount, expectedDocumentHash);
    }

    function _resolveOrderPayee(uint256 epoch, uint256 proposalId, uint256 milestoneId) internal view returns (address) {
        bytes32 sOrderKey = _scopedOrderKey(epoch, proposalId, milestoneId);
        PayeeRecord storage rec = orderPayees[sOrderKey];
        if (rec.currentTarget != address(0)) {
            return rec.currentTarget;
        }
        bytes32 orderKey = keccak256(abi.encodePacked(proposalId, milestoneId));
        if (registeredOrders[orderKey].exists && orderEpoch[orderKey] == epoch) {
            return registeredOrders[orderKey].recipient;
        }
        return address(0);
    }

    function _resolveDefaultMilestone(uint256 epoch, uint256 proposalId) internal view returns (uint256) {
        bytes32 orderKey1 = keccak256(abi.encodePacked(proposalId, uint256(1)));
        if (registeredOrders[orderKey1].exists && orderEpoch[orderKey1] == epoch) {
            return 1;
        }
        return 0;
    }

    function _savePayee(
        bytes32 sOrderKey,
        PayeeRecord memory rec
    ) internal {
        orderPayees[sOrderKey] = rec;
        orderModificationNonce[sOrderKey] = ++stateNonce;
    }

    // --- Payee Substitution Defense: Per-Order Change Tracking with Cooldown ---
    function requestOrderPayeeChange(uint256 proposalId, uint256 milestoneId, address newTarget) public {
        if (newTarget == address(0)) revert InvalidRecipient();

        uint256 epoch = _activeEpoch(proposalId);
        bytes32 sOrderKey = _scopedOrderKey(epoch, proposalId, milestoneId);
        address currentTarget = _resolveOrderPayee(epoch, proposalId, milestoneId);

        if (msg.sender != governor && msg.sender != owner() && (currentTarget == address(0) || msg.sender != currentTarget)) {
            revert Unauthorized();
        }

        uint256 expiry = block.timestamp + payeeChangeCooldown;
        _savePayee(sOrderKey, PayeeRecord(currentTarget, newTarget, expiry, true));
        emit PayeeChangeRequested(proposalId, currentTarget, newTarget, expiry);
    }

    function requestPayeeChange(uint256 proposalId, address newTarget) external {
        requestOrderPayeeChange(proposalId, _resolveDefaultMilestone(_activeEpoch(proposalId), proposalId), newTarget);
    }

    function confirmOrderPayeeChange(uint256 proposalId, uint256 milestoneId) public {
        uint256 epoch = _activeEpoch(proposalId);
        bytes32 sOrderKey = _scopedOrderKey(epoch, proposalId, milestoneId);
        PayeeRecord storage rec = orderPayees[sOrderKey];
        if (!rec.hasPendingChange) revert NoPendingPayeeChange(proposalId);
        if (block.timestamp < rec.cooldownExpiry) {
            revert CooldownNotExpired(block.timestamp, rec.cooldownExpiry);
        }

        address old = rec.currentTarget;
        address nextTarget = rec.pendingTarget;
        _savePayee(sOrderKey, PayeeRecord(nextTarget, address(0), rec.cooldownExpiry, false));
        emit PayeeChangeConfirmed(proposalId, old, nextTarget);
    }

    function confirmPayeeChange(uint256 proposalId) external {
        confirmOrderPayeeChange(proposalId, _resolveDefaultMilestone(_activeEpoch(proposalId), proposalId));
    }

    function overrideOrderPayeeChange(uint256 proposalId, uint256 milestoneId, address newTarget) public onlyGovernorOrOwner {
        if (newTarget == address(0)) revert InvalidRecipient();
        uint256 epoch = _activeEpoch(proposalId);
        bytes32 sOrderKey = _scopedOrderKey(epoch, proposalId, milestoneId);
        address old = _resolveOrderPayee(epoch, proposalId, milestoneId);

        _savePayee(sOrderKey, PayeeRecord(newTarget, address(0), block.timestamp, false));
        emit PayeeChangeConfirmed(proposalId, old, newTarget);
    }

    function overridePayeeChange(uint256 proposalId, address newTarget) external onlyGovernorOrOwner {
        overrideOrderPayeeChange(proposalId, _resolveDefaultMilestone(_activeEpoch(proposalId), proposalId), newTarget);
    }

    // --- Human Review Gate for Model Verdicts ---
    function approveReleaseHuman(bytes32 releaseKey) external {
        if (!isAuthorizedReviewer(msg.sender)) revert Unauthorized();
        humanApproved[releaseKey] = true;
        humanApprovalNonce[releaseKey] = stateNonce;
        emit HumanApprovalGranted(releaseKey, msg.sender);
    }

    function getReleaseAuthorization(
        address caller,
        uint256 amount,
        bytes32 releaseKey
    ) external view returns (
        bool canReleaseDirectly,
        bool requiresHumanApproval,
        string memory releaseRole
    ) {
        bool isHuman = isAuthorizedReviewer(caller);
        bool isAgent = isAuthorizedAgent(caller);
        bool isApproved = humanApproved[releaseKey];
        bool overCap = (amount > humanReviewThreshold);

        if (overCap && !isApproved && !isHuman) {
            return (false, true, isAgent ? "AGENT_STOPPED_AT_CAP" : "HUMAN_APPROVAL_REQUIRED");
        }
        if (!overCap && !isAgent && !isHuman) {
            return (false, false, "UNAUTHORIZED_CALLER");
        }

        return (true, overCap && !isApproved, isHuman ? "HUMAN_OPERATOR" : "AUTONOMOUS_AGENT");
    }

    // --- Storage Push Helpers to prevent bytecode bloat ---
    function _addTransaction(
        string memory txType,
        address party,
        uint256 amount,
        string memory tokenSymbol,
        string memory description,
        string memory deliverableURI
    ) internal {
        transactions.push(Transaction({
            txType: txType,
            party: party,
            amount: amount,
            tokenSymbol: tokenSymbol,
            description: description,
            timestamp: block.timestamp,
            deliverableURI: deliverableURI
        }));
    }

    function _queueWithdrawal(
        address recipient,
        uint256 amount,
        address token,
        string memory tokenSymbol,
        string memory description,
        string memory deliverableURI
    ) internal {
        if (token == usdcToken) {
            usdcReserved += amount;
        } else if (token == eurcToken) {
            eurcReserved += amount;
        }
        withdrawalCount++;
        queuedWithdrawals[withdrawalCount] = QueuedWithdrawal({
            id: withdrawalCount,
            recipient: recipient,
            amount: amount,
            token: token,
            tokenSymbol: tokenSymbol,
            description: description,
            executionTime: block.timestamp + withdrawalDelay,
            executed: false,
            canceled: false,
            deliverableURI: deliverableURI
        });
        emit WithdrawalQueued(withdrawalCount, recipient, amount, token, tokenSymbol, block.timestamp + withdrawalDelay);
    }

    function _recordReleaseEntry(
        bytes32 releaseKey,
        uint256 proposalId,
        uint256 milestoneId,
        bytes32 documentHash,
        bytes32 invoiceHash,
        address recipient,
        uint256 amount,
        bool executedNow
    ) internal {
        ReleaseEntry memory entry = ReleaseEntry({
            proposalId: proposalId,
            milestoneId: milestoneId,
            documentHash: documentHash,
            invoiceHash: invoiceHash,
            recipient: recipient,
            amount: amount,
            timestamp: block.timestamp,
            executed: executedNow
        });
        releaseEntries[releaseKey] = entry;
        allReleaseEntries.push(entry);
        releaseEntryIndex[releaseKey] = allReleaseEntries.length;
    }

    // --- Deposits ---
    function _depositToken(bool isUsdc, uint256 amount) internal {
        if (amount == 0) revert InvalidAmount();
        address token = isUsdc ? usdcToken : eurcToken;
        string memory sym = isUsdc ? "USDC" : "EURC";
        string memory desc = isUsdc ? "USDC Deposit" : "EURC Deposit";
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        if (isUsdc) {
            usdcBalance += amount;
            emit DepositUSDC(msg.sender, amount, block.timestamp);
        } else {
            eurcBalance += amount;
            emit DepositEURC(msg.sender, amount, block.timestamp);
        }
        _addTransaction("Inflow", msg.sender, amount, sym, desc, "");
        emit Inflow(msg.sender, amount, sym, desc, block.timestamp);
    }

    function depositUSDC(uint256 amount) external nonReentrant whenNotPaused {
        _depositToken(true, amount);
    }

    function depositEURC(uint256 amount) external nonReentrant whenNotPaused {
        _depositToken(false, amount);
    }

    // --- INTERNAL THREE-WAY MATCH VALIDATION ENGINE ---
    struct ValidationContext {
        bytes32 releaseKey;
        bytes32 scopedOrderKey;
        bytes32 scopedReleaseKey;
        uint256 orderAmount;
        bytes32 orderDocHash;
        address effectivePayee;
        address pendingPayeeTarget;
        uint256 pendingCooldownExpiry;
        bool isDuplicate;
        bool orderFound;
        bool payeeCooldown;
        bool payeeMatched;
        bool receiptMatched;
        bool amountMatched;
        bool confidenceOk;
        bool humanRequired;
        bool balanceOk;
    }

    function _evaluateMatch(
        uint256 proposalId,
        uint256 milestoneId,
        bytes32 documentHash,
        bytes32 invoiceHash,
        address recipient,
        uint256 amount,
        uint8 aiConfidenceScore
    ) internal view returns (ValidationContext memory ctx) {
        uint256 epoch = _activeEpoch(proposalId);
        bytes32 orderKey = keccak256(abi.encodePacked(proposalId, milestoneId));
        ctx.releaseKey = keccak256(abi.encodePacked(proposalId, milestoneId, invoiceHash));
        ctx.scopedOrderKey = _scopedOrderKey(epoch, proposalId, milestoneId);
        ctx.scopedReleaseKey = orderKey;

        // 1. Per-order & per-release idempotency check (F-42 + multi-milestone safe + epoch-scoped)
        if (
            (releasedOrders[orderKey] && releasedOrderEpoch[orderKey] == epoch) ||
            (executedReleases[ctx.releaseKey] && executedReleaseEpoch[ctx.releaseKey] == epoch)
        ) {
            ctx.isDuplicate = true;
            return ctx;
        }

        // 2. Explicit Registered Order Lookup (no Governor fallback bypass)
        address orderRecipient;
        if (registeredOrders[orderKey].exists && orderEpoch[orderKey] == epoch) {
            OrderTerms storage term = registeredOrders[orderKey];
            orderRecipient = term.recipient;
            ctx.orderAmount = term.amount;
            ctx.orderDocHash = term.expectedDocumentHash;
            ctx.orderFound = true;
        }

        if (!ctx.orderFound) {
            return ctx;
        }

        // 3. Per-Order Payee & Cooldown Check (explicit confirmPayeeChange required)
        ctx.effectivePayee = orderRecipient;
        PayeeRecord storage pRec = orderPayees[ctx.scopedOrderKey];
        if (pRec.hasPendingChange) {
            ctx.payeeCooldown = true;
            ctx.pendingPayeeTarget = pRec.pendingTarget;
            ctx.pendingCooldownExpiry = pRec.cooldownExpiry;
        } else if (pRec.currentTarget != address(0)) {
            ctx.effectivePayee = pRec.currentTarget;
        }

        ctx.payeeMatched = (recipient == ctx.effectivePayee && recipient != address(0));

        // 4. Receipt (Deliverable Hash) Check (no zero wildcard)
        ctx.receiptMatched = (
            documentHash != bytes32(0) &&
            ctx.orderDocHash != bytes32(0) &&
            documentHash == ctx.orderDocHash
        );

        // 5. Amount Check (Exact Match)
        ctx.amountMatched = (amount > 0 && amount == ctx.orderAmount);

        // 6. AI Confidence Check
        ctx.confidenceOk = (aiConfidenceScore >= minConfidenceScore);

        // 7. Human Review Requirement (bound to order/payee modification nonce)
        bool approvalValid = humanApproved[ctx.releaseKey] && humanApprovalNonce[ctx.releaseKey] >= orderModificationNonce[ctx.scopedOrderKey];
        ctx.humanRequired = (amount > humanReviewThreshold && !approvalValid);

        // 8. Liquidity Check
        ctx.balanceOk = (usdcBalance >= amount);
    }

    function _simulateReleaseFor(
        address caller,
        uint256 proposalId,
        uint256 milestoneId,
        bytes32 documentHash,
        bytes32 invoiceHash,
        address recipient,
        uint256 amount,
        uint8 aiConfidenceScore
    ) internal view returns (SimulationResult memory res) {
        ValidationContext memory ctx = _evaluateMatch(proposalId, milestoneId, documentHash, invoiceHash, recipient, amount, aiConfidenceScore);

        bool isHumanReviewer = isAuthorizedReviewer(caller);
        bool isAgent = isAuthorizedAgent(caller);
        bool effectiveHumanRequired = ctx.humanRequired && !isHumanReviewer;

        res.isDuplicate = ctx.isDuplicate;
        res.orderMatches = ctx.orderFound;
        res.receiptMatches = ctx.receiptMatched;
        res.invoiceMatches = ctx.amountMatched;
        res.payeeMatches = ctx.payeeMatched;
        res.payeeCooldownActive = ctx.payeeCooldown;
        res.requiresHumanApproval = effectiveHumanRequired;
        res.sufficientBalance = (usdcBalance >= amount);

        if (paused()) {
            res.statusMessage = "TREASURY_PAUSED";
            res.returnCode = 503;
        } else if (ctx.isDuplicate) {
            res.statusMessage = "DUPLICATE_RELEASE";
            res.returnCode = 409;
        } else if (!ctx.orderFound) {
            res.statusMessage = "ORDER_NOT_FOUND_OR_NOT_SUCCEEDED";
            res.returnCode = 404;
        } else if (ctx.payeeCooldown) {
            res.statusMessage = "PAYEE_COOLDOWN_ACTIVE";
            res.returnCode = 423;
        } else if (!ctx.payeeMatched) {
            res.statusMessage = "PAYEE_MISMATCH";
            res.returnCode = 403;
        } else if (!ctx.receiptMatched) {
            res.statusMessage = "RECEIPT_DOCUMENT_HASH_MISMATCH";
            res.returnCode = 422;
        } else if (!ctx.amountMatched) {
            res.statusMessage = "AMOUNT_MISMATCH";
            res.returnCode = 400;
        } else if (!ctx.confidenceOk) {
            res.statusMessage = "LOW_CONFIDENCE_SCORE";
            res.returnCode = 412;
        } else if (effectiveHumanRequired) {
            res.statusMessage = "HUMAN_APPROVAL_REQUIRED";
            res.returnCode = 201;
        } else if (amount <= humanReviewThreshold && caller != address(0) && !isAgent && !isHumanReviewer) {
            res.statusMessage = "UNAUTHORIZED_CALLER";
            res.returnCode = 401;
        } else if (!ctx.balanceOk) {
            res.statusMessage = "INSUFFICIENT_TREASURY_BALANCE";
            res.returnCode = 402;
        } else {
            res.canRelease = true;
            res.statusMessage = "READY_FOR_RELEASE";
            res.returnCode = 200;
        }
    }

    // --- DRY-RUN SIMULATION PATH (Ghostfolio pattern: duplicate signal & dry run before commit) ---
    function simulateRelease(
        uint256 proposalId,
        uint256 milestoneId,
        bytes32 documentHash,
        bytes32 invoiceHash,
        address recipient,
        uint256 amount,
        uint8 aiConfidenceScore
    ) external view returns (SimulationResult memory res) {
        return _simulateReleaseFor(address(0), proposalId, milestoneId, documentHash, invoiceHash, recipient, amount, aiConfidenceScore);
    }

    function simulateReleaseFor(
        address caller,
        uint256 proposalId,
        uint256 milestoneId,
        bytes32 documentHash,
        bytes32 invoiceHash,
        address recipient,
        uint256 amount,
        uint8 aiConfidenceScore
    ) external view returns (SimulationResult memory res) {
        return _simulateReleaseFor(caller, proposalId, milestoneId, documentHash, invoiceHash, recipient, amount, aiConfidenceScore);
    }

    // --- CONTRACT-LEVEL THREE-WAY MATCH RELEASE (Order, Receipt, Invoice) ---
    function releaseMilestone(
        uint256 proposalId,
        uint256 milestoneId,
        bytes32 documentHash,
        bytes32 invoiceHash,
        address recipient,
        uint256 amount,
        uint8 aiConfidenceScore
    ) public nonReentrant whenNotPaused {
        if (recipient == address(0)) revert InvalidRecipient();
        if (amount == 0) revert InvalidAmount();

        ValidationContext memory ctx = _evaluateMatch(proposalId, milestoneId, documentHash, invoiceHash, recipient, amount, aiConfidenceScore);

        if (ctx.isDuplicate) revert DuplicateRelease(ctx.releaseKey);
        if (!ctx.orderFound) revert OrderNotFound(proposalId, milestoneId);
        if (ctx.payeeCooldown) revert PayeeCooldownActive(ctx.pendingPayeeTarget, ctx.pendingCooldownExpiry);
        if (!ctx.payeeMatched) revert PayeeMismatch(ctx.effectivePayee, recipient);
        if (!ctx.receiptMatched) revert DocumentReceiptMismatch(ctx.orderDocHash, documentHash);
        if (!ctx.amountMatched) revert AmountMismatch(ctx.orderAmount, amount);
        if (!ctx.confidenceOk) revert LowConfidenceScore(aiConfidenceScore, minConfidenceScore);

        bool isHumanReviewer = isAuthorizedReviewer(msg.sender);
        bool isAgent = isAuthorizedAgent(msg.sender);
        if (ctx.humanRequired && !isHumanReviewer) {
            revert HumanApprovalRequired(ctx.releaseKey, amount, humanReviewThreshold);
        }
        if (amount <= humanReviewThreshold && !isAgent && !isHumanReviewer) {
            revert Unauthorized();
        }
        if (!ctx.balanceOk) revert InsufficientTreasuryBalance(usdcBalance, amount);

        // State mutations (per-order & per-release; does not block sibling milestones)
        uint256 epoch = _activeEpoch(proposalId);
        releasedOrderEpoch[ctx.scopedReleaseKey] = epoch;
        releasedOrders[ctx.scopedReleaseKey] = true;
        executedReleaseEpoch[ctx.releaseKey] = epoch;
        executedReleases[ctx.releaseKey] = true;
        usdcBalance -= amount;

        string memory uri = registeredOrders[ctx.scopedReleaseKey].deliverableURI;
        _recordReleaseEntry(ctx.releaseKey, proposalId, milestoneId, documentHash, invoiceHash, recipient, amount, true);
        _addTransaction("Outflow", recipient, amount, "USDC", "Three-way match release", uri);

        IERC20(usdcToken).safeTransfer(recipient, amount);

        emit ThreeWayMatchSuccess(
            ctx.releaseKey,
            proposalId,
            milestoneId,
            documentHash,
            invoiceHash,
            recipient,
            amount
        );
        emit Outflow(
            recipient,
            amount,
            "USDC",
            "Three-way match release",
            block.timestamp,
            uri
        );
    }

    // --- Governed withdrawal with proposal idempotency guard and deliverable attestation ---
    function withdraw(
        uint256 proposalId,
        address recipient,
        uint256 amount,
        string memory deliverableURI
    ) public onlyGovernor nonReentrant whenNotPaused {
        _withdrawInternal(proposalId, recipient, amount, deliverableURI);
    }

    // Legacy withdrawal compatibility for Governor / agent operating calls
    function withdraw(address recipient, uint256 amount) external onlyGovernor nonReentrant whenNotPaused {
        _withdrawInternal(0, recipient, amount, DEFAULT_URI);
    }

    function _withdrawInternal(
        uint256 proposalId,
        address recipient,
        uint256 amount,
        string memory deliverableURI
    ) internal {
        if (amount == 0) revert InvalidAmount();
        uint256 epoch = _activeEpoch(proposalId);
        if (proposalId > 0) {
            if (proposalReleased[proposalId] && proposalReleasedEpoch[proposalId] == epoch) revert AlreadyReleased();
            proposalReleasedEpoch[proposalId] = epoch;
            proposalReleased[proposalId] = true;
        }

        address effectiveRecipient = recipient;
        if (proposalId > 0) {
            bytes32 sOrderKey = _scopedOrderKey(epoch, proposalId, 0);
            PayeeRecord storage pRecord = orderPayees[sOrderKey];
            if (pRecord.hasPendingChange) {
                revert PayeeCooldownActive(pRecord.pendingTarget, pRecord.cooldownExpiry);
            } else if (pRecord.currentTarget != address(0)) {
                effectiveRecipient = pRecord.currentTarget;
            }
        }

        if (usdcBalance < amount) revert InsufficientTreasuryBalance(usdcBalance, amount);
        usdcBalance -= amount;

        bytes32 docHash = bytes(deliverableURI).length > 0 ? keccak256(bytes(deliverableURI)) : keccak256(abi.encode(proposalId));
        bytes32 invHash = keccak256(abi.encode(epoch, proposalId, block.timestamp, withdrawalCount));
        bytes32 releaseKey = keccak256(abi.encodePacked(proposalId, uint256(0), invHash));
        executedReleaseEpoch[releaseKey] = epoch;
        executedReleases[releaseKey] = true;

        bool instantAgentTopup = (proposalId == 0 && effectiveRecipient == agentAddress && amount <= humanReviewThreshold);
        _recordReleaseEntry(releaseKey, proposalId, 0, docHash, invHash, effectiveRecipient, amount, instantAgentTopup);

        if (instantAgentTopup) {
            IERC20(usdcToken).safeTransfer(effectiveRecipient, amount);
            _addTransaction("Outflow", effectiveRecipient, amount, "USDC", "Governance withdraw", deliverableURI);
            emit Outflow(effectiveRecipient, amount, "USDC", "Governance withdraw", block.timestamp, deliverableURI);
        } else {
            _queueWithdrawal(effectiveRecipient, amount, usdcToken, "USDC", "Governance withdraw", deliverableURI);
            queuedProposalId[withdrawalCount] = proposalId;
            queuedGovernorEpoch[withdrawalCount] = epoch;
            queuedReleaseKey[withdrawalCount] = releaseKey;
        }
    }

    // Withdrawal queueing functions (governor only, subject to timelock)
    function _queueTokenWithdraw(bool isUsdc, address recipient, uint256 amount) internal {
        if (amount == 0) revert InvalidAmount();
        uint256 bal = isUsdc ? usdcBalance : eurcBalance;
        if (bal < amount) revert InsufficientTreasuryBalance(bal, amount);
        if (isUsdc) {
            usdcBalance -= amount;
            _queueWithdrawal(recipient, amount, usdcToken, "USDC", "Governance USDC withdraw", DEFAULT_URI);
        } else {
            eurcBalance -= amount;
            _queueWithdrawal(recipient, amount, eurcToken, "EURC", "Governance EURC withdraw", DEFAULT_URI);
        }
    }

    function withdrawUSDC(address recipient, uint256 amount) external onlyGovernor nonReentrant whenNotPaused {
        _queueTokenWithdraw(true, recipient, amount);
    }

    function withdrawEURC(address recipient, uint256 amount) external onlyGovernor nonReentrant whenNotPaused {
        _queueTokenWithdraw(false, recipient, amount);
    }

    // Execute a queued withdrawal after the delay
    function executeWithdrawal(uint256 id) external nonReentrant whenNotPaused {
        if (id == 0 || id > withdrawalCount) revert BadParam();
        QueuedWithdrawal storage q = queuedWithdrawals[id];
        if (q.executed) revert BadParam();
        require(!q.canceled, "Canceled");
        require(block.timestamp >= q.executionTime, "Timelock not expired");

        address payoutRecipient = q.recipient;
        uint256 pId = queuedProposalId[id];
        if (pId > 0) {
            uint256 ep = queuedGovernorEpoch[id];
            PayeeRecord storage pRec = orderPayees[_scopedOrderKey(ep, pId, 0)];
            if (pRec.hasPendingChange) {
                revert PayeeCooldownActive(pRec.pendingTarget, pRec.cooldownExpiry);
            } else if (pRec.currentTarget != address(0)) {
                payoutRecipient = pRec.currentTarget;
            }
        }

        q.executed = true;
        if (q.token == usdcToken) {
            usdcReserved -= q.amount;
            emit WithdrawalUSDC(payoutRecipient, q.amount, block.timestamp);
        } else if (q.token == eurcToken) {
            eurcReserved -= q.amount;
            emit WithdrawalEURC(payoutRecipient, q.amount, block.timestamp);
        }

        bytes32 relKey = queuedReleaseKey[id];
        if (relKey != bytes32(0)) {
            releaseEntries[relKey].executed = true;
            releaseEntries[relKey].recipient = payoutRecipient;
            uint256 idx = releaseEntryIndex[relKey];
            if (idx > 0) {
                ReleaseEntry storage listed = allReleaseEntries[idx - 1];
                listed.executed = true;
                listed.recipient = payoutRecipient;
            }
        }

        IERC20(q.token).safeTransfer(payoutRecipient, q.amount);
        _addTransaction("Outflow", payoutRecipient, q.amount, q.tokenSymbol, q.description, q.deliverableURI);
        emit Outflow(payoutRecipient, q.amount, q.tokenSymbol, q.description, block.timestamp, q.deliverableURI);
        emit WithdrawalExecuted(id, payoutRecipient, q.amount, q.token);
    }

    // Cancel a queued withdrawal (emergency action by governor, or owner pre-expiry only)
    function cancelWithdrawal(uint256 id) external onlyGovernorOrOwner nonReentrant {
        if (id == 0 || id > withdrawalCount) revert BadParam();
        QueuedWithdrawal storage q = queuedWithdrawals[id];
        if (q.executed || q.canceled) revert BadParam();
        if (msg.sender != governor && block.timestamp >= q.executionTime) revert TimelockNotExpired();

        q.canceled = true;

        uint256 pId = queuedProposalId[id];
        if (pId > 0) {
            proposalReleasedEpoch[pId] = 0;
            proposalReleased[pId] = false;
        }
        bytes32 relKey = queuedReleaseKey[id];
        if (relKey != bytes32(0)) {
            executedReleaseEpoch[relKey] = 0;
            executedReleases[relKey] = false;
        }
        
        if (q.token == usdcToken) {
            usdcReserved -= q.amount;
            usdcBalance += q.amount;
        } else if (q.token == eurcToken) {
            eurcReserved -= q.amount;
            eurcBalance += q.amount;
        }

        emit WithdrawalCanceled(id);
    }

    function _syncToken(address token, uint256 accounted, string memory sym) internal returns (uint256 delta) {
        uint256 actual = IERC20(token).balanceOf(address(this));
        if (actual > accounted) {
            delta = actual - accounted;
            emit Inflow(msg.sender, delta, sym, "Direct transfer sync", block.timestamp);
        }
    }

    function syncBalance() external nonReentrant whenNotPaused {
        usdcBalance += _syncToken(usdcToken, usdcBalance + usdcReserved, "USDC");
        eurcBalance += _syncToken(eurcToken, eurcBalance + eurcReserved, "EURC");
    }

    function balance() external view returns (uint256) {
        return IERC20(usdcToken).balanceOf(address(this));
    }

    function tokenBalance(address token) external view returns (uint256) {
        return IERC20(token).balanceOf(address(this));
    }

    function getTransactions() external view returns (Transaction[] memory) {
        return transactions;
    }

    function getQueuedWithdrawals() external view returns (QueuedWithdrawal[] memory) {
        QueuedWithdrawal[] memory list = new QueuedWithdrawal[](withdrawalCount);
        for (uint256 i = 1; i <= withdrawalCount; i++) {
            list[i - 1] = queuedWithdrawals[i];
        }
        return list;
    }

    function getAllReleaseEntries() external view returns (ReleaseEntry[] memory) {
        return allReleaseEntries;
    }

    function getReleaseEntry(bytes32 releaseKey) external view returns (ReleaseEntry memory) {
        return releaseEntries[releaseKey];
    }
}
