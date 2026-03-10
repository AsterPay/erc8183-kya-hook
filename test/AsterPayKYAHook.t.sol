// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {AsterPayKYAHook} from "../src/AsterPayKYAHook.sol";
import {IAgenticCommerce} from "../src/interfaces/IAgenticCommerce.sol";
import {IAgentTrustScore} from "../src/interfaces/IAgentTrustScore.sol";
import {ISanctionsOracle} from "../src/interfaces/ISanctionsOracle.sol";

// ───────── Mock contracts ─────────

contract MockAgenticCommerce {
    mapping(uint256 => IAgenticCommerce.Job) public jobs;

    function setJob(
        uint256 jobId,
        address client,
        address provider,
        address evaluator
    ) external {
        jobs[jobId] = IAgenticCommerce.Job({
            status: IAgenticCommerce.Status.Open,
            client: client,
            provider: provider,
            evaluator: evaluator,
            hook: address(0),
            budget: 1000,
            expiredAt: block.timestamp + 7 days
        });
    }

    function getJob(uint256 jobId) external view returns (IAgenticCommerce.Job memory) {
        return jobs[jobId];
    }
}

contract MockTrustOracle {
    struct ScoreEntry {
        uint8   score;
        string  tier;
        uint256 updatedAt;
        uint8[7] components;
    }

    mapping(address => ScoreEntry) public scores;

    function setScore(address agent, uint8 score, string memory tier) external {
        scores[agent] = ScoreEntry({
            score: score,
            tier: tier,
            updatedAt: block.timestamp,
            components: [uint8(0), 0, 0, 0, 0, 0, 0]
        });
    }

    function setScoreWithAge(address agent, uint8 score, string memory tier, uint256 age) external {
        scores[agent] = ScoreEntry({
            score: score,
            tier: tier,
            updatedAt: block.timestamp - age,
            components: [uint8(0), 0, 0, 0, 0, 0, 0]
        });
    }

    function getTrustScore(address agent) external view returns (
        uint8 score, string memory tier, uint256 updatedAt
    ) {
        ScoreEntry memory e = scores[agent];
        return (e.score, e.tier, e.updatedAt);
    }

    function getTrustScoreBreakdown(address agent) external view returns (uint8[7] memory) {
        return scores[agent].components;
    }

    function meetsTrustThreshold(address agent, uint8 minimumScore) external view returns (bool) {
        return scores[agent].score >= minimumScore;
    }
}

contract MockSanctionsOracle {
    mapping(address => bool) public sanctioned;

    function setSanctioned(address addr, bool value) external {
        sanctioned[addr] = value;
    }

    function isSanctioned(address addr) external view returns (bool) {
        return sanctioned[addr];
    }
}

// ───────── Tests ─────────

contract AsterPayKYAHookTest is Test {
    AsterPayKYAHook hook;
    MockAgenticCommerce acp;
    MockTrustOracle trustOracle;
    MockSanctionsOracle sanctionsOracle;

    address constant CLIENT    = address(0xC11E47);
    address constant PROVIDER  = address(0xA1A1A1);
    address constant EVALUATOR = address(0xE1E1E1);
    address constant BAD_AGENT = address(0xBAD);

    event KYAVerified(uint256 indexed jobId, address indexed provider, uint8 trustScore, string tier);
    event KYABlocked(uint256 indexed jobId, address indexed provider, string reason);
    event ReputationPositive(uint256 indexed jobId, address indexed provider, address indexed evaluator, bytes32 reason);
    event ReputationNegative(uint256 indexed jobId, address indexed provider, address indexed evaluator, bytes32 reason);

    bytes4 constant FUND_SEL     = bytes4(keccak256("fund(uint256,uint256,bytes)"));
    bytes4 constant SET_PROV_SEL = bytes4(keccak256("setProvider(uint256,address,bytes)"));
    bytes4 constant COMPLETE_SEL = bytes4(keccak256("complete(uint256,bytes32,bytes)"));
    bytes4 constant REJECT_SEL   = bytes4(keccak256("reject(uint256,bytes32,bytes)"));

    function setUp() public {
        acp = new MockAgenticCommerce();
        trustOracle = new MockTrustOracle();
        sanctionsOracle = new MockSanctionsOracle();

        hook = new AsterPayKYAHook(
            address(acp),
            address(trustOracle),
            address(sanctionsOracle),
            20,   // minTrustScore = verified tier
            3600  // maxScoreAge = 1 hour
        );

        // Set up a default job
        acp.setJob(1, CLIENT, PROVIDER, EVALUATOR);

        // Provider passes KYA by default
        trustOracle.setScore(PROVIDER, 42, "verified");
    }

    // ═══════════════ FUND: beforeAction ═══════════════

    function test_fund_passesWithGoodScore() public {
        vm.prank(address(acp));
        hook.beforeAction(1, FUND_SEL, "");
        // no revert = pass

        AsterPayKYAHook.KYAResult memory result = hook.getJobKYA(1);
        assertEq(result.provider, PROVIDER);
        assertEq(result.trustScore, 42);
        assertTrue(result.sanctionsClear);
    }

    function test_fund_revertsIfSanctioned() public {
        sanctionsOracle.setSanctioned(PROVIDER, true);

        vm.prank(address(acp));
        vm.expectRevert(
            abi.encodeWithSelector(AsterPayKYAHook.SanctionedAddress.selector, PROVIDER)
        );
        hook.beforeAction(1, FUND_SEL, "");
    }

    function test_fund_revertsIfScoreTooLow() public {
        trustOracle.setScore(PROVIDER, 10, "open");

        vm.prank(address(acp));
        vm.expectRevert(
            abi.encodeWithSelector(
                AsterPayKYAHook.InsufficientTrustScore.selector,
                PROVIDER, uint8(10), uint8(20)
            )
        );
        hook.beforeAction(1, FUND_SEL, "");
    }

    function test_fund_revertsIfScoreExpired() public {
        vm.warp(100_000); // move time forward so subtraction doesn't underflow
        trustOracle.setScoreWithAge(PROVIDER, 42, "verified", 7200);

        vm.prank(address(acp));
        vm.expectRevert(); // TrustScoreExpired
        hook.beforeAction(1, FUND_SEL, "");
    }

    function test_fund_revertsIfBlockedTier() public {
        trustOracle.setScore(PROVIDER, 0, "blocked");

        vm.prank(address(acp));
        vm.expectRevert();
        hook.beforeAction(1, FUND_SEL, "");
    }

    // ═══════════════ SET_PROVIDER: beforeAction ═══════════════

    function test_setProvider_passesWithGoodScore() public {
        address newProvider = address(0x999);
        trustOracle.setScore(newProvider, 55, "trusted");

        bytes memory data = abi.encode(newProvider, "");

        vm.prank(address(acp));
        hook.beforeAction(1, SET_PROV_SEL, data);

        AsterPayKYAHook.KYAResult memory result = hook.getJobKYA(1);
        assertEq(result.provider, newProvider);
        assertEq(result.trustScore, 55);
    }

    function test_setProvider_revertsIfSanctioned() public {
        sanctionsOracle.setSanctioned(BAD_AGENT, true);
        bytes memory data = abi.encode(BAD_AGENT, "");

        vm.prank(address(acp));
        vm.expectRevert(
            abi.encodeWithSelector(AsterPayKYAHook.SanctionedAddress.selector, BAD_AGENT)
        );
        hook.beforeAction(1, SET_PROV_SEL, data);
    }

    // ═══════════════ COMPLETE: afterAction ═══════════════

    function test_complete_emitsReputationPositive() public {
        bytes32 reason = keccak256("good work");
        bytes memory data = abi.encode(reason, "");

        vm.prank(address(acp));
        vm.expectEmit(true, true, true, true);
        emit ReputationPositive(1, PROVIDER, EVALUATOR, reason);
        hook.afterAction(1, COMPLETE_SEL, data);
    }

    // ═══════════════ REJECT: afterAction ═══════════════

    function test_reject_emitsReputationNegative() public {
        bytes32 reason = keccak256("poor quality");
        bytes memory data = abi.encode(reason, "");

        vm.prank(address(acp));
        vm.expectEmit(true, true, true, true);
        emit ReputationNegative(1, PROVIDER, EVALUATOR, reason);
        hook.afterAction(1, REJECT_SEL, data);
    }

    // ═══════════════ Access control ═══════════════

    function test_onlyACPCanCallBeforeAction() public {
        vm.prank(address(0xDEAD));
        vm.expectRevert(AsterPayKYAHook.OnlyACP.selector);
        hook.beforeAction(1, FUND_SEL, "");
    }

    function test_onlyACPCanCallAfterAction() public {
        bytes memory data = abi.encode(bytes32(0), "");

        vm.prank(address(0xDEAD));
        vm.expectRevert(AsterPayKYAHook.OnlyACP.selector);
        hook.afterAction(1, COMPLETE_SEL, data);
    }

    // ═══════════════ View: wouldPass ═══════════════

    function test_wouldPass_returnsTrueForGoodAgent() public view {
        (bool passes, uint8 score, string memory tier, bool sanctionsClear) =
            hook.wouldPass(PROVIDER);

        assertTrue(passes);
        assertEq(score, 42);
        assertEq(keccak256(bytes(tier)), keccak256(bytes("verified")));
        assertTrue(sanctionsClear);
    }

    function test_wouldPass_returnsFalseForSanctioned() public {
        sanctionsOracle.setSanctioned(BAD_AGENT, true);

        (bool passes, , string memory tier, bool sanctionsClear) =
            hook.wouldPass(BAD_AGENT);

        assertFalse(passes);
        assertEq(keccak256(bytes(tier)), keccak256(bytes("blocked")));
        assertFalse(sanctionsClear);
    }

    function test_wouldPass_returnsFalseForLowScore() public {
        trustOracle.setScore(BAD_AGENT, 5, "open");

        (bool passes, uint8 score, , ) = hook.wouldPass(BAD_AGENT);

        assertFalse(passes);
        assertEq(score, 5);
    }

    // ═══════════════ Admin ═══════════════

    function test_ownerCanUpdateMinScore() public {
        hook.setMinTrustScore(50);
        assertEq(hook.minTrustScore(), 50);
    }

    function test_nonOwnerCannotUpdateMinScore() public {
        vm.prank(address(0xBEEF));
        vm.expectRevert("Not owner");
        hook.setMinTrustScore(50);
    }
}
