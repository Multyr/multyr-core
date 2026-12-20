// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {FixedPoint} from "../../libs/FixedPoint.sol";

/// @title ExitRedeemLib
/// @notice Sizes what an exit asks the strategies for, so that withdrawal slippage and share rounding neither
///         leave a residue nor read as a loss above the router's percentage cap.
library ExitRedeemLib {
    /// @dev Margin over the need; equals StrategyRouter's default loss cap.
    uint256 internal constant BUFFER_BPS = 50;

    /// @notice Smallest amount worth asking a strategy for: 0.01 units of `asset`.
    function minAsk(address asset) internal view returns (uint256) {
        uint8 dec = IERC20Metadata(asset).decimals();
        return dec >= 2 ? 10 ** (dec - 2) : 1;
    }

    /// @notice Amount to ask for so that at least `need` arrives.
    function askFor(uint256 need, address asset) internal view returns (uint256 ask) {
        ask = need + need * BUFFER_BPS / 10_000 + 1;
        uint256 floor = minAsk(asset);
        if (ask < floor) ask = floor;
    }

    /// @notice Least a redeem of `asked` must deliver for the epoch it funds to be covered afterwards.
    /// @dev A loss first uses up `equity`, which the epoch does not depend on. Beyond that the vault is insolvent
    ///      and every unfunded claim, this epoch's included, shrinks in proportion: the epoch absorbs
    ///      `unclaimed / freeOwed` of the loss. An epoch that holds all the unfunded claims absorbs all of it.
    /// @param asked Assets the redeem asks the strategies for
    /// @param deficit Assets missing to fund the epoch at the current valuation
    /// @param equity Assets the vault holds above its liabilities; 0 in insolvency
    /// @param unclaimed Nominal claims of the epoch
    /// @param freeOwed Nominal liabilities of the vault not covered by a reserve yet
    function fundingFloor(
        uint256 asked,
        uint256 deficit,
        uint256 equity,
        uint256 unclaimed,
        uint256 freeOwed
    ) internal pure returns (uint256 required) {
        if (asked < deficit + equity) return deficit;
        if (unclaimed >= freeOwed) return 0;
        uint256 absorbed =
            FixedPoint.mulDivDown(asked - deficit - equity, unclaimed, freeOwed - unclaimed);
        return absorbed < deficit ? deficit - absorbed : 0;
    }
}
