# cloth

A curtain of `rb-cloth` (32 by 24 vertices) in a 3D scene of `rb-draw` `Solid`. It hangs from
pins on its top row. A gusty wind moves it, and a green ball swings through it.

| Part | Where |
| --- | --- |
| The ball | a kinematic body of an `rb-phys` world (`Inline`), driven each step |
| The collider | `Cloth.mirror_all` puts the bodies near the curtain into the cloth each step |
| The step | `Cloth.step` on the GPU, before the render pass |
| The draw | `Solid.mesh_stream` with `Cloth.positions`, `Cloth.normals`, `Cloth.indices` |

To put a curtain into another game, keep the list of `(body, shape)` pairs of the bodies that
can touch it and call `mirror_all` before each step. A cloth takes at most 16 colliders. The
cloth is cosmetic: gameplay never reads it.

It needs a roc-boink checkout with its web host built at `.tmp/roc-boink` of this repository:

```sh
scripts/fetch-roc-boink.sh
(cd .tmp/roc-boink && scripts/fetch-tools.sh && tools/zig/zig build -Droc=tools/roc/roc host)
.tmp/roc-boink/tools/roc/roc build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 examples/cloth/app.roc
```
