// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/**
 * @title BaseHook
 * @notice Minimal BaseHook — no v4-periphery dependency.
 *
 * NOTE ON ADDRESS VALIDATION:
 * The original Uniswap BaseHook calls validateHookPermissions() in the constructor,
 * but this always fails with CREATE2 deployment because the contract code doesn't
 * exist at the target address until AFTER the constructor completes. We validate
 * lazily in afterDeploy() instead, which the deploy script must call explicitly.
 *
 * Pattern:
 *   hook = new InvariantHook{salt: salt}(...);   // deploy
 *   hook.afterDeploy();                           // validate address bits
 */

import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/src/types/BeforeSwapDelta.sol";

abstract contract BaseHook is IHooks {

    error NotPoolManager();
    error HookNotImplemented();
    error HookAddressInvalid();

    IPoolManager public immutable poolManager;

    constructor(IPoolManager _poolManager) {
        poolManager = _poolManager;
        // ⚠️  Do NOT validate hook address here.
        // During CREATE2 deployment the constructor runs at a temp address;
        // the target address has no code yet so getHookPermissions() would
        // staticcall into empty bytecode and revert. Call afterDeploy() instead.
    }

    /**
     * @notice Call this immediately after CREATE2 deployment to validate the
     *         hook address has the correct permission flags in its lower bits.
     * @dev    Only validates — reverts if the address is wrong, succeeds silently if correct.
     *         Anyone can call this; it's a pure sanity-check with no state changes.
     */
    function afterDeploy() external view {
        Hooks.validateHookPermissions(IHooks(address(this)), getHookPermissions());
    }

    // Override this to be a no-op in tests via a subclass
    function validateHookAddress(BaseHook) internal pure virtual {}

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        _;
    }

    /// @notice Return the hook permission flags. Must be implemented by subclass.
    function getHookPermissions() public pure virtual returns (Hooks.Permissions memory);

    // ── Public entry points (called by PoolManager) ───────────────────────────

    function beforeInitialize(address sender, PoolKey calldata key, uint160 sqrtPriceX96)
        external onlyPoolManager returns (bytes4)
    {
        return _beforeInitialize(sender, key, sqrtPriceX96);
    }

    function afterInitialize(address sender, PoolKey calldata key, uint160 sqrtPriceX96, int24 tick)
        external onlyPoolManager returns (bytes4)
    {
        return _afterInitialize(sender, key, sqrtPriceX96, tick);
    }

    function beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata params,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4) {
        return _beforeAddLiquidity(sender, key, params, hookData);
    }

    function afterAddLiquidity(
        address sender,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta feeDelta,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4, BalanceDelta) {
        return _afterAddLiquidity(sender, key, params, delta, feeDelta, hookData);
    }

    function beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata params,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4) {
        return _beforeRemoveLiquidity(sender, key, params, hookData);
    }

    function afterRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        IPoolManager.ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta feeDelta,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4, BalanceDelta) {
        return _afterRemoveLiquidity(sender, key, params, delta, feeDelta, hookData);
    }

    function beforeSwap(
        address sender,
        PoolKey calldata key,
        IPoolManager.SwapParams calldata params,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4, BeforeSwapDelta, uint24) {
        return _beforeSwap(sender, key, params, hookData);
    }

    function afterSwap(
        address sender,
        PoolKey calldata key,
        IPoolManager.SwapParams calldata params,
        BalanceDelta delta,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4, int128) {
        return _afterSwap(sender, key, params, delta, hookData);
    }

    function beforeDonate(
        address sender,
        PoolKey calldata key,
        uint256 amount0,
        uint256 amount1,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4) {
        return _beforeDonate(sender, key, amount0, amount1, hookData);
    }

    function afterDonate(
        address sender,
        PoolKey calldata key,
        uint256 amount0,
        uint256 amount1,
        bytes calldata hookData
    ) external onlyPoolManager returns (bytes4) {
        return _afterDonate(sender, key, amount0, amount1, hookData);
    }

    // ── Internal hooks — override these ──────────────────────────────────────

    function _beforeInitialize(address, PoolKey calldata, uint160)
        internal virtual returns (bytes4) { revert HookNotImplemented(); }

    function _afterInitialize(address, PoolKey calldata, uint160, int24)
        internal virtual returns (bytes4) { revert HookNotImplemented(); }

    function _beforeAddLiquidity(
        address, PoolKey calldata, IPoolManager.ModifyLiquidityParams calldata, bytes calldata
    ) internal virtual returns (bytes4) { revert HookNotImplemented(); }

    function _afterAddLiquidity(
        address, PoolKey calldata, IPoolManager.ModifyLiquidityParams calldata,
        BalanceDelta, BalanceDelta, bytes calldata
    ) internal virtual returns (bytes4, BalanceDelta) { revert HookNotImplemented(); }

    function _beforeRemoveLiquidity(
        address, PoolKey calldata, IPoolManager.ModifyLiquidityParams calldata, bytes calldata
    ) internal virtual returns (bytes4) { revert HookNotImplemented(); }

    function _afterRemoveLiquidity(
        address, PoolKey calldata, IPoolManager.ModifyLiquidityParams calldata,
        BalanceDelta, BalanceDelta, bytes calldata
    ) internal virtual returns (bytes4, BalanceDelta) { revert HookNotImplemented(); }

    function _beforeSwap(
        address, PoolKey calldata, IPoolManager.SwapParams calldata, bytes calldata
    ) internal virtual returns (bytes4, BeforeSwapDelta, uint24) { revert HookNotImplemented(); }

    function _afterSwap(
        address, PoolKey calldata, IPoolManager.SwapParams calldata, BalanceDelta, bytes calldata
    ) internal virtual returns (bytes4, int128) { revert HookNotImplemented(); }

    function _beforeDonate(
        address, PoolKey calldata, uint256, uint256, bytes calldata
    ) internal virtual returns (bytes4) { revert HookNotImplemented(); }

    function _afterDonate(
        address, PoolKey calldata, uint256, uint256, bytes calldata
    ) internal virtual returns (bytes4) { revert HookNotImplemented(); }
}
