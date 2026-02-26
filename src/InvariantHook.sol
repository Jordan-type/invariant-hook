// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "./utils/BaseHook.sol";

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/src/types/BeforeSwapDelta.sol";
import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";

import {IInvariantHook, StrategyParams, TwapAccumulator, Regime} from "./interfaces/IInvariantHook.sol";
import {InvariantRiskOracle} from "./InvariantRiskOracle.sol";
import {RegimeLib} from "./libraries/RegimeLib.sol";

contract InvariantHook is BaseHook, IInvariantHook {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using LPFeeLibrary for uint24;

    address public owner;
    InvariantRiskOracle public oracle;

    constructor(IPoolManager _poolManager, address _oracle, address _owner) BaseHook(_poolManager) {
        oracle = InvariantRiskOracle(_oracle);
        owner  = _owner;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize:                false,
            afterInitialize:                 false,
            beforeAddLiquidity:              true,
            afterAddLiquidity:               true,
            beforeRemoveLiquidity:           true,
            afterRemoveLiquidity:            false,
            beforeSwap:                      true,
            afterSwap:                       true,
            beforeDonate:                    false,
            afterDonate:                     false,
            beforeSwapReturnDelta:           false,
            afterSwapReturnDelta:            false,
            afterAddLiquidityReturnDelta:    false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // ── beforeSwap ────────────────────────────────────────────────────────────

    function _beforeSwap(
        address,
        PoolKey calldata key,
        IPoolManager.SwapParams calldata,
        bytes calldata
    ) internal override returns (bytes4, BeforeSwapDelta, uint24) {
        PoolId poolId = key.toId();

        if (!oracle.isRegistered(poolId)) {
            return (BaseHook.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        StrategyParams memory p = oracle.params(poolId);

        if (p.circuitBreaker && p.regime == Regime.HIGH) {
            emit CircuitBreakerTriggered(poolId, p.regime);
            revert CircuitBreakerActive(poolId, p.regime);
        }

        uint24 effectiveFee = RegimeLib.computeEffectiveFee(key.fee, p.feeOverride, p.regime);
        uint24 feeOverride = effectiveFee != key.fee
            ? effectiveFee | LPFeeLibrary.OVERRIDE_FEE_FLAG
            : 0;

        return (BaseHook.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, feeOverride);
    }

    // ── afterSwap ─────────────────────────────────────────────────────────────
    // Split into two internal helpers to avoid stack-too-deep.

    function _afterSwap(
        address,
        PoolKey calldata key,
        IPoolManager.SwapParams calldata,
        BalanceDelta delta,
        bytes calldata
    ) internal override returns (bytes4, int128) {
        PoolId poolId = key.toId();

        if (!oracle.isRegistered(poolId)) {
            return (BaseHook.afterSwap.selector, 0);
        }

        _updateTwapAndEmit(poolId, key.fee, delta);

        return (BaseHook.afterSwap.selector, 0);
    }

    /// @dev Separated to keep _afterSwap stack depth under 16.
    function _updateTwapAndEmit(PoolId poolId, uint24 fee, BalanceDelta delta) private {
        (uint160 sqrtPriceX96, int24 currentTick, , ) = poolManager.getSlot0(poolId);

        // Update TWAP
        TwapAccumulator memory acc = oracle.twap(poolId);
        TwapAccumulator memory updated = RegimeLib.updateTwap(acc, currentTick, uint32(block.timestamp));

        int128 amt0 = delta.amount0();
        uint128 vol = amt0 < 0 ? uint128(uint256(uint128(-amt0))) : uint128(uint128(amt0));

        oracle.updateTwap(poolId, updated.tickCumulative, updated.lastTick, updated.lastTimestamp, vol);

        // Read regime for event (after TWAP update)
        Regime regime = oracle.params(poolId).regime;

        emit SwapObserved(poolId, currentTick, sqrtPriceX96, delta.amount0(), delta.amount1(), fee, regime);
        emit TwapUpdated(poolId, updated.tickCumulative, updated.lastTick, updated.lastTimestamp);
    }

    // ── beforeAddLiquidity ────────────────────────────────────────────────────

    function _beforeAddLiquidity(
        address,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata params,
        bytes calldata
    ) internal override returns (bytes4) {
        PoolId poolId = key.toId();

        if (!oracle.isRegistered(poolId)) {
            return BaseHook.beforeAddLiquidity.selector;
        }

        StrategyParams memory p = oracle.params(poolId);
        uint8 errorCode = RegimeLib.validateRange(
            params.tickLower, params.tickUpper,
            p.tickLowerBound, p.tickUpperBound, p.minRangeWidth
        );

        if (errorCode == 1) revert TickLowerBelowBound(params.tickLower, p.tickLowerBound);
        if (errorCode == 2) revert TickUpperAboveBound(params.tickUpper, p.tickUpperBound);
        if (errorCode == 3) revert RangeTooNarrow(params.tickUpper - params.tickLower, p.minRangeWidth);

        return BaseHook.beforeAddLiquidity.selector;
    }

    // ── afterAddLiquidity ─────────────────────────────────────────────────────

    function _afterAddLiquidity(
        address sender,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata params,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        PoolId poolId = key.toId();
        if (oracle.isRegistered(poolId)) {
            emit PositionRegistered(
                poolId, sender, params.tickLower, params.tickUpper,
                params.liquidityDelta > 0 ? uint128(uint256(params.liquidityDelta)) : 0
            );
        }
        return (BaseHook.afterAddLiquidity.selector, BalanceDelta.wrap(0));
    }

    // ── beforeRemoveLiquidity ─────────────────────────────────────────────────

    function _beforeRemoveLiquidity(
        address,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata params,
        bytes calldata
    ) internal override returns (bytes4) {
        PoolId poolId = key.toId();

        if (!oracle.isRegistered(poolId)) {
            return BaseHook.beforeRemoveLiquidity.selector;
        }

        uint128 minLiq = oracle.minimumLiquidity(poolId);
        if (minLiq == 0) return BaseHook.beforeRemoveLiquidity.selector;

        uint128 current = poolManager.getLiquidity(poolId);
        uint128 removal = params.liquidityDelta < 0
            ? uint128(uint256(-params.liquidityDelta))
            : 0;

        if (RegimeLib.checkTvlFloor(current, removal, minLiq)) {
            revert TVLFloorBreached(current, minLiq);
        }

        return BaseHook.beforeRemoveLiquidity.selector;
    }

    // ── Views ─────────────────────────────────────────────────────────────────

    function strategyParams(PoolId poolId) external view override returns (StrategyParams memory) {
        return oracle.params(poolId);
    }

    function twapAccumulator(PoolId poolId) external view override returns (TwapAccumulator memory) {
        return oracle.twap(poolId);
    }

    function strategyManager() external view override returns (address) {
        return oracle.strategyManager();
    }

    // ── Admin ─────────────────────────────────────────────────────────────────

    function setOracle(address newOracle) external {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        oracle = InvariantRiskOracle(newOracle);
    }

    function transferOwnership(address newOwner) external {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        owner = newOwner;
    }
}
