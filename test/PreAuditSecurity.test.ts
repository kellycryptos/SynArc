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

      // Impersonate/temporarily set owner as governor to queue withdrawals directly
      await treasury.setGovernor(owner.address);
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

    it("F-11: Treasury emits GovernorUpdated and AgentAddressUpdated events", async function () {
      const oldGov = await treasury.governor();
      await expect(treasury.setGovernor(recipient.address))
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
      ).to.be.revertedWith("Invalid USDC address");
      await expect(
        SynArcTreasury.deploy(await mockUSDC.getAddress(), ethers.ZeroAddress)
      ).to.be.revertedWith("Invalid EURC address");
    });

    it("F-15 (partial), F-16, F-17, F-20: Agent resets allowances, checks target code, and bounds declared token spend", async function () {
      const fundAmt = 20n * 10n ** 6n;
      await mockUSDC.mint(await agent.getAddress(), 50n * 10n ** 6n);

      // Rejects zero or EOA target
      await expect(
        agent.connect(executor).executeYieldStrategy(ethers.ZeroAddress, await mockUSDC.getAddress(), fundAmt, "0x")
      ).to.be.revertedWith("Invalid target contract");
      await expect(
        agent.connect(executor).executeYieldStrategy(attacker.address, await mockUSDC.getAddress(), fundAmt, "0x")
      ).to.be.revertedWith("Invalid target contract");

      // Rejects spending more of the declared token than `amount`
      const overSpendData = mockUSDC.interface.encodeFunctionData("transfer", [attacker.address, fundAmt + 1n]);
      await expect(
        agent.connect(executor).executeYieldStrategy(await mockUSDC.getAddress(), await mockUSDC.getAddress(), fundAmt, overSpendData)
      ).to.be.revertedWith("Strategy spend exceeds amount");

      // Normal execution resets allowance to 0 after call
      const okData = mockUSDC.interface.encodeFunctionData("transfer", [recipient.address, fundAmt]);
      await agent.connect(executor).executeYieldStrategy(await mockUSDC.getAddress(), await mockUSDC.getAddress(), fundAmt, okData);
      expect(await mockUSDC.allowance(await agent.getAddress(), await mockUSDC.getAddress())).to.equal(0n);

      // fundCampaign also resets allowance to 0 after call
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

  describe("Open Findings — Proof-of-Concept Tests", function () {
    it("F-01 & F-02 & F-03 (Open): Zero-token proposer creates 0s votingDuration proposal passing with dust vote", async function () {
      // Give attacker 0 sARC and give voter1 only 1 wei of sARC
      await token.transfer(voter1.address, 1n);
      await token.connect(voter1).delegate(voter1.address);
      await ethers.provider.send("evm_mine", []);

      // F-03: attacker with 0 sARC can propose; F-01: votingDuration = 0 is accepted without revert
      await expect(
        governor.connect(attacker)["propose(string,string,string,uint256,uint256,address,string)"](
          "Zero Duration Proposal",
          "Zero duration",
          "Funding",
          0,
          0,
          ethers.ZeroAddress,
          ""
        )
      ).to.emit(governor, "ProposalCreated");

      // And a 1-second proposal from 0-sARC attacker passes immediately in the next block with just 1 wei vote (F-01, F-02)
      await governor.connect(attacker)["propose(string,string,string,uint256,uint256,address,string)"](
        "One Second Proposal",
        "One second duration",
        "Funding",
        1,
        0,
        ethers.ZeroAddress,
        ""
      );
      await governor.connect(voter1).castVote(2n, 1);
      await ethers.provider.send("evm_increaseTime", [62]);
      await ethers.provider.send("evm_mine", []);
      expect(await governor.state(2n)).to.equal(4); // Succeeded
    });

    it("F-09 (Open): Treasury owner can point governor to self and instant-withdraw", async function () {
      const amt = 100n * 10n ** 6n;
      await mockUSDC.mint(owner.address, amt);
      await mockUSDC.approve(await treasury.getAddress(), amt);
      await treasury.depositUSDC(amt);

      const balBefore = await mockUSDC.balanceOf(owner.address);
      await treasury.setGovernor(owner.address);
      await treasury["withdraw(uint256,address,uint256,string)"](1n, owner.address, amt, DELIVERABLE_CID);
      expect((await mockUSDC.balanceOf(owner.address)) - balBefore).to.equal(amt);
    });

    it("F-23 & F-24 (Open): Crowdfund creator dust-approves milestones before backers fund, and surplus is locked", async function () {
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
        ["M1"],
        [goal],
        ["Deliverable"]
      );

      // Creator contributes 1 micro-USDC and immediately approves milestone 0
      await mockUSDC.mint(owner.address, 1n);
      await mockUSDC.approve(await cf.getAddress(), 1n);
      await cf.contribute(1n);
      await cf.approveMilestone(0);

      // Backer funds the full goal (causing 1 micro-USDC surplus over goal)
      await mockUSDC.mint(voter1.address, goal);
      await mockUSDC.connect(voter1).approve(await cf.getAddress(), goal);
      await cf.connect(voter1).contribute(goal);

      // Milestone already approved; creator/recipient withdraws goal immediately
      await cf.withdrawMilestone(0);
      expect(await mockUSDC.balanceOf(recipient.address)).to.equal(goal);
      // 1 micro-USDC surplus remains locked with no refund/sweep path
      expect(await mockUSDC.balanceOf(await cf.getAddress())).to.equal(1n);
    });

    it("F-43 (Open, New): Releasing milestone 1 of a proposalId blocks milestone 2 of the same proposalId", async function () {
      const mAmt = 20n * 10n ** 6n;
      await mockUSDC.mint(owner.address, 100n * 10n ** 6n);
      await mockUSDC.approve(await treasury.getAddress(), 100n * 10n ** 6n);
      await treasury.depositUSDC(100n * 10n ** 6n);

      await treasury.registerOrder(10n, 1n, recipient.address, mAmt, DOC_HASH, DELIVERABLE_CID);
      await treasury.registerOrder(10n, 2n, recipient.address, mAmt, DOC_HASH, DELIVERABLE_CID);

      await treasury.releaseMilestone(10n, 1n, DOC_HASH, INVOICE_1, recipient.address, mAmt, 95);

      // Milestone 2 has a different milestoneId & invoiceHash, yet fails as DuplicateRelease because proposalReleased[10] was set
      await expect(
        treasury.releaseMilestone(10n, 2n, DOC_HASH, INVOICE_2, recipient.address, mAmt, 95)
      ).to.be.revertedWithCustomError(treasury, "DuplicateRelease");
    });

    it("F-44 (Open, New): Unauthenticated caller can trigger releaseMilestone on Succeeded Governor proposal under cap", async function () {
      const impact = 25n * 10n ** 6n; // <= 50 USDC threshold
      await mockUSDC.mint(owner.address, impact);
      await mockUSDC.approve(await treasury.getAddress(), impact);
      await treasury.depositUSDC(impact);

      await token.transfer(voter1.address, 1000n * 10n ** 18n);
      await token.connect(voter1).delegate(voter1.address);
      await ethers.provider.send("evm_mine", []);

      await governor["propose(string,string,string,uint256,uint256,address,string)"](
        "Small Grant",
        "Desc",
        "Grant",
        60,
        impact,
        recipient.address,
        DELIVERABLE_CID
      );
      await governor.connect(voter1).castVote(1n, 1);
      await ethers.provider.send("evm_increaseTime", [130]);
      await ethers.provider.send("evm_mine", []);
      expect(await governor.state(1n)).to.equal(4); // Succeeded

      // Arbitrary caller (attacker) triggers releaseMilestone immediately with caller-supplied score 100, bypassing Governor.execute & 24h queue
      await treasury.connect(attacker).releaseMilestone(1n, 0n, DOC_HASH, INVOICE_1, recipient.address, impact, 100);
      expect(await mockUSDC.balanceOf(recipient.address)).to.equal(impact);
    });
  });
});
