// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IAgentTrustScore} from "./interfaces/IAgentTrustScore.sol";

/// @title AgentTrustScoreOracle — On-chain trust score publisher
/// @author AsterPay (asterpay.io)
/// @notice Authorized signers push trust scores computed off-chain.
///         The KYA Hook and other consumers read scores via IAgentTrustScore.
contract AgentTrustScoreOracle is IAgentTrustScore {

    struct ScoreData {
        uint8    score;       // 0-100
        uint8[7] components;  // walletAge, walletActivity, sanctions, identity, kyb, history, bond
        uint256  updatedAt;
    }

    address public immutable owner;
    mapping(address => bool) public signers;
    mapping(address => ScoreData) internal scores;

    error OnlyOwner();
    error OnlySigner();
    error InvalidScore();

    modifier onlyOwner() { if (msg.sender != owner) revert OnlyOwner(); _; }
    modifier onlySigner() { if (!signers[msg.sender]) revert OnlySigner(); _; }

    constructor() {
        owner = msg.sender;
        signers[msg.sender] = true;
    }

    // ───────── Write (authorized signers) ─────────

    function publishScore(
        address agent,
        uint8 score,
        uint8[7] calldata components
    ) external onlySigner {
        if (score > 100) revert InvalidScore();

        scores[agent] = ScoreData({
            score: score,
            components: components,
            updatedAt: block.timestamp
        });

        emit TrustScoreUpdated(agent, score, _tierFromScore(score), block.timestamp);
    }

    function publishScoreBatch(
        address[] calldata agents,
        uint8[] calldata _scores,
        uint8[7][] calldata _components
    ) external onlySigner {
        require(agents.length == _scores.length && _scores.length == _components.length, "len");
        for (uint256 i = 0; i < agents.length; i++) {
            if (_scores[i] > 100) revert InvalidScore();
            scores[agents[i]] = ScoreData({
                score: _scores[i],
                components: _components[i],
                updatedAt: block.timestamp
            });
            emit TrustScoreUpdated(agents[i], _scores[i], _tierFromScore(_scores[i]), block.timestamp);
        }
    }

    // ───────── Read (IAgentTrustScore) ─────────

    function getTrustScore(address agent) external view override returns (
        uint8 score, string memory tier, uint256 updatedAt
    ) {
        ScoreData memory d = scores[agent];
        return (d.score, _tierFromScore(d.score), d.updatedAt);
    }

    function getTrustScoreBreakdown(address agent) external view override returns (
        uint8[7] memory components
    ) {
        return scores[agent].components;
    }

    function meetsTrustThreshold(address agent, uint8 minimumScore) external view override returns (
        bool meets
    ) {
        return scores[agent].score >= minimumScore;
    }

    // ───────── Admin ─────────

    function addSigner(address signer) external onlyOwner {
        signers[signer] = true;
    }

    function removeSigner(address signer) external onlyOwner {
        signers[signer] = false;
    }

    // ───────── Internal ─────────

    function _tierFromScore(uint8 score) internal pure returns (string memory) {
        if (score >= 80) return "enterprise";
        if (score >= 50) return "trusted";
        if (score >= 20) return "verified";
        return "open";
    }
}
