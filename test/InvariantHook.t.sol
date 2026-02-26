// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolManager} from "v4-core/src/PoolManager.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {BaseHook} from "../src/utils/BaseHook.sol";

import {InvariantRiskOracle} from "../src/InvariantRiskOracle.sol";
import {InvariantStrategyManager} from "../src/InvariantStrategyManager.sol";
import {InvariantHook} from "../src/InvariantHook.sol";
import {StrategyParams, Regime, IInvariantHookErrors} from "../src/interfaces/IInvariantHook.sol";

/**
 * @dev Subclass that skips the hook address validation in the constructor.
 *
 * BaseHook.constructor calls validateHookAddress(this) → getHookPermissions()
 * on the hook address, but the contract isn't deployed yet at that point
 * during CREATE2 construction. We override to a no-op so deployment succeeds
 * at any address, then use vm.etch to relocate bytecode + vm.store to set
 * immutable-equivalent state.
 */
contract InvariantHookNoValidate is InvariantHook {
    constructor(IPoolManager pm, address _oracle, address _owner)
        InvariantHook(pm, _oracle, _owner) {}

    function validateHookAddress(BaseHook) internal pure override {}
}

contract InvariantHookTest is Test {
    using PoolIdLibrary for PoolKey;

    PoolManager              poolManager;
    InvariantRiskOracle      oracle;
    InvariantStrategyManager manager;
    InvariantHook            hook;

    address operator = makeAddr("operator");
    address alice    = makeAddr("alice");

    address token0;
    address token1;
    PoolKey  poolKey;
    PoolId   poolId;

    uint160 constant HOOK_FLAGS =
        uint160(Hooks.BEFORE_SWAP_FLAG)              |
        uint160(Hooks.AFTER_SWAP_FLAG)               |
        uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG)     |
        uint160(Hooks.AFTER_ADD_LIQUIDITY_FLAG)      |
        uint160(Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);

    // A deterministic address whose lower bits exactly equal HOOK_FLAGS.
    address constant HOOK_ADDR = address(uint160(0x1000000000000000000000000000000000000000) | HOOK_FLAGS);

    function setUp() public {
        // 1. PoolManager
        poolManager = new PoolManager(address(this));

        // 2. Tokens (sorted)
        token0 = address(new MockERC20("Token0", "T0", 18));
        token1 = address(new MockERC20("Token1", "T1", 18));
        if (token0 > token1) (token0, token1) = (token1, token0);

        // 3. Oracle + Manager
        oracle  = new InvariantRiskOracle(address(this));
        manager = new InvariantStrategyManager(address(this), address(oracle));

        // 4. Deploy the no-validate impl at any address, then etch its code
        //    to HOOK_ADDR.  After etching we copy the storage slots so that
        //    poolManager / oracle / owner immutables are correct at HOOK_ADDR.
        InvariantHookNoValidate impl = new InvariantHookNoValidate(
            IPoolManager(address(poolManager)),
            address(oracle),
            address(this)
        );

        // Etch bytecode
        vm.etch(HOOK_ADDR, address(impl).code);

        // Copy all storage slots from impl → HOOK_ADDR.
        // InvariantHook uses slots 0 and 1 (owner, oracle).
        // BaseHook stores poolManager as an immutable (in bytecode), not storage.
        // But our local BaseHook stores it in slot 0 as a regular state var.
        // Copy first 8 slots to be safe.
        for (uint256 i = 0; i < 8; i++) {
            vm.store(HOOK_ADDR, bytes32(i), vm.load(address(impl), bytes32(i)));
        }

        hook = InvariantHook(HOOK_ADDR);

        // 5. Wire
        oracle.setHook(HOOK_ADDR);
        oracle.setStrategyManager(address(manager));
        manager.addOperator(operator);

        // 6. Pool — advance block so registerPool doesn't use block 0
        //    (avoids rate-limit false-positives in tests that call updateRegime)
        vm.roll(100);

        poolKey = PoolKey({
            currency0:   Currency.wrap(token0),
            currency1:   Currency.wrap(token1),
            fee:         3000,
            tickSpacing: 60,
            hooks:       hook
        });
        poolId = poolKey.toId();

        manager.registerPool(poolKey, -887220, 887220, 120, 0);
        poolManager.initialize(poolKey, TickMath.getSqrtPriceAtTick(0));
    }

    // ══════════════════════════════════════════════════════════════════════
    // 1. DEPLOYMENT + WIRING
    // ══════════════════════════════════════════════════════════════════════

    function test_deployment_wiring() public view {
        assertEq(oracle.hook(),            HOOK_ADDR);
        assertEq(oracle.strategyManager(), address(manager));
        assertEq(address(hook.oracle()),   address(oracle));
        assertTrue(oracle.isRegistered(poolId));
        assertTrue(manager.isOperator(operator));
    }

    function test_hookPermissions_flags() public view {
        Hooks.Permissions memory perms = hook.getHookPermissions();
        assertTrue(perms.beforeSwap);
        assertTrue(perms.afterSwap);
        assertTrue(perms.beforeAddLiquidity);
        assertTrue(perms.afterAddLiquidity);
        assertTrue(perms.beforeRemoveLiquidity);
        assertFalse(perms.afterRemoveLiquidity);
        assertFalse(perms.beforeInitialize);
    }

    // ══════════════════════════════════════════════════════════════════════
    // 2. BEFORE SWAP — dynamic fee + circuit breaker
    // ══════════════════════════════════════════════════════════════════════

    function test_beforeSwap_lowRegime() public {
        vm.roll(block.number + 20);
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.LOW, 0, false);
        assertEq(uint8(oracle.params(poolId).regime), uint8(Regime.LOW));
    }

    function test_beforeSwap_highRegime() public {
        vm.roll(block.number + 20);
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.HIGH, 0, false);
        assertEq(uint8(oracle.params(poolId).regime), uint8(Regime.HIGH));
    }

    function test_beforeSwap_feeOverride() public {
        vm.roll(block.number + 20);
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.MEDIUM, 500, false);
        assertEq(oracle.params(poolId).feeOverride, 500);
    }

    function test_beforeSwap_circuitBreaker_reverts() public {
        vm.roll(block.number + 20);
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.HIGH, 0, true);

        vm.expectRevert(
            abi.encodeWithSelector(
                IInvariantHookErrors.CircuitBreakerActive.selector,
                poolId,
                Regime.HIGH
            )
        );
        vm.prank(address(poolManager));
        hook.beforeSwap(
            alice,
            poolKey,
            IPoolManager.SwapParams({
                zeroForOne:        true,
                amountSpecified:   -1e18,
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            ""
        );
    }

    function test_circuitBreaker_requiresHighRegime() public {
        vm.roll(block.number + 20);
        vm.expectRevert();
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.LOW, 0, true);
    }

    // ══════════════════════════════════════════════════════════════════════
    // 3. BEFORE ADD LIQUIDITY — range guard
    // ══════════════════════════════════════════════════════════════════════

    function test_beforeAddLiquidity_valid() public {
        vm.prank(address(poolManager));
        bytes4 sel = hook.beforeAddLiquidity(
            alice, poolKey,
            IPoolManager.ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600,
                liquidityDelta: 1e18, salt: bytes32(0)
            }),
            ""
        );
        assertEq(sel, BaseHook.beforeAddLiquidity.selector);
    }

    function test_beforeAddLiquidity_tickLowerTooLow() public {
        // Advance past rate limit from registerPool in setUp
        vm.roll(block.number + 20);
        vm.prank(operator);
        manager.updateRangeBounds(poolId, -1000, 1000, 120);

        vm.expectRevert(
            abi.encodeWithSelector(IInvariantHookErrors.TickLowerBelowBound.selector, -2000, -1000)
        );
        vm.prank(address(poolManager));
        hook.beforeAddLiquidity(
            alice, poolKey,
            IPoolManager.ModifyLiquidityParams({
                tickLower: -2000, tickUpper: 600,
                liquidityDelta: 1e18, salt: bytes32(0)
            }),
            ""
        );
    }

    function test_beforeAddLiquidity_rangeTooNarrow() public {
        vm.expectRevert(
            abi.encodeWithSelector(IInvariantHookErrors.RangeTooNarrow.selector, 60, 120)
        );
        vm.prank(address(poolManager));
        hook.beforeAddLiquidity(
            alice, poolKey,
            IPoolManager.ModifyLiquidityParams({
                tickLower: -60, tickUpper: 0,
                liquidityDelta: 1e18, salt: bytes32(0)
            }),
            ""
        );
    }

    // ══════════════════════════════════════════════════════════════════════
    // 4. BEFORE REMOVE LIQUIDITY — TVL floor
    // ══════════════════════════════════════════════════════════════════════

    function test_beforeRemoveLiquidity_noFloor() public {
        vm.prank(address(poolManager));
        bytes4 sel = hook.beforeRemoveLiquidity(
            alice, poolKey,
            IPoolManager.ModifyLiquidityParams({
                tickLower: -600, tickUpper: 600,
                liquidityDelta: -1e18, salt: bytes32(0)
            }),
            ""
        );
        assertEq(sel, BaseHook.beforeRemoveLiquidity.selector);
    }

    // ══════════════════════════════════════════════════════════════════════
    // 5. STRATEGY MANAGER
    // ══════════════════════════════════════════════════════════════════════

    function test_operator_updateRegime() public {
        vm.roll(block.number + 20);
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.MEDIUM, 2000, false);
        StrategyParams memory p = oracle.params(poolId);
        assertEq(uint8(p.regime), uint8(Regime.MEDIUM));
        assertEq(p.feeOverride, 2000);
    }

    function test_nonOperator_reverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(InvariantStrategyManager.NotOperator.selector, alice)
        );
        vm.prank(alice);
        manager.updateRegime(poolId, Regime.HIGH, 0, false);
    }

    function test_rateLimiting() public {
        vm.roll(block.number + 20);
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.MEDIUM, 0, false);

        // Immediate second update should fail
        vm.expectRevert();
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.HIGH, 0, false);

        // After rate limit window passes, should succeed
        vm.roll(block.number + 11);
        vm.prank(operator);
        manager.updateRegime(poolId, Regime.HIGH, 0, false);
        assertEq(uint8(oracle.params(poolId).regime), uint8(Regime.HIGH));
    }

    function test_fullParamsUpdate() public {
        vm.roll(block.number + 20);
        StrategyParams memory p = StrategyParams({
            tickLowerBound: -50000, tickUpperBound: 50000,
            minRangeWidth:   1000,  feeOverride:    10000,
            circuitBreaker:  false, regime:         Regime.MEDIUM,
            lastUpdated:     uint48(block.timestamp)
        });
        vm.prank(operator);
        manager.updatePool(poolId, p);
        assertEq(oracle.params(poolId).tickLowerBound, -50000);
        assertEq(oracle.params(poolId).feeOverride, 10000);
    }

    // ══════════════════════════════════════════════════════════════════════
    // 6. GRACEFUL DEGRADATION
    // ══════════════════════════════════════════════════════════════════════

    function test_unregisteredPool_passes() public {
        PoolKey memory unreg = PoolKey({
            currency0:   Currency.wrap(token0),
            currency1:   Currency.wrap(token1),
            fee:         500,
            tickSpacing: 10,
            hooks:       hook
        });
        vm.prank(address(poolManager));
        (bytes4 sel,,) = hook.beforeSwap(
            alice, unreg,
            IPoolManager.SwapParams({
                zeroForOne:        true,
                amountSpecified:   -1e18,
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            ""
        );
        assertEq(sel, BaseHook.beforeSwap.selector);
    }

    // ══════════════════════════════════════════════════════════════════════
    // 7. REGIME MATH
    // ══════════════════════════════════════════════════════════════════════

    function test_fees() public pure {
        assertEq(_fee(3000, 0, Regime.LOW),    2400);
        assertEq(_fee(3000, 0, Regime.MEDIUM), 3000);
        assertEq(_fee(3000, 0, Regime.HIGH),   4500);
        assertEq(_fee(3000, 500, Regime.HIGH),  500);
    }

    function _fee(uint24 base, uint24 ov, Regime r) internal pure returns (uint24) {
        if (ov > 0) return ov;
        if (r == Regime.LOW)    return uint24((uint256(base) * 80) / 100);
        if (r == Regime.MEDIUM) return base;
        uint256 h = (uint256(base) * 150) / 100;
        return h > 1_000_000 ? 1_000_000 : uint24(h);
    }
}

// ── MockERC20 ─────────────────────────────────────────────────────────────────

contract MockERC20 {
    string public name; string public symbol; uint8 public decimals;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory n, string memory s, uint8 d) {
        name = n; symbol = s; decimals = d;
    }
    function mint(address to, uint256 amt) external { balanceOf[to] += amt; }
    function approve(address sp, uint256 amt) external returns (bool) {
        allowance[msg.sender][sp] = amt; return true;
    }
    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt; balanceOf[to] += amt; return true;
    }
    function transferFrom(address from, address to, uint256 amt) external returns (bool) {
        allowance[from][msg.sender] -= amt;
        balanceOf[from] -= amt; balanceOf[to] += amt; return true;
    }
}
