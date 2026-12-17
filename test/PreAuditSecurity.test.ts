import { expect } from "chai";
import { ethers } from "hardhat";

describe("SynArc Pre-Audit Security Verification (Regressions & Open PoCs)", function () {
  let token: any;
  let treasury: any;
  let governor: any;
  let agent: any;
  let mockUSDC: any;
  let mockEURC: any;

  let owner: any;
  let executor: any;
  let voter1: any;
  let recipient: any;
  let attacker: any;

  const DELIVERABLE_CID = "ipfs://QmPgvwkpDNgHSTx3V7NrLwCrQbppN39Zpji6o3TwbtVuiU";
  const DOC_HASH = ethers.keccak256(ethers.toUtf8Bytes(DELIVERABLE_CID));
  const INVOICE_1 = ethers.keccak256(ethers.toUtf8Bytes("INV-001"));
  const INVOICE_2 = ethers.keccak256(ethers.toUtf8Bytes("INV-002"));

  beforeEach(async function () {
    [owner, executor, voter1, recipient, attacker] = await ethers.getSigners();

    const MockERC20 = await ethers.getContractFactory("MockUSDC");
    mockUSDC = await MockERC20.deploy();
    mockEURC = await MockERC20.deploy();

    const SynArcToken = await ethers.getContractFactory("SynArcToken");
    token = await SynArcToken.deploy();

    const SynArcTreasury = await ethers.getContractFactory("SynArcTreasury");
    treasury = await SynArcTreasury.deploy(await mockUSDC.getAddress(), await mockEURC.getAddress());

    const SynArcGovernor = await ethers.getContractFactory("SynArcGovernor");
    governor = await SynArcGovernor.deploy(await token.getAddress(), await treasury.getAddress(), 60);

    await treasury.setGovernor(await governor.getAddress());

    const SynArcAgent = await ethers.getContractFactory("SynArcAgent");
    agent = await SynArcAgent.deploy(owner.address, executor.address, "SynArc Agent");
  });

  describe("Fixed Findings — Regression Tests", function () {
    it("F-05: Governor.execute is non-payable and rejects native ETH", async function () {
      const executeFn = governor.interface.getFunction("execute");
      expect(executeFn?.payable).to.be.false;

      const calldata = governor.interface.encodeFunctionData("execute", [1]);
      await expect(
        owner.sendTransaction({
          to: await governor.getAddress(),
          data: calldata,
          value: ethers.parseEther("0.01"),
        })
      ).to.be.reverted;
    });

    it("F-08: Treasury.syncBalance does not re-credit queued/reserved USDC or EURC", async function () {
      const depositAmt = 100n * 10n ** 6n;
      const queuedAmt = 60n * 10n ** 6n;

      await mockUSDC.mint(owner.address, depositAmt);
      await mockUSDC.approve(await treasury.getAddress(), depositAmt);
      await treasury.depositUSDC(depositAmt);

      await mockEURC.mint(owner.address, depositAmt);
      await mockEURC.approve(await treasury.getAddress(), depositAmt);
      await treasury.depositEURC(depositAmt);

      // Live Governor is a contract -> setGovernor initiates 48h timelock
      await treasury.setGovernor(owner.address);
      await ethers.provider.send("evm_increaseTime", [172801]);
      await ethers.provider.send("evm_mine", []);
      await treasury.confirmGovernorChange();
      await treasury.withdrawUSDC(recipient.address, queuedAmt);
      await treasury.withdrawEURC(recipient.address, queuedAmt);

      expect(await treasury.usdcBalance()).to.equal(depositAmt - queuedAmt);
      expect(await treasury.usdcReserved()).to.equal(queuedAmt);
      expect(await treasury.eurcBalance()).to.equal(depositAmt - queuedAmt);
      expect(await treasury.eurcReserved()).to.equal(queuedAmt);

      // Calling syncBalance must NOT re-credit the reserved 60 USDC / 60 EURC
      await treasury.syncBalance();
      expect(await treasury.usdcBalance()).to.equal(depositAmt - queuedAmt);
      expect(await treasury.eurcBalance()).to.equal(depositAmt - queuedAmt);

      // Direct transfer of 25 USDC still gets synced accurately on top of available balance
      const directTransfer = 25n * 10n ** 6n;
      await mockUSDC.mint(await treasury.getAddress(), directTransfer);
      await treasury.syncBalance();
      expect(await treasury.usdcBalance()).to.equal(depositAmt - queuedAmt + directTransfer);
      expect(await treasury.usdcReserved()).to.equal(queuedAmt);

      // Canceling queued USDC withdrawal #1 restores balance and clears reservation without double counting
      await treasury.cancelWithdrawal(1n);
      expect(await treasury.usdcReserved()).to.equal(0n);
      expect(await treasury.usdcBalance()).to.equal(depositAmt + directTransfer);

      // Executing queued EURC withdrawal #2 after 24h clears EURC reservation
      await ethers.provider.send("evm_increaseTime", [86401]);
      await ethers.provider.send("evm_mine", []);
      await treasury.executeWithdrawal(2n);
      expect(await treasury.eurcReserved()).to.equal(0n);
      expect(await treasury.eurcBalance()).to.equal(depositAmt - queuedAmt);
    });

    it("F-11 & 5.3.7: Treasury timelocks live Governor change and emits GovernorUpdated and AgentAddressUpdated", async function () {
      const oldGov = await treasury.governor();
      await expect(treasury.setGovernor(recipient.address))
        .to.emit(treasury, "GovernorChangeRequested");

      await ethers.provider.send("evm_increaseTime", [172801]);
      await ethers.provider.send("evm_mine", []);
      await expect(treasury.confirmGovernorChange())
        .to.emit(treasury, "GovernorUpdated")
        .withArgs(oldGov, recipient.address);

      await expect(treasury.setAgentAddress(await agent.getAddress()))
        .to.emit(treasury, "AgentAddressUpdated")
        .withArgs(ethers.ZeroAddress, await agent.getAddress());

      await expect(treasury.setAgentAddress(ethers.ZeroAddress))
        .to.emit(treasury, "AgentAddressUpdated")
        .withArgs(await agent.getAddress(), ethers.ZeroAddress);
    });

    it("F-12 & F-13: Treasury constructor rejects zero USDC and zero EURC addresses", async function () {
      const SynArcTreasury = await ethers.getContractFactory("SynArcTreasury");
      await expect(
        SynArcTreasury.deploy(ethers.ZeroAddress, await mockEURC.getAddress())
      ).to.be.revertedWithCustomError(treasury, "BadParam");
      await expect(
        SynArcTreasury.deploy(await mockUSDC.getAddress(), ethers.ZeroAddress)
      ).to.be.revertedWithCustomError(treasury, "BadParam");
    });

    it("F-15..F-20 & 5.2.9/5.3.14: Agent allowlists targets/selectors, blocks raw ERC20 transfers, resets allowances, and caps spend", async function () {
      const fundAmt = 20n * 10n ** 6n;
      await mockUSDC.mint(await agent.getAddress(), 60n * 10n ** 6n);
      await agent.setAllowedToken(await mockUSDC.getAddress(), true, 30n * 10n ** 6n);

      // Rejects zero or EOA target
      await expect(
        agent.connect(executor).executeYieldStrategy(ethers.ZeroAddress, await mockUSDC.getAddress(), fundAmt, "0x")
      ).to.be.revertedWith("Invalid target contract");
      await expect(
        agent.connect(executor).executeYieldStrategy(attacker.address, await mockUSDC.getAddress(), fundAmt, "0x")
      ).to.be.revertedWith("Invalid target contract");

      // Blocks token contract itself / raw ERC20 transfer selectors
      const transferData = mockUSDC.interface.encodeFunctionData("transfer", [recipient.address, fundAmt]);
      await expect(
        agent.connect(executor).executeYieldStrategy(await mockUSDC.getAddress(), await mockUSDC.getAddress(), fundAmt, transferData)
      ).to.be.revertedWith("Token contract cannot be strategy target");

      // Allowlisted strategy (treasury.depositUSDC) succeeds and resets allowance to 0
      const depositSel = treasury.interface.getFunction("depositUSDC(uint256)")!.selector;
      await agent.setAllowedStrategy(await treasury.getAddress(), depositSel, true);
      const okData = treasury.interface.encodeFunctionData("depositUSDC", [fundAmt]);
      await agent.connect(executor).executeYieldStrategy(await treasury.getAddress(), await mockUSDC.getAddress(), fundAmt, okData);
      expect(await mockUSDC.allowance(await agent.getAddress(), await treasury.getAddress())).to.equal(0n);
      expect(await treasury.usdcBalance()).to.equal(fundAmt);

      // Rejects spending more than per-tx token cap / rebalance limit
      await expect(
        agent.connect(executor).executeYieldStrategy(
          await treasury.getAddress(),
          await mockUSDC.getAddress(),
          35n * 10n ** 6n,
          treasury.interface.encodeFunctionData("depositUSDC", [35n * 10n ** 6n])
        )
      ).to.be.revertedWith("Amount exceeds token rebalance limit");

      // fundCampaign requires allowlisted campaign and resets allowance to 0 after call
      const SynArcCrowdfund = await ethers.getContractFactory("SynArcCrowdfund");
      const campaign = await SynArcCrowdfund.deploy(
        owner.address,
        recipient.address,
        await mockUSDC.getAddress(),
        100n * 10n ** 6n,
        7,
        false,
        "Test Campaign",
        "Desc",
        "Infra",
        ["M1"],
        [100n * 10n ** 6n],
        ["Milestone 1"]
      );
      await agent.setAllowedCampaign(await campaign.getAddress(), true);
      await agent.connect(executor).fundCampaign(await campaign.getAddress(), await mockUSDC.getAddress(), fundAmt);
      expect(await mockUSDC.allowance(await agent.getAddress(), await campaign.getAddress())).to.equal(0n);
    });

    it("F-21: Agent constructor rejects zero executor address", async function () {
      const SynArcAgent = await ethers.getContractFactory("SynArcAgent");
      await expect(
        SynArcAgent.deploy(owner.address, ethers.ZeroAddress, "SynArc Agent")
      ).to.be.revertedWith("Invalid executor address");
    });

    it("F-26: Crowdfund constructor rejects zero creator, recipient, or USDC address", async function () {
      const SynArcCrowdfund = await ethers.getContractFactory("SynArcCrowdfund");
      const baseArgs: [string, string, string, bigint, number, boolean, string, string, string, string[], bigint[], string[]] = [
        owner.address,
        recipient.address,
        await mockUSDC.getAddress(),
        100n,
        7,
        false,
        "Title",
        "Desc",
        "Cat",
        ["M1"],
        [100n],
        ["D1"],
      ];

      await expect(SynArcCrowdfund.deploy(ethers.ZeroAddress, ...baseArgs.slice(1))).to.be.revertedWith("Invalid creator address");
      await expect(SynArcCrowdfund.deploy(baseArgs[0], ethers.ZeroAddress, ...baseArgs.slice(2))).to.be.revertedWith("Invalid recipient address");
      await expect(SynArcCrowdfund.deploy(baseArgs[0], baseArgs[1], ethers.ZeroAddress, ...baseArgs.slice(3))).to.be.revertedWith("Invalid USDC address");
    });

    it("F-39: Governor constructor rejects zero token or zero treasury address", async function () {
      const SynArcGovernor = await ethers.getContractFactory("SynArcGovernor");
      await expect(
        SynArcGovernor.deploy(ethers.ZeroAddress, await treasury.getAddress(), 60)
      ).to.be.revertedWith("Invalid token address");
      await expect(
        SynArcGovernor.deploy(await token.getAddress(), ethers.ZeroAddress, 60)
      ).to.be.revertedWith("Invalid treasury address");
    });
  });

  describe("Fixed BugPoCer Findings — Security Assertions", function () {
    it("5.1.2 / 5.1.5 / 5.1.6 / 5.3.1 (F-01/F-02/F-03): Enforces threshold, min duration, votingDelay, and 4% quorum", async function () {
      await token.transfer(voter1.address, 1n);
      await token.connect(voter1).delegate(voter1.address);
      await token.delegate(owner.address);
      await ethers.provider.send("evm_mine", []);

      // 0-sARC proposer rejected
      await expect(
        governor.connect(attacker)["propose(string,string,string,uint256,uint256,address,string)"](
          "Spam",
          "No stake",
          "Funding",
          3600,
          0,
          ethers.ZeroAddress,
          ""
        )
      ).to.be.revertedWith("Governor: proposer votes below proposal threshold");

      // Sub-minimum votingDuration rejected
      await expect(
        governor["propose(string,string,string,uint256,uint256,address,string)"](
          "Too Short",
          "Sub-min duration",
          "Funding",
          60,
          0,
          ethers.ZeroAddress,
          ""
        )
      ).to.be.revertedWith("Governor: invalid voting duration");

      // Valid proposal enters Pending during votingDelay; immediate vote is blocked
      await governor["propose(string,string,string,uint256,uint256,address,string)"](
        "Valid Quorum Test",
        "Check delay and quorum",
        "Funding",
        3600,
        0,
        ethers.ZeroAddress,
        ""
      );
      expect(await governor.state(1n)).to.equal(0); // Pending
      await expect(governor.connect(voter1).castVote(1n, 1)).to.be.revertedWith("Proposal is not active");

      // Advance past votingDelay -> vote with 1 wei fails 4% quorum -> Defeated
      await ethers.provider.send("evm_increaseTime", [3601]);
      for (let i = 0; i < 6; i++) await ethers.provider.send("evm_mine", []);
      await governor.connect(voter1).castVote(1n, 1);

      await ethers.provider.send("evm_increaseTime", [3600 + 62]);
      await ethers.provider.send("evm_mine", []);
      expect(await governor.state(1n)).to.equal(3); // Defeated (no quorum)
    });

    it("5.2.14 / 5.3.7 (F-09): Live setGovernor is 48h-timelocked and proposalId > 0 withdrawal is queued", async function () {
      const amt = 25n * 10n ** 6n;
      await mockUSDC.mint(owner.address, amt);
      await mockUSDC.approve(await treasury.getAddress(), amt);
      await treasury.depositUSDC(amt);

      // Live governor is a contract, so setGovernor requires 48h delay before confirmGovernorChange
      await expect(treasury.setGovernor(owner.address)).to.emit(treasury, "GovernorChangeRequested");
      await expect(treasury.confirmGovernorChange()).to.be.revertedWithCustomError(treasury, "TimelockNotExpired");

      await ethers.provider.send("evm_increaseTime", [172801]);
      await ethers.provider.send("evm_mine", []);
      await treasury.confirmGovernorChange();

      // Calling withdraw(proposalId=1, ...) even as governor/owner queues behind 24h timelock (no instant transfer)
      const balBefore = await mockUSDC.balanceOf(owner.address);
      await expect(
        treasury["withdraw(uint256,address,uint256,string)"](1n, owner.address, amt, DELIVERABLE_CID)
      ).to.emit(treasury, "WithdrawalQueued");
      expect(await mockUSDC.balanceOf(owner.address)).to.equal(balBefore);
    });

    it("5.1.1 / 5.2.3 / 5.2.5 / 5.2.7 / 5.2.8 (F-23/F-24): Crowdfund blocks creator contribution, caps goal, gates approvals, and refunds ties", async function () {
      const goal = 100n * 10n ** 6n;
      const SynArcCrowdfund = await ethers.getContractFactory("SynArcCrowdfund");
      const cf = await SynArcCrowdfund.deploy(
        owner.address,
        recipient.address,
        await mockUSDC.getAddress(),
        goal,
        7,
        false,
        "Campaign",
        "Desc",
        "Cat",
        ["M1", "M2"],
        [50n * 10n ** 6n, 50n * 10n ** 6n],
        ["D1", "D2"]
      );

      // Creator & recipient cannot contribute
      await mockUSDC.mint(owner.address, goal);
      await mockUSDC.approve(await cf.getAddress(), goal);
      await expect(cf.contribute(1n)).to.be.revertedWith("Creator or recipient cannot contribute");

      // Backer1 funds 50 USDC; cannot approve milestone before goal is reached
      await mockUSDC.mint(voter1.address, 50n * 10n ** 6n);
      await mockUSDC.connect(voter1).approve(await cf.getAddress(), 50n * 10n ** 6n);
      await cf.connect(voter1).contribute(50n * 10n ** 6n);
      await expect(cf.connect(voter1).approveMilestone(0)).to.be.revertedWith("Goal not reached");

      // Over-goal contribution rejected
      await mockUSDC.mint(attacker.address, 60n * 10n ** 6n);
      await mockUSDC.connect(attacker).approve(await cf.getAddress(), 60n * 10n ** 6n);
      await expect(cf.connect(attacker).contribute(60n * 10n ** 6n)).to.be.revertedWith("Contribution exceeds goal");

      // Remaining 50 USDC reaches exact goal; 50/50 tie cannot approve milestone (>50% needed)
      await cf.connect(attacker).contribute(50n * 10n ** 6n);
      await cf.connect(voter1).approveMilestone(0);
      expect((await cf.getMilestones())[0].approved).to.be.false;

      // After deadline + 30d resolution window, unapproved milestone unlocks proportional refund
      await ethers.provider.send("evm_increaseTime", [7 * 86400 + 30 * 86400 + 10]);
      await ethers.provider.send("evm_mine", []);
      const balBefore = await mockUSDC.balanceOf(voter1.address);
      await cf.connect(voter1).claimUnapprovedMilestoneRefund(0);
      expect((await mockUSDC.balanceOf(voter1.address)) - balBefore).to.equal(25n * 10n ** 6n);
    });

    it("5.2.1 (F-43): Releasing milestone 1 does not block milestone 2 of the same proposalId", async function () {
      const mAmt = 20n * 10n ** 6n;
      await mockUSDC.mint(owner.address, 100n * 10n ** 6n);
      await mockUSDC.approve(await treasury.getAddress(), 100n * 10n ** 6n);
      await treasury.depositUSDC(100n * 10n ** 6n);

      await treasury.registerOrder(10n, 1n, recipient.address, mAmt, DOC_HASH, DELIVERABLE_CID);
      await treasury.registerOrder(10n, 2n, recipient.address, mAmt, DOC_HASH, DELIVERABLE_CID);

      await treasury.releaseMilestone(10n, 1n, DOC_HASH, INVOICE_1, recipient.address, mAmt, 95);
      await treasury.releaseMilestone(10n, 2n, DOC_HASH, INVOICE_2, recipient.address, mAmt, 95);
      expect(await mockUSDC.balanceOf(recipient.address)).to.equal(mAmt * 2n);
    });

    it("5.1.3 & 5.2.6 (F-44): Unregistered proposal cannot release and arbitrary callers are blocked", async function () {
      const impact = 25n * 10n ** 6n;
      await mockUSDC.mint(owner.address, impact);
      await mockUSDC.approve(await treasury.getAddress(), impact);
      await treasury.depositUSDC(impact);

      await token.delegate(owner.address);
      await token.transfer(voter1.address, 700_000n * 10n ** 18n);
      await token.connect(voter1).delegate(voter1.address);
      await ethers.provider.send("evm_mine", []);

      await governor["propose(string,string,string,uint256,uint256,address,string)"](
        "Small Grant",
        "Desc",
        "Grant",
        3600,
        impact,
        recipient.address,
        DELIVERABLE_CID
      );
      await ethers.provider.send("evm_increaseTime", [3601]);
      for (let i = 0; i < 6; i++) await ethers.provider.send("evm_mine", []);
      await governor.connect(voter1).castVote(1n, 1);
      await ethers.provider.send("evm_increaseTime", [3600 + 62]);
      await ethers.provider.send("evm_mine", []);
      expect(await governor.state(1n)).to.equal(4); // Succeeded

      // No Governor fallback bypass
      await expect(
        treasury.connect(attacker).releaseMilestone(1n, 0n, DOC_HASH, INVOICE_1, recipient.address, impact, 100)
      ).to.be.revertedWithCustomError(treasury, "OrderNotFound");

      // Even if explicitly registered, arbitrary attacker cannot release under-cap order
      await treasury.registerOrder(1n, 1n, recipient.address, impact, DOC_HASH, DELIVERABLE_CID);
      await expect(
        treasury.connect(attacker).releaseMilestone(1n, 1n, DOC_HASH, INVOICE_1, recipient.address, impact, 100)
      ).to.be.revertedWithCustomError(treasury, "Unauthorized");
    });

    it("5.1.4: Per-order payee override on milestone 1 does not affect milestone 2", async function () {
      const mAmt = 15n * 10n ** 6n;
      await mockUSDC.mint(owner.address, 100n * 10n ** 6n);
      await mockUSDC.approve(await treasury.getAddress(), 100n * 10n ** 6n);
      await treasury.depositUSDC(100n * 10n ** 6n);

      await treasury.registerOrder(77n, 1n, recipient.address, mAmt, DOC_HASH, DELIVERABLE_CID);
      await treasury.registerOrder(77n, 2n, recipient.address, mAmt, DOC_HASH, DELIVERABLE_CID);

      // Update payee strictly for milestone 1 to executor
      await treasury.requestOrderPayeeChange(77n, 1n, executor.address);
      await ethers.provider.send("evm_increaseTime", [2 * 86400 + 1]);
      await ethers.provider.send("evm_mine", []);
      await treasury.confirmOrderPayeeChange(77n, 1n);

      // Milestone 1 goes to executor; Milestone 2 still goes to original recipient
      await treasury.releaseMilestone(77n, 1n, DOC_HASH, INVOICE_1, executor.address, mAmt, 95);
      await treasury.releaseMilestone(77n, 2n, DOC_HASH, INVOICE_2, recipient.address, mAmt, 95);
      expect(await mockUSDC.balanceOf(executor.address)).to.equal(mAmt);
      expect(await mockUSDC.balanceOf(recipient.address)).to.equal(mAmt);
    });

    it("5.2.4 & 5.2.11 & 5.2.12: proposeAction (EURC), rolling supermajority window, and epoch isolation", async function () {
      const [, , , , , voter2] = await ethers.getSigners();
      const amt = 30n * 10n ** 6n;
      await mockEURC.mint(owner.address, amt);
      await mockEURC.approve(await treasury.getAddress(), amt);
      await treasury.depositEURC(amt);

      await token.delegate(owner.address);
      await token.transfer(voter1.address, 600_000n * 10n ** 18n);
      await token.transfer(voter2.address, 400_000n * 10n ** 18n);
      await token.connect(voter1).delegate(voter1.address);
      await token.connect(voter2).delegate(voter2.address);
      await ethers.provider.send("evm_mine", []);

      // Proposal #1: 30 USDC impact (<= 50), 60% For passes
      await governor["propose(string,string,string,uint256,uint256,address,string)"](
        "Split 1", "Batch 1", "Funding", 3600, amt, recipient.address, DELIVERABLE_CID
      );
      await ethers.provider.send("evm_increaseTime", [3601]);
      for (let i = 0; i < 6; i++) await ethers.provider.send("evm_mine", []);
      await governor.connect(voter1).castVote(1n, 1);
      await governor.connect(voter2).castVote(1n, 0);

      // Proposal #2: another 30 USDC in rolling window -> cumulative 60 > 50 forces 66% supermajority
      await governor["propose(string,string,string,uint256,uint256,address,string)"](
        "Split 2", "Batch 2", "Funding", 3600, amt, recipient.address, DELIVERABLE_CID
      );
      await ethers.provider.send("evm_increaseTime", [3601]);
      for (let i = 0; i < 6; i++) await ethers.provider.send("evm_mine", []);
      await governor.connect(voter1).castVote(2n, 1);
      await governor.connect(voter2).castVote(2n, 0);
      await ethers.provider.send("evm_increaseTime", [3600 + 62]);
      await ethers.provider.send("evm_mine", []);
      expect(await governor.state(2n)).to.equal(3); // Defeated (60% < 66%)

      // Proposal #3: typed proposeAction calling treasury.withdrawEURC (with 70% supermajority via owner vote)
      const eurcData = treasury.interface.encodeFunctionData("withdrawEURC", [recipient.address, amt]);
      await governor.proposeAction(
        "EURC Grant",
        "Withdraw EURC via typed action",
        "Funding",
        3600,
        0,
        await treasury.getAddress(),
        eurcData,
        DELIVERABLE_CID
      );
      await ethers.provider.send("evm_increaseTime", [3601]);
      for (let i = 0; i < 6; i++) await ethers.provider.send("evm_mine", []);
      await governor.connect(voter1).castVote(3n, 1);
      await ethers.provider.send("evm_increaseTime", [3600 + 62]);
      await ethers.provider.send("evm_mine", []);
      await expect(governor.execute(3n)).to.emit(treasury, "WithdrawalQueued");

      // 5.2.12: rotating governor bumps governorEpoch, preventing proposalId collision
      const epochBefore = await treasury.governorEpoch();
      await treasury.setGovernor(owner.address);
      await ethers.provider.send("evm_increaseTime", [172801]);
      await ethers.provider.send("evm_mine", []);
      await treasury.confirmGovernorChange();
      expect(await treasury.governorEpoch()).to.equal(epochBefore + 1n);
    });

    it("5.3.5 & 5.3.15: Configurable ERC8004 registry and Ownable2Step with disabled renounceOwnership", async function () {
      await expect(agent.setERC8004Registry(await treasury.getAddress()))
        .to.emit(agent, "RegistryUpdated");
      expect(await agent.ERC8004_REGISTRY()).to.equal(await treasury.getAddress());

      // renounceOwnership disabled; transferOwnership uses 2-step acceptance
      await expect(treasury.renounceOwnership()).to.be.revertedWithCustomError(treasury, "Unauthorized");
      await treasury.transferOwnership(voter1.address);
      expect(await treasury.owner()).to.equal(owner.address);
      await treasury.connect(voter1).acceptOwnership();
      expect(await treasury.owner()).to.equal(voter1.address);
    });
  });
});
