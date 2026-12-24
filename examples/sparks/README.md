# sparks

A fountain of 2,048 sparks over three drifting balls, the demo of `rb-particles`. The sparks
live and collide on the GPU: with the balls (as mirrors), the walls and each other. The balls
are sprites of `rb-draw`.

It needs a roc-boink checkout with its web host built, linked at `.tmp/roc-boink` of this
repository:

```sh
mkdir -p .tmp && ln -sfn /path/to/roc-boink .tmp/roc-boink
.tmp/roc-boink/tools/roc/roc build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 examples/sparks/app.roc
```
