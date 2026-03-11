// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/**
 * @title HookMiner
 * @notice Mines a CREATE2 salt such that the resulting hook address has EXACTLY
 *         the required permission flags in its lower 14 bits.
 *
 * IMPORTANT: Uniswap v4's Hooks.validateHookPermissions checks that the hook
 * address lower 14 bits EXACTLY equal the permission flags — not just that the
 * required bits are set. Extra bits cause HookAddressNotValid. This library
 * uses an exact-match check accordingly.
 */
library HookMiner {
    // Lower 14 bits mask — all permission flag bits
    uint160 constant HOOK_MASK = 0x3FFF;

    /**
     * @notice Find a salt such that CREATE2(deployer, salt, keccak256(initcode))
     *         produces an address whose lower 14 bits EXACTLY equal `flags`.
     * @param deployer  The CREATE2 deployer address (msg.sender of the deploy tx)
     * @param flags     Required lower-14-bit value — must match EXACTLY
     * @param initcode  Full initcode (creationCode + abi.encode(constructorArgs))
     * @return hookAddress  The precomputed hook address
     * @return salt         The salt to pass to CREATE2
     */
    function find(
        address deployer,
        uint160 flags,
        bytes memory initcode
    ) external pure returns (address hookAddress, bytes32 salt) {
        require(flags <= HOOK_MASK, "HookMiner: flags exceed 14 bits");

        bytes32 initcodeHash = keccak256(initcode);

        for (uint256 i = 0; i < 100_000; i++) {
            salt = bytes32(i);
            hookAddress = _computeAddress(deployer, salt, initcodeHash);

            // EXACT match on lower 14 bits — not subset
            if (uint160(hookAddress) & HOOK_MASK == flags) {
                return (hookAddress, salt);
            }
        }

        revert("HookMiner: could not find salt in 100000 iterations");
    }

    /**
     * @notice Precompute a CREATE2 address.
     * @dev keccak256(0xff ++ deployer ++ salt ++ keccak256(initcode))[12:]
     */
    function computeAddress(
        address deployer,
        bytes32 salt,
        bytes memory initcode
    ) external pure returns (address) {
        return _computeAddress(deployer, salt, keccak256(initcode));
    }

    function _computeAddress(
        address deployer,
        bytes32 salt,
        bytes32 initcodeHash
    ) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(
            bytes1(0xff),
            deployer,
            salt,
            initcodeHash
        )))));
    }
}
