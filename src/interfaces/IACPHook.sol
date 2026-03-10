// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.20;

/// @title IACPHook — ERC-8183 Agentic Commerce Hook Interface
/// @notice Two-function hook called before/after every hookable ACP action.
///         The `selector` identifies which core function triggered the hook.
interface IACPHook {
    /// @param jobId  The job being acted upon
    /// @param selector  4-byte selector of the core function (fund, submit, …)
    /// @param data  ABI-encoded function-specific params (see ERC-8183 §Data encoding)
    function beforeAction(uint256 jobId, bytes4 selector, bytes calldata data) external;
    function afterAction(uint256 jobId, bytes4 selector, bytes calldata data) external;
}
