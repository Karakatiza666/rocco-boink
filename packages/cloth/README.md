# cloth

A grid of cloth in GPU streams (XPBD).

## Limits

| Limit | Value |
| --- | --- |
| Grid | at most 128 by 128 vertices |
| Colliders | at most 16 per step (sphere, capsule, box); extra ones are left out |
| Not supported | self collision, tearing, speed or friction from a collider |
| Collision test | per vertex, not per triangle, so a small or sharp collider can pass between vertices |
| Game use | nothing is read back |

## Determinism

Cosmetic only. The CPU executor is the test oracle. Results on a GPU can differ between devices (the last bits).

## Measured capacity

The count that fits 2 ms of GPU compute time per step on one AMD RDNA3 integrated GPU. See "Measured capacity" in the root README for the method.

| Item | Count | Scene and settings |
| --- | --- | --- |
| Vertices | about 14,000 | 8 substeps of 1 iteration |
