// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {HookMiner} from "../src/utils/HookMiner.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

import {InvariantRiskOracle} from "../src/InvariantRiskOracle.sol";
import {InvariantStrategyManager} from "../src/InvariantStrategyManager.sol";
import {InvariantHook} from "../src/InvariantHook.sol";
import {StrategyParams, Regime} from "../src/interfaces/IInvariantHook.sol";

/**
 * @title DeployInvariant
 * @notice Foundry deploy script for the Invariant hook system.
 *
 * Deploy order:
 *   1. InvariantRiskOracle (needs no deps)
 *   2. InvariantStrategyManager (needs oracle)
 *   3. InvariantHook (needs PoolManager + oracle) — deployed via CREATE2 to get correct address bits
 *   4. Wire: oracle.setHook(hook), oracle.setStrategyManager(manager)
 *   5. Register initial pools
 *
 * Usage (Base mainnet):
 *   forge script script/DeployInvariant.s.sol \
 *     --rpc-url $BASE_RPC \
 *     --private-key $PRIVATE_KEY \
 *     --broadcast \
 *     --verify
 *
 * Usage (local Anvil with v4 deployed):
 *   make deploy-to-anvil
 *   forge script script/DeployInvariant.s.sol --rpc-url http://localhost:8545 \
 *     --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 \
 *     --broadcast
 */
contract DeployInvariant is Script {
    using PoolIdLibrary for PoolKey;

    // ── Chain-specific addresses ──────────────────────────────────────────────
    // Override via env vars: POOL_MANAGER, TOKEN0, TOKEN1

    // Base mainnet
    address constant BASE_POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address constant BASE_USDC         = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant BASE_WETH         = 0x4200000000000000000000000000000000000006;

    // ── Hook flags ────────────────────────────────────────────────────────────
    // Must match getHookPermissions() in InvariantHook.sol
    // beforeSwap | afterSwap | beforeAddLiquidity | afterAddLiquidity | beforeRemoveLiquidity
    uint160 constant HOOK_FLAGS =
        uint160(Hooks.BEFORE_SWAP_FLAG) |
        uint160(Hooks.AFTER_SWAP_FLAG) |
        uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG) |
        uint160(Hooks.AFTER_ADD_LIQUIDITY_FLAG) |
        uint160(Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);

    function run() external {
        address deployer = vm.envOr("DEPLOYER", msg.sender);
        address poolManagerAddr = vm.envOr("POOL_MANAGER", BASE_POOL_MANAGER);

        console2.log("=== Deploying Invariant Hook System ===");
        console2.log("Deployer:     ", deployer);
        console2.log("PoolManager:  ", poolManagerAddr);
        console2.log("Chain ID:     ", block.chainid);
        console2.log("");

        vm.startBroadcast();

        // ── 1. Deploy InvariantRiskOracle ─────────────────────────────────────
        InvariantRiskOracle oracle = new InvariantRiskOracle(deployer);
        console2.log("InvariantRiskOracle:      ", address(oracle));

        // ── 2. Deploy InvariantStrategyManager ────────────────────────────────
        InvariantStrategyManager manager = new InvariantStrategyManager(
            deployer,
            address(oracle)
        );
        console2.log("InvariantStrategyManager: ", address(manager));

        // ── 3. Mine hook address + deploy via CREATE2 ─────────────────────────
        //
        // The hook address lower 14 bits must encode the permission flags.
        // HookMiner finds a salt such that:
        //   CREATE2(deployer, salt, initcode) produces an address with correct bits.
        //
        IPoolManager poolManager = IPoolManager(poolManagerAddr);

        bytes memory hookInitCode = abi.encodePacked(
            type(InvariantHook).creationCode,
            abi.encode(poolManager, address(oracle), deployer)
        );

        // Find a salt that produces the correct address bits
        (address hookAddr, bytes32 salt) = HookMiner.find(
            deployer,         // deployer (CREATE2 factory)
            HOOK_FLAGS,       // required address bits
            hookInitCode      // initcode to hash
        );

        console2.log("Mining hook address...");
        console2.log("Required flags:  ", HOOK_FLAGS);
        console2.log("Hook address:    ", hookAddr);
        console2.log("Salt:            ");
        console2.logBytes32(salt);

        // Deploy at mined address
        InvariantHook hook = new InvariantHook{salt: salt}(
            poolManager,
            address(oracle),
            deployer
        );

        require(address(hook) == hookAddr, "Hook address mismatch - re-mine salt");
        console2.log("InvariantHook:            ", address(hook));

        // ── 4. Wire contracts ─────────────────────────────────────────────────
        oracle.setHook(address(hook));
        oracle.setStrategyManager(address(manager));
        console2.log("");
        console2.log("Oracle wired to hook + manager");

        // ── 5. Add initial operator (deployer for now) ────────────────────────
        manager.addOperator(deployer);
        console2.log("Added deployer as operator: ", deployer);

        // ── 6. Register initial pools ─────────────────────────────────────────
        address token0 = vm.envOr("TOKEN0", BASE_USDC);
        address token1 = vm.envOr("TOKEN1", BASE_WETH);

        // Uniswap v4: currency0 < currency1 (by address)
        if (token0 > token1) (token0, token1) = (token1, token0);

        PoolKey memory usdcEthKey = PoolKey({
            currency0:   Currency.wrap(token0),
            currency1:   Currency.wrap(token1),
            fee:         3000,
            tickSpacing: 60,
            hooks:       hook
        });

        PoolId poolId = usdcEthKey.toId();

        manager.registerPool(
            usdcEthKey,
            -887220,   // tickLowerBound: full range lower (±887220 is near max for tickSpacing 60)
            887220,    // tickUpperBound: full range upper
            120,       // minRangeWidth: 2 tick spacings minimum
            0          // minLiquidity: no TVL floor initially
        );

        console2.log("Registered pool: USDC/ETH 0.30%");
        console2.log("  PoolId: ");
        console2.logBytes32(PoolId.unwrap(poolId));

        vm.stopBroadcast();

        console2.log("");
        console2.log("=== Deployment Complete ===");
        console2.log("Add to your .env:");
        console2.log("INVARIANT_ORACLE=    ", address(oracle));
        console2.log("INVARIANT_MANAGER=   ", address(manager));
        console2.log("INVARIANT_HOOK=      ", address(hook));
    }
}
