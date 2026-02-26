# Invariant Hook Contracts — Makefile
# ─────────────────────────────────────────────────────────────────────────────

.PHONY: install build test test-v clean deploy-base deploy-anvil anvil fmt

# ── Setup ─────────────────────────────────────────────────────────────────────

install:
	forge install Uniswap/v4-core --no-commit
	forge install Uniswap/v4-periphery --no-commit
	forge install foundry-rs/forge-std --no-commit

build:
	forge build

fmt:
	forge fmt

clean:
	forge clean

# ── Tests ─────────────────────────────────────────────────────────────────────

test:
	forge test -vv

test-v:
	forge test -vvvv

test-gas:
	forge test --gas-report

test-coverage:
	forge coverage

# Run specific test
test-hook:
	forge test --match-contract InvariantHookTest -vvvv

# ── Local development ─────────────────────────────────────────────────────────

anvil:
	anvil --chain-id 31337 \
	      --block-time 2 \
	      --accounts 10

# Start anvil with Uniswap v4 pre-deployed (fork from Base)
anvil-fork:
	anvil --fork-url $(BASE_RPC) \
	      --chain-id 8453 \
	      --block-time 2

deploy-anvil:
	forge script script/DeployInvariant.s.sol \
		--rpc-url http://localhost:8545 \
		--private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 \
		--broadcast \
		-vvvv

# ── Production deploys ────────────────────────────────────────────────────────

deploy-base-sep:
	@echo "Deploying to Base Sepolia..."
	forge script script/DeployInvariant.s.sol \
		--rpc-url $(BASE_SEP_RPC) \
		--private-key $(PRIVATE_KEY) \
		--broadcast \
		--verify \
		--etherscan-api-key $(BASESCAN_API_KEY) \
		-vvvv

deploy-base:
	@echo "Deploying to Base mainnet..."
	@read -p "Are you sure? (y/N): " confirm && [ "$$confirm" = "y" ]
	forge script script/DeployInvariant.s.sol \
		--rpc-url $(BASE_RPC) \
		--private-key $(PRIVATE_KEY) \
		--broadcast \
		--verify \
		--etherscan-api-key $(BASESCAN_API_KEY) \
		-vvvv

# ── Utilities ─────────────────────────────────────────────────────────────────

# Mine a hook address with correct permission bits
mine-address:
	@echo "Mining hook address with flags: 0xF8"
	forge script script/MineHookAddress.s.sol --rpc-url http://localhost:8545

# Decode hook permissions from address
decode-hook-perms:
	@node -e "const a='$(addr)'; const n=BigInt(a); const flags=['beforeSwapReturnDelta','afterSwapReturnDelta','afterAddLiquidityReturnDelta','afterRemoveLiquidityReturnDelta','beforeInitialize','afterInitialize','beforeAddLiquidity','afterAddLiquidity','beforeRemoveLiquidity','afterRemoveLiquidity','beforeSwap','afterSwap','beforeDonate','afterDonate']; let res=[]; for(let i=0;i<14;i++) if(n & (1n << BigInt(i))) res.push(flags[i]); console.log('Hook:', a); console.log('Permissions:', res.join(', '));"
