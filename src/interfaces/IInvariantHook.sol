// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolId} from "v4-core/src/types/PoolId.sol";

/**
 * @title IInvariantHook
 * @notice Events, errors, and types for the Invariant adaptive liquidity hook.
 *
 * ARCHITECTURE OVERVIEW
 * ─────────────────────
 * InvariantHook (this contract) is the onchain enforcement layer.
 * It does NOT make strategy decisions — it enforces them.
 *
 * Offchain strategy engine:
 *   1. Observes pool state (swap events, price, volume, volatility)
 *   2. Computes regime + optimal fee + range bounds
 *   3. Calls InvariantStrategyManager.updatePool() via trusted operator
 *   4. InvariantStrategyManager writes to InvariantRiskOracle
 *
 * Hook callbacks read from InvariantRiskOracle and enforce:
 *   - beforeSwap:            dynamic fee override, circuit breaker
 *   - afterSwap:             TWAP update, volatility accumulator, emit signal
 *   - beforeAddLiquidity:    range constraint enforcement
 *   - afterAddLiquidity:     position registration
 *   - beforeRemoveLiquidity: TVL floor invariant check
 *
 * Strategy loop (offchain):
 *   observe → signal → simulate → execute via hook guard
 */

// ── Regime ────────────────────────────────────────────────────────────────────

/**
 * @notice Risk regime for a pool.
 * LOW    = stable market, narrow range, low fee
 * MEDIUM = moderate volatility, normal range
 * HIGH   = spike / oracle shock, wide range or gate, high fee
 */
enum Regime {
    LOW,
    MEDIUM,
    HIGH
}

// ── Strategy params ───────────────────────────────────────────────────────────

/**
 * @notice Per-pool strategy configuration, written by InvariantStrategyManager
 * and read by the hook in beforeAddLiquidity.
 *
 * @param tickLowerBound   Minimum tickLower for new positions in this pool
 * @param tickUpperBound   Maximum tickUpper for new positions in this pool
 * @param minRangeWidth    Minimum (tickUpper - tickLower) — prevents too-tight positions
 * @param feeOverride      Fee to override lpFee (0 = use pool default). In hundredths of a bip.
 * @param circuitBreaker   If true AND regime == HIGH, beforeSwap reverts
 * @param regime           Current risk regime
 * @param lastUpdated      Block timestamp when params were last set
 */
struct StrategyParams {
    int24   tickLowerBound;
    int24   tickUpperBound;
    int24   minRangeWidth;
    uint24  feeOverride;
    bool    circuitBreaker;
    Regime  regime;
    uint48  lastUpdated;
}

// ── TWAP accumulator ──────────────────────────────────────────────────────────

/**
 * @notice Lightweight onchain TWAP accumulator. The hook updates this in afterSwap.
 * Offchain reads this to compute TWAPs for strategy decisions.
 */
struct TwapAccumulator {
    int56   tickCumulative;    // sum of tick * elapsed_time
    uint32  lastTimestamp;     // last update timestamp
    int24   lastTick;          // most recent tick observed
    uint128 cumulativeVolume;  // total swap volume accumulator (token0 units)
}

// ── Events ────────────────────────────────────────────────────────────────────

interface IInvariantHookEvents {
    /**
     * @notice Emitted in afterSwap. Offchain strategy engine listens to this
     * to update its state and decide if a rebalance signal is needed.
     */
    event SwapObserved(
        PoolId   indexed poolId,
        int24    tick,
        uint160  sqrtPriceX96,
        int128   amount0Delta,
        int128   amount1Delta,
        uint24   feeApplied,
        Regime   regime
    );

    /**
     * @notice Emitted when strategy params are updated by InvariantStrategyManager.
     */
    event StrategyParamsUpdated(
        PoolId   indexed poolId,
        Regime   newRegime,
        uint24   newFeeOverride,
        int24    tickLowerBound,
        int24    tickUpperBound,
        bool     circuitBreaker
    );

    /**
     * @notice Emitted when a position is registered in afterAddLiquidity.
     */
    event PositionRegistered(
        PoolId   indexed poolId,
        address  indexed owner,
        int24    tickLower,
        int24    tickUpper,
        uint128  liquidity
    );

    /**
     * @notice Emitted when beforeSwap circuit breaker activates.
     */
    event CircuitBreakerTriggered(
        PoolId indexed poolId,
        Regime regime
    );

    /**
     * @notice Emitted when TWAP accumulator is updated.
     */
    event TwapUpdated(
        PoolId  indexed poolId,
        int56   tickCumulative,
        int24   tick,
        uint32  timestamp
    );
}

// ── Errors ────────────────────────────────────────────────────────────────────

interface IInvariantHookErrors {
    /// @notice beforeSwap reverted because circuit breaker is active in HIGH regime
    error CircuitBreakerActive(PoolId poolId, Regime regime);

    /// @notice beforeAddLiquidity: tickLower is below the strategy's allowed minimum
    error TickLowerBelowBound(int24 provided, int24 minimum);

    /// @notice beforeAddLiquidity: tickUpper is above the strategy's allowed maximum
    error TickUpperAboveBound(int24 provided, int24 maximum);

    /// @notice beforeAddLiquidity: range is too narrow (tickUpper - tickLower < minRangeWidth)
    error RangeTooNarrow(int24 width, int24 minimum);

    /// @notice beforeRemoveLiquidity: removing would breach TVL floor invariant
    error TVLFloorBreached(uint128 currentLiquidity, uint128 minimumLiquidity);

    /// @notice Caller is not the authorized strategy manager
    error NotStrategyManager(address caller);

    /// @notice Caller is not the hook owner
    error NotOwner(address caller);

    /// @notice Pool is not registered with Invariant
    error PoolNotRegistered(PoolId poolId);

    /// @notice Strategy params have not been initialized for this pool
    error ParamsNotInitialized(PoolId poolId);
}

interface IInvariantHook is IInvariantHookEvents, IInvariantHookErrors {
    function strategyParams(PoolId poolId) external view returns (StrategyParams memory);
    function twapAccumulator(PoolId poolId) external view returns (TwapAccumulator memory);
    function strategyManager() external view returns (address);
}
