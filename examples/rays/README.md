# rays

1,500 boxes move in a square. Each step, a linear BVH over them (`Lbvh` of `rb-gpu-prims`) is
built on the GPU, or refit (7 steps of 8), and 4,096 rays from a moving eye are cast through it.

| Part | Where it runs | How it is drawn |
| --- | --- | --- |
| the boxes move | `field/boxes.wgsl` | instances that the kernel writes (`Solid.from_buffer`) |
| the tree | the kernels of `Lbvh` | not drawn |
| the rays | `field/rays.wgsl`, then `Lbvh` ray queries | 64 of them as `Solid.line` segments: red to a hit, grey to the ground |
| the hits | `field/markers.wgsl` | a yellow cube at each hit (`Solid.from_buffer`) |
| the hit count and the lines | `field/report.wgsl`, read back some steps late | the count is text on the page |

The kernels of `field/` have CPU twins; `roc test examples/rays/field/main.roc` checks the hits
of the graph against a search of every box.

It needs a roc-boink checkout with its web host built at `.tmp/roc-boink` of this repository:

```sh
scripts/fetch-roc-boink.sh
(cd .tmp/roc-boink && scripts/fetch-tools.sh && tools/zig/zig build -Droc=tools/roc/roc host)
.tmp/roc-boink/tools/roc/roc build -j1 --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 examples/rays/app.roc
```

`tests/rays/run.sh` checks it in headless Chromium, with 500 boxes and 256 rays: SwiftShader is too
slow for the sizes of the app.
