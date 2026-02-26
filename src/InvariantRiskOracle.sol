// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolId} from "v4-core/src/types/PoolId.sol";
import {IInvariantHook, StrategyParams, TwapAccumulator, Regime} from "./interfaces/IInvariantHook.sol";

/**
 * @title InvariantRiskOracle
 * @notice Stores per-pool strategy params and TWAP accumulators.
 *
 * This is the single source of truth that:
 *   - InvariantHook reads in every callback (beforeSwap, beforeAddLiquidity, etc.)
 *   - InvariantStrategyManager writes to when the offchain engine signals a change
 *
 * TRUST MODEL:
 *   - Only the InvariantStrategyManager can update strategy params
 *   - Only the InvariantHook can update TWAP accumulators (written in afterSwap)
 *   - Owner can update the strategyManager and hook addresses
 *
 * DESIGN CHOICE — why a separate oracle contract?
 *   We separate storage from logic so that:
 *   1. The hook can be upgraded (new hook address) without losing strategy state
 *   2. Multiple hooks can theoretically read from the same oracle
 *   3. Strategy params can be updated atomically without touching hook code
 */
contract InvariantRiskOracle {

    // ── Storage ───────────────────────────────────────────────────────────────

    address public owner;
    address public hook;            // InvariantHook — can update TWAP accumulators
    address public strategyManager; // InvariantStrategyManager — can update strategy params

    /// @notice Strategy params per pool. Zero-value = pool not registered.
    mapping(PoolId => StrategyParams) private _params;

    /// @notice TWAP accumulators per pool. Updated by hook in afterSwap.
    mapping(PoolId => TwapAccumulator) private _twap;

    /// @notice Minimum liquidity floor per pool. Updated by strategy manager.
    mapping(PoolId => uint128) public minimumLiquidity;

    /// @notice Whether a pool has been registered (params initialized).
    mapping(PoolId => bool) public isRegistered;

    // ── Events ────────────────────────────────────────────────────────────────

    event PoolRegistered(PoolId indexed poolId, address indexed by);
    event ParamsUpdated(PoolId indexed poolId, Regime regime, uint24 feeOverride);
    event TwapUpdated(PoolId indexed poolId, int56 tickCumulative, int24 lastTick);
    event HookUpdated(address newHook);
    event StrategyManagerUpdated(address newManager);

    // ── Errors ────────────────────────────────────────────────────────────────

    error NotOwner();
    error NotHook();
    error NotStrategyManager();
    error PoolAlreadyRegistered(PoolId poolId);
    error PoolNotRegistered(PoolId poolId);

    // ── Constructor ───────────────────────────────────────────────────────────

    constructor(address _owner) {
        owner = _owner;
    }

    // ── Modifiers ─────────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyHook() {
        if (msg.sender != hook) revert NotHook();
        _;
    }

    modifier onlyStrategyManager() {
        if (msg.sender != strategyManager) revert NotStrategyManager();
        _;
    }

    modifier onlyRegistered(PoolId poolId) {
        if (!isRegistered[poolId]) revert PoolNotRegistered(poolId);
        _;
    }

    // ── Admin ─────────────────────────────────────────────────────────────────

    function setHook(address _hook) external onlyOwner {
        hook = _hook;
        emit HookUpdated(_hook);
    }

    function setStrategyManager(address _manager) external onlyOwner {
        strategyManager = _manager;
        emit StrategyManagerUpdated(_manager);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }

    // ── Pool registration ─────────────────────────────────────────────────────

    /**
     * @notice Register a pool with initial strategy params.
     * Can only be called once per pool. Called by InvariantStrategyManager
     * when Invariant starts managing a new pool.
     *
     * @param poolId           The v4 pool identifier (keccak256 of pool key)
     * @param initialParams    Initial strategy params
     * @param minLiquidity     TVL floor — hook will revert removals below this
     */
    function registerPool(
        PoolId poolId,
        StrategyParams calldata initialParams,
        uint128 minLiquidity
    ) external onlyStrategyManager {
        if (isRegistered[poolId]) revert PoolAlreadyRegistered(poolId);

        _params[poolId] = initialParams;
        _twap[poolId]   = TwapAccumulator({
            tickCumulative:  0,
            lastTimestamp:   uint32(block.timestamp),
            lastTick:        0,
            cumulativeVolume: 0
        });
        minimumLiquidity[poolId] = minLiquidity;
        isRegistered[poolId]     = true;

        emit PoolRegistered(poolId, msg.sender);
    }

    // ── Strategy params ───────────────────────────────────────────────────────

    /**
     * @notice Read strategy params for a pool.
     * Called by InvariantHook in every callback.
     */
    function params(PoolId poolId) external view returns (StrategyParams memory) {
        return _params[poolId];
    }

    /**
     * @notice Update strategy params for a registered pool.
     * Only callable by InvariantStrategyManager (which is controlled by the
     * offchain strategy engine via trusted operators).
     *
     * This is the key write path:
     *   offchain engine → operator tx → strategyManager.updatePool() → oracle.updateParams()
     */
    function updateParams(
        PoolId poolId,
        StrategyParams calldata newParams
    ) external onlyStrategyManager onlyRegistered(poolId) {
        _params[poolId] = newParams;
        emit ParamsUpdated(poolId, newParams.regime, newParams.feeOverride);
    }

    /**
     * @notice Update only the regime (lighter weight than full params update).
     * Used when the strategy engine detects a regime shift mid-block.
     */
    function updateRegime(
        PoolId poolId,
        Regime newRegime,
        uint24 newFeeOverride
    ) external onlyStrategyManager onlyRegistered(poolId) {
        _params[poolId].regime      = newRegime;
        _params[poolId].feeOverride = newFeeOverride;
        _params[poolId].lastUpdated = uint48(block.timestamp);
        emit ParamsUpdated(poolId, newRegime, newFeeOverride);
    }

    /**
     * @notice Update range bounds.
     * Called when the strategy engine decides to rebalance the allowed range.
     */
    function updateRangeBounds(
        PoolId poolId,
        int24 tickLowerBound,
        int24 tickUpperBound,
        int24 minRangeWidth
    ) external onlyStrategyManager onlyRegistered(poolId) {
        StrategyParams storage p = _params[poolId];
        p.tickLowerBound = tickLowerBound;
        p.tickUpperBound = tickUpperBound;
        p.minRangeWidth  = minRangeWidth;
        p.lastUpdated    = uint48(block.timestamp);
    }

    /**
     * @notice Set/update the TVL floor.
     */
    function updateMinimumLiquidity(
        PoolId poolId,
        uint128 newMinimum
    ) external onlyStrategyManager onlyRegistered(poolId) {
        minimumLiquidity[poolId] = newMinimum;
    }

    // ── TWAP accumulators ─────────────────────────────────────────────────────

    /**
     * @notice Read TWAP accumulator for a pool.
     */
    function twap(PoolId poolId) external view returns (TwapAccumulator memory) {
        return _twap[poolId];
    }

    /**
     * @notice Update TWAP accumulator. Only callable by InvariantHook (in afterSwap).
     * The hook calls this after every swap to maintain the onchain TWAP.
     */
    function updateTwap(
        PoolId poolId,
        int56  newTickCumulative,
        int24  newLastTick,
        uint32 newTimestamp,
        uint128 volumeDelta
    ) external onlyHook {
        TwapAccumulator storage acc = _twap[poolId];
        acc.tickCumulative  = newTickCumulative;
        acc.lastTick        = newLastTick;
        acc.lastTimestamp   = newTimestamp;
        acc.cumulativeVolume += volumeDelta;
        emit TwapUpdated(poolId, newTickCumulative, newLastTick);
    }
}
