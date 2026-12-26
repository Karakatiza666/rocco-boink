# crowd

Flow fields to 1 to 4 goal sets and steering of agents along them, on the GPU.

## Limits

| Limit | Value |
| --- | --- |
| Agents | 8,192 |
| Field side | at most 256 cells |
| Neighbour cells | at most 65,536 |
| Neighbours | each agent tests at most 32 agents in each of 9 cells |
| Goal sets | 1 to 4 |
| New goals | settle over some steps; restart the field after a change of cells |

## Determinism

The field is integer work, so it has the same words on the GPU and on the CPU executor. Steering is F32 and can differ between devices. `Settle` reads one count back, with the latency of the config.

## Measured capacity

The count that fits 2 ms of GPU compute time per step on one AMD RDNA3 integrated GPU. See "Measured capacity" in the root README for the method.

| Item | Count | Scene and settings |
| --- | --- | --- |
| Agents, settled field | 8,192 in 0.4 ms (the limit) | grid of the same agent density as `examples/crowd`, 8 relax passes; approximate |
| Agents, field relaxed each step | 8,192 in 0.9 ms (the limit) | the same |
