// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract SynArcCrowdfund is ReentrancyGuard {
    using SafeERC20 for IERC20;

    struct Milestone {
        string title;
        uint256 amount;
        bool approved;
        bool claimed;
        string description;
    }

    address public immutable creator;
    address public immutable recipient;
    address public immutable usdcToken;
    uint256 public immutable goal;
    uint256 public immutable deadline;
    bool public immutable isAgent;
    string public title;
    string public description;
    string public category;
    
    uint256 public constant MILESTONE_RESOLUTION_WINDOW = 30 days;

    uint256 public totalRaised;
    uint256 public totalContributors;
    uint256 public totalWithdrawn;
    uint256 public totalRefunded;
    mapping(address => uint256) public contributions;
    
    // Milestone index -> contributor -> voted approval
    mapping(uint256 => mapping(address => bool)) public milestoneVotes;
    // Milestone index -> total vote weight (contributions)
    mapping(uint256 => uint256) public milestoneApprovedWeight;
    // Milestone index -> contributor -> refunded flag (post-resolution expiry)
    mapping(uint256 => mapping(address => bool)) public milestoneRefundClaimed;
    mapping(uint256 => uint256) public milestoneRefundedAmount;
    
    Milestone[] public milestones;

    event Contributed(address indexed contributor, uint256 amount);
    event MilestoneApproved(uint256 indexed milestoneIndex);
    event MilestoneVoted(uint256 indexed milestoneIndex, address indexed contributor, uint256 weight);
    event FundsWithdrawn(address indexed recipient, uint256 amount);
    event RefundClaimed(address indexed contributor, uint256 amount);
    event MilestoneRefundClaimed(uint256 indexed milestoneIndex, address indexed contributor, uint256 amount);
    event ExcessTokensRescued(address indexed token, address indexed to, uint256 amount);

    constructor(
        address _creator,
        address _recipient,
        address _usdcToken,
        uint256 _goal,
        uint256 _durationDays,
        bool _isAgent,
        string memory _title,
        string memory _description,
        string memory _category,
        string[] memory milestoneTitles,
        uint256[] memory milestoneAmounts,
        string[] memory milestoneDescriptions
    ) {
        require(_creator != address(0), "Invalid creator address");
        require(_recipient != address(0), "Invalid recipient address");
        require(_usdcToken != address(0), "Invalid USDC address");
        require(milestoneTitles.length == milestoneAmounts.length && milestoneAmounts.length == milestoneDescriptions.length, "Mismatched milestones");
        require(_goal > 0, "Goal must be > 0");
        
        creator = _creator;
        recipient = _recipient;
        usdcToken = _usdcToken;
        goal = _goal;
        deadline = block.timestamp + (_durationDays * 1 days);
        isAgent = _isAgent;
        title = _title;
        description = _description;
        category = _category;

        uint256 totalMilestoneAmount = 0;
        for (uint256 i = 0; i < milestoneTitles.length; i++) {
            milestones.push(Milestone({
                title: milestoneTitles[i],
                amount: milestoneAmounts[i],
                approved: false,
                claimed: false,
                description: milestoneDescriptions[i]
            }));
            totalMilestoneAmount += milestoneAmounts[i];
        }
        require(totalMilestoneAmount == _goal, "Milestone budgets must equal goal");
    }

    function contribute(uint256 amount) external nonReentrant {
        require(block.timestamp <= deadline, "Campaign has ended");
        require(amount > 0, "Contribution must be > 0");
        require(msg.sender != creator && msg.sender != recipient, "Creator or recipient cannot contribute");
        require(totalRaised + amount <= goal, "Contribution exceeds goal");

        IERC20(usdcToken).safeTransferFrom(msg.sender, address(this), amount);
        
        if (contributions[msg.sender] == 0) {
            totalContributors++;
        }
        contributions[msg.sender] += amount;
        totalRaised += amount;

        emit Contributed(msg.sender, amount);
    }

    function approveMilestone(uint256 index) external nonReentrant {
        require(index < milestones.length, "Invalid milestone index");
        require(totalRaised >= goal, "Goal not reached");
        require(block.timestamp <= deadline + MILESTONE_RESOLUTION_WINDOW, "Milestone resolution window expired");
        require(!milestones[index].approved, "Milestone already approved");
        require(msg.sender != creator && msg.sender != recipient, "Creator or recipient cannot vote");
        
        uint256 weight = contributions[msg.sender];
        require(weight > 0, "Only contributors can approve");
        require(!milestoneVotes[index][msg.sender], "Already voted for this milestone");

        milestoneVotes[index][msg.sender] = true;
        milestoneApprovedWeight[index] += weight;

        emit MilestoneVoted(index, msg.sender, weight);

        // If approved by > 50% of final totalRaised, mark it as approved
        if (milestoneApprovedWeight[index] * 2 > totalRaised) {
            milestones[index].approved = true;
            emit MilestoneApproved(index);
        }
    }

    function withdrawMilestone(uint256 index) external nonReentrant {
        require(msg.sender == recipient || msg.sender == creator, "Only recipient can withdraw");
        require(index < milestones.length, "Invalid milestone index");
        require(milestones[index].approved, "Milestone not approved yet");
        require(!milestones[index].claimed, "Milestone already claimed");
        require(totalRaised >= goal, "Goal not reached");

        milestones[index].claimed = true;
        uint256 amount = milestones[index].amount;
        totalWithdrawn += amount;
        IERC20(usdcToken).safeTransfer(recipient, amount);

        emit FundsWithdrawn(recipient, amount);
    }

    function claimRefund() external nonReentrant {
        require(block.timestamp > deadline, "Campaign has not ended yet");
        require(totalRaised < goal, "Goal was reached, no refunds");
        
        uint256 amount = contributions[msg.sender];
        require(amount > 0, "No contribution to refund");
        
        contributions[msg.sender] = 0;
        totalRefunded += amount;
        IERC20(usdcToken).safeTransfer(msg.sender, amount);
        
        emit RefundClaimed(msg.sender, amount);
    }

    function claimUnapprovedMilestoneRefund(uint256 index) external nonReentrant {
        require(block.timestamp > deadline + MILESTONE_RESOLUTION_WINDOW, "Resolution window active");
        require(totalRaised >= goal, "Goal not reached, use claimRefund");
        require(index < milestones.length, "Invalid milestone index");
        require(!milestones[index].approved && !milestones[index].claimed, "Milestone approved or claimed");

        uint256 contrib = contributions[msg.sender];
        require(contrib > 0, "No contribution to refund");
        require(!milestoneRefundClaimed[index][msg.sender], "Milestone refund already claimed");

        uint256 refundAmount = (milestones[index].amount * contrib) / totalRaised;
        require(refundAmount > 0, "Refund amount is zero");

        milestoneRefundClaimed[index][msg.sender] = true;
        milestoneRefundedAmount[index] += refundAmount;
        totalRefunded += refundAmount;
        IERC20(usdcToken).safeTransfer(msg.sender, refundAmount);

        emit MilestoneRefundClaimed(index, msg.sender, refundAmount);
    }

    function rescueExcessTokens(address token, address to) external nonReentrant {
        require(msg.sender == creator, "Only creator can rescue");
        require(to != address(0), "Invalid recipient");
        uint256 bal = IERC20(token).balanceOf(address(this));
        uint256 rescueAmount = bal;
        if (token == usdcToken) {
            uint256 committed = totalRaised - totalWithdrawn - totalRefunded;
            require(bal > committed, "No excess USDC to rescue");
            rescueAmount = bal - committed;
        } else {
            require(bal > 0, "No tokens to rescue");
        }
        IERC20(token).safeTransfer(to, rescueAmount);
        emit ExcessTokensRescued(token, to, rescueAmount);
    }

    function getMilestones() external view returns (Milestone[] memory) {
        return milestones;
    }
}
