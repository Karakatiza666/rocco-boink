# core

Entity stores (`Store`), the fixed-step game spec (`Game`) and the latency rules for answers that come later (`Late`).

## Limits

| Limit | Value |
| --- | --- |
| Fixed steps in one frame | `max_steps` of the spec; whole steps above it are dropped |
| Input of a frame | reaches the first step only |
| Store size | `with_capacity` gives the room at the start; a store that grows past it allocates |
| `Late` answers | `k` (or `max`) is 1 or more, and `k + 2 + max_steps` is at most 127 |
| Lost answers | a stall of more than `stall_frames` vsync turns gives `Lost` |

## Determinism

Steps have a fixed length, so the same input facts per step give the same step order. `core` does no IO.
