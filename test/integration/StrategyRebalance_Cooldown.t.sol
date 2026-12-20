// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Op} from "../../src/automation/VaultUpkeep.sol";
import {AllocationTypes} from "../../src/interfaces/IAllocationTypes.sol";
import {IExecutionMemory} from "../../src/interfaces/IExecutionMemory.sol";
import {IRouterRebalanceGuard} from "../../src/interfaces/IRouterRebalanceGuard.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {LossyStrategyStub} from "../helpers/RouterGuardStubs.sol";
import {TwoStrategyFixture} from "../helpers/TwoStrategyFixture.sol";

/// @title StrategyRebalance_Cooldown
/// @notice Rebalances two strategies through the real router with its batch cooldown on and the ops reserve
///         short of its target.
contract StrategyRebalance_Cooldown is TwoStrategyFixture {
    function _rebalance() internal returns (uint256 hotBefore) {
        hotBefore = _hot();
        assertLt(hotBefore, OPS_TARGET, "the ops reserve is short");
        _liquidity().rebalanceStrategies();
    }

    function _assertMoved(uint256 amount, uint256 hotBefore) internal view {
        assertEq(_held(strategy), IN_STRATEGY - amount, "withdrawn from the first strategy");
        assertEq(_held(target), amount, "delivered to the second strategy");
        assertEq(_hot(), hotBefore, "the vault's own cash does not change");
    }

    function test_scorerRebalance_movesTheCapital() public {
        _scorerAsks(MOVE);
        uint256 hotBefore = _rebalance();
        _assertMoved(MOVE, hotBefore);
    }

    function test_policyRebalance_movesTheCapital() public {
        _policyAsks(MOVE);
        uint256 hotBefore = _rebalance();
        _assertMoved(MOVE, hotBefore);
    }

    function test_rebalance_doesNotNeedASurplus() public {
        _setCooldown(0);
        _policyAsks(MOVE);
        uint256 hotBefore = _rebalance();
        _assertMoved(MOVE, hotBefore);
    }

    function test_rebalance_respectsTheTargetCap() public {
        router.setMaxStrategyBps(address(target), 1_000);
        uint256 cap = vault.grossAssets() / 10;
        _scorerAsks(MOVE);
        uint256 snapshot = vm.snapshotState();

        uint256 hotBefore = _rebalance();
        _assertMoved(cap, hotBefore);

        vm.revertToState(snapshot);
        _policyAsks(MOVE);
        hotBefore = _rebalance();
        _assertMoved(cap, hotBefore);
    }

    function test_rebalance_sharesTheCapBetweenTwoEntriesOfTheSameTarget() public {
        router.setMaxStrategyBps(address(target), 1_000);
        uint256 cap = vault.grossAssets() / 10;
        AllocationTypes.RebalancePlan memory plan = _movePlan(MOVE);
        address[] memory strategies = new address[](3);
        strategies[0] = address(strategy);
        strategies[1] = address(target);
        strategies[2] = address(target);
        plan.strategies = strategies;
        plan.withdrawAmounts = new uint256[](3);
        plan.withdrawAmounts[0] = MOVE;
        plan.depositAmounts = new uint256[](3);
        plan.depositAmounts[1] = cap * 3 / 4;
        plan.depositAmounts[2] = MOVE - cap * 3 / 4;
        _policyAnswers(plan);

        _rebalance();
        assertEq(_held(target), cap, "the two entries share one cap");
    }

    function test_rebalance_leavesTheCapitalInPlace_whenTheTargetIsPaused() public {
        vm.mockCall(address(target), abi.encodeWithSignature("paused()"), abi.encode(true));
        uint64 lastBatch = router.lastBatchTimestamp();
        _scorerAsks(MOVE);
        uint256 hotBefore = _rebalance();
        _assertMoved(0, hotBefore);

        _policyAsks(MOVE);
        hotBefore = _rebalance();
        _assertMoved(0, hotBefore);
        assertEq(router.lastBatchTimestamp(), lastBatch, "no batch runs");
    }

    function test_safetyRebalance_leavesTheSource_whenTheTargetIsPaused() public {
        vm.mockCall(address(target), abi.encodeWithSignature("paused()"), abi.encode(true));
        AllocationTypes.RebalancePlan memory plan = _movePlan(MOVE);
        plan.isSafetyPlan = true;
        _policyAnswers(plan);

        uint256 hotBefore = _rebalance();
        assertEq(_held(strategy), IN_STRATEGY - MOVE, "withdrawn in full");
        assertEq(_held(target), 0);
        assertEq(_hot(), hotBefore + MOVE, "it waits in the vault");
    }

    function test_rebalance_keepsAWithdrawalMeantForTheVault() public {
        router.setMaxStrategyBps(address(target), 1_000);
        uint256 cap = vault.grossAssets() / 10;
        AllocationTypes.RebalancePlan memory plan = _movePlan(MOVE);
        plan.withdrawAmounts[0] = MOVE + 50_000e6;
        _policyAnswers(plan);

        uint256 hotBefore = _rebalance();
        assertEq(_held(target), cap);
        assertEq(_hot(), hotBefore + 50_000e6, "only the undeliverable part stays in the source");
    }

    function test_rebalance_withdrawsInFull_whenTheTargetCanTakeIt() public {
        router.setMaxStrategyBps(address(target), 4_500);
        AllocationTypes.RebalancePlan memory plan = _movePlan(MOVE);
        plan.depositAmounts[1] = MOVE + 100_000e6;
        _policyAnswers(plan);

        uint256 hotBefore = _rebalance();
        _assertMoved(MOVE, hotBefore);
    }

    function test_rebalance_cutToTheCap_isNotRecordedAsSlippage() public {
        router.setMaxStrategyBps(address(target), 1_000);
        address executionMemory = makeAddr("executionMemory");
        vm.etch(executionMemory, hex"00");
        _policyAsks(MOVE);
        vault.setRebalanceModulesUnsafe(policy, guard, executionMemory);
        bytes memory recorded = abi.encodeCall(
            IExecutionMemory.recordExecution, (address(target), 100_000e12, 0, 0, true)
        );
        vm.mockCall(executionMemory, recorded, "");

        vm.expectCall(executionMemory, recorded);
        _rebalance();
    }

    function test_rebalance_dropsAWithdrawalCutToDust() public {
        router.setMaxStrategyBps(address(target), 1);
        uint256 cap = vault.grossAssets() / 10_000;
        vm.prank(address(strategy));
        usdc.transfer(address(target), cap - 5_000);
        uint64 lastBatch = router.lastBatchTimestamp();
        _policyAsks(MOVE);

        _rebalance();
        assertEq(_held(target), cap - 5_000);
        assertEq(router.lastBatchTimestamp(), lastBatch, "no batch runs for dust");
    }

    function test_rebalance_thatMovesNothing_leavesTheGuardAndTheMemoryAlone() public {
        router.setMaxStrategyBps(address(target), 1);
        uint256 cap = vault.grossAssets() / 10_000;
        vm.prank(address(strategy));
        usdc.transfer(address(target), cap - 5_000);
        address executionMemory = makeAddr("executionMemory");
        vm.etch(executionMemory, hex"00");
        _policyAsks(MOVE);
        vault.setRebalanceModulesUnsafe(policy, guard, executionMemory);

        vm.expectCall(
            executionMemory, abi.encodeWithSelector(IExecutionMemory.recordExecution.selector), 0
        );
        vm.expectCall(
            guard, abi.encodeWithSelector(IRouterRebalanceGuard.consumeBudget.selector), 0
        );
        _rebalance();
    }

    function test_rebalance_sendsNoMoreThanItWithdrew() public {
        vm.etch(address(strategy), address(new LossyStrategyStub(address(usdc))).code);
        LossyStrategyStub(address(strategy)).setLossUnits(0);
        LossyStrategyStub(address(strategy)).setLossBps(40);
        _policyAsks(MOVE);
        uint256 hotBefore = _rebalance();
        assertEq(_held(target), MOVE - MOVE * 40 / 10_000, "what the first strategy returned");
        assertEq(_hot(), hotBefore, "the vault's own cash is not used");
    }

    function test_rebalance_staysWithinTheBatchCooldown() public {
        _policyAsks(MOVE / 4);
        _liquidity().rebalanceStrategies();
        vm.expectRevert(
            abi.encodeWithSignature("CooldownNotMet(uint256,uint256)", 0, ROUTER_COOLDOWN)
        );
        _liquidity().rebalanceStrategies();
    }

    function testFuzz_rebalance_conservesTheAssets(
        uint256 asked,
        uint256 reserve,
        uint16 capBps,
        bool throughPolicy
    ) public {
        asked = bound(asked, 1, IN_STRATEGY);
        usdc._mint(address(vault), bound(reserve, 0, 2 * OPS_TARGET));
        capBps = uint16(bound(capBps, 1, 10_000));
        router.setMaxStrategyBps(address(target), capBps);
        if (throughPolicy) _policyAsks(asked);
        else _scorerAsks(asked);
        uint256 gross = vault.grossAssets();
        uint256 hotBefore = _hot();

        _liquidity().rebalanceStrategies();

        uint256 cap = gross * capBps / 10_000;
        assertEq(vault.grossAssets(), gross, "nothing is lost");
        assertEq(_hot(), hotBefore, "everything withdrawn is delivered");
        if (asked <= cap) {
            assertEq(_held(target), asked, "the move is the one asked for");
        } else {
            assertApproxEqAbs(_held(target), cap, 1e4, "up to the cap");
            assertLe(_held(target), cap, "the cap holds");
        }
    }

    function test_keeper_rebalancesOnceTheCooldownEnds() public {
        vm.warp(vm.getBlockTimestamp() + upkeep.strategyRebalanceCooldown());
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](1);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: 1e6});
        vm.prank(address(vault));
        router.executeRedeemBatch(plan);
        uint256 cooldownEnd = vm.getBlockTimestamp() + ROUTER_COOLDOWN;
        _policyAsks(MOVE);

        while (vm.getBlockTimestamp() + KEEPER_PERIOD < cooldownEnd) {
            assertTrue(_keeperTick() != Op.STRATEGY_REBALANCE, "proposed inside the cooldown");
            assertEq(upkeep.consecutiveFailures(), 0, "no failure inside the cooldown");
        }
        while (_held(target) == 0) {
            assertLe(vm.getBlockTimestamp(), cooldownEnd + 2 * KEEPER_PERIOD, "no rebalance");
            _keeperTick();
        }
        assertEq(upkeep.consecutiveFailures(), 0);
        assertEq(_held(target), MOVE);
    }
}
