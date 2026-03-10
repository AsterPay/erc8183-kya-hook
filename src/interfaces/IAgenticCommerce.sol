// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title IAgenticCommerce — minimal view interface for the ERC-8183 core contract
/// @notice Only the getters the KYA Hook needs to read job state.
interface IAgenticCommerce {
    enum Status { Open, Funded, Submitted, Completed, Rejected, Expired }

    struct Job {
        Status  status;
        address client;
        address provider;
        address evaluator;
        address hook;
        uint256 budget;
        uint256 expiredAt;
    }

    function getJob(uint256 jobId) external view returns (Job memory);
}
