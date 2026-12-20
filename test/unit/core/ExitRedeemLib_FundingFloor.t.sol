// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {ExitRedeemLib} from "../../../src/core/libraries/ExitRedeemLib.sol";
import {FixedPoint} from "../../../src/libs/FixedPoint.sol";

/// @title ExitRedeemLib_FundingFloor
/// @notice Compares the least an exit redeem must deliver with the funding rule of EpochedQueueModule.
contract ExitRedeemLib_FundingFloor is Test {
    struct Vault {
        uint256 hot;
        uint256 inStrategies;
        uint256 reserved;
        uint256 freeOwed;
        uint256 unclaimed;
    }

    function _target(Vault memory v, uint256 loss) internal pure returns (uint256) {
        uint256 freeAssets = v.hot + v.inStrategies - v.reserved - loss;
        if (freeAssets >= v.freeOwed) return v.unclaimed;
        return FixedPoint.mulDivDown(v.unclaimed, freeAssets, v.freeOwed);
    }

    function _isFunded(Vault memory v, uint256 asked, uint256 got) internal pure returns (bool) {
        return v.hot + got >= _target(v, asked - got) + v.reserved;
    }

    function _bounded(Vault memory v) internal pure returns (Vault memory) {
        v.reserved = bound(v.reserved, 0, 1e12);
        v.hot = v.reserved + bound(v.hot, 0, 1e12);
        v.inStrategies = bound(v.inStrategies, 1e6, 1e13);
        uint256 free = v.hot - v.reserved + v.inStrategies;
        v.freeOwed = bound(v.freeOwed, free / 2, free * 2);
        v.unclaimed = bound(v.unclaimed, 1, v.freeOwed);
        return v;
    }

    function _floor(Vault memory v, uint256 asked, uint256 deficit)
        internal
        pure
        returns (uint256)
    {
        uint256 free = v.hot - v.reserved + v.inStrategies;
        return ExitRedeemLib.fundingFloor(
            asked, deficit, free > v.freeOwed ? free - v.freeOwed : 0, v.unclaimed, v.freeOwed
        );
    }

    function testFuzz_theFloor_isWhatFundsTheEpoch(Vault memory v, uint256 asked) public pure {
        v = _bounded(v);
        uint256 needed = _target(v, 0) + v.reserved;
        vm.assume(needed > v.hot);
        uint256 deficit = needed - v.hot;
        asked = bound(asked, 1, v.inStrategies);

        uint256 floor = _floor(v, asked, deficit);

        if (floor > asked) {
            assertFalse(_isFunded(v, asked, asked), "refused only when nothing would fund it");
            return;
        }
        assertTrue(_isFunded(v, asked, floor), "the floor is enough");
        uint256 others = v.freeOwed - v.unclaimed;
        uint256 rounding = 3 + (others == 0 ? 0 : 2 * v.unclaimed / others);
        if (floor > rounding) {
            assertFalse(_isFunded(v, asked, floor - rounding), "and no lower amount is");
        }
    }

    function test_aSolventEpoch_needsItsWholeDeficit() public pure {
        assertEq(ExitRedeemLib.fundingFloor(1_005, 1_000, 1_000_000, 1_000, 2_000), 1_000);
    }

    function test_aLastEpochInInsolvency_takesWhatArrives() public pure {
        assertEq(ExitRedeemLib.fundingFloor(1_000, 1_000, 0, 5_000, 5_000), 0);
    }

    function test_aRedeemThatCannotCoverTheDeficit_isRefused() public pure {
        assertEq(ExitRedeemLib.fundingFloor(999, 1_000, 0, 5_000, 5_000), 1_000);
    }
}
