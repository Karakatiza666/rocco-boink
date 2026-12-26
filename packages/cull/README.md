# cull

Frustum culling and distance LOD of instances on the GPU, with indirect draw arguments.

## Limits

| Limit | Value |
| --- | --- |
| LODs | 3 |
| Instances | tested to 262,144; a store has at least 16 slots |
| Test | bounding spheres against the six planes; no occlusion test |
| Counts | read back one step late with `counts`; the draw does not need them |

## Determinism

The CPU executor and the `Cull.cull` oracle give the reference. A sphere near a plane can fall on the other side on another device.

## Measured capacity

The count that fits 2 ms of GPU compute time per step on one AMD RDNA3 integrated GPU. See "Measured capacity" in the root README for the method.

| Item | Count | Scene and settings |
| --- | --- | --- |
| Instances | 262,144 (the limit) | 3 levels of detail |
