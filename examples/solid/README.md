# solid

Lit meshes in 3D with `Solid` of `rb-draw`. The entities are in 3D stores of `rb-core`
(`Store.with_capacity3`, `Game.store3`, `Game.spawn3`), and each frame draws them at the 3D pose
between the last two fixed steps.

| Store | Entities | Draws |
| --- | --- | --- |
| `probe` | a green cube in front of a larger magenta cube, on the line of the camera | 1 (`Cube`) |
| `props` | the floor (`Plane`), a `Sphere`, a `Capsule`, a `Cylinder` and a `Cube` that turn | 5, one for each mesh |
| `ring` | 240 small cubes that turn and go round | 1 (`Cube`) |

Besides the stores, the frame draws the other kinds of `Solid`:

| Draw | Content |
| --- | --- |
| `stream` | 4 yellow spheres from a GPU buffer of 32-byte records |
| `mesh_stream` | a cyan flag from position and normal buffers, seen from its back |
| `line` | a red line |
| `overlay` | a red sprite of a 2D `Draw` with `keep`, over the 3D pass |
| `indirect` | only the pipeline and a bind group (the pinned roc-boink has no op 0x010C) |

The camera stands still at (0, 1, 10) and looks at (0, 1, 0). The light is `Solid.sun`.

## What it needs

The same as `examples/rocks` (see its README): the roc-boink checkout at `.tmp/roc-boink` with
its tools and its web hosts built.

```sh
.tmp/roc-boink/zig-out/bin/boink dev --roc=tools/roc/roc examples/solid/app.roc
```

## The checks

`tests/solid/run.sh [checkout] [frames]` builds the example with `--opt=speed` on the check host
of the checkout and runs `tests/solid/solid_web.mjs` in headless Chromium with WebGPU
(SwiftShader). Frames: 2000.

| Check | Bar |
| --- | --- |
| Depth test | the middle pixel is green: the near cube hides the far cube, which the frame draws after it |
| Picture | the far cube shows around the near one; the sky shows in a corner |
| Other draws | the yellow sphere, the flag lit from its back, the red line and the sprite show |
| Draws | 9 indexed draws and 2 other draws in each drawing turn |
| Allocations | at most 2 in each turn (the model box and the reports list of the check host) |
| Command list | it keeps its data pointer and capacity (frame counters `moved` 0, `shared` 0) |
| Resize | a narrower page gives a narrower target and a new depth texture; the depth test holds there too |
| Errors | no page error |
