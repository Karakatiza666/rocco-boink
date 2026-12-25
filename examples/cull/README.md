# cull

GPU frustum culling with indirect draws: `cull` culls 262,144 shapes (the browser check uses 8,192) and `Solid.indirect` of
`draw` draws the result.

| Item | Content |
| --- | --- |
| Scene | a field of 512 columns of shapes around the origin, with bounding spheres (stream 0 of `cull`) and 48-byte instances in a storage buffer, made at run time (not in the wasm) |
| LOD | by the distance from the eye: spheres under 30, cylinders under 70, cubes farther |
| Draw | one `Solid.indirect` for each LOD, with the list of the LOD and its five argument words at byte `20 k` |
| Counts | the args are read back one step late (`Fixed(1)`); the page shows them |
| Camera | W, A, S, D walk; Space and Shift go up and down; the arrows or a drag turn |
| C | counts the shapes of the view with the CPU oracle `Cull.cull`, for comparison |
| No WebGPU | the page shows a note and draws nothing |

## What it needs

The same as `examples/rocks` (see its README): the roc-boink checkout at `.tmp/roc-boink` with
its tools and its web hosts built.

```sh
.tmp/roc-boink/zig-out/bin/boink dev --roc=tools/roc/roc examples/cull/app.roc
```

## The checks

`tests/cull/run.sh [checkout] [frames] [runs...]` builds the example with `--opt=speed` on the
check host of the checkout and runs `tests/cull/cull_web.mjs` in headless Chromium with WebGPU
(SwiftShader). Frames: 600. Runs: `gpu` and `nogpu`. The check holds the next frame while the GPU
is behind, as a real browser does.

| Check | Bar |
| --- | --- |
| Draws | 3 indexed indirect draws and no direct draw in each turn; the culling dispatches run |
| Picture | shapes show on more than 5 % of the pixels |
| Count | the count of the page is at most 2 off the CPU count of the same view, at the start and after a turn |
| Turn | a turn of the camera changes the count |
| LOD | each of the 3 LODs draws at the start |
| Allocations | at most 2 in each turn |
| Command list | it keeps its data pointer and capacity |
| No WebGPU | a note shows; no draw and no dispatch |
| Errors | no page error |
