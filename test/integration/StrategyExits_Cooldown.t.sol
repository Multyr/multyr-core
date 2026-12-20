// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EpochedQueueModule, EpochQueueStorage} from "../../src/core/modules/EpochedQueueModule.sol";
import {ERC4626Module} from "../../src/core/modules/ERC4626Module.sol";
import {StrategyRouter} from "../../src/core/modules/StrategyRouter.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {LossyStrategyStub} from "../helpers/RouterGuardStubs.sol";
import {TwoStrategyFixture} from "../helpers/TwoStrategyFixture.sol";

/// @title StrategyExits_Cooldown
/// @notice Funds an epoch and runs forceWithdraw right after another batch of the router.
contract StrategyExits_Cooldown is TwoStrategyFixture {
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

    function _recentBatch() internal {
        IStrategyRouter.Pull[] memory plan = _pull(address(strategy), 1e6);
        vm.prank(address(vault));
        router.executeRedeemBatch(plan);
        assertEq(router.lastBatchTimestamp(), vm.getBlockTimestamp(), "the cooldown is open");
    }

    function _pull(address strat, uint256 amount)
        internal
        pure
        returns (IStrategyRouter.Pull[] memory plan)
    {
        plan = new IStrategyRouter.Pull[](1);
        plan[0] = IStrategyRouter.Pull({strat: strat, amount: amount});
    }

    function _isFunded(uint256 epochId) internal view returns (bool) {
        return queue.epochData(epochId).state == EpochQueueStorage.EpochState.Funded;
    }

    function _forceWithdraw(uint256 assets, IStrategyRouter.Pull[] memory plan) internal {
        vm.prank(alice);
        ERC4626Module(address(vault)).forceWithdraw(assets, alice, alice, plan, type(uint256).max);
    }

    function testFuzz_fundEpoch_doesNotWaitForTheCooldown(uint256 shares, uint256 elapsed) public {
        uint256 epochId = _closedEpoch(bound(shares, 20_000e6, 900_000e6));
        _recentBatch();
        vm.warp(vm.getBlockTimestamp() + bound(elapsed, 0, ROUTER_COOLDOWN - 1));

        queue.fundEpoch(epochId);

        assertTrue(_isFunded(epochId), "the epoch is funded at once");
        assertGe(_hot(), queue.reservedForClaims(), "its claims are covered");
    }

    function test_fundEpoch_redeemsNothingItCannotComplete() public {
        uint256 epochId = _closedEpoch(800_000e6);
        router.toggle(address(target), false);
        _recentBatch();
        uint256 hotBefore = _hot();

        queue.fundEpoch(epochId);
        assertFalse(_isFunded(epochId));
        assertEq(_hot(), hotBefore, "an incomplete redeem waits for the cooldown");

        vm.warp(vm.getBlockTimestamp() + ROUTER_COOLDOWN);
        queue.fundEpoch(epochId);
        assertGt(_hot(), hotBefore, "and runs when the cooldown is over");
    }

    function testFuzz_forceWithdraw_doesNotWaitForTheCooldown(uint256 assets, uint256 elapsed)
        public
    {
        assets = bound(assets, 20_000e6, 500_000e6);
        _recentBatch();
        vm.warp(vm.getBlockTimestamp() + bound(elapsed, 0, ROUTER_COOLDOWN - 1));

        _forceWithdraw(assets, _pull(address(strategy), IN_STRATEGY - MOVE - 1e6));
        assertEq(usdc.balanceOf(alice), assets, "paid in full");
    }

    function test_forceWithdraw_insideTheCooldown_redeemsOnlyWhatItNeeds() public {
        _recentBatch();
        uint256 needed = 100_000e6 - _hot();
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](2);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: 150_000e6});
        plan[1] = IStrategyRouter.Pull({strat: address(target), amount: 50_000e6});
        uint256 heldBefore = _held(strategy);

        _forceWithdraw(100_000e6, plan);

        assertEq(heldBefore - _held(strategy), needed + needed / 200 + 1, "the need and its margin");
        assertEq(_held(target), MOVE, "the second leg is not needed");
    }

    function test_forceWithdraw_insideTheCooldown_usesEveryLegItNeeds() public {
        _recentBatch();
        uint256 heldBefore = _held(target);
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](2);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: 60_000e6});
        plan[1] = IStrategyRouter.Pull({strat: address(target), amount: 60_000e6});

        _forceWithdraw(100_000e6, plan);

        assertEq(usdc.balanceOf(alice), 100_000e6, "paid in full");
        assertLt(heldBefore - _held(target), 60_000e6, "the last leg is trimmed");
    }

    function test_forceWithdraw_insideTheCooldown_leavesTheReservedClaimsAlone() public {
        uint256 epochId = _closedEpoch(200_000e6);
        queue.fundEpoch(epochId);
        uint256 reserved = queue.reservedForClaims();
        assertEq(reserved, 200_000e6, "the claims of the epoch are reserved");

        _forceWithdraw(300_000e6, _pull(address(strategy), 350_000e6));

        assertEq(usdc.balanceOf(alice), 300_000e6, "paid in full");
        assertGe(_hot(), reserved, "the reserved claims are still covered");
    }

    function test_forceWithdraw_insideTheCooldown_neverAsksAStrategyForDust() public {
        _recentBatch();
        uint256 needed = 100_000e6 - _hot();
        router.setLossCapPerStrategy(address(target), 50);
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](2);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: needed + needed / 200});
        plan[1] = IStrategyRouter.Pull({strat: address(target), amount: 50_000e6});
        uint256 heldBefore = _held(target);

        _forceWithdraw(100_000e6, plan);

        assertEq(heldBefore - _held(target), 1e4, "the smallest ask, not the missing unit");
    }

    function test_forceWithdraw_insideTheCooldown_failsWhenTheStrategyIsIlliquid() public {
        _recentBatch();
        vm.mockCallRevert(
            address(strategy), abi.encodeWithSelector(strategy.withdraw.selector), "illiquid"
        );
        IStrategyRouter.Pull[] memory plan = _pull(address(strategy), 100_000e6);
        uint256 sharesBefore = vault.balanceOf(alice);

        vm.prank(alice);
        vm.expectRevert();
        ERC4626Module(address(vault))
            .forceWithdraw(100_000e6, alice, alice, plan, type(uint256).max);
        assertEq(vault.balanceOf(alice), sharesBefore, "no share is spent");
    }

    function test_aLossAboveTheCap_insideTheCooldown_stopsTheExit() public {
        uint256 epochId = _closedEpoch(200_000e6);
        _recentBatch();
        vm.etch(address(strategy), address(new LossyStrategyStub(address(usdc))).code);
        LossyStrategyStub(address(strategy)).setLossUnits(0);
        LossyStrategyStub(address(strategy)).setLossBps(60);
        router.toggle(address(target), false);
        uint256 hotBefore = _hot();

        queue.fundEpoch(epochId);
        assertFalse(_isFunded(epochId), "the epoch waits");
        assertEq(_hot(), hotBefore, "nothing is redeemed");

        IStrategyRouter.Pull[] memory plan = _pull(address(strategy), 350_000e6);
        vm.prank(alice);
        vm.expectPartialRevert(StrategyRouter.AggregatedLossCapExceeded.selector);
        ERC4626Module(address(vault))
            .forceWithdraw(300_000e6, alice, alice, plan, type(uint256).max);
    }
}
