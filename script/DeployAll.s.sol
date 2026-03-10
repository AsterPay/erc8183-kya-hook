// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import {AgentTrustScoreOracle} from "../src/AgentTrustScoreOracle.sol";
import {MockAgenticCommerce} from "../src/MockAgenticCommerce.sol";
import {AsterPayKYAHook} from "../src/AsterPayKYAHook.sol";

/// @title Deploy full AsterPay KYA stack to Base Sepolia
/// @dev Deploys: Oracle + MockACP + KYA Hook, then publishes a test score.
///
///   forge script script/DeployAll.s.sol:DeployAll \
///     --rpc-url base_sepolia --broadcast --verify
contract DeployAll is Script {
    // Chainalysis Sanctions Oracle on Base Mainnet (also works on Sepolia for testing)
    address constant CHAINALYSIS_BASE = 0x3A91A31cB3dC49b4db9Ce721F50a9D076c8D739B;

    function run() external {
        // Use env var or fallback to zero address for sanctions (not on Sepolia)
        address sanctionsOracle = vm.envOr("SANCTIONS_ORACLE", address(0));

        vm.startBroadcast();

        // 1. Deploy Trust Score Oracle
        AgentTrustScoreOracle oracle = new AgentTrustScoreOracle();
        console.log("AgentTrustScoreOracle:", address(oracle));

        // 2. Deploy Mock ACP (until ERC-8183 reference is live)
        MockAgenticCommerce mockAcp = new MockAgenticCommerce();
        console.log("MockAgenticCommerce:  ", address(mockAcp));

        // 3. Deploy KYA Hook
        AsterPayKYAHook hook = new AsterPayKYAHook(
            address(mockAcp),
            address(oracle),
            sanctionsOracle,
            20,    // minTrustScore = verified
            3600   // maxScoreAge = 1 hour
        );
        console.log("AsterPayKYAHook:      ", address(hook));

        // 4. Publish a test score for AsterPay Agent #16850 wallet
        //    Vitalik's address as example: score 34, verified tier
        address vitalik = 0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045;
        oracle.publishScore(
            vitalik,
            34,
            [uint8(8), 6, 20, 0, 0, 0, 0] // walletAge=8, activity=6, sanctions=20
        );
        console.log("Published test score for Vitalik: 34 (verified)");

        vm.stopBroadcast();

        console.log("");
        console.log("=== DEPLOYMENT COMPLETE ===");
        console.log("Oracle:   ", address(oracle));
        console.log("Mock ACP: ", address(mockAcp));
        console.log("KYA Hook: ", address(hook));
        console.log("");
        console.log("Next: create a job on MockACP with hook =", address(hook));
    }
}
