// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IWarmAdapter} from "../../src/interfaces/IWarmAdapter.sol";

/// @title WarmAdapterStub
/// @notice Holds warm cash and returns what it is asked for, up to its balance, less a loss set by the test.
contract WarmAdapterStub is IWarmAdapter {
    address public immutable asset;
    address public immutable coreVault;
    uint256 public lossUnits;

    constructor(address asset_, address core_) {
        asset = asset_;
        coreVault = core_;
    }

    function setLossUnits(uint256 units) external {
        lossUnits = units;
    }

    function totalAssets() external view returns (uint256) {
        return IERC20(asset).balanceOf(address(this));
    }

    function deposit(uint256 amount) external returns (uint256) {
        IERC20(asset).transferFrom(coreVault, address(this), amount);
        return amount;
    }

    function withdraw(uint256 amount, address to) external returns (uint256 sent) {
        uint256 held = IERC20(asset).balanceOf(address(this));
        if (amount > held) amount = held;
        uint256 lost = amount < lossUnits ? amount : lossUnits;
        sent = amount - lost;
        IERC20(asset).transfer(address(0xdead), lost);
        IERC20(asset).transfer(to, sent);
    }
}
