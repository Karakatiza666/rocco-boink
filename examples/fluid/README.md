# fluid

A dam break in a tank, the demo of the particle fluid `Sph` of `rb-fluid`. 1,056 water
particles start as a block at the left wall, fall and flow on the GPU. A red ball, an object of
the game on the CPU, moves from side to side and pushes the water (a sphere collider). The
particles draw from the simulation buffer with `Solid.stream` of `rb-draw`; nothing is read
back.

It needs a roc-boink checkout with its web host built at `.tmp/roc-boink` of this repository:

```sh
scripts/fetch-roc-boink.sh
(cd .tmp/roc-boink && scripts/fetch-tools.sh && tools/zig/zig build -Droc=tools/roc/roc host)
.tmp/roc-boink/tools/roc/roc build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 examples/fluid/app.roc
```
