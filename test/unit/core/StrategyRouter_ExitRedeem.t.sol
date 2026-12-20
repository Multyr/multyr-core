// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {StrategyRouter} from "../../../src/core/modules/StrategyRouter.sol";
import {IRouterExitRedeem} from "../../../src/interfaces/IRouterExitRedeem.sol";
import {IStrategyRouter} from "../../../src/interfaces/IStrategyRouter.sol";
import {RouterGuardFixture} from "../../helpers/RouterGuardFixture.sol";

/// @title StrategyRouter_ExitRedeem
/// @notice Runs the exit redeem inside the batch cooldown and against each check it shares with a batch.
contract StrategyRouter_ExitRedeem is RouterGuardFixture {
    function _exit(uint256 fromFirst, uint256 fromSecond, uint256 required)
        internal
        returns (uint256)
    {
        IStrategyRouter.Pull[] memory plan = _plan(fromFirst, fromSecond);
        vm.prank(address(core));
        return router.executeExitRedeem(plan, required);
    }

    function _expectExitRevert(bytes memory reason) internal {
        IStrategyRouter.Pull[] memory plan = _plan(100e6, 100e6);
        vm.prank(address(core));
        vm.expectRevert(reason);
        router.executeExitRedeem(plan, 1);
    }

    function testFuzz_exit_runsInsideTheCooldown(uint256 amount, uint256 elapsed) public {
        amount = bound(amount, 1, HELD);
        _exit(1e6, 0, 1e6);
        vm.warp(vm.getBlockTimestamp() + bound(elapsed, 0, COOLDOWN - 1));

        assertEq(_exit(0, amount, amount), amount);
        assertEq(router.lastBatchTimestamp(), vm.getBlockTimestamp(), "other batches wait again");
    }

    function test_exit_deliversEverythingItIsAskedFor_orReverts() public {
        first.setLossBps(10);
        IStrategyRouter.Pull[] memory plan = _plan(100e6, 0);
        vm.prank(address(core));
        vm.expectRevert(
            abi.encodeWithSelector(IRouterExitRedeem.ExitRedeemShort.selector, 100e6, 99_900_000)
        );
        router.executeExitRedeem(plan, 100e6);
        assertEq(router.lastBatchTimestamp(), 0, "no cooldown starts");

        assertEq(_exit(100e6, 0, 99_900_000), 99_900_000);
    }

    function test_exit_isOnlyForTheCore() public {
        IStrategyRouter.Pull[] memory plan = _plan(1, 1);
        vm.expectRevert(bytes("not-core"));
        router.executeExitRedeem(plan, 1);
    }

    function test_exit_keepsTheChecksOfABatch() public {
        params.setMaxActions(1);
        _expectExitRevert(abi.encodeWithSelector(StrategyRouter.TooManyActions.selector, 2, 1));
        params.setMaxActions(10);

        params.setBlocked(address(second), true);
        _expectExitRevert(
            abi.encodeWithSelector(StrategyRouter.AdapterNotAllowed.selector, address(second))
        );
        params.setBlocked(address(second), false);

        oracle.setFresh(false);
        _expectExitRevert(
            abi.encodeWithSelector(
                StrategyRouter.OracleDataStale.selector, address(oracle), 0, 3600
            )
        );
        oracle.setFresh(true);

        params.setOracle(address(0));
        _expectExitRevert(
            abi.encodeWithSelector(StrategyRouter.OracleNotConfigured.selector, address(usdc))
        );
    }

    function test_exit_keepsTheLossLimitsOfABatch() public {
        first.setLossBps(120);
        _expectExitRevert(
            abi.encodeWithSelector(
                StrategyRouter.AggregatedLossCapExceeded.selector, 200e6, 198_800_000, 60
            )
        );
        router.setLossCapPerStrategy(address(first), 10);
        _expectExitRevert(
            abi.encodeWithSelector(
                StrategyRouter.LossCapExceeded.selector, address(first), 100e6, 98_800_000, 120
            )
        );
    }

    function test_exit_keepsTheNavDeltaOfABatch() public {
        params.setMaxNavDelta(0);
        router.setLossCapBps(500);
        first.setLossBps(500);
        IStrategyRouter.Pull[] memory plan = _plan(HELD, 0);
        vm.prank(address(core));
        vm.expectRevert(abi.encodeWithSelector(StrategyRouter.NavDeltaExceeded.selector, 250, 0));
        router.executeExitRedeem(plan, 1);
    }
}
