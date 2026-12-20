// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Op} from "../../src/automation/VaultUpkeep.sol";
import {EpochedQueueModule, EpochQueueStorage} from "../../src/core/modules/EpochedQueueModule.sol";
import {LiquidityOpsModule} from "../../src/core/modules/LiquidityOpsModule.sol";
import {MockStrategy} from "./CoreVault_KeeperRouting.t.sol";
import {VaultUpkeepFixture} from "../helpers/VaultUpkeepFixture.sol";

/// @title VaultUpkeep_EpochOps
/// @notice Closes and funds a real epoch while the keeper's other operations fail or liquidity is short.
contract VaultUpkeep_EpochOps is VaultUpkeepFixture {
    EpochedQueueModule internal queue;

    function _requestWithdrawal() internal returns (uint256 epochId, uint256 claimId) {
        queue = EpochedQueueModule(address(vault));
        vm.prank(alice);
        (epochId, claimId) = queue.requestEpochWithdrawal(200_000e6);
        vm.warp(vm.getBlockTimestamp() + 7 days);
    }

    function _startBackoff() internal {
        vm.mockCallRevert(
            address(vault),
            abi.encodeWithSelector(LiquidityOpsModule.deployToStrategies.selector),
            "deploy failed"
        );
        for (uint256 i; i < upkeep.failureThreshold(); ++i) {
            upkeep.performUpkeep(abi.encode(Op.DEPLOY, uint256(0)));
        }
    }

    function _assertPaid(uint256 epochId, uint256 claimId) internal {
        assertTrue(queue.epochData(epochId).state == EpochQueueStorage.EpochState.Funded, "funded");
        vm.prank(alice);
        assertGt(queue.claimEpochAssets(epochId, claimId), 0, "the claim is paid");
    }

    function test_epochCloseAndFund_completeDuringTheBackoff() public {
        (uint256 epochId, uint256 claimId) = _requestWithdrawal();
        _startBackoff();

        assertEq(uint8(_keeperTick()), uint8(Op.EPOCH_CLOSE), "the epoch closes");
        assertEq(uint8(_keeperTick()), uint8(Op.EPOCH_FUND), "the epoch is funded");
        assertEq(uint8(_keeperTick()), uint8(Op.NONE), "the other operations still wait");
        assertEq(
            upkeep.consecutiveFailures(), upkeep.failureThreshold(), "the backoff is unchanged"
        );
        _assertPaid(epochId, claimId);
    }

    function test_shortEpoch_isFundedOnceLiquidityReturns_duringTheBackoff() public {
        (uint256 epochId, uint256 claimId) = _requestWithdrawal();
        _startBackoff();
        assertEq(uint8(_keeperTick()), uint8(Op.EPOCH_CLOSE), "the epoch closes");

        vm.mockCallRevert(
            address(strategy), abi.encodeWithSelector(MockStrategy.withdraw.selector), "illiquid"
        );
        assertEq(uint8(_keeperTick()), uint8(Op.EPOCH_FUND), "funding is tried");
        assertEq(queue.oldestUnfundedEpochId(), epochId, "liquidity is short");

        vm.clearMockedCalls();
        vm.mockCall(
            address(params),
            abi.encodeCall(params.minRebalanceCooldown, ()),
            abi.encode(ROUTER_COOLDOWN)
        );
        assertEq(uint8(_keeperTick()), uint8(Op.EPOCH_FUND), "funding is tried again");
        _assertPaid(epochId, claimId);
    }
}
