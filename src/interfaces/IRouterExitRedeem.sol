// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IStrategyRouter} from "./IStrategyRouter.sol";

/// @title IRouterExitRedeem
/// @notice Router redeem reserved for exits: funding a closed epoch and forceWithdraw.
interface IRouterExitRedeem {
    error ExitRedeemShort(uint256 required, uint256 got);

    /// @notice Redeems `plan` to the vault without waiting for the batch cooldown, under every other check of
    ///         executeRedeemBatch. Reverts unless it delivers at least `required`, so it only runs when it
    ///         completes the exit it is called for.
    /// @return got Assets the vault received
    function executeExitRedeem(IStrategyRouter.Pull[] calldata plan, uint256 required)
        external
        returns (uint256 got);
}
