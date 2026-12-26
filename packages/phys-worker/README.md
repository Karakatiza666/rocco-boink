# phys-worker

The CPU world in a Worker service: `Port` on the main thread and `Service` in the Worker.

## Limits

| Limit | Value |
| --- | --- |
| Worlds in one service | one; each `Sim` needs a port of its own |
| Body count and features | those of `phys-cpu` (4,096 bodies) |
| Result delay | an answer arrives in a later turn |
| Lost service | its steps read `Lost` |
| Hosts | a Worker post reaches the frame on web, Linux and Windows; on macOS, iOS and Android the posts are skipped |

## Determinism

`Exact`: the service runs the CPU world, so the views have the same bits as `Inline`.
