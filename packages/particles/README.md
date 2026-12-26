# particles

Cosmetic particle populations in GPU streams.

## Limits

| Limit | Value |
| --- | --- |
| Capacity | the slots of the ring; a full ring overwrites the oldest |
| Burst | at most `capacity` particles |
| Mirrors | at most `mirrors` per step, never more than `capacity`; extra ones are left out |
| Contacts | 2D; each particle tests at most 32 particles in each of 9 cells; the grid has at most 1024 cells in a row or column |
| Game use | nothing is read back |

## Determinism

Cosmetic only. The CPU executor is the test oracle. Results on a GPU can differ between devices.

## Measured capacity

The count that fits 2 ms of GPU compute time per step on one AMD RDNA3 integrated GPU. See "Measured capacity" in the root README for the method.

| Item | Count | Scene and settings |
| --- | --- | --- |
| Particles | about 600,000 | radius 3, bounds that grow with the count |
| Particles with contacts | about 40,000 | the same; approximate |
