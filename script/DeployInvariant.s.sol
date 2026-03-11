// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

import {InvariantRiskOracle} from "../src/InvariantRiskOracle.sol";
import {InvariantStrategyManager} from "../src/InvariantStrategyManager.sol";
import {InvariantHook} from "../src/InvariantHook.sol";
import {HookMiner} from "../src/utils/HookMiner.sol";

/**
 * @title DeployInvariant
 * @notice Foundry deploy script for the Invariant hook system.
 *
 * HOW CREATE2 + HOOK ADDRESSES WORK:
 *   Uniswap v4 requires the hook address lower 14 bits to encode permission flags.
 *   We use Foundry's built-in CREATE2: `new Contract{salt: s}(...)`.
 *   Foundry routes this through the deterministic CREATE2 deployer at
 *   0x4e59b44847b379578588920cA78FbF26c0B4956C.
 *   HookMiner.find() mines a salt so the resulting address has the correct bits.
 *
 * WHY afterDeploy() IS NEEDED:
 *   BaseHook cannot validate its own address in the constructor because during
 *   CREATE2 deployment the code doesn't exist at the target address yet — the
 *   constructor runs first, THEN the code is written. So we validate post-deploy.
 *
 * Usage (Base Sepolia):
 *   forge script script/DeployInvariant.s.sol \
 *     --rpc-url $BASE_SEPOLIA_RPC \
 *     --private-key $PRIVATE_KEY \
 *     --broadcast
 *
 * Usage (Base mainnet):
 *   forge script script/DeployInvariant.s.sol \
 *     --rpc-url $BASE_RPC \
 *     --private-key $PRIVATE_KEY \
 *     --broadcast --verify
 */
contract DeployInvariant is Script {
    using PoolIdLibrary for PoolKey;

    // ── Addresses ─────────────────────────────────────────────────────────────
    // Base Sepolia testnet
    address constant BASE_SEP_POOL_MANAGER = 0x9a13F98Cb987694C9F086b1F5eB990EeA8264Ec3;

    // Base mainnet
    address constant BASE_POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address constant BASE_USDC         = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant BASE_WETH         = 0x4200000000000000000000000000000000000006;

    // Foundry's deterministic CREATE2 deployer (same address on all chains)
    address constant CREATE2_DEPLOYER   = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    // ── Hook permission flags (must match InvariantHook.getHookPermissions) ───
    uint160 constant HOOK_FLAGS =
        uint160(Hooks.BEFORE_SWAP_FLAG) |
        uint160(Hooks.AFTER_SWAP_FLAG) |
        uint160(Hooks.BEFORE_ADD_LIQUIDITY_FLAG) |
        uint160(Hooks.AFTER_ADD_LIQUIDITY_FLAG) |
        uint160(Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);

    function run() external {
        address deployer = vm.envOr("DEPLOYER", msg.sender);

        // Auto-select PoolManager by chain, override with env var
        address defaultPM = block.chainid == 84532
            ? BASE_SEP_POOL_MANAGER
            : BASE_POOL_MANAGER;
        address poolManagerAddr = vm.envOr("POOL_MANAGER", defaultPM);

        console2.log("=== Deploying Invariant Hook System ===");
        console2.log("Chain ID:     ", block.chainid);
        console2.log("Deployer:     ", deployer);
        console2.log("PoolManager:  ", poolManagerAddr);
        console2.log("");

        vm.startBroadcast();

        // ── 1. Oracle ─────────────────────────────────────────────────────────
        InvariantRiskOracle oracle = new InvariantRiskOracle(deployer);
        console2.log("InvariantRiskOracle:      ", address(oracle));

        // ── 2. StrategyManager ────────────────────────────────────────────────
        InvariantStrategyManager manager = new InvariantStrategyManager(
            deployer,
            address(oracle)
        );
        console2.log("InvariantStrategyManager: ", address(manager));

        // ── 3. Mine salt + deploy hook via CREATE2 ────────────────────────────
        //
        // Foundry's `new Contract{salt: s}(...)` deploys through CREATE2_DEPLOYER.
        // The hook address = keccak256(0xff ++ CREATE2_DEPLOYER ++ salt ++ initcodeHash)[12:]
        // We need that address's lower 14 bits == HOOK_FLAGS.
        //
        bytes memory hookInitCode = abi.encodePacked(
            type(InvariantHook).creationCode,
            abi.encode(
                IPoolManager(poolManagerAddr),
                address(oracle),
                deployer
            )
        );

        (address hookAddr, bytes32 salt) = HookMiner.find(
            CREATE2_DEPLOYER,
            HOOK_FLAGS,
            hookInitCode
        );

        console2.log("Mining hook address...");
        console2.log("  Required flags: ", HOOK_FLAGS);
        console2.log("  Hook address:   ", hookAddr);
        console2.log("  Salt:           ");
        console2.logBytes32(salt);

        // Deploy at the mined address
        // BaseHook constructor does NOT validate address (code doesn't exist yet during ctor)
        InvariantHook hook = new InvariantHook{salt: salt}(
            IPoolManager(poolManagerAddr),
            address(oracle),
            deployer
        );

        // Sanity check addresses match
        require(
            address(hook) == hookAddr,
            "Hook address mismatch - salt is stale, re-run script"
        );

        // Post-deploy validation: now that code exists at the address,
        // confirm the lower bits actually encode the correct permission flags.
        hook.afterDeploy();

        console2.log("InvariantHook:            ", address(hook));

        // ── 4. Wire ───────────────────────────────────────────────────────────
        oracle.setHook(address(hook));
        oracle.setStrategyManager(address(manager));
        console2.log("");
        console2.log("Oracle wired to hook + manager");

        // ── 5. Initial operator ───────────────────────────────────────────────
        manager.addOperator(deployer);
        console2.log("Deployer added as operator: ", deployer);

        // ── 6. Register initial pools ─────────────────────────────────────────
        address token0 = vm.envOr("TOKEN0", BASE_USDC);
        address token1 = vm.envOr("TOKEN1", BASE_WETH);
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
            -887220,  // tickLowerBound: near-max for tickSpacing 60
             887220,  // tickUpperBound
             120,     // minRangeWidth: 2 tick spacings
             0        // minLiquidity: no floor initially
        );

        console2.log("Registered pool: USDC/WETH 0.30%");
        console2.log("  PoolId:");
        console2.logBytes32(PoolId.unwrap(poolId));

        vm.stopBroadcast();

        console2.log("");
        console2.log("=== Deployment Complete ===");
        console2.log("Add to your .env:");
        console2.log("  INVARIANT_ORACLE=  ", address(oracle));
        console2.log("  INVARIANT_MANAGER= ", address(manager));
        console2.log("  INVARIANT_HOOK=    ", address(hook));
    }
}
