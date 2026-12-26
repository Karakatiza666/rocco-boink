# gpu-prims

Reduce, exclusive sum, compaction, uniform grid, sorts and a linear BVH (`Lbvh`), each with a WGSL kernel and a Roc twin.

## Limits

| Limit | Value |
| --- | --- |
| Block size | 64 words |
| Sums | wrap at 32 bits |
| Grid cells | a slot with a key at or above `cells` is in no cell; one long cell is sorted by one invocation |
| Radix sort | stable; bitonic sort orders by key, then value |
| `Lbvh` inputs | `n`, `rays` and `queries` are not above the capacity; boxes with NaN are not ordered; ray direction components are at most 1e30 in size |
| `Lbvh` queries | at most `cap` slots per box query |

## Determinism

Integer and min and max work has the same bits on the GPU and on the CPU executor. `Lbvh` ray answers have the same bits on a device that does not flush subnormal numbers.

## Measured capacity

The count that fits 2 ms of GPU compute time per step on one AMD RDNA3 integrated GPU. See "Measured capacity" in the root README for the method.

| Item | Count | Scene and settings |
| --- | --- | --- |
| `Lbvh` boxes, refit and 4,096 rays | about 65,000 | the moving boxes of `examples/rays` |
| `Lbvh` boxes, build and 4,096 rays | about 30,000 | the same; other programs used the GPU at times, so read the counts as approximate |
