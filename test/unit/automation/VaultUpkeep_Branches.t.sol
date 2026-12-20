// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {VaultUpkeep, Op} from "../../../src/automation/VaultUpkeep.sol";
import {StrategyRouter} from "../../../src/core/modules/StrategyRouter.sol";
import {
    UpkeepCoreStub,
    UpkeepBufferStub,
    UpkeepRouterStub,
    UpkeepConfigStub
} from "../../helpers/VaultUpkeepStubs.sol";

/// @title VaultUpkeep_Branches
/// @notice Pins the operation order, the DEPLOY/REALIZE fairness and the failure backoff of VaultUpkeep.
contract VaultUpkeep_Branches is Test {
    uint256 internal constant ROUTER_COOLDOWN = 3600;
    uint256 internal constant GAP = 5e6;
    uint256 internal constant START = 1_800_000_000;

    UpkeepCoreStub internal core;
    UpkeepBufferStub internal buffer;
    UpkeepRouterStub internal router;
    UpkeepConfigStub internal config;
    VaultUpkeep internal upkeep;

    function setUp() public {
        vm.warp(START);
        core = new UpkeepCoreStub();
        buffer = new UpkeepBufferStub();
        router = new UpkeepRouterStub();
        config = new UpkeepConfigStub(ROUTER_COOLDOWN);
        upkeep = new VaultUpkeep(
            address(core),
            address(buffer),
            address(router),
            address(config),
            type(uint256).max,
            type(uint256).max,
            10,
            10_000
        );
    }

    function _proposed() internal view returns (Op op, uint256 arg) {
        (bool needed, bytes memory data) = upkeep.checkUpkeep("");
        if (!needed) return (Op.NONE, 0);
        return abi.decode(data, (Op, uint256));
    }

    function _assertProposed(Op expected, string memory reason) internal view {
        (Op op,) = _proposed();
        assertEq(uint8(op), uint8(expected), reason);
    }

    function _perform(Op op) internal {
        upkeep.performUpkeep(abi.encode(op, uint256(0)));
    }

    function test_priorityOrder_fromEpochFundToRealize() public {
        core.setEpochs(1, 2);
        core.setCanClose(true, 1);
        core.setPendingExits(1);
        core.setCanCrystallize(true);
        buffer.setCanRebalance(true);
        core.setCanRebalanceStrategies(true);
        core.setCanDeploy(true);

        _assertProposed(Op.EPOCH_FUND, "funding an epoch comes first");
        core.setEpochs(2, 2);
        _assertProposed(Op.EPOCH_CLOSE, "then closing the epoch");
        core.setCanClose(false, 0);
        _assertProposed(Op.RECONCILE, "then pending exits");
        core.setPendingExits(0);
        _assertProposed(Op.CRYSTALLIZE, "then crystallize");
        core.setCanCrystallize(false);
        _assertProposed(Op.REBALANCE, "then the buffer");
        buffer.setCanRebalance(false);
        _assertProposed(Op.STRATEGY_REBALANCE, "then the strategies");
        core.setCanRebalanceStrategies(false);
        _assertProposed(Op.DEPLOY, "then deploy");
        core.setCanDeploy(false);
        core.setGap(GAP);
        _assertProposed(Op.REALIZE, "then realize");
        core.setGap(0);
        _assertProposed(Op.NONE, "then nothing");
    }

    function test_operationsAboveTheStrategies_ignoreTheRouterCooldown() public {
        router.setLastBatchTimestamp(uint64(START));

        core.setEpochs(1, 2);
        _assertProposed(Op.EPOCH_FUND, "epoch fund inside the cooldown");
        core.setEpochs(2, 2);
        core.setCanClose(true, 1);
        _assertProposed(Op.EPOCH_CLOSE, "epoch close inside the cooldown");
        core.setCanClose(false, 0);
        core.setPendingExits(1);
        _assertProposed(Op.RECONCILE, "reconcile inside the cooldown");
        core.setPendingExits(0);
        core.setCanCrystallize(true);
        _assertProposed(Op.CRYSTALLIZE, "crystallize inside the cooldown");
        core.setCanCrystallize(false);
        buffer.setCanRebalance(true);
        _assertProposed(Op.REBALANCE, "buffer rebalance inside the cooldown");
        buffer.setCanRebalance(false);
    }

    function test_strategyRebalance_waitsForTheRouterCooldown() public {
        core.setCanRebalanceStrategies(true);
        router.setLastBatchTimestamp(uint64(START));

        vm.warp(START + ROUTER_COOLDOWN - 1);
        _assertProposed(Op.NONE, "no rebalance one second before the cooldown ends");
        vm.warp(START + ROUTER_COOLDOWN);
        _assertProposed(Op.STRATEGY_REBALANCE, "rebalance when the cooldown ends");
    }

    function test_strategyRebalanceFailure_onTheRouterCooldown_isNotCounted() public {
        core.setRebalanceRevert(
            abi.encodeWithSelector(StrategyRouter.CooldownNotMet.selector, 60, ROUTER_COOLDOWN)
        );
        _perform(Op.STRATEGY_REBALANCE);
        assertEq(upkeep.consecutiveFailures(), 0, "the cooldown ends by itself");
        assertEq(upkeep.failureCountByOp(Op.STRATEGY_REBALANCE), 1, "still recorded");
        assertEq(upkeep.lastStrategyRebalanceTs(), 0, "the rebalance did not run");
    }

    function test_strategyRebalanceFailure_countsTowardsTheBackoff() public {
        core.setRebalanceRevert(
            abi.encodeWithSelector(StrategyRouter.NavDeltaExceeded.selector, 600, 500)
        );
        _perform(Op.STRATEGY_REBALANCE);
        assertEq(upkeep.consecutiveFailures(), 1);
    }

    function test_reconcileBacklogAboveThreshold_precedesEpochFund() public {
        core.setEpochs(1, 2);
        core.setPendingExits(upkeep.reconcileHighThreshold() + 1);
        _assertProposed(Op.RECONCILE, "a large backlog jumps the queue");
    }

    function test_deploy_waitsForTheRouterCooldown() public {
        core.setCanDeploy(true);
        router.setLastBatchTimestamp(uint64(START));

        vm.warp(START + ROUTER_COOLDOWN - 1);
        _assertProposed(Op.NONE, "no deploy one second before the cooldown ends");
        vm.warp(START + ROUTER_COOLDOWN);
        _assertProposed(Op.DEPLOY, "deploy when the cooldown ends");
    }

    function test_starvedRealize_precedesDeploy_outsideTheCooldown() public {
        core.setCanDeploy(true);
        core.setGap(GAP);
        (Op op, uint256 arg) = _proposed();
        assertEq(uint8(op), uint8(Op.REALIZE), "a starved realize runs before deploy");
        assertEq(arg, GAP, "realize asks for the gap");
    }

    function test_deployAndRealize_alternate_whenNeitherIsStarved() public {
        core.setCanDeploy(true);
        core.setGap(GAP);
        _perform(Op.DEPLOY);
        _perform(Op.REALIZE);

        vm.warp(vm.getBlockTimestamp() + upkeep.deployRealizeCooldown());
        _assertProposed(Op.DEPLOY, "deploy goes first after a realize");

        _perform(Op.REALIZE);
        _perform(Op.DEPLOY);
        vm.warp(vm.getBlockTimestamp() + upkeep.deployRealizeCooldown());
        _assertProposed(Op.REALIZE, "realize goes first after a deploy");
    }

    function test_realize_ignoresAGapUnderTheFloor() public {
        core.setGap(9_999);
        _assertProposed(Op.NONE, "a gap under the floor is not worth a transaction");
    }

    function test_threeFailures_startTheBackoff() public {
        core.setCanCrystallize(true);
        core.setDeployRevert(abi.encodeWithSignature("Error(string)", "deploy failed"));
        _perform(Op.DEPLOY);
        _perform(Op.DEPLOY);
        assertEq(upkeep.consecutiveFailures(), 2);
        _assertProposed(Op.CRYSTALLIZE, "two failures leave the upkeep running");

        _perform(Op.DEPLOY);
        assertEq(upkeep.consecutiveFailures(), 3);
        _assertProposed(Op.NONE, "the third failure starts the backoff");

        vm.warp(START + upkeep.failureBackoffSeconds() - 1);
        _assertProposed(Op.NONE, "still waiting one second before the backoff ends");
        vm.warp(START + upkeep.failureBackoffSeconds());
        _assertProposed(Op.CRYSTALLIZE, "released when the backoff ends");
    }

    function test_realizeFailure_countsTowardsTheBackoff() public {
        core.setRealizeRevert(
            abi.encodeWithSelector(StrategyRouter.NavDeltaExceeded.selector, 600, 500)
        );
        _perform(Op.REALIZE);
        assertEq(upkeep.consecutiveFailures(), 1);
        assertEq(upkeep.failureCountByOp(Op.REALIZE), 1);
        assertEq(upkeep.lastRealizeTs(), 0, "a failed realize does not restart its clock");
    }

    function test_realizeFailureWithoutReason_countsTowardsTheBackoff() public {
        core.setRealizeRevert("");
        core.setRealizeReverts(true);
        _perform(Op.REALIZE);
        assertEq(upkeep.consecutiveFailures(), 1);
    }

    function test_deployFailure_countsTowardsTheBackoff_evenOnTheRouterCooldown() public {
        core.setDeployRevert(
            abi.encodeWithSelector(StrategyRouter.CooldownNotMet.selector, 60, ROUTER_COOLDOWN)
        );
        _perform(Op.DEPLOY);
        assertEq(upkeep.consecutiveFailures(), 1);
        assertEq(upkeep.failureCountByOp(Op.DEPLOY), 1);
    }

    function test_success_clearsTheFailures() public {
        core.setDeployRevert(abi.encodeWithSignature("Error(string)", "deploy failed"));
        _perform(Op.DEPLOY);
        _perform(Op.DEPLOY);
        _perform(Op.REALIZE);
        assertEq(upkeep.consecutiveFailures(), 0);
        assertEq(upkeep.lastRealizeTs(), START);
        assertEq(upkeep.lastAction(), 2);
    }

    function _failDeploys(uint256 count) internal {
        core.setDeployRevert(abi.encodeWithSignature("Error(string)", "deploy failed"));
        for (uint256 i; i < count; ++i) {
            _perform(Op.DEPLOY);
        }
    }

    function test_backoff_appliesToEverythingButEpochFundAndClose() public {
        core.setEpochs(1, 2);
        core.setCanClose(true, 1);
        core.setPendingExits(upkeep.reconcileHighThreshold() + 1);
        core.setCanCrystallize(true);
        buffer.setCanRebalance(true);
        core.setCanRebalanceStrategies(true);
        _failDeploys(upkeep.failureThreshold());

        _assertProposed(Op.EPOCH_FUND, "funding runs during the backoff");
        core.setEpochs(2, 2);
        _assertProposed(Op.EPOCH_CLOSE, "closing runs during the backoff");
        core.setCanClose(false, 0);
        _assertProposed(Op.NONE, "everything else waits");

        vm.warp(START + upkeep.failureBackoffSeconds());
        _assertProposed(Op.RECONCILE, "and resumes when the backoff ends");
    }

    function testFuzz_epochOps_doNotDependOnTheFailures(
        uint256 failures,
        uint256 elapsed,
        bool awaitingFunding,
        uint256 claims
    ) public {
        _failDeploys(bound(failures, 0, 300));
        vm.warp(START + bound(elapsed, 0, 2 days));
        core.setEpochs(awaitingFunding ? 1 : 2, 2);
        core.setCanClose(true, bound(claims, 1, 1000));

        _assertProposed(awaitingFunding ? Op.EPOCH_FUND : Op.EPOCH_CLOSE, "epoch work comes first");
    }

    function test_failureCount_stopsAtItsMaximum() public {
        _failDeploys(uint256(type(uint8).max) + 5);
        assertEq(upkeep.consecutiveFailures(), type(uint8).max);
        _perform(Op.REALIZE);
        assertEq(upkeep.consecutiveFailures(), 0, "a success still clears it");
    }

    function test_stalledEpochFund_comesRightAfterTheBufferRebalance() public {
        core.setEpochs(1, 2);
        core.setCanClose(true, 1);
        core.setPendingExits(1);
        core.setCanCrystallize(true);
        buffer.setCanRebalance(true);
        core.setCanRebalanceStrategies(true);
        core.setCanDeploy(true);
        core.setGap(GAP);
        upkeep.performUpkeep(abi.encode(Op.EPOCH_FUND, uint256(1)));
        assertEq(upkeep.epochFundStallCount(), 1);

        _assertProposed(Op.EPOCH_CLOSE, "the next epoch can close");
        core.setCanClose(false, 0);
        _assertProposed(Op.RECONCILE, "then pending exits");
        core.setPendingExits(0);
        _assertProposed(Op.CRYSTALLIZE, "then crystallize");
        core.setCanCrystallize(false);
        _assertProposed(Op.REBALANCE, "then the buffer");
        buffer.setCanRebalance(false);
        _assertProposed(Op.EPOCH_FUND, "then funding, before the strategies, deploy and realize");
        _failDeploys(upkeep.failureThreshold());
        _assertProposed(Op.EPOCH_FUND, "also during the backoff");
    }
}
