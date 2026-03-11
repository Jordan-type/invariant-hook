# Invariant Hook — Pool Seeding

## Celo Sepolia Testnet · Chain ID `11142220`

All three pools seeded across two script runs on **10 March 2026**.

---

## Seeded Pools

| # | Pair | Fee | Regime | Tick Range | Min Width | Pool ID |
|---|---|---|---|---|---|---|
| 1 | cUSD / CELO | 0.30% | **MEDIUM** | [-50,000 · +50,000] | 120 | `0xcdca84e5...4b20` |
| 2 | cUSD / CELO | 0.05% | **LOW** | [-10,000 · +10,000] | 20 | `0x1b4154f8...8108` |
| 3 | cUSD / CELO | 1.00% | **HIGH** | [-887,200 · +887,200] | 600 | `0x9c585c94...c0a0` |

### Full Pool IDs

```
Pool 1  0xcdca84e5a776f61547721a932b58eac311b81627eb167d8122239eafcf2a4b20
Pool 2  0x1b4154f8609f39767701c9943b277cd140ede2c1fe81febaa11e528079448108
Pool 3  0x9c585c9486ce2b8fb793f93400b4db5ec439f1d4d17b9d2e9bc0a54f57959ca0
```

---

## Regime Fee Behaviour

| Regime | Fee Multiplier | Effect on Pool |
|---|---|---|
| **LOW** | 80% of base | Stable pair — reduced fees to attract volume |
| **MEDIUM** | 100% of base | Normal conditions — fees unchanged |
| **HIGH** | 150% of base | Volatile conditions — circuit breaker eligible |

---

## Run 1 — Registration (Block 19884793)

Pools 2 and 3 registered. Pool 1 params updated (was registered by deploy script).

| Tx | Action | Gas |
|---|---|---|
| [`0x24d6536b...`](https://explorer.celo-sepolia.drpc.org/tx/0x24d6536b8dbf48fcf90f8ac962141e5a531324c1731e42c83319fd8e1b6acf17) | Update Pool 1 params (MEDIUM) | 55,430 |
| [`0xf12e8e6a...`](https://explorer.celo-sepolia.drpc.org/tx/0xf12e8e6aa02a92f8c07f9d01fe3fb16169fdd48ba16048960eaba0bb2c2a3963) | Register Pool 2 (0.05%) | 131,603 |
| [`0xc3796602...`](https://explorer.celo-sepolia.drpc.org/tx/0xc3796602c56d28abc3edb1da898e5739f174479bb5b0461b1fa4512d7a8c7d32) | Register Pool 3 (1.00%) | 131,627 |

**Total:** 318,660 gas · 0.00797 CELO

---

## Run 2 — Param Finalization (Block 19885094)

Pools 2 and 3 updated with final regime and range bounds (301 blocks after Run 1 — well past the 10-block rate limit).

| Tx | Action | Gas |
|---|---|---|
| [`0x66c483ce...`](https://explorer.celo-sepolia.drpc.org/tx/0x66c483cea5357a208c0d8044e2a1d0c7096ce66d19aba6a35192bd333c467260) | Update Pool 1 params (MEDIUM, idempotent) | 55,430 |
| [`0x6c389cfc...`](https://explorer.celo-sepolia.drpc.org/tx/0x6c389cfca1c17c34e0644e226f7b0fd8ce0c711db60dec8f2a200f5650d0593e) | Update Pool 2 params (LOW) | 55,442 |
| [`0xce53b2a4...`](https://explorer.celo-sepolia.drpc.org/tx/0xce53b2a49830d3153d4747b14447eeed55461301674ef106a141c892c4d10a0f) | Update Pool 3 params (HIGH) | 55,418 |

**Total:** 166,290 gas · 0.00416 CELO

---

## Token Addresses (Celo Sepolia)

| Token | Address |
|---|---|
| cUSD | `0x874069Fa1Eb16D44d622F2e0Ca25eeA172369bC1` |
| CELO | `0xF194afDf50B03e69Bd7D057c1Aa9e10c9954E4C9` |

---

## Contract Addresses

| Contract | Address |
|---|---|
| `InvariantRiskOracle` | `0x12feFfb127AF86290Cd55223418Fd7f9b21B08FF` |
| `InvariantStrategyManager` | `0x6f8f2E7C463EAdd54ABF10C614332370AFE0691B` |
| `InvariantHook` | `0x13abcE40845B1d5b7b510fFBDB7C34EBf3558ec0` |

---

## Total Seeding Cost

| Run | Gas | CELO |
|---|---|---|
| Run 1 | 318,660 | 0.00797 |
| Run 2 | 166,290 | 0.00416 |
| **Total** | **484,950** | **0.01213** |

---

## Notes

- **Rate limiter:** `InvariantStrategyManager` enforces a minimum of 10 blocks between updates per pool. This is why seeding required two script runs — `registerPool()` occupies the rate-limit slot, so `updatePool()` must be called in a subsequent block.
- **Pool 1** was originally registered by `DeployInvariant.s.sol` with default params. Both seed runs updated it to MEDIUM regime with tighter [-50k, +50k] bounds.
- **Idempotent:** Running `SeedPools.s.sol` again after 10+ blocks will simply re-apply the same params with no side effects.
