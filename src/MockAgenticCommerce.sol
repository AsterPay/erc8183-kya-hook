// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IAgenticCommerce} from "./interfaces/IAgenticCommerce.sol";

/// @title MockAgenticCommerce — Minimal ERC-8183 ACP mock for testing on testnet
/// @notice Allows creating and reading jobs. Does NOT implement full ACP logic.
///         Used until the official ERC-8183 reference implementation is deployed.
contract MockAgenticCommerce {
    uint256 private nextJobId = 1;
    mapping(uint256 => IAgenticCommerce.Job) public jobs;

    event JobCreated(uint256 indexed jobId, address client, address provider, address evaluator, uint256 expiredAt);

    function createJob(
        address provider,
        address evaluator,
        uint256 expiredAt,
        string calldata /* description */,
        address hook
    ) external returns (uint256) {
        uint256 jobId = nextJobId++;
        jobs[jobId] = IAgenticCommerce.Job({
            status: IAgenticCommerce.Status.Open,
            client: msg.sender,
            provider: provider,
            evaluator: evaluator,
            hook: hook,
            budget: 0,
            expiredAt: expiredAt
        });
        emit JobCreated(jobId, msg.sender, provider, evaluator, expiredAt);
        return jobId;
    }

    function getJob(uint256 jobId) external view returns (IAgenticCommerce.Job memory) {
        return jobs[jobId];
    }

    function setProvider(uint256 jobId, address provider) external {
        require(msg.sender == jobs[jobId].client, "not client");
        jobs[jobId].provider = provider;
    }

    function setBudget(uint256 jobId, uint256 amount) external {
        jobs[jobId].budget = amount;
    }
}
