// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/**
 * @title HookMiner
 * @notice Utility for mining a CREATE2 salt that produces a hook address
 * with the correct permission flags encoded in the lower bits.
 *
 * In Uniswap v4, the hook address lower 14 bits MUST match the permission
 * flags declared in getHookPermissions(). PoolManager enforces this on
 * pool initialization.
 *
 * This is a pure Solidity implementation — no v4-periphery dependency.
 * Equivalent to the HookMiner in v4-periphery/src/utils/HookMiner.sol.
 */
library HookMiner {

    // Max iterations before giving up
    uint256 constant MAX_LOOP = 100_000;

    /**
     * @notice Find a salt such that CREATE2(deployer, salt, initcodeHash)
     * produces an address whose lower bits match `flags`.
     *
     * @param deployer      Address that will call CREATE2
     * @param flags         Required lower-bit flags (uint160 with permission bits set)
     * @param creationCode  The contract's creation bytecode (type(X).creationCode)
     * @param constructorArgs ABI-encoded constructor arguments
     *
     * @return hookAddress  The mined address
     * @return salt         The salt to pass to CREATE2
     */
    function find(
        address deployer,
        uint160 flags,
        bytes memory creationCode,
        bytes memory constructorArgs
    ) external pure returns (address hookAddress, bytes32 salt) {
        bytes memory initcode = abi.encodePacked(creationCode, constructorArgs);
        bytes32 initcodeHash = keccak256(initcode);

        for (uint256 i = 0; i < MAX_LOOP; i++) {
            salt = bytes32(i);
            hookAddress = _computeAddress(deployer, salt, initcodeHash);
            if (_hasFlags(hookAddress, flags)) {
                return (hookAddress, salt);
            }
        }

        revert("HookMiner: could not find salt in MAX_LOOP iterations");
    }

    /**
     * @notice Overload that accepts pre-computed initcode (creationCode ++ constructorArgs).
     * Matches the signature used by v4-periphery's HookMiner.
     */
    function find(
        address deployer,
        uint160 flags,
        bytes memory initcode
    ) external pure returns (address hookAddress, bytes32 salt) {
        bytes32 initcodeHash = keccak256(initcode);

        for (uint256 i = 0; i < MAX_LOOP; i++) {
            salt = bytes32(i);
            hookAddress = _computeAddress(deployer, salt, initcodeHash);
            if (_hasFlags(hookAddress, flags)) {
                return (hookAddress, salt);
            }
        }

        revert("HookMiner: could not find salt in MAX_LOOP iterations");
    }

    /**
     * @notice Compute CREATE2 address without deploying.
     */
    function computeAddress(
        address deployer,
        bytes32 salt,
        bytes32 initcodeHash
    ) external pure returns (address) {
        return _computeAddress(deployer, salt, initcodeHash);
    }

    // ── Internals ──────────────────────────────────────────────────────────────

    function _computeAddress(
        address deployer,
        bytes32 salt,
        bytes32 initcodeHash
    ) internal pure returns (address) {
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), deployer, salt, initcodeHash)
                    )
                )
            )
        );
    }

    function _hasFlags(address hookAddress, uint160 flags) internal pure returns (bool) {
        return (uint160(hookAddress) & flags) == flags;
    }
}
