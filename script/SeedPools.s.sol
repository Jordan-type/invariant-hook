// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";

import {InvariantStrategyManager} from "../src/InvariantStrategyManager.sol";
import {InvariantRiskOracle} from "../src/InvariantRiskOracle.sol";
import {InvariantHook} from "../src/InvariantHook.sol";
import {StrategyParams, Regime} from "../src/interfaces/IInvariantHook.sol";

import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

/**
 * @title SeedPools
 * @notice Seeds strategy data into already-deployed Invariant contracts on Celo Sepolia.
 *
 * RATE LIMITER RULES:
 *   - registerPool() sets lastUpdateBlock[poolId] = block.number
 *   - updatePool() / updateRegime() / updateRangeBounds() all check that
 *     block.number - lastUpdateBlock >= minUpdateInterval (10 blocks)
 *   - So you CANNOT call registerPool() + updatePool() in the same block
 *
 * SOLUTION:
 *   - On first run: pools 2+3 get registered only (no update call after)
 *   - On second run (>=10 blocks later): pools 2+3 are already registered,
 *     so the else branch fires and updatePool() succeeds
 *   - Pool 1 was registered by DeployInvariant in a previous block, so
 *     updatePool() on it works immediately
 *
 * Run twice:
 *   forge script script/SeedPools.s.sol --rpc-url $RPC --private-key $PK --broadcast
 *   # wait a few seconds for 10 blocks
 *   forge script script/SeedPools.s.sol --rpc-url $RPC --private-key $PK --broadcast
 */
contract SeedPools is Script {
    using PoolIdLibrary for PoolKey;

    // Celo Sepolia tokens
    address constant CELO_CUSD  = 0x874069Fa1Eb16D44d622F2e0Ca25eeA172369bC1;
    address constant CELO_TOKEN = 0xF194afDf50B03e69Bd7D057c1Aa9e10c9954E4C9;

    // Deployed contracts (Celo Sepolia, March 2026)
    address constant ORACLE  = 0x12feFfb127AF86290Cd55223418Fd7f9b21B08FF;
    address constant MANAGER = 0x6f8f2E7C463EAdd54ABF10C614332370AFE0691B;
    address constant HOOK    = 0x13abcE40845B1d5b7b510fFBDB7C34EBf3558ec0;

    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");

        address managerAddr = vm.envOr("INVARIANT_MANAGER", MANAGER);
        address oracleAddr  = vm.envOr("INVARIANT_ORACLE",  ORACLE);
        address hookAddr    = vm.envOr("INVARIANT_HOOK",    HOOK);

        InvariantStrategyManager manager = InvariantStrategyManager(managerAddr);
        InvariantRiskOracle      oracle  = InvariantRiskOracle(oracleAddr);
        InvariantHook            hook    = InvariantHook(hookAddr);

        console2.log("=== Seeding Invariant Hook System ===");
        console2.log("Oracle:  ", oracleAddr);
        console2.log("Manager: ", managerAddr);
        console2.log("Hook:    ", hookAddr);
        console2.log("");

        address t0 = vm.envOr("TOKEN0", CELO_CUSD);
        address t1 = vm.envOr("TOKEN1", CELO_TOKEN);
        if (t0 > t1) (t0, t1) = (t1, t0);

        vm.startBroadcast(deployerKey);

        // ── Pool 1: cUSD/CELO 0.30% — MEDIUM ─────────────────────────────────
        // Registered by DeployInvariant in a previous block — updatePool is safe.
        {
            PoolKey memory key = PoolKey({
                currency0: Currency.wrap(t0), currency1: Currency.wrap(t1),
                fee: 3000, tickSpacing: 60, hooks: hook
            });
            PoolId id = key.toId();

            if (!oracle.isRegistered(id)) {
                manager.registerPool(key, -887220, 887220, 120, 0);
                console2.log("Pool 1: registered (update params on next run)");
            } else {
                manager.updatePool(id, StrategyParams({
                    tickLowerBound: -50000,
                    tickUpperBound:  50000,
                    minRangeWidth:   120,
                    feeOverride:     0,
                    circuitBreaker:  false,
                    regime:          Regime.MEDIUM,
                    lastUpdated:     uint48(block.timestamp)
                }));
                console2.log("Pool 1: MEDIUM regime | range [-50000, +50000]");
            }
            console2.logBytes32(PoolId.unwrap(id));
            console2.log("");
        }

        // ── Pool 2: cUSD/CELO 0.05% — LOW (stable pair) ──────────────────────
        // First run: register only. Second run: updatePool with LOW regime.
        {
            PoolKey memory key = PoolKey({
                currency0: Currency.wrap(t0), currency1: Currency.wrap(t1),
                fee: 500, tickSpacing: 10, hooks: hook
            });
            PoolId id = key.toId();

            if (!oracle.isRegistered(id)) {
                // Register with sensible initial bounds.
                // Regime stays LOW (0 = default) — no follow-up call needed this block.
                manager.registerPool(key, -10000, 10000, 20, 0);
                console2.log("Pool 2: registered run script again in 10+ blocks to finalize params");
            } else {
                manager.updatePool(id, StrategyParams({
                    tickLowerBound: -10000,
                    tickUpperBound:  10000,
                    minRangeWidth:   20,
                    feeOverride:     0,
                    circuitBreaker:  false,
                    regime:          Regime.LOW,
                    lastUpdated:     uint48(block.timestamp)
                }));
                console2.log("Pool 2: LOW regime | range [-10000, +10000]");
            }
            console2.logBytes32(PoolId.unwrap(id));
            console2.log("");
        }

        // ── Pool 3: cUSD/CELO 1.00% — HIGH (volatile pair) ───────────────────
        // First run: register only. Second run: updatePool with HIGH regime.
        {
            PoolKey memory key = PoolKey({
                currency0: Currency.wrap(t0), currency1: Currency.wrap(t1),
                fee: 10000, tickSpacing: 200, hooks: hook
            });
            PoolId id = key.toId();

            if (!oracle.isRegistered(id)) {
                manager.registerPool(key, -887200, 887200, 600, 0);
                console2.log("Pool 3: registered run script again in 10+ blocks to finalize params");
            } else {
                manager.updatePool(id, StrategyParams({
                    tickLowerBound: -887200,
                    tickUpperBound:  887200,
                    minRangeWidth:   600,
                    feeOverride:     0,
                    circuitBreaker:  false,
                    regime:          Regime.HIGH,
                    lastUpdated:     uint48(block.timestamp)
                }));
                console2.log("Pool 3: HIGH regime | range [-887200, +887200]");
            }
            console2.logBytes32(PoolId.unwrap(id));
            console2.log("");
        }

        vm.stopBroadcast();

        console2.log("=== Done ===");
        console2.log("If any pool showed 'registered', wait ~30s and run again to set final params.");
    }
}
