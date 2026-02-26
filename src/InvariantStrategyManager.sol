// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolId} from "v4-core/src/types/PoolId.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {IInvariantHook, StrategyParams, Regime} from "./interfaces/IInvariantHook.sol";
import {InvariantRiskOracle} from "./InvariantRiskOracle.sol";
import {RegimeLib} from "./libraries/RegimeLib.sol";

/**
 * @title InvariantStrategyManager
 * @notice The bridge between the offchain strategy engine and the onchain oracle.
 *
 * TRUST MODEL:
 *   - Owner = Invariant multisig (ultimately controls everything)
 *   - Operators = trusted signers authorized to submit strategy updates
 *   - Each update is signed by an operator and submitted onchain
 *
 * WHAT OPERATORS DO (offchain loop):
 *   1. Monitor pool state via node RPC (slot0, liquidity, recent swaps)
 *   2. Compute regime + optimal fee + range bounds using AI strategy engine
 *   3. Call updatePool() or updateRegime() here with the new params
 *   4. This writes to InvariantRiskOracle
 *   5. Next hook callback reads from oracle and enforces updated params
 *
 * OPERATOR AUTHORIZATION:
 *   Operators are whitelisted addresses. In a production system with EigenLayer,
 *   operators would register via EigenLayer's AVS framework and post slashable
 *   stake — similar to UniCow's AVS design. For now, simple whitelist.
 *
 * NOTE ON SIGNATURE SCHEME:
 *   Full EigenLayer AVS integration would use EigenLayer's ECDSA aggregation
 *   to require M-of-N operator signatures before any state update.
 *   The `submitWithSignatures` function below is the hook point for that.
 */
contract InvariantStrategyManager {
    using PoolIdLibrary for PoolKey;
    using RegimeLib for *;

    // ── Storage ───────────────────────────────────────────────────────────────

    address public owner;
    InvariantRiskOracle public oracle;

    /// @notice Whitelisted operator addresses
    mapping(address => bool) public isOperator;

    /// @notice Per-pool: last block an update was submitted.
    /// Prevents rapid-fire updates that could be used to manipulate fees.
    mapping(PoolId => uint256) public lastUpdateBlock;

    /// @notice Minimum blocks between updates (rate limiting).
    uint256 public minUpdateInterval = 10; // ~20 seconds on Base

    /// @notice Nonce per operator to prevent replay attacks on signed updates.
    mapping(address => uint256) public nonces;

    // ── Events ────────────────────────────────────────────────────────────────

    event OperatorAdded(address indexed operator);
    event OperatorRemoved(address indexed operator);
    event PoolRegistered(PoolId indexed poolId, address indexed by);
    event RegimeUpdated(PoolId indexed poolId, Regime oldRegime, Regime newRegime, address indexed by);
    event FullParamsUpdated(PoolId indexed poolId, address indexed by);
    event UpdateIntervalChanged(uint256 newInterval);

    // ── Errors ────────────────────────────────────────────────────────────────

    error NotOwner();
    error NotOperator(address caller);
    error UpdateTooFrequent(PoolId poolId, uint256 blocksSinceLastUpdate, uint256 required);
    error InvalidParams(string reason);
    error InvalidSignature();

    // ── Constructor ───────────────────────────────────────────────────────────

    constructor(address _owner, address _oracle) {
        owner   = _owner;
        oracle  = InvariantRiskOracle(_oracle);
    }

    // ── Modifiers ─────────────────────────────────────────────────────────────

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyOperator() {
        if (!isOperator[msg.sender] && msg.sender != owner) revert NotOperator(msg.sender);
        _;
    }

    modifier rateLimited(PoolId poolId) {
        uint256 blocksSince = block.number - lastUpdateBlock[poolId];
        if (lastUpdateBlock[poolId] != 0 && blocksSince < minUpdateInterval) {
            revert UpdateTooFrequent(poolId, blocksSince, minUpdateInterval);
        }
        _;
        lastUpdateBlock[poolId] = block.number;
    }

    // ── Admin ─────────────────────────────────────────────────────────────────

    function addOperator(address op) external onlyOwner {
        isOperator[op] = true;
        emit OperatorAdded(op);
    }

    function removeOperator(address op) external onlyOwner {
        isOperator[op] = false;
        emit OperatorRemoved(op);
    }

    function setMinUpdateInterval(uint256 blocks) external onlyOwner {
        minUpdateInterval = blocks;
        emit UpdateIntervalChanged(blocks);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        owner = newOwner;
    }

    // ── Pool registration ─────────────────────────────────────────────────────

    /**
     * @notice Register a new pool with Invariant.
     * Initializes strategy params with sensible defaults.
     * Only callable by owner.
     *
     * @param poolKey       Uniswap v4 pool key
     * @param tickBoundLow  Initial lower tick bound for new positions
     * @param tickBoundHigh Initial upper tick bound for new positions
     * @param minRangeWidth Minimum (tickUpper - tickLower) allowed
     * @param minLiquidity  TVL floor — removing below this reverts
     */
    function registerPool(
        PoolKey calldata poolKey,
        int24 tickBoundLow,
        int24 tickBoundHigh,
        int24 minRangeWidth,
        uint128 minLiquidity
    ) external onlyOwner {
        if (tickBoundHigh <= tickBoundLow) revert InvalidParams("tickBoundHigh <= tickBoundLow");
        if (minRangeWidth <= 0) revert InvalidParams("minRangeWidth <= 0");

        PoolId poolId = poolKey.toId();

        StrategyParams memory initial = StrategyParams({
            tickLowerBound: tickBoundLow,
            tickUpperBound: tickBoundHigh,
            minRangeWidth:  minRangeWidth,
            feeOverride:    0,
            circuitBreaker: false,
            regime:         Regime.LOW,
            lastUpdated:    uint48(block.timestamp)
        });

        oracle.registerPool(poolId, initial, minLiquidity);
        lastUpdateBlock[poolId] = block.number;
        emit PoolRegistered(poolId, msg.sender);
    }

    // ── Strategy updates (operator callable) ─────────────────────────────────

    /**
     * @notice Update only the regime and fee override for a pool.
     * This is the hot path — called frequently as market conditions change.
     * Rate-limited to prevent manipulation.
     *
     * @param poolId      The pool to update
     * @param newRegime   New risk regime
     * @param feeOverride Dynamic fee override (0 = computed from regime)
     * @param enableCB    Whether to enable circuit breaker (only in HIGH regime)
     */
    function updateRegime(
        PoolId poolId,
        Regime newRegime,
        uint24 feeOverride,
        bool enableCB
    ) external onlyOperator rateLimited(poolId) {
        // Circuit breaker may only be enabled in HIGH regime
        if (enableCB && newRegime != Regime.HIGH) {
            revert InvalidParams("Circuit breaker only valid in HIGH regime");
        }

        StrategyParams memory current = oracle.params(poolId);
        Regime oldRegime = current.regime;

        oracle.updateRegime(poolId, newRegime, feeOverride);

        // Update circuit breaker flag separately if changed
        if (current.circuitBreaker != enableCB) {
            current.circuitBreaker = enableCB;
            current.regime         = newRegime;
            current.feeOverride    = feeOverride;
            current.lastUpdated    = uint48(block.timestamp);
            oracle.updateParams(poolId, current);
        }

        emit RegimeUpdated(poolId, oldRegime, newRegime, msg.sender);
    }

    /**
     * @notice Full strategy params update — regime, fee, range bounds, and circuit breaker.
     * Called less frequently than updateRegime (e.g. after a full rebalance signal).
     *
     * @param poolId     The pool to update
     * @param newParams  New strategy params
     */
    function updatePool(
        PoolId poolId,
        StrategyParams calldata newParams
    ) external onlyOperator rateLimited(poolId) {
        // Validate
        if (newParams.tickUpperBound <= newParams.tickLowerBound) {
            revert InvalidParams("tickUpperBound <= tickLowerBound");
        }
        if (newParams.minRangeWidth <= 0) {
            revert InvalidParams("minRangeWidth <= 0");
        }
        if (newParams.circuitBreaker && newParams.regime != Regime.HIGH) {
            revert InvalidParams("Circuit breaker only valid in HIGH regime");
        }
        if (newParams.feeOverride > 1_000_000) {
            revert InvalidParams("feeOverride > 100%");
        }

        oracle.updateParams(poolId, newParams);
        emit FullParamsUpdated(poolId, msg.sender);
    }

    /**
     * @notice Update only the range bounds (tick lower/upper constraints).
     * Called when the strategy decides to rebalance to a new range.
     */
    function updateRangeBounds(
        PoolId poolId,
        int24 tickLowerBound,
        int24 tickUpperBound,
        int24 minRangeWidth
    ) external onlyOperator rateLimited(poolId) {
        if (tickUpperBound <= tickLowerBound) revert InvalidParams("upper <= lower");
        if (minRangeWidth <= 0) revert InvalidParams("minRangeWidth <= 0");

        oracle.updateRangeBounds(poolId, tickLowerBound, tickUpperBound, minRangeWidth);
    }

    /**
     * @notice Update the TVL floor for a pool.
     */
    function updateMinimumLiquidity(
        PoolId poolId,
        uint128 newMinimum
    ) external onlyOwner {
        oracle.updateMinimumLiquidity(poolId, newMinimum);
    }

    // ── EigenLayer AVS hook (future) ──────────────────────────────────────────

    /**
     * @notice Submit a signed strategy update from multiple operators.
     * This is the EigenLayer AVS integration point. In production:
     *   - Operators run BLS keys registered with EigenLayer
     *   - Aggregated BLS signature verifies M-of-N quorum approval
     *   - This prevents any single operator from unilaterally manipulating fees
     *
     * Currently a placeholder — implement with EigenLayer's ECDSA aggregation lib.
     *
     * @param poolId     Pool to update
     * @param newParams  New strategy params
     * @param signatures Aggregated operator signatures (EigenLayer ECDSA bundle)
     */
    function submitWithSignatures(
        PoolId poolId,
        StrategyParams calldata newParams,
        bytes calldata signatures
    ) external {
        // TODO: verify EigenLayer quorum signatures
        // IEigenLayerAVS.verifyQuorum(poolId, abi.encode(newParams), signatures);
        // For now: require at least 1 operator signature
        // In production: require M-of-N from EigenLayer-registered operators
        revert("EigenLayer AVS integration not yet implemented");
    }

    // ── View ──────────────────────────────────────────────────────────────────

    function getParams(PoolId poolId) external view returns (StrategyParams memory) {
        return oracle.params(poolId);
    }

    function isPoolRegistered(PoolId poolId) external view returns (bool) {
        return oracle.isRegistered(poolId);
    }
}
