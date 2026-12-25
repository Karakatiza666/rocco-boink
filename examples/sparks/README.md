# sparks

A fountain of up to 8,192 sparks (the browser check uses 2,048) over three drifting balls, the demo of `rb-particles`. The sparks
live and collide on the GPU: with the balls (as mirrors), the walls and each other. The balls
are sprites of `rb-draw`.

It needs a roc-boink checkout with its web host built at `.tmp/roc-boink` of this repository:

```sh
scripts/fetch-roc-boink.sh
(cd .tmp/roc-boink && scripts/fetch-tools.sh && tools/zig/zig build -Droc=tools/roc/roc host)
.tmp/roc-boink/tools/roc/roc build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 examples/sparks/app.roc
```
