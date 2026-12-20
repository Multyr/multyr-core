// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EpochedQueueModule, EpochQueueStorage} from "../../src/core/modules/EpochedQueueModule.sol";
import {ERC4626Module} from "../../src/core/modules/ERC4626Module.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {TwoStrategyFixture} from "../helpers/TwoStrategyFixture.sol";

/// @title StrategyExits_Baseline
/// @notice Pins how epoch funding and forceWithdraw redeem from the strategies when no batch is recent.
contract StrategyExits_Baseline is TwoStrategyFixture {
    EpochedQueueModule internal queue;

    function setUp() public override {
        super.setUp();
        queue = EpochedQueueModule(address(vault));
        vault.setModule(ERC4626Module.forceWithdraw.selector, address(vault.erc4626Module()), 0);
        vm.prank(address(strategy));
        usdc.transfer(address(target), MOVE);
    }

    function _closedEpoch(uint256 shares) internal returns (uint256 epochId) {
        vm.prank(alice);
        (epochId,) = queue.requestEpochWithdrawal(shares);
        vm.warp(vm.getBlockTimestamp() + 7 days);
        buffer.refreshWarmNav();
        queue.closeCurrentEpoch();
    }

    function test_fundEpoch_redeemsTheDeficit() public {
        uint256 epochId = _closedEpoch(200_000e6);
        queue.fundEpoch(epochId);
        assertTrue(queue.epochData(epochId).state == EpochQueueStorage.EpochState.Funded);
        assertEq(router.lastBatchTimestamp(), vm.getBlockTimestamp(), "it opens the cooldown");
    }

    function test_fundEpoch_keepsAPartialRedeem() public {
        uint256 epochId = _closedEpoch(200_000e6);
        uint256 hotBefore = _hot();
        vm.prank(address(strategy));
        usdc.transfer(address(target), IN_STRATEGY - MOVE - 50_000e6);
        router.toggle(address(target), false);

        queue.fundEpoch(epochId);
        assertTrue(queue.epochData(epochId).state == EpochQueueStorage.EpochState.Closed);
        assertEq(_hot() - hotBefore, 50_000e6, "what could be redeemed stays in the vault");
    }

    function test_forceWithdraw_executesTheWholePlan() public {
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](2);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: 150_000e6});
        plan[1] = IStrategyRouter.Pull({strat: address(target), amount: 50_000e6});
        uint256 hotBefore = _hot();

        vm.prank(alice);
        ERC4626Module(address(vault))
            .forceWithdraw(100_000e6, alice, alice, plan, type(uint256).max);
        assertEq(usdc.balanceOf(alice), 100_000e6, "paid in full");
        assertEq(_hot(), hotBefore + 100_000e6, "the rest of the plan stays in the vault");
        assertEq(_held(target), MOVE - 50_000e6, "every leg ran");
    }
}
