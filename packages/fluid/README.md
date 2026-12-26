# fluid

`Sph`: particle fluids. `Smoke`: a 2D grid fluid with dye. Both in GPU streams.

## Limits

| Limit | Value |
| --- | --- |
| `Sph` capacity | the slots of the ring; a full ring overwrites the oldest |
| `Sph` neighbours | at most 64 per cell; at most 262,144 cells |
| `Sph` colliders | at most `colliders` per step (default 16), spheres and boxes |
| `Smoke` splats | at most 8 per step |
| Draw | the package has none; use `Solid.stream` or `Field` of `draw` |
| Game use | nothing is read back |

## Determinism

Cosmetic only. The CPU executor is the test oracle. Results on a GPU can differ between devices.

## Measured capacity

The count that fits 2 ms of GPU compute time per step on one AMD RDNA3 integrated GPU. See "Measured capacity" in the root README for the method.

| Item | Count | Scene and settings |
| --- | --- | --- |
| `Sph` particles | about 5,000 | the dam break of `examples/fluid` in a larger tank |
| `Smoke` cells | about 90,000 | 30 pressure iterations |
