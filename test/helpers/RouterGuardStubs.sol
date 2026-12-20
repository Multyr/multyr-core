// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IPriceOracleMiddleware} from "../../src/interfaces/IPriceOracleMiddleware.sol";

/// @title RouterCoreStub
/// @notice Vault stand-in holding the cash the router moves, with a NAV the test can shift per read.
contract RouterCoreStub {
    address public immutable asset;
    address public bufferManager;
    address[] public strategies;

    constructor(address asset_) {
        asset = asset_;
    }

    function addStrategy(address strategy) external {
        strategies.push(strategy);
    }

    function grossAssets() external view returns (uint256 total) {
        total = IERC20(asset).balanceOf(address(this));
        for (uint256 i; i < strategies.length; ++i) {
            total += IERC20(asset).balanceOf(strategies[i]);
        }
    }
}

/// @title RouterParamsStub
/// @notice Config stand-in with every limit the router's batch guards read, set by the test.
contract RouterParamsStub {
    uint256 public minRebalanceCooldown;
    uint8 public maxActionsPerBatch = 10;
    uint16 public maxNavDeltaBps = 1_000;
    uint256 public maxStaleness = 3600;
    address public oracle;
    mapping(address => bool) public blocked;

    function setCooldown(uint256 seconds_) external {
        minRebalanceCooldown = seconds_;
    }

    function setMaxActions(uint8 max) external {
        maxActionsPerBatch = max;
    }

    function setMaxNavDelta(uint16 bps) external {
        maxNavDeltaBps = bps;
    }

    function setOracle(address oracle_) external {
        oracle = oracle_;
    }

    function setBlocked(address adapter, bool on) external {
        blocked[adapter] = on;
    }

    function isAdapterAllowed(address adapter) external view returns (bool) {
        return !blocked[adapter];
    }

    function oracleConfigFor(address, address) external view returns (address, uint256) {
        return (oracle, maxStaleness);
    }

    function stratTaGas(address) external pure returns (uint256) {
        return 1_000_000;
    }
}

/// @title RouterOracleStub
/// @notice Oracle stand-in quoting one dollar, with a freshness flag set by the test.
contract RouterOracleStub {
    bool public fresh = true;

    function setFresh(bool on) external {
        fresh = on;
    }

    function getQuote(address) external view returns (IPriceOracleMiddleware.Quote memory) {
        return IPriceOracleMiddleware.Quote({
            price: 1e18, decimals: 18, lastUpdate: uint48(block.timestamp), fresh: fresh
        });
    }
}

/// @title LossyStrategyStub
/// @notice Strategy stand-in that delivers less than it is asked for, or nothing, as set by the test. What it
///         does not deliver is lost, except the retained units, which stay in it.
contract LossyStrategyStub {
    address public immutable asset;
    uint256 public lossBps;
    uint256 public lossUnits;
    bool public frozen;
    bool public paused;
    bool public depositsDisabled;
    bool public unvaluedOnceWithdrawn;
    bool public unvalued;
    uint256 public retainedUnits;

    constructor(address asset_) {
        asset = asset_;
    }

    function setLossBps(uint256 bps) external {
        lossBps = bps;
    }

    function setLossUnits(uint256 units) external {
        lossUnits = units;
    }

    function setFrozen(bool on) external {
        frozen = on;
    }

    function setPaused(bool on) external {
        paused = on;
    }

    function setRetainedUnits(uint256 units) external {
        retainedUnits = units;
    }

    function setUnvaluedOnceWithdrawn(bool on) external {
        unvaluedOnceWithdrawn = on;
    }

    function totalAssets() external view returns (uint256) {
        require(!unvalued, "unvalued");
        return IERC20(asset).balanceOf(address(this));
    }

    function deposit(uint256 amount) external pure returns (uint256) {
        return amount;
    }

    function withdraw(uint256 amount, address to) external returns (uint256 delivered) {
        require(!frozen, "frozen");
        uint256 held = IERC20(asset).balanceOf(address(this));
        if (amount > held) amount = held;
        amount = amount > retainedUnits ? amount - retainedUnits : 0;
        unvalued = unvaluedOnceWithdrawn;
        uint256 lost = amount * lossBps / 10_000 + lossUnits;
        delivered = amount - lost;
        IERC20(asset).transfer(address(0xdead), lost);
        IERC20(asset).transfer(to, delivered);
    }
}
