// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";

import {BufferManager} from "../../src/core/modules/BufferManager.sol";
import {EpochedQueueModule, EpochQueueStorage} from "../../src/core/modules/EpochedQueueModule.sol";
import {ERC4626Module} from "../../src/core/modules/ERC4626Module.sol";
import {LiquidityOpsModule} from "../../src/core/modules/LiquidityOpsModule.sol";
import {StrategyRouter} from "../../src/core/modules/StrategyRouter.sol";
import {ERC20Mock} from "../../src/mocks/ERC20Mock.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {CoreHarness} from "../helpers/CoreHarness.sol";
import {LossyStrategyStub} from "../helpers/RouterGuardStubs.sol";
import {TwoStrategyFixture} from "../helpers/TwoStrategyFixture.sol";

/// @title ExitRedeemHandler
/// @notice Runs the vault's public operations in any order and records every exit that breaks its bound.
contract ExitRedeemHandler is CommonBase, StdCheats, StdUtils {
    uint256 internal constant COOLDOWN = 3600;

    CoreHarness internal vault;
    BufferManager internal buffer;
    StrategyRouter internal router;
    ERC20Mock internal usdc;
    address internal user;
    address[2] internal strategies;

    uint256 public partialFundings;
    uint256 public oversizedExits;
    uint256 public refusedExits;
    uint256 public unfundedInsideTheCooldown;
    uint256 public fundedInsideTheCooldown;
    uint256 public withdrawnInsideTheCooldown;

    constructor(
        CoreHarness vault_,
        BufferManager buffer_,
        StrategyRouter router_,
        ERC20Mock usdc_,
        address user_,
        address[2] memory strategies_
    ) {
        vault = vault_;
        buffer = buffer_;
        router = router_;
        usdc = usdc_;
        user = user_;
        strategies = strategies_;
    }

    function inStrategies() public view returns (uint256) {
        return usdc.balanceOf(strategies[0]) + usdc.balanceOf(strategies[1]);
    }

    function _insideCooldown() internal view returns (bool) {
        return vm.getBlockTimestamp() < uint256(router.lastBatchTimestamp()) + COOLDOWN;
    }

    function _queue() internal view returns (EpochedQueueModule) {
        return EpochedQueueModule(address(vault));
    }

    function wait_(uint256 seconds_) external {
        vm.warp(vm.getBlockTimestamp() + bound(seconds_, 1, COOLDOWN / 2));
        buffer.refreshWarmNav();
    }

    function setSlippage(uint256 lossBps) external {
        lossBps = bound(lossBps, 0, 49);
        for (uint256 i; i < 2; ++i) {
            LossyStrategyStub(strategies[i]).setLossBps(lossBps);
        }
    }

    function setTargetEnabled(bool on) external {
        vm.prank(router.owner());
        router.toggle(strategies[1], on);
    }

    function moveBetweenStrategies(uint256 amount, bool toTarget) external {
        address from = strategies[toTarget ? 0 : 1];
        amount = bound(amount, 0, usdc.balanceOf(from));
        vm.prank(from);
        usdc.transfer(strategies[toTarget ? 1 : 0], amount);
    }

    function deploy() external {
        try LiquidityOpsModule(address(vault)).deployToStrategies(type(uint256).max) {} catch {}
    }

    function realize(uint256 amount) external {
        try LiquidityOpsModule(address(vault))
            .realizeForReserveAndOps(bound(amount, 1, 50_000e6)) {}
            catch {}
    }

    function realizeForQueue(uint256 amount) external {
        try LiquidityOpsModule(address(vault)).realizeForQueue(bound(amount, 1, 50_000e6)) {}
            catch {}
    }

    function requestAndClose(uint256 shares) external {
        uint256 held = vault.balanceOf(user);
        if (held < 1e6) return;
        vm.prank(user);
        try _queue().requestEpochWithdrawal(bound(shares, 1e6, held / 4 + 1e6)) {} catch {}
        vm.warp(vm.getBlockTimestamp() + 7 days);
        buffer.refreshWarmNav();
        try _queue().closeCurrentEpoch() {} catch {}
    }

    function fund() external {
        uint256 epochId = _queue().oldestUnfundedEpochId();
        if (epochId >= _queue().currentEpochId()) return;
        bool inside = _insideCooldown();
        uint256 before = inStrategies();

        _queue().fundEpoch(epochId);

        bool funded = _queue().epochData(epochId).state == EpochQueueStorage.EpochState.Funded;
        if (!inside) return;
        if (funded) ++fundedInsideTheCooldown;
        else ++unfundedInsideTheCooldown;
        if (!funded && inStrategies() != before) ++partialFundings;
    }

    function claim(uint256 epochId) external {
        uint256 current = _queue().currentEpochId();
        if (current == 0) return;
        epochId = bound(epochId, 0, current - 1);
        uint256 last = _queue().nextClaimIdForEpoch(epochId);
        for (uint256 id = 1; id <= last; ++id) {
            vm.prank(user);
            try _queue().claimEpochAssets(epochId, id) {} catch {}
        }
    }

    function forceWithdraw(uint256 assets, uint256 oversize) external {
        uint256 most = vault.convertToAssets(vault.balanceOf(user)) / 2;
        if (most < 2e6) return;
        assets = bound(assets, 1e6, most);
        uint256 due = assets + _queue().reservedForClaims();
        uint256 asked = due * 102 / 100 + bound(oversize, 0, assets);
        IStrategyRouter.Pull[] memory plan = new IStrategyRouter.Pull[](2);
        for (uint256 i; i < 2; ++i) {
            uint256 held = usdc.balanceOf(strategies[i]);
            plan[i] =
                IStrategyRouter.Pull(strategies[i], held == 0 ? 1 : (asked < held ? asked : held));
        }
        bool inside = _insideCooldown();
        uint256 before = inStrategies();
        uint256 hot = usdc.balanceOf(address(vault));
        uint256 needed = due > hot ? due - hot : 0;

        vm.prank(user);
        try ERC4626Module(address(vault))
            .forceWithdraw(assets, user, user, plan, type(uint256).max) {
            if (!inside) return;
            ++withdrawnInsideTheCooldown;
            if (before - inStrategies() > needed + needed / 200 + 2e4) ++oversizedExits;
        } catch {
            if (router.isStrategyEnabled(strategies[1]) && before >= needed * 102 / 100) {
                ++refusedExits;
            }
        }
    }
}

/// @title ExitRedeem_Invariants
/// @notice Inside the batch cooldown an exit completes or moves nothing, and takes no more than it needs.
contract ExitRedeem_Invariants is TwoStrategyFixture {
    ExitRedeemHandler internal handler;
    uint256 internal supply;

    function setUp() public override {
        super.setUp();
        vault.setModule(ERC4626Module.forceWithdraw.selector, address(vault.erc4626Module()), 0);
        vm.prank(address(strategy));
        usdc.transfer(address(target), MOVE);
        bytes memory lossy = address(new LossyStrategyStub(address(usdc))).code;
        vm.etch(address(strategy), lossy);
        vm.etch(address(target), lossy);
        LossyStrategyStub(address(strategy)).setLossUnits(0);
        LossyStrategyStub(address(target)).setLossUnits(0);
        handler = new ExitRedeemHandler(
            vault, buffer, router, usdc, alice, [address(strategy), address(target)]
        );
        handler.setSlippage(0);
        supply = _accounted();
        targetContract(address(handler));
    }

    function test_theHandler_reachesTheExitsInsideTheCooldown() public {
        handler.setSlippage(40);
        handler.requestAndClose(200_000e6);
        handler.realizeForQueue(1e6);
        handler.fund();
        assertEq(handler.fundedInsideTheCooldown(), 1, "an epoch is funded");
        handler.forceWithdraw(300_000e6, 0);
        assertEq(handler.withdrawnInsideTheCooldown(), 1, "a force exit is paid");
        uint256 claimable = usdc.balanceOf(alice);
        handler.claim(0);
        assertGt(usdc.balanceOf(alice), claimable, "a claim is paid");

        handler.requestAndClose(150_000e6);
        handler.realizeForQueue(1e6);
        handler.setTargetEnabled(false);
        handler.moveBetweenStrategies(usdc.balanceOf(address(strategy)) - 5_000e6, true);
        handler.fund();
        assertEq(handler.unfundedInsideTheCooldown(), 1, "an epoch is left waiting");
    }

    function _accounted() internal view returns (uint256) {
        return
            _hot() + handler.inStrategies() + usdc.balanceOf(alice)
                + usdc.balanceOf(address(0xdead));
    }

    function invariant_fundingInsideTheCooldown_completesOrMovesNothing() public view {
        assertEq(handler.partialFundings(), 0);
    }

    function invariant_forceWithdrawInsideTheCooldown_takesOnlyItsNeed() public view {
        assertEq(handler.oversizedExits(), 0);
    }

    function invariant_aForceWithdrawWithAFullPlan_isNeverRefused() public view {
        assertEq(handler.refusedExits(), 0);
    }

    function invariant_assetsAreConserved_andReservedClaimsCovered() public view {
        assertEq(_accounted(), supply);
        assertGe(_hot(), EpochedQueueModule(address(vault)).reservedForClaims());
    }
}
