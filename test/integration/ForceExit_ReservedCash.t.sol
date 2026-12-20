// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {EpochedQueueModule} from "../../src/core/modules/EpochedQueueModule.sol";
import {ERC4626Module} from "../../src/core/modules/ERC4626Module.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {WarmAdapterStub} from "../helpers/WarmAdapterStub.sol";
import {VaultUpkeepFixture} from "../helpers/VaultUpkeepFixture.sol";

/// @title ForceExit_ReservedCash
/// @notice Force exits while part of the vault's cash is reserved for the claims of a funded epoch.
contract ForceExit_ReservedCash is VaultUpkeepFixture {
    EpochedQueueModule internal queue;
    WarmAdapterStub internal warm;

    function setUp() public override {
        super.setUp();
        queue = EpochedQueueModule(address(vault));
        vault.setModule(ERC4626Module.forceWithdraw.selector, address(vault.erc4626Module()), 0);
        vault.setModule(ERC4626Module.forceWithdrawAll.selector, address(vault.erc4626Module()), 0);
        warm = new WarmAdapterStub(address(usdc), address(vault));
        address[] memory adapters = new address[](1);
        adapters[0] = address(warm);
        buffer.setWarmAdapters(adapters);
    }

    function _reserve(uint256 amount) internal {
        vm.prank(alice);
        (uint256 epochId,) = queue.requestEpochWithdrawal(amount);
        vm.warp(vm.getBlockTimestamp() + 7 days);
        buffer.refreshWarmNav();
        queue.closeCurrentEpoch();
        queue.fundEpoch(epochId);
        assertEq(queue.reservedForClaims(), amount, "the claims are reserved");
        vm.warp(vm.getBlockTimestamp() + ROUTER_COOLDOWN);
        buffer.refreshWarmNav();
    }

    function _moveToWarm(uint256 amount) internal {
        vm.prank(address(strategy));
        usdc.transfer(address(warm), amount);
        buffer.refreshWarmNav();
    }

    function _planFor(uint256 amount) internal view returns (IStrategyRouter.Pull[] memory plan) {
        uint256 held = usdc.balanceOf(address(strategy));
        if (amount > held) amount = held;
        plan = new IStrategyRouter.Pull[](1);
        plan[0] = IStrategyRouter.Pull({strat: address(strategy), amount: amount});
    }

    function _hot() internal view returns (uint256) {
        return usdc.balanceOf(address(vault));
    }

    function testFuzz_forceWithdraw_redeemsWhatTheReserveHolds(
        uint256 reserved,
        uint256 assets,
        uint256 inWarm
    ) public {
        _reserve(bound(reserved, 1, 400_000e6));
        _moveToWarm(bound(inWarm, 0, 100_000e6));
        reserved = queue.reservedForClaims();
        assets = bound(assets, 1e6, 400_000e6);
        IStrategyRouter.Pull[] memory plan = _planFor(assets + reserved);

        vm.prank(alice);
        ERC4626Module(address(vault)).forceWithdraw(assets, alice, alice, plan, type(uint256).max);

        assertEq(usdc.balanceOf(alice), assets, "paid in full");
        assertGe(_hot(), reserved, "the reserved claims are still covered");
    }

    function test_forceWithdraw_drawsOnWarmCashForTheReserveToo() public {
        _reserve(200_000e6);
        _moveToWarm(100_000e6);
        uint256 free = _hot() - 200_000e6;
        uint256 inStrategy = usdc.balanceOf(address(strategy));

        vm.prank(alice);
        ERC4626Module(address(vault))
            .forceWithdraw(
                free + 40_000e6, alice, alice, new IStrategyRouter.Pull[](0), type(uint256).max
            );

        assertEq(usdc.balanceOf(address(warm)), 60_000e6, "warm cash covers it");
        assertEq(usdc.balanceOf(address(strategy)), inStrategy, "no redeem is needed");
        assertEq(_hot(), 200_000e6, "the reserve is whole");
    }

    function test_forceWithdraw_refusesAPlanThatLeavesTheReserveOut() public {
        _reserve(200_000e6);
        uint256 free = _hot() - 200_000e6;
        IStrategyRouter.Pull[] memory plan = _planFor(100_000e6 - free - 1);

        vm.prank(alice);
        vm.expectRevert(ERC4626Module.PlanSumInsufficient.selector);
        ERC4626Module(address(vault))
            .forceWithdraw(100_000e6, alice, alice, plan, type(uint256).max);
    }

    function testFuzz_forceWithdrawAll_isPaidInFull(uint256 reserved, uint256 kept, uint256 inWarm)
        public
    {
        _reserve(bound(reserved, 1, 400_000e6));
        _moveToWarm(bound(inWarm, 0, 100_000e6));
        reserved = queue.reservedForClaims();
        uint256 shares = vault.balanceOf(alice);
        kept = bound(kept, 1e6, shares);
        vm.prank(alice);
        vault.transfer(address(0xBEEF), shares - kept);
        uint256 due = vault.convertToAssets(kept);

        vm.prank(alice);
        uint256 received = ERC4626Module(address(vault)).forceWithdrawAll(alice, due);

        assertEq(received, due, "paid in full");
        assertEq(vault.balanceOf(alice), 0);
        assertGe(_hot(), reserved, "the reserved claims are still covered");
    }
}
