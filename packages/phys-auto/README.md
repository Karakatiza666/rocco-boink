# phys-auto

The backend of a world, chosen at run time: the Worker port, the GPU world or the inline CPU world.

## Limits

| Limit | Value |
| --- | --- |
| Worker first | a world of at most 1,024 bodies goes to the Worker port where it is open and fits |
| GPU world | not for a world with a state hash (`hash_every` above 0) |
| GPU tags | each GPU world needs a readback tag of its own |
| Hosts | the app gives the host kind; on macOS, iOS and Android a Worker world is not chosen |

## Determinism

The determinism is that of the arm that runs. A `Lockstep` gameplay world is admitted only on an `Exact` arm.
