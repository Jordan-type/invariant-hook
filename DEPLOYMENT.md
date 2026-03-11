# Invariant Hook System — Deployment

## Celo Sepolia Testnet

**Deployed:** March 2026  
**Chain ID:** `11142220`  
**Deployer:** `0xbabe714f243Bc1Ee1Cb17772800096750a1D0C2f`

---

## Contract Addresses

| Contract | Address | Explorer |
|---|---|---|
| `InvariantRiskOracle` | `0x12feFfb127AF86290Cd55223418Fd7f9b21B08FF` | [View](https://explorer.celo-sepolia.drpc.org/address/0x12feFfb127AF86290Cd55223418Fd7f9b21B08FF) |
| `InvariantStrategyManager` | `0x6f8f2E7C463EAdd54ABF10C614332370AFE0691B` | [View](https://explorer.celo-sepolia.drpc.org/address/0x6f8f2E7C463EAdd54ABF10C614332370AFE0691B) |
| `InvariantHook` | `0x13abcE40845B1d5b7b510fFBDB7C34EBf3558ec0` | [View](https://explorer.celo-sepolia.drpc.org/address/0x13abcE40845B1d5b7b510fFBDB7C34EBf3558ec0) |

---

## Registered Pools

| Pool | Fee | Hook | Pool ID |
|---|---|---|---|
| USDC / WETH | 0.30% | `0x13abcE40...58ec0` | `0xcdca84e5a776f61547721a932b58eac311b81627eb167d8122239eafcf2a4b20` |

---

## Deployment Transactions

| Tx | Description | Block | Gas Paid |
|---|---|---|---|
| [`0xccc382e8...`](https://explorer.celo-sepolia.drpc.org/tx/0xccc382e8eab29e039ca6c50cfb72f73d1a053999610629ad771a1f21373996e1) | Deploy setup | 19878902 | 281,841 |
| [`0x5804a67e...`](https://explorer.celo-sepolia.drpc.org/tx/0x5804a67e6b0905123667c2e59c4b4fe9fd13d21a1e339f39fe2df7735339c170) | Deploy `InvariantRiskOracle` | 19878903 | 1,066,326 |
| [`0xe30259a7...`](https://explorer.celo-sepolia.drpc.org/tx/0xe30259a7c17b6d12a0f655f01b0300fa92788015423eedd0ea049bde08efec03) | Deploy `InvariantStrategyManager` | 19878904 | 1,451,403 |
| [`0x51ade9b0...`](https://explorer.celo-sepolia.drpc.org/tx/0x51ade9b0464aecc67c933c62e6eb19558e7e8c9b117278f297df2e99fd409697) | Wire oracle → hook | 19878904 | 47,092 |
| [`0xf5c383b4...`](https://explorer.celo-sepolia.drpc.org/tx/0xf5c383b42634b3b28849b254662b72a6e22e43d0e31e46287d714c9a609eabb4) | Wire oracle → manager | 19878904 | 47,294 |
| [`0x9e42eff3...`](https://explorer.celo-sepolia.drpc.org/tx/0x9e42eff31288a8c072d9912eb2ab79a31a4422f6f4b63f08ed36fe3188b31773) | Add deployer as operator | 19878904 | 131,615 |
| [`0x2d7aea8b...`](https://explorer.celo-sepolia.drpc.org/tx/0x2d7aea8ba22ceffeb87f7ed908750ba151335ab6164f8914644294387a8749e9) | Register USDC/WETH pool | 19878904 | 47,125 |
| [`0xd2df90e3...`](https://explorer.celo-sepolia.drpc.org/tx/0xd2df90e310ea94d7335d686aea046454865517944e9a9f4a6cbacb3497d16d68) | Deploy `InvariantHook` (CREATE2) | 19878904 | 2,121,255 |

**Total gas:** 5,193,951  
**Total cost:** 0.1299 CELO

---

## Hook Configuration

```
Hook flags:       3776 (0x0EC0)
CREATE2 salt:     0x0000000000000000000000000000000000000000000000000000000000001c36
PoolManager:      0x9a13F98Cb987694C9F086b1F5eB990EeA8264Ec3
```

**Permissions enabled:**
- `beforeSwap` — dynamic fee calculation per regime
- `afterSwap` — TWAP update + SwapObserved event emission
- `beforeAddLiquidity` — range guard enforcement
- `afterAddLiquidity` — position registration
- `beforeRemoveLiquidity` — TVL floor check

---

## Architecture

```
InvariantStrategyManager
        │
        │  updateRegime() / updatePool()
        ▼
InvariantRiskOracle  ◄──── offchain strategy engine (reads SwapObserved events)
        │
        │  params() / twap()
        ▼
  InvariantHook  ◄──── PoolManager calls beforeSwap / afterSwap / etc.
```

**Flow:**
1. Offchain engine observes SwapObserved events from InvariantHook
2. Engine detects regime change (LOW / MEDIUM / HIGH volatility)
3. Operator calls InvariantStrategyManager.updateRegime() (rate-limited: 10 blocks)
4. Oracle stores updated StrategyParams
5. Next swap reads params and applies dynamic fee, enforces circuit breaker if HIGH

---

## .env

```bash
INVARIANT_ORACLE=0x12feFfb127AF86290Cd55223418Fd7f9b21B08FF
INVARIANT_MANAGER=0x6f8f2E7C463EAdd54ABF10C614332370AFE0691B
INVARIANT_HOOK=0x13abcE40845B1d5b7b510fFBDB7C34EBf3558ec0
```

---

## Next Steps

- [ ] Verify contracts on Celo Sepolia explorer
- [ ] Deploy offchain strategy engine pointing at INVARIANT_HOOK
- [ ] Register additional pools (cbETH/ETH, USDC/cbBTC)
- [ ] Test circuit breaker in HIGH regime
- [ ] Audit before mainnet deployment
