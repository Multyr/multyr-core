// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {TwoStrategyFixture} from "../helpers/TwoStrategyFixture.sol";

/// @title StrategyRebalance_Baseline
/// @notice Pins a rebalance between two strategies with no batch cooldown and the ops reserve covered.
contract StrategyRebalance_Baseline is TwoStrategyFixture {
    function setUp() public override {
        super.setUp();
        _setCooldown(0);
        _fillReserve();
    }

    function _assertMoved(uint256 hotBefore) internal view {
        assertEq(_held(strategy), IN_STRATEGY - MOVE, "withdrawn from the first strategy");
        assertEq(_held(target), MOVE, "delivered to the second strategy");
        assertEq(_hot(), hotBefore, "the vault's own cash is not used");
    }

    function test_scorerRebalance_movesTheCapital() public {
        _scorerAsks(MOVE);
        assertTrue(_liquidity().canRebalanceStrategies());
        uint256 hotBefore = _hot();
        _liquidity().rebalanceStrategies();
        _assertMoved(hotBefore);
    }

    function test_policyRebalance_movesTheCapital() public {
        _policyAsks(MOVE);
        assertTrue(_liquidity().canRebalanceStrategies());
        uint256 hotBefore = _hot();
        _liquidity().rebalanceStrategies();
        _assertMoved(hotBefore);
    }
}
