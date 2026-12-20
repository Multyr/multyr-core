// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title UpkeepCoreStub
/// @notice Vault stand-in exposing every probe and operation VaultUpkeep calls, each set by the test.
contract UpkeepCoreStub {
    uint256 public oldestUnfundedEpochId;
    uint256 public currentEpochId;
    bool public canCloseCurrentEpoch;
    uint256 public currentEpochClaimCount;
    uint256 public pendingExitCount;
    bool public canCrystallize;
    bool public canRebalanceStrategies;
    bool public canDeploy;
    uint256 public gap;

    bool public realizeReverts;
    bytes public realizeRevert;
    bytes public deployRevert;
    bytes public rebalanceRevert;

    function setEpochs(uint256 oldestUnfunded, uint256 current) external {
        oldestUnfundedEpochId = oldestUnfunded;
        currentEpochId = current;
    }

    function setCanClose(bool on, uint256 claims) external {
        canCloseCurrentEpoch = on;
        currentEpochClaimCount = claims;
    }

    function setPendingExits(uint256 count) external {
        pendingExitCount = count;
    }

    function setCanCrystallize(bool on) external {
        canCrystallize = on;
    }

    function setCanRebalanceStrategies(bool on) external {
        canRebalanceStrategies = on;
    }

    function setCanDeploy(bool on) external {
        canDeploy = on;
    }

    function setGap(uint256 gap_) external {
        gap = gap_;
    }

    function setRealizeReverts(bool on) external {
        realizeReverts = on;
    }

    function setRealizeRevert(bytes calldata reason) external {
        realizeRevert = reason;
        realizeReverts = reason.length > 0;
    }

    function setDeployRevert(bytes calldata reason) external {
        deployRevert = reason;
    }

    function setRebalanceRevert(bytes calldata reason) external {
        rebalanceRevert = reason;
    }

    function canRealizeWithGap() external view returns (bool, uint256) {
        return (gap > 0, gap);
    }

    function grossAssets() external pure returns (uint256) {
        return 1_000_000e6;
    }

    function realizeForReserveAndOps(uint256) external view {
        if (realizeReverts) _revertWith(realizeRevert);
    }

    function deployToStrategies(uint256) external view {
        if (deployRevert.length > 0) _revertWith(deployRevert);
    }

    function rebalanceStrategies() external view {
        if (rebalanceRevert.length > 0) _revertWith(rebalanceRevert);
    }

    function _revertWith(bytes memory reason) private pure {
        assembly {
            revert(add(reason, 32), mload(reason))
        }
    }
}

/// @title UpkeepBufferStub
/// @notice Buffer stand-in with a rebalance probe set by the test.
contract UpkeepBufferStub {
    bool public canRebalance;

    function setCanRebalance(bool on) external {
        canRebalance = on;
    }

    function rebalance() external {}
}

/// @title UpkeepRouterStub
/// @notice Router stand-in exposing the timestamp of its last batch.
contract UpkeepRouterStub {
    uint64 public lastBatchTimestamp;

    function setLastBatchTimestamp(uint64 ts) external {
        lastBatchTimestamp = ts;
    }
}

/// @title UpkeepConfigStub
/// @notice Config stand-in exposing the router's batch cooldown.
contract UpkeepConfigStub {
    uint256 public minRebalanceCooldown;

    constructor(uint256 cooldown) {
        minRebalanceCooldown = cooldown;
    }
}
