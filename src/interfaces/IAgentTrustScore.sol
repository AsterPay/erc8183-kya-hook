// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title IAgentTrustScore — on-chain trust score oracle (from AsterPay EIP draft)
/// @notice Returns a composite 0-100 trust score for an AI agent wallet.
interface IAgentTrustScore {
    event TrustScoreUpdated(
        address indexed agent,
        uint8   score,
        string  tier,
        uint256 timestamp
    );

    /// @return score     0-100 composite trust score
    /// @return tier      "open" | "verified" | "trusted" | "enterprise" | "blocked"
    /// @return updatedAt timestamp of last score update
    function getTrustScore(address agent)
        external view returns (uint8 score, string memory tier, uint256 updatedAt);

    /// @return components  7 component scores in standard order:
    ///   [walletAge, walletActivity, sanctionsClean, agentIdentity,
    ///    operatorKyb, paymentHistory, trustBond]
    function getTrustScoreBreakdown(address agent)
        external view returns (uint8[7] memory components);

    /// @return meets  true if agent's score >= minimumScore
    function meetsTrustThreshold(address agent, uint8 minimumScore)
        external view returns (bool meets);
}
