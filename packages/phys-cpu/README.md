# phys-cpu

The CPU world of `phys` (`CpuWorld`) and the backend that runs it on the main thread (`Inline`).

## Limits

| Limit | Value |
| --- | --- |
| Bodies | 4,096 |
| Dimensions | 3D, with spheres, boxes, capsules and static meshes |
| `Hull` | not supported: the backend refuses it |
| History | 64 steps |
| Solver | sequential impulses, 8 passes, friction 0.5, no bounce |
| Mesh bodies | static only |

## Determinism

`Exact`: the same bits on x86_64, aarch64 and wasm32 (`tests/determinism`; CI runs x86_64 and wasm32).
