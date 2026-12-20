// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EpochedQueueModule, EpochQueueStorage} from "../../src/core/modules/EpochedQueueModule.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {LossyStrategyStub} from "../helpers/RouterGuardStubs.sol";
import {VaultUpkeepFixture} from "../helpers/VaultUpkeepFixture.sol";

/// @title StrategyExits_FundingFloor
/// @notice Funds one of several epochs right after another batch, from a strategy with withdrawal slippage and
///         with the vault anywhere between insolvency and a thin equity.
contract StrategyExits_FundingFloor is VaultUpkeepFixture {
    EpochedQueueModule internal queue;

    function setUp() public override {
        super.setUp();
        queue = EpochedQueueModule(address(vault));
    }

    function _request(uint256 shares) internal returns (uint256 epochId) {
        vm.prank(alice);
        (epochId,) = queue.requestEpochWithdrawal(shares);
    }

    function _close() internal {
        vm.warp(vm.getBlockTimestamp() + 7 days);
        buffer.refreshWarmNav();
        queue.closeCurrentEpoch();
    }

    function testFuzz_aRedeemInsideTheCooldown_alwaysFundsTheEpoch(
        uint256 shares,
        uint256 laterShares,
        uint256 gross,
        uint256 lossBps,
        uint256 retained
    ) public {
        queue.fundEpoch(_fundable(50_000e6));
        uint256 held = vault.balanceOf(alice);
        shares = bound(shares, 10_000e6, held - 10_000e6);
        uint256 epochId = _request(shares);
        _close();
        laterShares = bound(laterShares, 0, held - shares);
        if (laterShares > 0) _request(laterShares);

        gross = bound(gross, vault.totalOwed() * 6 / 10, vault.totalOwed() * 1001 / 1000);
        if (gross < vault.grossAssets()) {
            uint256 spare = usdc.balanceOf(address(strategy)) - 10_000e6;
            uint256 burnt = vault.grossAssets() - gross;
            if (burnt > spare) burnt = spare;
            vm.prank(address(strategy));
            usdc.transfer(address(0xdead), burnt);
        }
        _openTheCooldown();
        lossBps = bound(lossBps, 0, 50);
        vm.etch(address(strategy), address(new LossyStrategyStub(address(usdc))).code);
        LossyStrategyStub(address(strategy)).setLossUnits(0);
        LossyStrategyStub(address(strategy)).setLossBps(lossBps);
        retained = retained % 3 == 0 ? 0 : bound(retained, 1, 2_000e6);
        LossyStrategyStub(address(strategy)).setRetainedUnits(retained);
        uint256 hotBefore = usdc.balanceOf(address(vault));

        try queue.fundEpoch(epochId) {}
        catch (bytes memory reason) {
            assertEq(bytes4(reason), EpochedQueueModule.ExitRedeemDidNotFund.selector);
            assertGt(retained, 0, "a real loss never undoes the call");
        }

        bool funded = queue.epochData(epochId).state == EpochQueueStorage.EpochState.Funded;
        uint256 hot = usdc.balanceOf(address(vault));
        if (lossBps < 50 && retained == 0) {
            assertTrue(funded, "slippage under the margin never holds the epoch");
        }
        if (!funded) assertEq(hot, hotBefore, "what does not fund the epoch moves nothing");
        assertGe(hot, queue.reservedForClaims(), "the reserved claims are covered");
    }

    function _fundable(uint256 shares) internal returns (uint256 epochId) {
        epochId = _request(shares);
        _close();
    }

    function _openTheCooldown() internal {
        vm.warp(vm.getBlockTimestamp() + ROUTER_COOLDOWN);
        buffer.refreshWarmNav();
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](1);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: 1e6});
        vm.prank(address(vault));
        router.executeRedeemBatch(plan);
    }
}
