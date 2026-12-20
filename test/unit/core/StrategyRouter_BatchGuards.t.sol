// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {StrategyHealthRegistry} from "../../../src/core/modules/StrategyHealthRegistry.sol";
import {StrategyRouter} from "../../../src/core/modules/StrategyRouter.sol";
import {IStrategyRouter} from "../../../src/interfaces/IStrategyRouter.sol";
import {RouterGuardFixture} from "../../helpers/RouterGuardFixture.sol";

/// @title StrategyRouter_BatchGuards
/// @notice Pins who can call the router and what each batch checks.
contract StrategyRouter_BatchGuards is RouterGuardFixture {
    function _redeem(uint256 fromFirst, uint256 fromSecond)
        internal
        returns (uint256 got, uint256 loss)
    {
        IStrategyRouter.Pull[] memory plan = _plan(fromFirst, fromSecond);
        vm.prank(address(core));
        return router.executeRedeemBatch(plan);
    }

    function _expectRedeemRevert(bytes memory reason) internal {
        IStrategyRouter.Pull[] memory plan = _plan(100e6, 100e6);
        vm.prank(address(core));
        vm.expectRevert(reason);
        router.executeRedeemBatch(plan);
    }

    function test_redeem_paysTheCoreAndOpensTheCooldown() public {
        (uint256 got, uint256 loss) = _redeem(100e6, 50e6);
        assertEq(got, 150e6);
        assertEq(loss, 0);
        assertEq(usdc.balanceOf(address(core)), 150e6);
        assertEq(router.lastBatchTimestamp(), vm.getBlockTimestamp());
    }

    function test_redeem_waitsForTheCooldown_beforeAnyOtherCheck() public {
        _redeem(100e6, 0);
        vm.warp(vm.getBlockTimestamp() + COOLDOWN - 1);
        params.setMaxActions(1);
        _expectRedeemRevert(
            abi.encodeWithSelector(StrategyRouter.CooldownNotMet.selector, COOLDOWN - 1, COOLDOWN)
        );

        params.setMaxActions(10);
        vm.warp(vm.getBlockTimestamp() + 1);
        (uint256 got,) = _redeem(100e6, 0);
        assertEq(got, 100e6);
    }

    function test_redeem_limitsTheBatchSize() public {
        params.setMaxActions(1);
        _expectRedeemRevert(abi.encodeWithSelector(StrategyRouter.TooManyActions.selector, 2, 1));
    }

    function test_redeem_refusesABlockedStrategy() public {
        params.setBlocked(address(second), true);
        _expectRedeemRevert(
            abi.encodeWithSelector(StrategyRouter.AdapterNotAllowed.selector, address(second))
        );
    }

    function test_redeem_needsAnOracle() public {
        params.setOracle(address(0));
        _expectRedeemRevert(
            abi.encodeWithSelector(StrategyRouter.OracleNotConfigured.selector, address(usdc))
        );
    }

    function test_redeem_needsAFreshPrice() public {
        oracle.setFresh(false);
        _expectRedeemRevert(
            abi.encodeWithSelector(
                StrategyRouter.OracleDataStale.selector, address(oracle), 0, 3600
            )
        );
    }

    function test_redeem_enforcesTheCapOfEachStrategy() public {
        router.setLossCapPerStrategy(address(first), 10);
        first.setLossBps(20);
        _expectRedeemRevert(
            abi.encodeWithSelector(
                StrategyRouter.LossCapExceeded.selector, address(first), 100e6, 99_800_000, 20
            )
        );
    }

    function test_redeem_enforcesTheCapOfTheBatch() public {
        first.setLossBps(120);
        _expectRedeemRevert(
            abi.encodeWithSelector(
                StrategyRouter.AggregatedLossCapExceeded.selector, 200e6, 198_800_000, 60
            )
        );
    }

    function test_redeem_enforcesTheNavDelta() public {
        params.setMaxNavDelta(0);
        router.setLossCapBps(500);
        first.setLossBps(500);
        IStrategyRouter.Pull[] memory plan = _plan(HELD, 0);
        vm.prank(address(core));
        vm.expectRevert(abi.encodeWithSelector(StrategyRouter.NavDeltaExceeded.selector, 250, 0));
        router.executeRedeemBatch(plan);
    }

    function test_redeem_skipsAStrategyThatReverts_withinTheLossCap() public {
        first.setFrozen(true);
        (uint256 got, uint256 loss) = _redeem(100e6, 100_000e6);
        assertEq(got, 100_000e6);
        assertEq(loss, 9);
    }

    function test_redeem_recordsTheValuationOfTheStrategy() public {
        StrategyHealthRegistry registry = new StrategyHealthRegistry(address(this), address(this));
        router.setHealthRegistry(address(registry));
        _expectRedeemRevert(
            abi.encodeWithSelector(StrategyHealthRegistry.OnlyAuthorizedCaller.selector)
        );

        registry.setAuthorizedCaller(address(router), true);
        _redeem(100e6, 0);
        assertEq(registry.getStrategyHealth(address(first)).lastKnownNAV, HELD - 100e6);
    }

    function test_onlyTheCoreRunsBatches() public {
        IStrategyRouter.Pull[] memory plan = _plan(1, 1);
        vm.expectRevert(bytes("not-core"));
        router.executeRedeemBatch(plan);
        vm.expectRevert(bytes("not-core"));
        router.executeDepositBatch(new IStrategyRouter.Allocation[](0));
        vm.expectRevert(bytes("not-core"));
        router.forceRedeemForWithdraw(1);
        vm.expectRevert(bytes("not-core"));
        router.harvest(0);
    }

    function test_onlyTheOwnerConfigures() public {
        bytes[] memory calls = new bytes[](21);
        calls[0] = abi.encodeCall(router.setCore, (address(1)));
        calls[1] = abi.encodeCall(router.setParamsProvider, (address(1)));
        calls[2] = abi.encodeCall(router.setSecondaryOracle, (address(1)));
        calls[3] = abi.encodeCall(router.setMaxOracleDeviation, (1));
        calls[4] = abi.encodeCall(router.setHealthRegistry, (address(1)));
        calls[5] = abi.encodeCall(router.setLossCapPerStrategy, (address(first), 1));
        calls[6] = abi.encodeCall(router.setMaxStrategyBps, (address(first), 1));
        calls[7] = abi.encodeCall(router.setGasPerStrategyWithdraw, (100_000));
        calls[8] = abi.encodeCall(router.setScorer, (address(1)));
        calls[9] = abi.encodeCall(router.setStrategyAllowlistDelay, (1 days));
        calls[10] = abi.encodeCall(router.proposeStrategyAllowlist, (address(1)));
        calls[11] = abi.encodeCall(router.cancelStrategyAllowlistProposal, (address(1)));
        calls[12] = abi.encodeCall(router.executeStrategyAllowlist, (address(1)));
        calls[13] = abi.encodeCall(router.revokeStrategyAllowlist, (address(first)));
        calls[14] = abi.encodeCall(router.register, (address(1), 0, 1));
        calls[15] = abi.encodeCall(router.toggle, (address(first), false));
        calls[16] = abi.encodeCall(router.setIntakeMode, (IStrategyRouter.IntakeMode.NONE));
        calls[17] = abi.encodeCall(router.setLossCapBps, (1));
        calls[18] = abi.encodeCall(router.transferOwnership, (address(1)));
        calls[19] = abi.encodeCall(router.withdrawAllToCore, (address(first)));
        calls[20] = abi.encodeCall(router.emergencyRedeemBatch, (_plan(1, 1)));

        address[2] memory others = [address(core), makeAddr("stranger")];
        for (uint256 c; c < others.length; ++c) {
            for (uint256 i; i < calls.length; ++i) {
                vm.prank(others[c]);
                (bool ok, bytes memory reason) = address(router).call(calls[i]);
                assertFalse(ok, "a configuration call needs the owner");
                assertEq(reason, abi.encodeWithSignature("Error(string)", "not-owner"));
            }
        }
        vm.prank(address(core));
        vm.expectRevert(bytes("not-owner"));
        router.setWeights(new address[](0), new uint16[](0));
    }
}
