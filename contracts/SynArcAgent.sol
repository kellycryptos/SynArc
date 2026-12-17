// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

interface IERC8004Registry {
    function registerAgent(
        address agentAddress,
        string calldata name,
        string calldata description,
        string calldata capabilities,
        string calldata metadataURI
    ) external;
}

interface ISynArcGovernor {
    function propose(
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address executionTarget,
        string memory deliverableURI
    ) external returns (uint256);

    function propose(
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address executionTarget
    ) external returns (uint256);
}

interface ISynArcCrowdfund {
    function contribute(uint256 amount) external;
    function usdcToken() external view returns (address);
    function goal() external view returns (uint256);
    function totalRaised() external view returns (uint256);
    function deadline() external view returns (uint256);
}

/**
 * @title SynArcAgent
 * @dev On-chain Autonomous AI Agent executing governance actions and yield strategies.
 * Integrates natively with the ERC-8004 Trustless Agents Identity Registry.
 */
contract SynArcAgent is Ownable2Step, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    // Configurable ERC-8004 Identity Registry Address (defaults to Arc Testnet)
    address public erc8004Registry = 0x8004A818BFB912233c491871b3d84c89A494BD9e;

    // The authorized hot-wallet script executor address for autonomous triggers
    address public executor;
    address public trustedGovernor;

    // Framework description metadata
    string public frameworkModel;

    // Safety limits: maximum amount per rebalance operation (default 50 USDC, 6-decimal base)
    uint256 public maxRebalanceAmount = 50 * 10**6;
    uint256 public dailySpendLimit = 250 * 10**6; // Cumulative 24h cap (6-decimal USDC units)
    uint256 public currentSpendPeriod;
    uint256 public periodCumulativeSpend;
    uint256 public periodProposalImpact;

    // Owner-managed allowlists (5.2.9, 5.2.15, 5.3.20)
    mapping(address => bool) public allowedTokens;
    mapping(address => uint256) public tokenPerTxCap;
    mapping(address => bool) public allowedCampaigns;
    mapping(address => bool) public allowedStrategyTargets;
    mapping(address => mapping(bytes4 => bool)) public allowedStrategySelectors;

    struct QueuedAgentWithdrawal {
        uint256 id;
        address token; // address(0) for native ETH/ARC
        address payable recipient;
        uint256 amount;
        uint256 executionTime;
        bool executed;
        bool canceled;
    }

    mapping(uint256 => QueuedAgentWithdrawal) public queuedWithdrawals;
    uint256 public withdrawalCount;
    uint256 public constant WITHDRAWAL_DELAY = 86400; // 24-hour timelock

    // Idempotency registry for autonomous agent actions
    mapping(bytes32 => bool) public processedActionKeys;

    event ExecutorUpdated(address indexed oldExecutor, address indexed newExecutor);
    event RegisteredOnERC8004(address indexed registry, string name, string metadataURI);
    event RegistryUpdated(address indexed oldRegistry, address indexed newRegistry);
    event TrustedGovernorUpdated(address indexed oldGovernor, address indexed newGovernor);
    event AllowedTokenUpdated(address indexed token, bool allowed, uint256 perTxCap);
    event AllowedCampaignUpdated(address indexed campaign, bool allowed);
    event AllowedStrategyUpdated(address indexed target, bytes4 indexed selector, bool allowed);
    event DailySpendLimitUpdated(uint256 oldLimit, uint256 newLimit);
    event DAOProposalCreated(address indexed governor, uint256 indexed proposalId, string title);
    event CampaignFunded(address indexed campaign, uint256 amount);
    event StrategyExecuted(address indexed targetContract, uint256 amount);
    event MaxRebalanceAmountUpdated(uint256 oldLimit, uint256 newLimit);
    
    // Structured reconciliation event for off-chain accounting auditors
    event AgentAction(
        bytes32 indexed actionId,
        uint256 indexed proposalId,
        address indexed recipient,
        uint256 amount,
        string actionType,
        string deliverableURI,
        string reason,
        uint256 timestamp
    );
    
    event WithdrawalQueued(uint256 indexed id, address indexed token, address indexed recipient, uint256 amount, uint256 executionTime);
    event WithdrawalExecuted(uint256 indexed id, address indexed token, address indexed recipient, uint256 amount);
    event WithdrawalCanceled(uint256 indexed id);

    modifier onlyExecutorOrOwner() {
        require(msg.sender == executor || msg.sender == owner(), "Unauthorized: Caller is not executor or owner");
        _;
    }

    constructor(
        address _owner,
        address _executor,
        string memory _frameworkModel
    ) Ownable(_owner) {
        require(_executor != address(0), "Invalid executor address");
        executor = _executor;
        frameworkModel = _frameworkModel;
        emit ExecutorUpdated(address(0), _executor);
    }

    function renounceOwnership() public pure override {
        revert("Renounce ownership disabled");
    }

    function ERC8004_REGISTRY() external view returns (address) {
        return erc8004Registry;
    }

    receive() external payable {}
    fallback() external payable {}

    // Emergency Pause Controls
    function pause() external onlyExecutorOrOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    /**
     * @notice Updates the maximum allowed amount per rebalance operation
     */
    function setMaxRebalanceAmount(uint256 _newLimit) external onlyOwner {
        emit MaxRebalanceAmountUpdated(maxRebalanceAmount, _newLimit);
        maxRebalanceAmount = _newLimit;
    }

    function setDailySpendLimit(uint256 _newLimit) external onlyOwner {
        emit DailySpendLimitUpdated(dailySpendLimit, _newLimit);
        dailySpendLimit = _newLimit;
    }

    function setTrustedGovernor(address _governor) external onlyOwner {
        require(_governor != address(0), "Invalid governor address");
        emit TrustedGovernorUpdated(trustedGovernor, _governor);
        trustedGovernor = _governor;
    }

    function setERC8004Registry(address _registry) external onlyOwner {
        require(_registry != address(0) && _registry.code.length > 0, "Invalid registry contract");
        emit RegistryUpdated(erc8004Registry, _registry);
        erc8004Registry = _registry;
    }

    function setAllowedToken(address token, bool allowed, uint256 perTxCap) external onlyOwner {
        require(token != address(0), "Invalid token address");
        allowedTokens[token] = allowed;
        tokenPerTxCap[token] = perTxCap;
        emit AllowedTokenUpdated(token, allowed, perTxCap);
    }

    function setAllowedCampaign(address campaign, bool allowed) external onlyOwner {
        require(campaign != address(0) && campaign.code.length > 0, "Invalid campaign address");
        allowedCampaigns[campaign] = allowed;
        emit AllowedCampaignUpdated(campaign, allowed);
    }

    function setAllowedStrategy(address target, bytes4 selector, bool allowed) external onlyOwner {
        require(target != address(0) && target.code.length > 0, "Invalid target contract");
        require(!allowedTokens[target], "Token contract cannot be strategy target");
        require(
            selector != bytes4(0xa9059cbb) && // transfer
            selector != bytes4(0x095ea7b3) && // approve
            selector != bytes4(0x23b872dd) && // transferFrom
            selector != bytes4(0x39509351),   // increaseAllowance
            "ERC20 transfer/approve selectors forbidden"
        );
        allowedStrategyTargets[target] = allowed;
        allowedStrategySelectors[target][selector] = allowed;
        emit AllowedStrategyUpdated(target, selector, allowed);
    }

    /**
     * @notice Updates the authorized AI agent script address
     * @param _newExecutor The new hot-wallet script execution address
     */
    function setExecutor(address _newExecutor) external onlyOwner {
        require(_newExecutor != address(0), "Invalid executor address");
        address old = executor;
        executor = _newExecutor;
        emit ExecutorUpdated(old, _newExecutor);
    }

    /**
     * @notice Updates the framework model information metadata
     */
    function setFrameworkModel(string calldata _frameworkModel) external onlyOwner {
        frameworkModel = _frameworkModel;
    }

    /**
     * @notice Registers this contract in the ERC-8004 Identity Registry autonomously
     */
    function registerOnRegistry(
        string calldata name,
        string calldata description,
        string calldata capabilities,
        string calldata metadataURI
    ) external onlyExecutorOrOwner whenNotPaused {
        require(erc8004Registry != address(0) && erc8004Registry.code.length > 0, "ERC8004 registry not deployed");
        IERC8004Registry(erc8004Registry).registerAgent(
            address(this),
            name,
            description,
            capabilities,
            metadataURI
        );
        emit RegisteredOnERC8004(erc8004Registry, name, metadataURI);
    }

    /**
     * @notice Submits a governance proposal autonomously on the SynArc Governor contract with document attestation and idempotency
     */
    /**
     * @notice Validates that an attestation URI matches recognized cryptographic / document schemes:
     * - IPFS CIDv0: ipfs://Qm... (53 chars)
     * - IPFS CIDv1: ipfs://baf... (59+ chars)
     * - Circle Iris API: https://iris-api...
     * - HTTPS Document URL: https://... (at least 12 chars)
     * - Circle CCTP Message Hash: cctp:0x... (71 chars)
     */
    uint256 public constant MIN_VOTING_DURATION = 1 hours;
    uint256 public constant MAX_VOTING_DURATION = 30 days;

    function _isBase58Char(bytes1 c) internal pure returns (bool) {
        return (c >= '1' && c <= '9') ||
               (c >= 'A' && c <= 'H') || (c >= 'J' && c <= 'N') || (c >= 'P' && c <= 'Z') ||
               (c >= 'a' && c <= 'k') || (c >= 'm' && c <= 'z');
    }

    function _isBase32Char(bytes1 c) internal pure returns (bool) {
        return (c >= 'a' && c <= 'z') || (c >= '2' && c <= '7');
    }

    function _isHexChar(bytes1 c) internal pure returns (bool) {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
    }

    function _startsWith(bytes memory b, bytes memory prefix) internal pure returns (bool) {
        if (b.length < prefix.length) return false;
        for (uint256 i = 0; i < prefix.length; i++) {
            if (b[i] != prefix[i]) return false;
        }
        return true;
    }

    function isValidAttestationURI(string memory uri) public pure returns (bool) {
        bytes memory b = bytes(uri);
        uint256 len = b.length;
        if (len < 12 || len > 256) {
            return false;
        }

        // ipfs:// schema check
        if (_startsWith(b, "ipfs://")) {
            // CIDv0: ipfs://Qm... (46 char base58 string)
            if (len == 53 && b[7] == 'Q' && b[8] == 'm') {
                for (uint256 i = 7; i < 53; i++) {
                    if (!_isBase58Char(b[i])) return false;
                }
                return true;
            }
            // CIDv1: ipfs://baf... (base32 string)
            if (len >= 59 && b[7] == 'b' && b[8] == 'a' && b[9] == 'f') {
                for (uint256 i = 7; i < len; i++) {
                    if (!_isBase32Char(b[i])) return false;
                }
                return true;
            }
            return false;
        }

        // Allowlisted HTTPS endpoints (Circle Iris API & Pinata IPFS gateway)
        if (
            _startsWith(b, "https://iris-api.circle.com/") ||
            _startsWith(b, "https://iris-api-sandbox.circle.com/") ||
            _startsWith(b, "https://gateway.pinata.cloud/ipfs/")
        ) {
            return true;
        }

        // cctp:0x schema check (Circle CCTP 32-byte messageHash reference)
        if (len == 71 && _startsWith(b, "cctp:0x")) {
            for (uint256 i = 7; i < 71; i++) {
                if (!_isHexChar(b[i])) return false;
            }
            return true;
        }

        return false;
    }

    function _normalizeTo6Decimals(address token, uint256 amount) internal view returns (uint256) {
        uint8 dec = IERC20Metadata(token).decimals();
        if (dec == 6) return amount;
        if (dec > 6) return amount / (10 ** (dec - 6));
        return amount * (10 ** (6 - dec));
    }

    function _rollSpendWindow() internal {
        uint256 period = block.timestamp / 1 days;
        if (period != currentSpendPeriod) {
            currentSpendPeriod = period;
            periodCumulativeSpend = 0;
            periodProposalImpact = 0;
        }
    }

    function _enforceTokenSpend(address token, uint256 amount) internal {
        require(allowedTokens[token], "Token not allowlisted");
        uint256 perTxCap = tokenPerTxCap[token];
        if (perTxCap > 0) {
            require(amount <= perTxCap, "Amount exceeds token rebalance limit");
        } else {
            require(_normalizeTo6Decimals(token, amount) <= maxRebalanceAmount, "Amount exceeds limit per rebalance");
        }
        uint256 norm = _normalizeTo6Decimals(token, amount);
        _rollSpendWindow();
        require(periodCumulativeSpend + norm <= dailySpendLimit, "Daily cumulative spend cap exceeded");
        periodCumulativeSpend += norm;
    }

    function submitDAOProposal(
        address governor,
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address executionTarget,
        string memory deliverableURI,
        bytes32 actionId
    ) public onlyExecutorOrOwner whenNotPaused returns (uint256) {
        if (trustedGovernor != address(0)) {
            require(governor == trustedGovernor, "Agent: untrusted governor");
        }
        require(
            votingDuration >= MIN_VOTING_DURATION && votingDuration <= MAX_VOTING_DURATION,
            "Agent: invalid voting duration"
        );
        if (actionId != bytes32(0)) {
            require(!processedActionKeys[actionId], "Agent: action already processed (idempotency guard)");
            processedActionKeys[actionId] = true;
        }

        // Enforce per-proposal & cumulative 24h rebalance limit if it is a funding proposal
        if (treasuryImpactValue > 0) {
            require(treasuryImpactValue <= maxRebalanceAmount, "Amount exceeds limit per rebalance");
            _rollSpendWindow();
            require(periodProposalImpact + treasuryImpactValue <= dailySpendLimit, "Daily proposal impact cap exceeded");
            periodProposalImpact += treasuryImpactValue;
            require(isValidAttestationURI(deliverableURI), "Agent: valid deliverable attestation URI required");
        }

        uint256 propId = ISynArcGovernor(governor).propose(
            title,
            description,
            category,
            votingDuration,
            treasuryImpactValue,
            executionTarget,
            deliverableURI
        );

        emit DAOProposalCreated(governor, propId, title);

        emit AgentAction(
            actionId != bytes32(0) ? actionId : keccak256(abi.encodePacked(governor, propId, block.timestamp)),
            propId,
            executionTarget,
            treasuryImpactValue,
            "PROPOSAL_SUBMITTED",
            deliverableURI,
            description,
            block.timestamp
        );

        return propId;
    }

    // Backward-compatible 7-argument overload
    function submitDAOProposal(
        address governor,
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address executionTarget
    ) external onlyExecutorOrOwner whenNotPaused returns (uint256) {
        return submitDAOProposal(
            governor,
            title,
            description,
            category,
            votingDuration,
            treasuryImpactValue,
            executionTarget,
            "",
            bytes32(0)
        );
    }

    /**
     * @notice Records an arbitrary structured agent decision / audit entry for reconciliation
     */
    function recordAgentAction(
        bytes32 actionId,
        uint256 proposalId,
        address recipient,
        uint256 amount,
        string calldata actionType,
        string calldata deliverableURI,
        string calldata reason
    ) external onlyExecutorOrOwner whenNotPaused {
        if (actionId != bytes32(0)) {
            require(!processedActionKeys[actionId], "Agent: action already processed (idempotency guard)");
            processedActionKeys[actionId] = true;
        }

        if (bytes(deliverableURI).length > 0) {
            require(isValidAttestationURI(deliverableURI), "Agent: invalid deliverable attestation format");
        }

        emit AgentAction(
            actionId,
            proposalId,
            recipient,
            amount,
            actionType,
            deliverableURI,
            reason,
            block.timestamp
        );
    }

    /**
     * @notice Contributes to an allowlisted crowdfunding campaign on-chain without overfunding goal
     */
    function fundCampaign(
        address campaign,
        address usdcToken,
        uint256 amount
    ) external onlyExecutorOrOwner nonReentrant whenNotPaused {
        require(campaign != address(0) && usdcToken != address(0), "Invalid address");
        require(allowedCampaigns[campaign], "Campaign not allowlisted");
        require(amount > 0, "Amount must be > 0");
        require(ISynArcCrowdfund(campaign).usdcToken() == usdcToken, "Campaign token mismatch");
        require(block.timestamp <= ISynArcCrowdfund(campaign).deadline(), "Campaign ended");
        require(
            ISynArcCrowdfund(campaign).totalRaised() + amount <= ISynArcCrowdfund(campaign).goal(),
            "Amount exceeds remaining campaign goal"
        );
        _enforceTokenSpend(usdcToken, amount);
        
        IERC20(usdcToken).forceApprove(campaign, amount);
        ISynArcCrowdfund(campaign).contribute(amount);
        IERC20(usdcToken).forceApprove(campaign, 0);
        emit CampaignFunded(campaign, amount);
    }

    /**
     * @notice Sweeps or executes yields into allowlisted smart contract strategies
     */
    function executeYieldStrategy(
        address targetContract,
        address token,
        uint256 amount,
        bytes calldata data
    ) external onlyExecutorOrOwner nonReentrant whenNotPaused {
        require(targetContract != address(0) && targetContract.code.length > 0, "Invalid target contract");
        require(token != address(0), "Invalid token address");
        require(targetContract != token && !allowedTokens[targetContract], "Token contract cannot be strategy target");
        require(data.length >= 4, "Invalid strategy calldata");
        bytes4 selector = bytes4(data[:4]);
        require(
            allowedStrategyTargets[targetContract] && allowedStrategySelectors[targetContract][selector],
            "Strategy target or selector not allowlisted"
        );
        require(amount > 0, "Amount must be > 0");
        _enforceTokenSpend(token, amount);

        uint256 balanceBefore = IERC20(token).balanceOf(address(this));

        // Set exact allowance safely and reset residual allowance after execution
        IERC20(token).forceApprove(targetContract, amount);

        // Trigger yield operation or pool sweep
        (bool success, ) = targetContract.call(data);
        require(success, "Yield strategy execution failed");

        IERC20(token).forceApprove(targetContract, 0);

        uint256 balanceAfter = IERC20(token).balanceOf(address(this));
        if (balanceAfter < balanceBefore) {
            require(balanceBefore - balanceAfter <= amount, "Strategy spend exceeds amount");
        }

        emit StrategyExecuted(targetContract, amount);
    }

    /**
     * @notice Queues a withdrawal subject to a 24-hour timelock (only owner)
     */
    function queueWithdrawal(
        address token,
        address payable recipient,
        uint256 amount
    ) external onlyOwner whenNotPaused {
        require(recipient != address(0), "Invalid recipient address");
        require(amount > 0, "Amount must be > 0");
        
        withdrawalCount++;
        queuedWithdrawals[withdrawalCount] = QueuedAgentWithdrawal({
            id: withdrawalCount,
            token: token,
            recipient: recipient,
            amount: amount,
            executionTime: block.timestamp + WITHDRAWAL_DELAY,
            executed: false,
            canceled: false
        });

        emit WithdrawalQueued(withdrawalCount, token, recipient, amount, block.timestamp + WITHDRAWAL_DELAY);
    }

    /**
     * @notice Executes a queued withdrawal after the 24-hour delay has passed
     */
    function executeWithdrawal(uint256 id) external onlyOwner nonReentrant whenNotPaused {
        require(id > 0 && id <= withdrawalCount, "Invalid withdrawal ID");
        QueuedAgentWithdrawal storage q = queuedWithdrawals[id];
        require(!q.executed, "Already executed");
        require(!q.canceled, "Canceled");
        require(block.timestamp >= q.executionTime, "Timelock not expired");

        q.executed = true;

        if (q.token == address(0)) {
            (bool success, ) = q.recipient.call{value: q.amount}("");
            require(success, "Native transfer failed");
        } else {
            IERC20(q.token).safeTransfer(q.recipient, q.amount);
        }

        emit WithdrawalExecuted(id, q.token, q.recipient, q.amount);
    }

    /**
     * @notice Cancels a queued withdrawal
     */
    function cancelWithdrawal(uint256 id) external onlyOwner whenNotPaused {
        require(id > 0 && id <= withdrawalCount, "Invalid withdrawal ID");
        QueuedAgentWithdrawal storage q = queuedWithdrawals[id];
        require(!q.executed, "Already executed");
        require(!q.canceled, "Already canceled");

        q.canceled = true;
        emit WithdrawalCanceled(id);
    }

    // View helper for queued withdrawals
    function getQueuedWithdrawals() external view returns (QueuedAgentWithdrawal[] memory) {
        QueuedAgentWithdrawal[] memory list = new QueuedAgentWithdrawal[](withdrawalCount);
        for (uint256 i = 1; i <= withdrawalCount; i++) {
            list[i - 1] = queuedWithdrawals[i];
        }
        return list;
    }
}
