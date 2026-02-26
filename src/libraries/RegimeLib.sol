// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IInvariantHook, Regime, TwapAccumulator} from "../interfaces/IInvariantHook.sol";

/**
 * @title RegimeLib
 * @notice Pure/view helpers for regime transitions, TWAP math, and fee computation.
 * Used internally by InvariantHook. No state — all functions are pure or view.
 */
library RegimeLib {

    // ── TWAP math ─────────────────────────────────────────────────────────────

    /**
     * @notice Update the tick cumulative accumulator.
     * Called in afterSwap with the new tick.
     */
    function updateTwap(
        TwapAccumulator memory acc,
        int24 newTick,
        uint32 currentTime
    ) internal pure returns (TwapAccumulator memory) {
        uint32 elapsed = currentTime - acc.lastTimestamp;
        if (elapsed > 0) {
            acc.tickCumulative += int56(acc.lastTick) * int56(uint56(elapsed));
        }
        acc.lastTick = newTick;
        acc.lastTimestamp = currentTime;
        return acc;
    }

    /**
     * @notice Compute TWAP tick over a window (secondsAgo).
     * Uses the stored tickCumulative and the current time.
     * Returns the arithmetic mean tick over the window.
     */
    function computeTwapTick(
        TwapAccumulator memory acc,
        uint32 currentTime,
        uint32 secondsAgo
    ) internal pure returns (int24 twapTick) {
        if (secondsAgo == 0) return acc.lastTick;

        uint32 windowStart = currentTime - secondsAgo;
        if (acc.lastTimestamp < windowStart) {
            // No update in window — use last known tick
            return acc.lastTick;
        }

        // Approximate: current cumulative at currentTime
        int56 currentCumulative = acc.tickCumulative
            + int56(acc.lastTick) * int56(uint56(currentTime - acc.lastTimestamp));

        // We don't store historical checkpoints in this lightweight version.
        // For full historical TWAP, store checkpoints array (like Uniswap v3).
        // This returns an approximation based on the full cumulative.
        int56 elapsed = int56(uint56(currentTime - acc.lastTimestamp));
        if (elapsed == 0) return acc.lastTick;

        return int24(currentCumulative / elapsed);
    }

    // ── Fee computation ───────────────────────────────────────────────────────

    /**
     * @notice Compute the effective fee based on regime and base fee.
     *
     * Fee schedule (Invariant-specific):
     *   LOW    regime: 80% of base fee   (narrow range, tight market)
     *   MEDIUM regime: 100% of base fee  (default)
     *   HIGH   regime: 150% of base fee  (volatility premium for LPs)
     *
     * If feeOverride > 0, use that instead of the computed fee.
     * Fee is in hundredths of a bip (same as Uniswap v4 lpFee).
     * Max fee in v4 is 1_000_000 (100%).
     */
    function computeEffectiveFee(
        uint24 baseFee,
        uint24 feeOverride,
        Regime regime
    ) internal pure returns (uint24 fee) {
        if (feeOverride > 0) return feeOverride;

        if (regime == Regime.LOW) {
            // 80% of base
            fee = uint24((uint256(baseFee) * 80) / 100);
        } else if (regime == Regime.MEDIUM) {
            fee = baseFee;
        } else {
            // HIGH: 150% of base, capped at 1_000_000
            uint256 computed = (uint256(baseFee) * 150) / 100;
            fee = computed > 1_000_000 ? 1_000_000 : uint24(computed);
        }
    }

    // ── Regime transitions ────────────────────────────────────────────────────

    /**
     * @notice Derive a regime from the deviation between current tick and TWAP tick.
     * This is used by InvariantStrategyManager offchain but can also be called
     * onchain for emergency regime detection.
     *
     * Thresholds (configurable off this function via params in the manager):
     *   |tick - twapTick| < 50  ticks → LOW
     *   |tick - twapTick| < 200 ticks → MEDIUM
     *   otherwise                     → HIGH
     *
     * @param currentTick  Current pool tick (from slot0)
     * @param twapTick     TWAP tick computed over window
     * @param lowThreshold Tick deviation below which regime is LOW
     * @param highThreshold Tick deviation above which regime is HIGH
     */
    function deriveRegime(
        int24 currentTick,
        int24 twapTick,
        int24 lowThreshold,
        int24 highThreshold
    ) internal pure returns (Regime) {
        int24 deviation = currentTick > twapTick
            ? currentTick - twapTick
            : twapTick - currentTick;

        if (deviation < lowThreshold) return Regime.LOW;
        if (deviation >= highThreshold) return Regime.HIGH;
        return Regime.MEDIUM;
    }

    // ── Range validation ──────────────────────────────────────────────────────

    /**
     * @notice Check whether a proposed [tickLower, tickUpper] is within strategy bounds.
     * Returns (isValid, error code):
     *   0 = valid
     *   1 = tickLower too low
     *   2 = tickUpper too high
     *   3 = range too narrow
     */
    function validateRange(
        int24 tickLower,
        int24 tickUpper,
        int24 boundLower,
        int24 boundUpper,
        int24 minWidth
    ) internal pure returns (uint8 errorCode) {
        if (tickLower < boundLower) return 1;
        if (tickUpper > boundUpper) return 2;
        if ((tickUpper - tickLower) < minWidth) return 3;
        return 0;
    }

    // ── TVL floor ─────────────────────────────────────────────────────────────

    /**
     * @notice Check if removing liquidityDelta would breach the TVL floor.
     * @param currentLiquidity  Current total active liquidity
     * @param liquidityDelta    Amount being removed (positive value)
     * @param minimumLiquidity  Floor set by strategy params
     */
    function checkTvlFloor(
        uint128 currentLiquidity,
        uint128 liquidityDelta,
        uint128 minimumLiquidity
    ) internal pure returns (bool breached) {
        if (currentLiquidity <= liquidityDelta) return minimumLiquidity > 0;
        return (currentLiquidity - liquidityDelta) < minimumLiquidity;
    }
}
