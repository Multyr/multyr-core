// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EpochedQueueModule} from "../../src/core/modules/EpochedQueueModule.sol";
import {LiquidityOpsModule} from "../../src/core/modules/LiquidityOpsModule.sol";
import {AllocationTypes} from "../../src/interfaces/IAllocationTypes.sol";
import {IRouterAllocationPolicy} from "../../src/interfaces/IRouterAllocationPolicy.sol";
import {IRouterRebalanceGuard} from "../../src/interfaces/IRouterRebalanceGuard.sol";
import {IStrategyScorer} from "../../src/interfaces/IStrategyScorer.sol";
import {MockStrategy} from "../integration/CoreVault_KeeperRouting.t.sol";
import {VaultUpkeepFixture} from "./VaultUpkeepFixture.sol";

/// @title TwoStrategyFixture
/// @notice Adds an empty second strategy to the upkeep fixture and lets a test ask for a move from the
///         first one to it, through the scorer or through the policy and guard.
abstract contract TwoStrategyFixture is VaultUpkeepFixture {
    uint256 internal constant MOVE = 400_000e6;

    MockStrategy internal target;
    address internal scorer = makeAddr("scorer");
    address internal policy = makeAddr("policy");
    address internal guard = makeAddr("guard");

    function setUp() public virtual override {
        super.setUp();
        target = new MockStrategy(address(usdc), "Target");
        router.proposeStrategyAllowlist(address(target));
        vm.warp(vm.getBlockTimestamp() + router.strategyAllowlistDelay());
        router.executeStrategyAllowlist(address(target));
        router.register(address(target), 1, 0);
        buffer.refreshWarmNav();
        EpochedQueueModule(address(vault)).endEpochCrystallize();
    }

    function _liquidity() internal view returns (LiquidityOpsModule) {
        return LiquidityOpsModule(address(vault));
    }

    function _scorerAsks(uint256 toTarget) internal {
        vm.etch(scorer, hex"00");
        router.setScorer(scorer);
        uint256[] memory targets = new uint256[](2);
        targets[0] = IN_STRATEGY - toTarget;
        targets[1] = toTarget;
        vm.mockCall(
            scorer,
            abi.encodeWithSelector(IStrategyScorer.computeAllocations.selector),
            abi.encode(targets)
        );
        vm.mockCall(
            scorer,
            abi.encodeWithSelector(IStrategyScorer.shouldRebalance.selector),
            abi.encode(true)
        );
    }

    function _policyAsks(uint256 toTarget) internal {
        _policyAnswers(_movePlan(toTarget));
    }

    function _movePlan(uint256 toTarget)
        internal
        view
        returns (AllocationTypes.RebalancePlan memory plan)
    {
        plan.strategies = new address[](2);
        plan.strategies[0] = address(strategy);
        plan.strategies[1] = address(target);
        plan.withdrawAmounts = new uint256[](2);
        plan.withdrawAmounts[0] = toTarget;
        plan.depositAmounts = new uint256[](2);
        plan.depositAmounts[1] = toTarget;
        plan.totalMoveUsd = toTarget;
        plan.driftBps = 4_000;
    }

    function _policyAnswers(AllocationTypes.RebalancePlan memory plan) internal {
        vm.etch(policy, hex"00");
        vm.etch(guard, hex"00");
        AllocationTypes.PlanEvaluation memory evaluation;
        evaluation.proceed = true;
        evaluation.allowedMoveBps = 4_000;

        vm.mockCall(
            policy,
            abi.encodeWithSelector(IRouterAllocationPolicy.buildRebalancePlan.selector),
            abi.encode(plan)
        );
        vm.mockCall(
            guard,
            abi.encodeWithSelector(IRouterRebalanceGuard.evaluatePlan.selector),
            abi.encode(evaluation)
        );
        vm.mockCall(
            guard,
            abi.encodeWithSelector(IRouterRebalanceGuard.currentRegime.selector),
            abi.encode(uint8(0))
        );
        vm.mockCall(guard, abi.encodeWithSelector(IRouterRebalanceGuard.consumeBudget.selector), "");
        vault.setRebalanceModulesUnsafe(policy, guard, address(0));
    }

    function _setCooldown(uint256 seconds_) internal {
        vm.mockCall(
            address(params), abi.encodeCall(params.minRebalanceCooldown, ()), abi.encode(seconds_)
        );
    }

    function _fillReserve() internal {
        usdc._mint(address(vault), 2 * OPS_TARGET);
    }

    function _hot() internal view returns (uint256) {
        return usdc.balanceOf(address(vault));
    }

    function _held(MockStrategy strat) internal view returns (uint256) {
        return usdc.balanceOf(address(strat));
    }
}
