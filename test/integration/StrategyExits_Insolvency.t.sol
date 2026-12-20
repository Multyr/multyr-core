// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Op} from "../../src/automation/VaultUpkeep.sol";
import {EpochedQueueModule, EpochQueueStorage} from "../../src/core/modules/EpochedQueueModule.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {LossyStrategyStub} from "../helpers/RouterGuardStubs.sol";
import {VaultUpkeepFixture} from "../helpers/VaultUpkeepFixture.sol";
import {WarmAdapterStub} from "../helpers/WarmAdapterStub.sol";

/// @title StrategyExits_Insolvency
/// @notice Funds an epoch owed more than the vault holds, right after another batch, from a strategy that
///         rounds its withdrawals down.
contract StrategyExits_Insolvency is VaultUpkeepFixture {
    EpochedQueueModule internal queue;
    uint256 internal epochId;

    function setUp() public override {
        super.setUp();
        queue = EpochedQueueModule(address(vault));
        uint256 shares = vault.balanceOf(alice);
        vm.prank(alice);
        (epochId,) = queue.requestEpochWithdrawal(shares);
        vm.warp(vm.getBlockTimestamp() + 7 days);
        queue.closeCurrentEpoch();

        vm.prank(address(strategy));
        usdc.transfer(address(0xdead), IN_STRATEGY / 10);
        buffer.refreshWarmNav();
        assertLt(vault.grossAssets(), vault.totalOwed(), "the vault owes more than it holds");

        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](1);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: 1e6});
        vm.prank(address(vault));
        router.executeRedeemBatch(plan);
        vm.etch(address(strategy), address(new LossyStrategyStub(address(usdc))).code);
        LossyStrategyStub(address(strategy)).setLossBps(0);
    }

    function _roundDownBy(uint256 units) internal {
        LossyStrategyStub(address(strategy)).setLossUnits(units);
    }

    function _assertFundedWithEverything() internal view {
        EpochQueueStorage.EpochData memory epoch = queue.epochData(epochId);
        assertTrue(epoch.state == EpochQueueStorage.EpochState.Funded, "funded at once");
        assertEq(epoch.reservedRemaining, vault.grossAssets(), "with everything there is");
    }

    function _assertRefused(uint256 hotBefore) internal view {
        assertTrue(queue.epochData(epochId).state == EpochQueueStorage.EpochState.Closed);
        assertEq(usdc.balanceOf(address(vault)), hotBefore, "nothing is redeemed");
    }

    function test_fundEpoch_acceptsARoundingLoss() public {
        _roundDownBy(8);
        queue.fundEpoch(epochId);
        _assertFundedWithEverything();
    }

    function testFuzz_fundEpoch_acceptsTheSlippageOfABatch(uint256 lossBps) public {
        LossyStrategyStub(address(strategy)).setLossBps(bound(lossBps, 0, router.lossCapBps()));
        queue.fundEpoch(epochId);
        _assertFundedWithEverything();
    }

    function test_fundEpoch_refusesALossAboveTheCap() public {
        LossyStrategyStub(address(strategy)).setLossBps(router.lossCapBps() + 1);
        uint256 hotBefore = usdc.balanceOf(address(vault));
        queue.fundEpoch(epochId);
        _assertRefused(hotBefore);
    }

    function test_fundEpoch_leavesTheCooldownAlone_whenNothingArrives() public {
        uint256 left = 5_000;
        uint256 rest = usdc.balanceOf(address(strategy)) - left;
        vm.prank(address(strategy));
        usdc.transfer(address(vault), rest);
        vm.warp(vm.getBlockTimestamp() + 60);
        buffer.refreshWarmNav();
        vm.mockCallRevert(
            address(strategy), abi.encodeWithSelector(strategy.withdraw.selector), "illiquid"
        );
        uint64 openedAt = router.lastBatchTimestamp();

        queue.fundEpoch(epochId);

        assertTrue(queue.epochData(epochId).state == EpochQueueStorage.EpochState.Closed);
        assertEq(router.lastBatchTimestamp(), openedAt, "an empty redeem does not restart it");
    }

    function test_fundEpoch_undoesARedeem_whenTheStrategyKeepsPartOfIt() public {
        LossyStrategyStub(address(strategy)).setLossBps(2);
        LossyStrategyStub(address(strategy)).setRetainedUnits(2_000e6);
        uint256 hotBefore = usdc.balanceOf(address(vault));

        vm.expectRevert(EpochedQueueModule.ExitRedeemDidNotFund.selector);
        queue.fundEpoch(epochId);
        _assertRefused(hotBefore);

        vm.warp(vm.getBlockTimestamp() + ROUTER_COOLDOWN);
        buffer.refreshWarmNav();
        queue.fundEpoch(epochId);
        assertGt(usdc.balanceOf(address(vault)), hotBefore, "the cooldown allows a partial redeem");
        assertTrue(queue.epochData(epochId).state == EpochQueueStorage.EpochState.Closed);
    }

    function test_fundEpoch_undoesARedeem_whenTheStrategyCanNoLongerBeValued() public {
        LossyStrategyStub(address(strategy)).setUnvaluedOnceWithdrawn(true);
        uint256 hotBefore = usdc.balanceOf(address(vault));

        vm.expectRevert(EpochedQueueModule.ExitRedeemDidNotFund.selector);
        queue.fundEpoch(epochId);
        _assertRefused(hotBefore);
    }

    function test_keeper_countsAnUndoneRedeemAsAStall() public {
        LossyStrategyStub(address(strategy)).setRetainedUnits(2_000e6);
        uint256 hotBefore = usdc.balanceOf(address(vault));

        upkeep.performUpkeep(abi.encode(Op.EPOCH_FUND, epochId));
        _assertRefused(hotBefore);
        assertEq(upkeep.epochFundStallCount(), 1);
    }

    function test_fundEpoch_fundsInOneCall_whenTheWarmRefillLosesAUnit() public {
        WarmAdapterStub warm = new WarmAdapterStub(address(usdc), address(vault));
        usdc._mint(address(warm), 1_000e6);
        warm.setLossUnits(1);
        buffer.addWarmAdapter(address(warm));
        buffer.refreshWarmNav();

        queue.fundEpoch(epochId);
        _assertFundedWithEverything();
    }
}
