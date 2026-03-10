// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IACPHook} from "./interfaces/IACPHook.sol";
import {IAgenticCommerce} from "./interfaces/IAgenticCommerce.sol";
import {IAgentTrustScore} from "./interfaces/IAgentTrustScore.sol";
import {ISanctionsOracle} from "./interfaces/ISanctionsOracle.sol";

/// @title AsterPayKYAHook — Know Your Agent gate for ERC-8183 Agentic Commerce
/// @author AsterPay (asterpay.io)
///
/// @notice Implements the IACPHook interface to enforce KYA (Know Your Agent)
///         checks before key job lifecycle transitions:
///
///   ┌─────────────┐   beforeAction(fund)    ┌──────────────────────┐
///   │  Client      │ ──────────────────────> │ KYA check:           │
///   │  calls fund  │                         │  1. Sanctions oracle │
///   └─────────────┘                         │  2. Trust Score ≥ N  │
///                                           │  3. Tier ≥ required  │
///                                           └──────┬───────────────┘
///                                                  │ revert or pass
///
///   ┌───────────────┐  beforeAction(setProvider) ┌──────────────────┐
///   │ Client calls   │ ─────────────────────────> │ Same KYA check   │
///   │ setProvider    │                            │ on new provider  │
///   └───────────────┘                            └──────────────────┘
///
///   ┌────────────────┐  afterAction(complete)  ┌──────────────────────┐
///   │ Evaluator calls │ ─────────────────────> │ Emit reputation      │
///   │ complete        │                        │ attestation event    │
///   └────────────────┘                        └──────────────────────┘
///
///   ┌────────────────┐  afterAction(reject)    ┌──────────────────────┐
///   │ Evaluator calls │ ─────────────────────> │ Emit negative signal │
///   │ reject          │                        └──────────────────────┘
///   └────────────────┘
///
contract AsterPayKYAHook is IACPHook {

    // ───────── Errors ─────────
    error OnlyACP();
    error SanctionedAddress(address addr);
    error InsufficientTrustScore(address agent, uint8 score, uint8 required);
    error TrustScoreExpired(address agent, uint256 updatedAt, uint256 maxAge);
    error TierTooLow(address agent, string tier, string required);
    error ZeroAddress();

    // ───────── Events ─────────
    /// @notice Emitted when a provider passes KYA verification for a job
    event KYAVerified(
        uint256 indexed jobId,
        address indexed provider,
        uint8   trustScore,
        string  tier
    );

    /// @notice Emitted when a provider is blocked by KYA
    event KYABlocked(
        uint256 indexed jobId,
        address indexed provider,
        string  reason
    );

    /// @notice Reputation signal after job completion (positive)
    event ReputationPositive(
        uint256 indexed jobId,
        address indexed provider,
        address indexed evaluator,
        bytes32 reason
    );

    /// @notice Reputation signal after job rejection (negative/neutral)
    event ReputationNegative(
        uint256 indexed jobId,
        address indexed provider,
        address indexed evaluator,
        bytes32 reason
    );

    // ───────── Selectors for hookable ACP functions ─────────
    bytes4 private constant FUND_SELECTOR       = bytes4(keccak256("fund(uint256,uint256,bytes)"));
    bytes4 private constant SET_PROVIDER_SEL    = bytes4(keccak256("setProvider(uint256,address,bytes)"));
    bytes4 private constant SUBMIT_SELECTOR     = bytes4(keccak256("submit(uint256,bytes32,bytes)"));
    bytes4 private constant COMPLETE_SELECTOR   = bytes4(keccak256("complete(uint256,bytes32,bytes)"));
    bytes4 private constant REJECT_SELECTOR     = bytes4(keccak256("reject(uint256,bytes32,bytes)"));
    bytes4 private constant SET_BUDGET_SEL      = bytes4(keccak256("setBudget(uint256,uint256,bytes)"));

    // ───────── Immutables ─────────
    /// @notice The ERC-8183 core contract this hook is bound to
    IAgenticCommerce public immutable acp;

    /// @notice AsterPay Agent Trust Score oracle
    IAgentTrustScore public immutable trustOracle;

    /// @notice Chainalysis Sanctions Oracle
    ISanctionsOracle public immutable sanctionsOracle;

    /// @notice Contract owner (AsterPay deployer)
    address public immutable owner;

    // ───────── Configuration ─────────
    /// @notice Minimum trust score (0-100) a provider must have to participate
    uint8 public minTrustScore;

    /// @notice Maximum age (seconds) of a trust score before it's considered stale
    uint256 public maxScoreAge;

    /// @notice Whether sanctions screening is enabled (fail-closed if oracle unreachable)
    bool public sanctionsEnabled;

    /// @notice Per-job KYA results cache
    mapping(uint256 => KYAResult) public jobKYA;

    struct KYAResult {
        address provider;
        uint8   trustScore;
        bool    sanctionsClear;
        uint256 checkedAt;
    }

    // ───────── Constructor ─────────
    /// @param _acp             ERC-8183 AgenticCommerce contract address
    /// @param _trustOracle     AsterPay IAgentTrustScore contract address
    /// @param _sanctionsOracle Chainalysis ISanctionsOracle contract address
    /// @param _minTrustScore   Minimum trust score to pass KYA (e.g., 20 = verified tier)
    /// @param _maxScoreAge     Maximum acceptable age of trust score in seconds (e.g., 3600)
    constructor(
        address _acp,
        address _trustOracle,
        address _sanctionsOracle,
        uint8   _minTrustScore,
        uint256 _maxScoreAge
    ) {
        if (_acp == address(0) || _trustOracle == address(0)) revert ZeroAddress();

        acp             = IAgenticCommerce(_acp);
        trustOracle     = IAgentTrustScore(_trustOracle);
        sanctionsOracle = ISanctionsOracle(_sanctionsOracle);
        owner           = msg.sender;
        minTrustScore   = _minTrustScore;
        maxScoreAge     = _maxScoreAge;
        sanctionsEnabled = _sanctionsOracle != address(0);
    }

    // ───────── Modifiers ─────────
    modifier onlyACP() {
        if (msg.sender != address(acp)) revert OnlyACP();
        _;
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    // ═══════════════════════════════════════════════════════════════
    //  IACPHook implementation
    // ═══════════════════════════════════════════════════════════════

    /// @inheritdoc IACPHook
    function beforeAction(
        uint256 jobId,
        bytes4 selector,
        bytes calldata data
    ) external onlyACP {
        if (selector == FUND_SELECTOR) {
            _preFund(jobId, data);
        } else if (selector == SET_PROVIDER_SEL) {
            _preSetProvider(jobId, data);
        }
        // setBudget, submit: no pre-check needed (pass through)
    }

    /// @inheritdoc IACPHook
    function afterAction(
        uint256 jobId,
        bytes4 selector,
        bytes calldata data
    ) external onlyACP {
        if (selector == COMPLETE_SELECTOR) {
            _postComplete(jobId, data);
        } else if (selector == REJECT_SELECTOR) {
            _postReject(jobId, data);
        }
    }

    // ═══════════════════════════════════════════════════════════════
    //  Pre-action hooks
    // ═══════════════════════════════════════════════════════════════

    /// @dev Before funding: verify the job's provider passes KYA
    function _preFund(uint256 jobId, bytes calldata /* data */) internal {
        IAgenticCommerce.Job memory job = acp.getJob(jobId);
        address provider = job.provider;

        _runKYACheck(jobId, provider);
    }

    /// @dev Before setting provider: verify the candidate address passes KYA
    function _preSetProvider(uint256 jobId, bytes calldata data) internal {
        // data = abi.encode(address provider, bytes optParams)
        (address provider, ) = abi.decode(data, (address, bytes));

        _runKYACheck(jobId, provider);
    }

    /// @dev Core KYA verification logic — sanctions + trust score
    function _runKYACheck(uint256 jobId, address provider) internal {
        // 1. Sanctions screening (fail-closed)
        if (sanctionsEnabled) {
            bool sanctioned;
            try sanctionsOracle.isSanctioned(provider) returns (bool result) {
                sanctioned = result;
            } catch {
                // Oracle unreachable → fail closed (EIP recommendation)
                sanctioned = true;
            }

            if (sanctioned) {
                emit KYABlocked(jobId, provider, "sanctioned");
                revert SanctionedAddress(provider);
            }
        }

        // 2. Trust Score check
        (uint8 score, string memory tier, uint256 updatedAt) =
            trustOracle.getTrustScore(provider);

        // 2a. Freshness check
        if (maxScoreAge > 0 && block.timestamp - updatedAt > maxScoreAge) {
            emit KYABlocked(jobId, provider, "score_expired");
            revert TrustScoreExpired(provider, updatedAt, maxScoreAge);
        }

        // 2b. Minimum score
        if (score < minTrustScore) {
            emit KYABlocked(jobId, provider, "low_score");
            revert InsufficientTrustScore(provider, score, minTrustScore);
        }

        // 2c. Check not "blocked" tier
        if (_isBlockedTier(tier)) {
            emit KYABlocked(jobId, provider, "blocked_tier");
            revert TierTooLow(provider, tier, "open");
        }

        // Cache result
        jobKYA[jobId] = KYAResult({
            provider: provider,
            trustScore: score,
            sanctionsClear: true,
            checkedAt: block.timestamp
        });

        emit KYAVerified(jobId, provider, score, tier);
    }

    // ═══════════════════════════════════════════════════════════════
    //  Post-action hooks
    // ═══════════════════════════════════════════════════════════════

    /// @dev After completion: emit positive reputation signal
    function _postComplete(uint256 jobId, bytes calldata data) internal {
        (bytes32 reason, ) = abi.decode(data, (bytes32, bytes));

        IAgenticCommerce.Job memory job = acp.getJob(jobId);
        emit ReputationPositive(jobId, job.provider, job.evaluator, reason);
    }

    /// @dev After rejection: emit negative/neutral reputation signal
    function _postReject(uint256 jobId, bytes calldata data) internal {
        (bytes32 reason, ) = abi.decode(data, (bytes32, bytes));

        IAgenticCommerce.Job memory job = acp.getJob(jobId);
        emit ReputationNegative(jobId, job.provider, job.evaluator, reason);
    }

    // ═══════════════════════════════════════════════════════════════
    //  Admin
    // ═══════════════════════════════════════════════════════════════

    function setMinTrustScore(uint8 _score) external onlyOwner {
        require(_score <= 100, "Score > 100");
        minTrustScore = _score;
    }

    function setMaxScoreAge(uint256 _age) external onlyOwner {
        maxScoreAge = _age;
    }

    function setSanctionsEnabled(bool _enabled) external onlyOwner {
        sanctionsEnabled = _enabled;
    }

    // ═══════════════════════════════════════════════════════════════
    //  View helpers
    // ═══════════════════════════════════════════════════════════════

    /// @notice Check if a provider would pass KYA (view, no state change)
    function wouldPass(address provider) external view returns (
        bool passes,
        uint8 score,
        string memory tier,
        bool sanctionsClear
    ) {
        // Sanctions check
        if (sanctionsEnabled) {
            try sanctionsOracle.isSanctioned(provider) returns (bool result) {
                if (result) return (false, 0, "blocked", false);
            } catch {
                return (false, 0, "blocked", false);
            }
        }

        (uint8 s, string memory t, uint256 updatedAt) =
            trustOracle.getTrustScore(provider);

        if (maxScoreAge > 0 && block.timestamp - updatedAt > maxScoreAge) {
            return (false, s, t, true);
        }

        if (s < minTrustScore || _isBlockedTier(t)) {
            return (false, s, t, true);
        }

        return (true, s, t, true);
    }

    /// @notice Get the KYA result stored for a specific job
    function getJobKYA(uint256 jobId) external view returns (KYAResult memory) {
        return jobKYA[jobId];
    }

    // ───────── Internal ─────────

    function _isBlockedTier(string memory tier) internal pure returns (bool) {
        return keccak256(bytes(tier)) == keccak256(bytes("blocked"));
    }
}
