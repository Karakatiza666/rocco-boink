# smoke

Smoke in a box, the demo of the grid fluid of `rb-fluid` (`Smoke`). Two jets rise from the
floor. Drag the pointer to push the smoke and to paint it. The grid is 320 by 240 cells (the browser check uses 128 by 96); the
velocity, the pressure and the dye live on the GPU, and `rb-draw` `Field` draws the dye.

It needs a roc-boink checkout with its web host built at `.tmp/roc-boink` of this repository:

```sh
scripts/fetch-roc-boink.sh
(cd .tmp/roc-boink && scripts/fetch-tools.sh && tools/zig/zig build -Droc=tools/roc/roc host)
.tmp/roc-boink/tools/roc/roc build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 examples/smoke/app.roc
```
