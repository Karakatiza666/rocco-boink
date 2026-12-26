# math

Vectors, quaternions, poses, matrices, a camera with its culling planes, std140 packers, and `sin`, `cos`, `atan2`, `sqrt`.

## Limits

| Limit | Value |
| --- | --- |
| `sin`, `cos` | `abs(x)` at most 16777216 (2^24); NaN outside it |
| `atan2` | every pair without NaN |
| Error of `sin`, `cos`, `atan2` | at most 0.501 ulp; `sqrt` is correctly rounded |
| Camera pitch | at most 1.55 radians up or down |

## Determinism

`Math` and the vector types give the same bits on every target. They call no platform libm and use no fused multiply-add.
