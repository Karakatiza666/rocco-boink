# phys: a physics world in a Worker

Balls fall on a slab. The world of `rb-phys` runs in a Worker service (`rb-phys-worker`:
`Port` on the main thread, `Service` in the Worker). A second world runs the same script on the
main thread (`Inline` of `rb-phys-cpu`). Each step compares the hash of the world and the pose
of a ball, and the page shows the count of steps that differ.

## What it needs

The roc-boink web platform with the frame loop and the services. That platform is not in a
release yet, so the header of `app.roc` names a roc-boink checkout through the link
`.tmp/roc-boink` at the root of this repository.

| Step | Command |
| --- | --- |
| Get the checkout | a roc-boink checkout of the branch `rocco-boink` |
| Build its web hosts and boink | in the checkout: `zig build -Droc=tools/roc/roc host boink` |
| Make the link | in this repository: `mkdir -p .tmp && ln -sfn /path/to/roc-boink .tmp/roc-boink` |

## Run it

```sh
.tmp/roc-boink/zig-out/bin/boink dev --roc=tools/roc/roc examples/phys/app.roc
```

`tests/phys/run.sh [checkout]` builds it with `--opt=speed` and checks it in headless Chromium.
