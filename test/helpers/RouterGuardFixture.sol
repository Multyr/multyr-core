// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {StrategyRouter} from "../../src/core/modules/StrategyRouter.sol";
import {IStrategyRouter} from "../../src/interfaces/IStrategyRouter.sol";
import {ERC20Mock} from "../../src/mocks/ERC20Mock.sol";
import {
    LossyStrategyStub,
    RouterCoreStub,
    RouterOracleStub,
    RouterParamsStub
} from "./RouterGuardStubs.sol";

/// @title RouterGuardFixture
/// @notice Wires the real router to a vault, a config and an oracle set by the test, with two funded
///         strategies.
abstract contract RouterGuardFixture is Test {
    uint256 internal constant COOLDOWN = 3600;
    uint256 internal constant HELD = 1_000_000e6;

    ERC20Mock internal usdc;
    RouterCoreStub internal core;
    RouterParamsStub internal params;
    RouterOracleStub internal oracle;
    StrategyRouter internal router;
    LossyStrategyStub internal first;
    LossyStrategyStub internal second;

    function setUp() public {
        vm.warp(1_800_000_000);
        usdc = new ERC20Mock("USDC", "USDC", 6);
        core = new RouterCoreStub(address(usdc));
        params = new RouterParamsStub();
        oracle = new RouterOracleStub();
        params.setOracle(address(oracle));
        params.setCooldown(COOLDOWN);
        router = new StrategyRouter(address(this), address(core), address(params));
        first = _addStrategy(0);
        second = _addStrategy(1);
    }

    function _addStrategy(uint16 priority) internal returns (LossyStrategyStub strategy) {
        strategy = new LossyStrategyStub(address(usdc));
        core.addStrategy(address(strategy));
        usdc._mint(address(strategy), HELD);
        router.proposeStrategyAllowlist(address(strategy));
        vm.warp(vm.getBlockTimestamp() + router.strategyAllowlistDelay());
        router.executeStrategyAllowlist(address(strategy));
        router.register(address(strategy), priority, 5_000);
    }

    function _plan(uint256 fromFirst, uint256 fromSecond)
        internal
        view
        returns (IStrategyRouter.Pull[] memory plan)
    {
        plan = new IStrategyRouter.Pull[](2);
        plan[0] = IStrategyRouter.Pull({strat: address(first), amount: fromFirst});
        plan[1] = IStrategyRouter.Pull({strat: address(second), amount: fromSecond});
    }
}
