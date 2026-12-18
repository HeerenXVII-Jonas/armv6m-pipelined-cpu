# Write buffer: results

Branch `write-buffer` compared with `early-restart` (`b74cba5`). Measured 2026-12-14. `vtor-pendsv` is not included.

## Summary

| Metric | `early-restart` | `write-buffer` | Change |
|---|---:|---:|---:|
| Cycles, six suite programs, `none` | 456,035 | 449,253 | -1.5 % |
| Cycles, six suite programs, `mram` | 671,681 | 620,838 | -7.6 % |
| Cycles, six suite programs, `sdram` | 579,475 | 558,090 | -3.7 % |
| Cycles, six suite programs, `qspi` | 1,618,406 | 1,563,180 | -3.4 % |
| `fmax`, seed 1 | 26.9 MHz | 30.1 MHz | see note |
| `fmax`, seed 2 | 25.8 MHz | 30.2 MHz | see note |
| Area (`just area`) | 19,827 | 20,795 | +4.9 % |
| Cache and buffer bits (cap 4,500) | 4,328 | 4,472 | +3.3 % |
| Lint warnings | 20 | 20 | none new |

**`fmax` note:** treat this as no timing cost, not a speedup. The buffer changes nothing on the old slowest path,
two seeds is a small sample, and placement alone moves results by several MHz.

## Cycles per program

Lower is better. Negative change means the write buffer is faster.

### `none`

| Program | `early-restart` | `write-buffer` | Change |
|---|---:|---:|---:|
| `memcopy` | 28,488 | 28,397 | -0.3 % |
| `memcopy_long` | 59,937 | 56,842 | -5.2 % |
| `objsort` | 72,665 | 72,240 | -0.6 % |
| `matmult` | 130,112 | 128,833 | -1.0 % |
| `interp` | 91,991 | 91,954 | -0.0 % |
| `tree` | 72,842 | 70,987 | -2.5 % |

### `mram`

| Program | `early-restart` | `write-buffer` | Change |
|---|---:|---:|---:|
| `memcopy` | 34,776 | 30,451 | -12.4 % |
| `memcopy_long` | 106,427 | 77,155 | -27.5 % |
| `objsort` | 106,621 | 104,887 | -1.6 % |
| `matmult` | 207,540 | 198,547 | -4.3 % |
| `interp` | 106,248 | 106,140 | -0.1 % |
| `tree` | 110,069 | 103,658 | -5.8 % |

### `sdram`

| Program | `early-restart` | `write-buffer` | Change |
|---|---:|---:|---:|
| `memcopy` | 29,730 | 29,562 | -0.6 % |
| `memcopy_long` | 76,628 | 67,335 | -12.1 % |
| `objsort` | 90,194 | 89,442 | -0.8 % |
| `matmult` | 189,503 | 181,385 | -4.3 % |
| `interp` | 96,079 | 96,032 | -0.0 % |
| `tree` | 97,341 | 94,334 | -3.1 % |

### `qspi`

| Program | `early-restart` | `write-buffer` | Change |
|---|---:|---:|---:|
| `memcopy` | 48,827 | 42,239 | -13.5 % |
| `memcopy_long` | 178,037 | 149,182 | -16.2 % |
| `objsort` | 279,434 | 277,891 | -0.6 % |
| `matmult` | 630,658 | 621,711 | -1.4 % |
| `interp` | 199,662 | 199,659 | -0.0 % |
| `tree` | 281,788 | 272,498 | -3.3 % |

## What didn't help

- Merging same-word stores saved 0 cycles on all six programs.
- Depths of 2, 3, 4 and 6 entries are mostly within 1 % of each other.
