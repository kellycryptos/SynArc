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

    address public immutable creator; // F-35
    address public immutable recipient; // F-35
    address public immutable usdcToken; // F-35
    uint256 public immutable goal; // F-35
    uint256 public immutable deadline; // F-35
    bool public immutable isAgent; // F-35
    string public title;
    string public description;
    string public category;
    
    uint256 public totalRaised;
    uint256 public totalContributors;
    mapping(address => uint256) public contributions;
    
    // Milestone index -> contributor -> voted approval
    mapping(uint256 => mapping(address => bool)) public milestoneVotes;
    // Milestone index -> total vote weight (contributions)
    mapping(uint256 => uint256) public milestoneApprovedWeight;
    
    Milestone[] public milestones;

    event Contributed(address indexed contributor, uint256 amount);
    event MilestoneApproved(uint256 indexed milestoneIndex);
    event MilestoneVoted(uint256 indexed milestoneIndex, address indexed contributor, uint256 weight);
    event FundsWithdrawn(address indexed recipient, uint256 amount);
    event RefundClaimed(address indexed contributor, uint256 amount);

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
        require(_creator != address(0), "Invalid creator address"); // F-26
        require(_recipient != address(0), "Invalid recipient address"); // F-26
        require(_usdcToken != address(0), "Invalid USDC address"); // F-26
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
        require(!milestones[index].approved, "Milestone already approved");
        
        uint256 weight = contributions[msg.sender];
        require(weight > 0, "Only contributors can approve");
        require(!milestoneVotes[index][msg.sender], "Already voted for this milestone");

        milestoneVotes[index][msg.sender] = true;
        milestoneApprovedWeight[index] += weight;

        emit MilestoneVoted(index, msg.sender, weight);

        // If approved by > 50% of the total raised contributions, mark it as approved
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
        IERC20(usdcToken).safeTransfer(recipient, amount);

        emit FundsWithdrawn(recipient, amount);
    }

    function claimRefund() external nonReentrant {
        require(block.timestamp > deadline, "Campaign has not ended yet");
        require(totalRaised < goal, "Goal was reached, no refunds");
        
        uint256 amount = contributions[msg.sender];
        require(amount > 0, "No contribution to refund");
        
        contributions[msg.sender] = 0;
        IERC20(usdcToken).safeTransfer(msg.sender, amount);
        
        emit RefundClaimed(msg.sender, amount);
    }

    function getMilestones() external view returns (Milestone[] memory) {
        return milestones;
    }
}
