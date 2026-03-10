// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import {AsterPayKYAHook} from "../src/AsterPayKYAHook.sol";

/// @title Deploy AsterPayKYAHook to Base (mainnet or Sepolia)
/// @dev Usage:
///   forge script script/Deploy.s.sol:DeployKYAHook \
///     --rpc-url base_sepolia --broadcast --verify
///
///   Environment variables:
///     ACP_ADDRESS           — ERC-8183 AgenticCommerce contract
///     TRUST_ORACLE_ADDRESS  — AsterPay IAgentTrustScore oracle
///     SANCTIONS_ORACLE      — Chainalysis oracle (Base: 0x3A91…)
///     MIN_TRUST_SCORE       — minimum score (default: 20 = verified)
///     MAX_SCORE_AGE         — max score age in seconds (default: 3600)
contract DeployKYAHook is Script {
    // Chainalysis Sanctions Oracle on Base Mainnet
    address constant CHAINALYSIS_BASE = 0x3A91A31cB3dC49b4db9Ce721F50a9D076c8D739B;

    function run() external {
        address acp            = vm.envAddress("ACP_ADDRESS");
        address trustOracle    = vm.envAddress("TRUST_ORACLE_ADDRESS");
        address sanctionsOracle = vm.envOr("SANCTIONS_ORACLE", CHAINALYSIS_BASE);
        uint8   minScore       = uint8(vm.envOr("MIN_TRUST_SCORE", uint256(20)));
        uint256 maxAge         = vm.envOr("MAX_SCORE_AGE", uint256(3600));

        vm.startBroadcast();

        AsterPayKYAHook hook = new AsterPayKYAHook(
            acp,
            trustOracle,
            sanctionsOracle,
            minScore,
            maxAge
        );

        vm.stopBroadcast();

        console.log("AsterPayKYAHook deployed at:", address(hook));
        console.log("  ACP:              ", acp);
        console.log("  Trust Oracle:     ", trustOracle);
        console.log("  Sanctions Oracle: ", sanctionsOracle);
        console.log("  Min Trust Score:  ", uint256(minScore));
        console.log("  Max Score Age:    ", maxAge);
    }
}
