// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {ERC20Mock} from "../../src/mocks/ERC20Mock.sol";
import {VaultUpkeep, Op} from "../../src/automation/VaultUpkeep.sol";
import {BufferManager} from "../../src/core/modules/BufferManager.sol";
import {EpochedQueueModule} from "../../src/core/modules/EpochedQueueModule.sol";
import {StrategyRouter} from "../../src/core/modules/StrategyRouter.sol";
import {IBufferManager} from "../../src/interfaces/IBufferManager.sol";
import {CoreHarness} from "./CoreHarness.sol";
import {MockParamsProvider} from "./MockParamsProvider.sol";
import {MockOracle, MockStrategy} from "../integration/CoreVault_KeeperRouting.t.sol";

/// @title VaultUpkeepFixture
/// @notice Wires VaultUpkeep to the real vault, buffer and router, with the ops reserve short of its
///         target, and runs it as the keeper does.
abstract contract VaultUpkeepFixture is Test {
    uint256 internal constant ROUTER_COOLDOWN = 3600;
    uint256 internal constant KEEPER_PERIOD = 240;
    uint256 internal constant DEPOSIT = 1_000_000e6;
    uint256 internal constant IN_STRATEGY = 990_000e6;
    uint256 internal constant OPS_TARGET = 30_000e6;

    ERC20Mock internal usdc;
    MockParamsProvider internal params;
    CoreHarness internal vault;
    BufferManager internal buffer;
    StrategyRouter internal router;
    VaultUpkeep internal upkeep;
    MockStrategy internal strategy;

    address internal alice = makeAddr("alice");

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        usdc = new ERC20Mock("USDC", "USDC", 6);
        params = new MockParamsProvider();
        params.setOracle(address(new MockOracle()));
        vm.mockCall(
            address(params),
            abi.encodeCall(params.minRebalanceCooldown, ()),
            abi.encode(ROUTER_COOLDOWN)
        );

        vault = new CoreHarness(
            IERC20Metadata(address(usdc)),
            "Vault",
            "vUSDC",
            address(this),
            address(this),
            address(params)
        );
        router = new StrategyRouter(address(this), address(vault), address(params));
        vault.setStrategyRouterUnsafe(address(router));

        IBufferManager.BufferConfig memory cfg;
        cfg.targetHotBps = 300;
        cfg.minHotBps = 50;
        cfg.opsReserveTargetBps = 300;
        cfg.asset = address(usdc);
        buffer = new BufferManager(address(this), address(vault), cfg);
        vault.setBufferManagerUnsafe(address(buffer));

        strategy = new MockStrategy(address(usdc), "Strategy");
        router.proposeStrategyAllowlist(address(strategy));
        vm.warp(vm.getBlockTimestamp() + router.strategyAllowlistDelay());
        router.executeStrategyAllowlist(address(strategy));
        router.register(address(strategy), 0, 10_000);

        upkeep = new VaultUpkeep(
            address(vault),
            address(buffer),
            address(router),
            address(params),
            type(uint256).max,
            type(uint256).max,
            10,
            10_000
        );
        buffer.setKeeper(address(upkeep));
        buffer.setRebalanceParams(600, 1e6, 6 hours);
        buffer.refreshWarmNav();

        usdc._mint(alice, DEPOSIT);
        vm.startPrank(alice);
        usdc.approve(address(vault), DEPOSIT);
        vault.deposit(DEPOSIT, alice);
        vm.stopPrank();
        EpochedQueueModule(address(vault)).endEpochCrystallize();

        vm.prank(address(vault));
        usdc.transfer(address(strategy), IN_STRATEGY);
    }

    function _proposed() internal view returns (Op op, bytes memory data) {
        bool needed;
        (needed, data) = upkeep.checkUpkeep("");
        if (needed) (op,) = abi.decode(data, (Op, uint256));
    }

    function _keeperTick() internal returns (Op op) {
        vm.warp(vm.getBlockTimestamp() + KEEPER_PERIOD);
        bytes memory data;
        (op, data) = _proposed();
        if (op != Op.NONE) upkeep.performUpkeep(data);
    }
}
