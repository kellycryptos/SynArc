// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/utils/Address.sol";
import "./SynArcToken.sol";
import "./SynArcTreasury.sol";

contract SynArcGovernor {
    enum ProposalState { Pending, Active, Canceled, Defeated, Succeeded, Queued, Expired, Executed }

    struct Proposal {
        uint256 id;
        address proposer;
        string title;
        string description;
        string category;
        uint256 votingDuration; // duration in seconds
        uint256 startTime;
        uint256 endTime;
        uint256 forVotes;
        uint256 againstVotes;
        uint256 abstainVotes;
        bool canceled;
        bool executed;
        uint256 treasuryImpactValue;
        address executionTarget;
        string deliverableURI;
        uint256 snapshotBlock;
    }

    uint256 public constant MIN_VOTING_DURATION = 1 hours;
    uint256 public constant MAX_VOTING_DURATION = 30 days;
    uint256 public constant MIN_VOTING_DELAY = 60;
    uint256 public constant MAX_VOTING_DELAY = 7 days;
    uint256 public constant PROPOSAL_EXPIRATION_GRACE = 14 days;
    uint256 public constant IMPACT_WINDOW = 1 days;

    SynArcToken public immutable token;
    SynArcTreasury public immutable treasury;
    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => bool)) public hasVoted;
    uint256 public immutable executionDelay;

    // Governance security parameters
    uint256 public votingDelay = 1 hours;
    uint256 public votingDelayBlocks = 5;
    uint256 public votingPeriod = 3 days;
    uint256 public quorumNumerator = 4; // 4% of past total supply
    uint256 public proposalThreshold = 1000 * 10**18; // 1,000 delegated sARC

    // Large withdrawal threshold config (default 50 USDC, i.e., 50 * 10^6)
    uint256 public largeWithdrawalThreshold = 50 * 10**6;
    // Supermajority voting threshold percentage (default 66, i.e., 66%)
    uint256 public largeWithdrawalVotingThreshold = 66;

    // Rolling-window aggregate treasury impact tracking (anti-splitting)
    mapping(uint256 => uint256) public windowTreasuryImpact;
    mapping(uint256 => uint256) public proposalCumulativeImpact;

    // Typed governed actions (for EURC withdrawals & Governor self-configuration)
    mapping(uint256 => address) public proposalActionTarget;
    mapping(uint256 => bytes) public proposalActionCalldata;

    event ProposalCreated(
        uint256 indexed proposalId,
        address indexed proposer,
        string title,
        string description,
        string category,
        uint256 startTime,
        uint256 endTime,
        uint256 treasuryImpactValue,
        address executionTarget,
        string deliverableURI
    );

    event VoteCast(
        address indexed voter,
        uint256 indexed proposalId,
        uint8 support,
        uint256 weight,
        string reason
    );

    event ProposalExecuted(uint256 indexed proposalId);
    event ProposalCanceled(uint256 indexed proposalId);
    event LargeWithdrawalConfigUpdated(uint256 oldThreshold, uint256 newThreshold, uint256 oldVotingThreshold, uint256 newVotingThreshold);
    event GovernanceParametersUpdated(uint256 votingDelay, uint256 votingDelayBlocks, uint256 quorumNumerator, uint256 proposalThreshold);

    constructor(address _token, address payable _treasury, uint256 _executionDelay) {
        require(_token != address(0), "Invalid token address");
        require(_treasury != address(0), "Invalid treasury address");
        token = SynArcToken(_token);
        treasury = SynArcTreasury(_treasury);
        executionDelay = _executionDelay;
    }

    // Config setters (only callable by the governor itself via proposal execution)
    function setLargeWithdrawalThreshold(uint256 _threshold) external {
        require(msg.sender == address(this), "Only governor can call");
        emit LargeWithdrawalConfigUpdated(largeWithdrawalThreshold, _threshold, largeWithdrawalVotingThreshold, largeWithdrawalVotingThreshold);
        largeWithdrawalThreshold = _threshold;
    }

    function setLargeWithdrawalVotingThreshold(uint256 _votingThreshold) external {
        require(msg.sender == address(this), "Only governor can call");
        require(_votingThreshold > 50 && _votingThreshold <= 100, "Invalid voting threshold percentage");
        emit LargeWithdrawalConfigUpdated(largeWithdrawalThreshold, largeWithdrawalThreshold, largeWithdrawalVotingThreshold, _votingThreshold);
        largeWithdrawalVotingThreshold = _votingThreshold;
    }

    function setGovernanceParameters(
        uint256 _votingDelay,
        uint256 _votingDelayBlocks,
        uint256 _quorumNumerator,
        uint256 _proposalThreshold
    ) external {
        require(msg.sender == address(this), "Only governor can call");
        require(_votingDelay >= MIN_VOTING_DELAY && _votingDelay <= MAX_VOTING_DELAY, "Invalid voting delay");
        require(_votingDelayBlocks >= 1 && _votingDelayBlocks <= 50000, "Invalid block delay");
        require(_quorumNumerator >= 1 && _quorumNumerator <= 50, "Invalid quorum numerator");
        votingDelay = _votingDelay;
        votingDelayBlocks = _votingDelayBlocks;
        quorumNumerator = _quorumNumerator;
        proposalThreshold = _proposalThreshold;
        emit GovernanceParametersUpdated(_votingDelay, _votingDelayBlocks, _quorumNumerator, _proposalThreshold);
    }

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

    /**
     * @notice Validates that an attestation URI matches recognized cryptographic / document schemes:
     * - IPFS CIDv0: ipfs://Qm... (53 chars base58)
     * - IPFS CIDv1: ipfs://baf... (59+ chars base32)
     * - Circle Iris API: https://iris-api.circle.com/... or https://iris-api-sandbox.circle.com/...
     * - Circle CCTP Message Hash: cctp:0x... (71 chars hex)
     */
    function isValidAttestationURI(string memory uri) public pure returns (bool) {
        bytes memory b = bytes(uri);
        uint256 len = b.length;
        if (len < 12 || len > 256) {
            return false;
        }

        // ipfs:// schema check
        if (_startsWith(b, "ipfs://")) {
            // CIDv0: ipfs://Qm... (46 char base58 string => total 53)
            if (len == 53 && b[7] == 'Q' && b[8] == 'm') {
                for (uint256 i = 7; i < 53; i++) {
                    if (!_isBase58Char(b[i])) return false;
                }
                return true;
            }
            // CIDv1: ipfs://baf... (59+ char base32 string)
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

    function _createProposal(
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address executionTarget,
        string memory deliverableURI
    ) internal returns (uint256) {
        require(block.number > 0, "Invalid block");
        require(
            token.getPastVotes(msg.sender, block.number - 1) >= proposalThreshold,
            "Governor: proposer votes below proposal threshold"
        );
        require(
            votingDuration >= MIN_VOTING_DURATION && votingDuration <= MAX_VOTING_DURATION,
            "Governor: invalid voting duration"
        );
        if (treasuryImpactValue > 0) {
            require(isValidAttestationURI(deliverableURI), "Governor: valid attestation URI required (ipfs://baf..., ipfs://Qm..., Iris API, or cctp:0x...)");
        }

        proposalCount++;
        uint256 proposalId = proposalCount;

        uint256 start = block.timestamp + votingDelay;
        uint256 end = start + votingDuration;
        uint256 snap = block.number + votingDelayBlocks;

        Proposal storage newProposal = proposals[proposalId];
        newProposal.id = proposalId;
        newProposal.proposer = msg.sender;
        newProposal.title = title;
        newProposal.description = description;
        newProposal.category = category;
        newProposal.votingDuration = votingDuration;
        newProposal.startTime = start;
        newProposal.endTime = end;
        newProposal.treasuryImpactValue = treasuryImpactValue;
        newProposal.executionTarget = executionTarget;
        newProposal.deliverableURI = deliverableURI;
        newProposal.snapshotBlock = snap;

        if (treasuryImpactValue > 0) {
            uint256 bucket = block.timestamp / IMPACT_WINDOW;
            windowTreasuryImpact[bucket] += treasuryImpactValue;
            proposalCumulativeImpact[proposalId] = windowTreasuryImpact[bucket];
        }

        emit ProposalCreated(
            proposalId,
            msg.sender,
            title,
            description,
            category,
            start,
            end,
            treasuryImpactValue,
            executionTarget,
            deliverableURI
        );

        return proposalId;
    }

    function propose(
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address executionTarget,
        string memory deliverableURI
    ) public returns (uint256) {
        return _createProposal(title, description, category, votingDuration, treasuryImpactValue, executionTarget, deliverableURI);
    }

    // Backward compatible 6-argument overload strictly for non-treasury proposals
    function propose(
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address executionTarget
    ) external returns (uint256) {
        require(treasuryImpactValue == 0, "Governor: funded proposals require deliverableURI");
        return _createProposal(title, description, category, votingDuration, 0, executionTarget, "");
    }

    // Governed action proposal for Treasury EURC withdrawals and Governor config setters
    function proposeAction(
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 treasuryImpactValue,
        address actionTarget,
        bytes calldata actionCalldata,
        string memory deliverableURI
    ) external returns (uint256) {
        require(
            actionTarget == address(this) || actionTarget == address(treasury) || actionTarget == address(token),
            "Governor: unsupported action target"
        );
        require(actionCalldata.length >= 4, "Governor: empty action calldata");

        uint256 proposalId = _createProposal(
            title,
            description,
            category,
            votingDuration,
            treasuryImpactValue,
            actionTarget,
            deliverableURI
        );
        proposalActionTarget[proposalId] = actionTarget;
        proposalActionCalldata[proposalId] = actionCalldata;
        return proposalId;
    }


    function castVote(uint256 proposalId, uint8 support) external returns (uint256) {
        return _castVoteWithReason(proposalId, support, "");
    }

    function castVoteWithReason(
        uint256 proposalId,
        uint8 support,
        string memory reason
    ) external returns (uint256) {
        return _castVoteWithReason(proposalId, support, reason);
    }

    function _castVoteWithReason(
        uint256 proposalId,
        uint8 support,
        string memory reason
    ) internal returns (uint256) {
        Proposal storage p = proposals[proposalId];
        require(state(proposalId) == ProposalState.Active, "Proposal is not active");
        require(!hasVoted[proposalId][msg.sender], "Already voted");

        uint256 weight = token.getPastVotes(msg.sender, p.snapshotBlock);
        require(weight > 0, "No voting power");

        if (support == 0) {
            p.againstVotes += weight;
        } else if (support == 1) {
            p.forVotes += weight;
        } else if (support == 2) {
            p.abstainVotes += weight;
        } else {
            revert("Invalid vote support option");
        }

        hasVoted[proposalId][msg.sender] = true;

        emit VoteCast(msg.sender, proposalId, support, weight, reason);
        return weight;
    }

    function execute(uint256 proposalId) external {
        Proposal storage p = proposals[proposalId];
        require(state(proposalId) == ProposalState.Succeeded, "Proposal cannot be executed");
        
        p.executed = true;

        bytes memory callData = proposalActionCalldata[proposalId];
        if (callData.length > 0) {
            address target = proposalActionTarget[proposalId];
            require(target == address(this) || target == address(treasury) || target == address(token), "Governor: invalid action target");
            Address.functionCall(target, callData);
        } else if (p.treasuryImpactValue > 0 && p.executionTarget != address(0)) {
            // Standard treasury USDC withdrawal with proposal idempotency guard and deliverable attestation
            treasury.withdraw(proposalId, p.executionTarget, p.treasuryImpactValue, p.deliverableURI);
        }

        emit ProposalExecuted(proposalId);
    }

    function cancel(uint256 proposalId) external {
        Proposal storage p = proposals[proposalId];
        ProposalState currentState = state(proposalId);
        if (currentState == ProposalState.Pending) {
            require(msg.sender == p.proposer, "Only proposer can cancel pending proposal");
        } else {
            require(currentState == ProposalState.Defeated, "Can only cancel defeated proposals");
        }
        
        p.canceled = true;

        emit ProposalCanceled(proposalId);
    }

    function state(uint256 proposalId) public view returns (ProposalState) {
        Proposal storage p = proposals[proposalId];
        require(p.id != 0, "Proposal does not exist");

        if (p.canceled) {
            return ProposalState.Canceled;
        }
        if (p.executed) {
            return ProposalState.Executed;
        }
        if (block.timestamp < p.startTime || block.number <= p.snapshotBlock) {
            return ProposalState.Pending;
        }
        if (block.timestamp <= p.endTime) {
            return ProposalState.Active;
        }

        // Quorum check against total supply at snapshotBlock
        uint256 pastSupply = token.getPastTotalSupply(p.snapshotBlock);
        uint256 totalParticipation = p.forVotes + p.againstVotes + p.abstainVotes;
        uint256 quorumRequired = (pastSupply * quorumNumerator) / 100;
        bool quorumReached = (pastSupply > 0 && totalParticipation > 0 && totalParticipation >= quorumRequired);

        // After end time:
        bool passes = false;
        if (quorumReached) {
            bool isLargeWithdrawal = (
                p.executionTarget != address(0) &&
                (p.treasuryImpactValue > largeWithdrawalThreshold ||
                    proposalCumulativeImpact[proposalId] > largeWithdrawalThreshold)
            );
            if (isLargeWithdrawal) {
                // Large or split cumulative withdrawal requires supermajority (default 66%)
                uint256 totalActiveVotes = p.forVotes + p.againstVotes;
                passes = (totalActiveVotes > 0 && p.forVotes * 100 >= totalActiveVotes * largeWithdrawalVotingThreshold);
            } else {
                // Standard proposal requires simple majority
                passes = (p.forVotes > p.againstVotes);
            }
        }

        if (passes) {
            if (block.timestamp < p.endTime + executionDelay) {
                return ProposalState.Queued;
            }
            if (block.timestamp > p.endTime + executionDelay + PROPOSAL_EXPIRATION_GRACE) {
                return ProposalState.Expired;
            }
            return ProposalState.Succeeded;
        } else {
            return ProposalState.Defeated;
        }
    }

    function getProposal(uint256 proposalId) external view returns (
        uint256 id,
        address proposer,
        string memory title,
        string memory description,
        string memory category,
        uint256 votingDuration,
        uint256 startTime,
        uint256 endTime,
        uint256 forVotes,
        uint256 againstVotes,
        uint256 abstainVotes,
        bool canceled,
        bool executed,
        uint256 treasuryImpactValue,
        address executionTarget,
        string memory deliverableURI
    ) {
        Proposal storage p = proposals[proposalId];
        return (
            p.id,
            p.proposer,
            p.title,
            p.description,
            p.category,
            p.votingDuration,
            p.startTime,
            p.endTime,
            p.forVotes,
            p.againstVotes,
            p.abstainVotes,
            p.canceled,
            p.executed,
            p.treasuryImpactValue,
            p.executionTarget,
            p.deliverableURI
        );
    }

    function getProposalDeliverable(uint256 proposalId) external view returns (string memory) {
        return proposals[proposalId].deliverableURI;
    }

    function getProposalDeliverableHash(uint256 proposalId) external view returns (bytes32) {
        string memory uri = proposals[proposalId].deliverableURI;
        if (bytes(uri).length == 0) return bytes32(0);
        return keccak256(bytes(uri));
    }

    function getProposalExecutionData(uint256 proposalId) external view returns (
        address executionTarget,
        uint256 treasuryImpactValue,
        bytes32 deliverableHash,
        string memory deliverableURI,
        ProposalState proposalState
    ) {
        Proposal storage p = proposals[proposalId];
        bytes32 dHash = bytes(p.deliverableURI).length > 0 ? keccak256(bytes(p.deliverableURI)) : bytes32(0);
        return (p.executionTarget, p.treasuryImpactValue, dHash, p.deliverableURI, state(proposalId));
    }
}
