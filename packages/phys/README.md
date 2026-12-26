# phys

One physics API for every backend: `Sim`, the wire format, admission, queries, snapshots and the state hash. It has no backend.

## Limits

| Limit | Value |
| --- | --- |
| Latency | `k` or `max` is 1 or 2 |
| Body count | `capacity` of the config, at most the backend's limit |
| Asks and events in a step | `asks_cap` (default 64) and `events_cap` (default 256) |
| `ray_at` | one of the last `keep` views |
| Main-thread queries | `Hull` and `Mesh` have no geometry there, so nothing hits them |
| `Lockstep` | a gameplay world needs an `Exact` backend and a `Fixed` latency |
| Snapshots | the private block is only for a backend of the same name and version |

## Determinism

Each backend states `Exact` (the same bits on every host), `Device` (one adapter and driver) or `Loose`. `Phys.admit` refuses a world that its backend cannot run. The state hash is FNV-1a 64 over the poses and velocities of the live bodies.
