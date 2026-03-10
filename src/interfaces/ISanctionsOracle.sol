// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title ISanctionsOracle — Chainalysis Sanctions Oracle interface
/// @notice Returns whether an address is on OFAC / EU / UN sanctions lists.
interface ISanctionsOracle {
    function isSanctioned(address addr) external view returns (bool);
}
