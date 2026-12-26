# phys-gpu

The GPU backend of `phys`: a 2D world of circles and boxes, or a 3D world of spheres and boxes that turn.

## Limits

| Limit | Value |
| --- | --- |
| Bodies | `max_capacity` is 131,072; with every pose in the result, the readback limit of a frame refuses a smaller world first (about 32,000 at `max_steps` 4) |
| Contacts | 3D: at most 8 points per body, 4 per box pair |
| Events | at most one per slot and step; no `Hit` events; a removed body gives no `End` |
| Not supported | capsules, hulls, meshes, state hash, snapshots, `correct` |
| 2D turn | bodies do not turn |
| Large bodies | a body larger than half a cell is in no cell; every other body tests it |
| Grid | wraps; at least 3 cells each way |
| 3D gyroscopic term | none |
| `Aim` on kinematic bodies | does not move them |

## Determinism

`Device`: the same bits on one adapter and driver, not across devices, so it does not serve a `Lockstep` gameplay world. The CPU executor runs the Roc twin of each kernel. In 3D, it and the CPU world differ within the tolerances of `phys-conformance`.

## Measured capacity

The count that fits 2 ms of GPU compute time per step on one AMD RDNA3 integrated GPU. See "Measured capacity" in the root README for the method.

| Item | Count | Scene and settings |
| --- | --- | --- |
| 3D bodies | none | 6 to 7 ms from 64 to 1,000 bodies, 9 ms at 4,000, 16 ms at 10,000; boxes and spheres that fall between walls, 8 substeps |
