// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Op} from "../../src/automation/VaultUpkeep.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {VaultUpkeepFixture} from "../helpers/VaultUpkeepFixture.sol";

/// @title VaultUpkeep_RealizeCooldown
/// @notice Runs the keeper while the router's batch cooldown is open.
contract VaultUpkeep_RealizeCooldown is VaultUpkeepFixture {
    function _startCooldown() internal {
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](1);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: 1e6});
        vm.prank(address(vault));
        router.executeRedeemBatch(plan);
        assertEq(router.lastBatchTimestamp(), vm.getBlockTimestamp(), "a batch opens the cooldown");
    }

    function test_keeper_neverFailsARealizeDuringTheCooldown() public {
        _startCooldown();
        uint256 cooldownEnd = vm.getBlockTimestamp() + ROUTER_COOLDOWN;

        while (vm.getBlockTimestamp() + KEEPER_PERIOD < cooldownEnd) {
            Op op = _keeperTick();
            assertTrue(op != Op.REALIZE, "realize proposed inside the cooldown");
            assertEq(upkeep.consecutiveFailures(), 0, "no failure inside the cooldown");
        }

        while (usdc.balanceOf(address(vault)) < OPS_TARGET) {
            assertLe(
                vm.getBlockTimestamp(),
                cooldownEnd + 2 * KEEPER_PERIOD,
                "realize must follow the cooldown"
            );
            _keeperTick();
        }
        assertEq(upkeep.consecutiveFailures(), 0, "realize succeeds once the cooldown is over");
        assertGt(upkeep.lastRealizeTs(), 0, "the upkeep ran the realize");
    }

    function testFuzz_starvedRealize_waitsForTheWholeCooldown(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, ROUTER_COOLDOWN - 1);
        _startCooldown();
        vm.warp(vm.getBlockTimestamp() + elapsed);
        buffer.refreshWarmNav();

        (Op op,) = _proposed();
        assertEq(uint8(op), uint8(Op.NONE), "nothing to do until the cooldown ends");
    }

    function testFuzz_realizeProposedAfterTheCooldown_succeeds(uint256 elapsed) public {
        elapsed = bound(elapsed, ROUTER_COOLDOWN, 30 days);
        _startCooldown();
        vm.warp(vm.getBlockTimestamp() + elapsed);
        buffer.refreshWarmNav();

        (Op op, bytes memory data) = _proposed();
        assertEq(uint8(op), uint8(Op.REALIZE), "realize proposed once the cooldown is over");
        upkeep.performUpkeep(data);
        assertEq(upkeep.consecutiveFailures(), 0);
        assertEq(usdc.balanceOf(address(vault)), OPS_TARGET, "the ops reserve is back at target");
    }

    function test_batchLandingBeforeTheRealize_isNotAFailure() public {
        _startCooldown();
        vm.warp(vm.getBlockTimestamp() + ROUTER_COOLDOWN);
        buffer.refreshWarmNav();
        (Op op, bytes memory data) = _proposed();
        assertEq(uint8(op), uint8(Op.REALIZE));

        _startCooldown();
        upkeep.performUpkeep(data);

        assertEq(upkeep.lastRealizeTs(), 0, "the realize did not run");
        assertEq(upkeep.consecutiveFailures(), 0, "a cooldown revert is not a failure");
        assertEq(upkeep.failureCountByOp(Op.REALIZE), 1, "still counted");
    }
}
