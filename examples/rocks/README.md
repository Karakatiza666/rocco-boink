# rocks: the B0 game

A field of 10,000 rocks that drift and spin, and a turret at the center that fires one shot each
fixed step (about 1,000 shots in the air). A wave of rocks lives 6 to 8 seconds. When the field
is empty, the next wave starts. The game uses `rb-core` (`Store`, `Game`), `rb-draw` (`Draw`,
`Pen`, `Sprites`), `rb-input` (`Mapper`, `Actions`, `Source`) and `rocco-math`.

| Key | Action |
| --- | --- |
| Space | fire a ring of 32 shots (one step of the press only) |
| ArrowLeft, ArrowRight | turn the turret |

Click the canvas first, so that it has the keyboard focus.

## What it needs

The game runs on the roc-boink web platform with the GPU frame loop (`Frame`, `Render`,
`Controls`). That platform is not in a release yet, so the header of `app.roc` names a
roc-boink checkout through the link `.tmp/roc-boink` at the root of this repository.

| Step | Command |
| --- | --- |
| Get the checkout | a roc-boink checkout of the branch `rocco-boink` |
| Build its web hosts and boink | in the checkout: `zig build -Droc=tools/roc/roc host boink` |
| Make the link | in this repository: `mkdir -p .tmp && ln -sfn /path/to/roc-boink .tmp/roc-boink` |

## Run it in a browser

```sh
.tmp/roc-boink/zig-out/bin/boink dev --roc=tools/roc/roc examples/rocks/app.roc
```

Open the address that boink prints (`http://127.0.0.1:8788/`) in a browser with WebGPU. Use
`--port=N` for another port.

## The pass criteria

`tests/b0/run.sh` builds the game with `--opt=speed` and `--opt=dev` on the check host of the
checkout, and runs `tests/b0/rocks_web.mjs` in headless Chromium with WebGPU (SwiftShader).

```sh
tests/b0/run.sh [checkout] [frames]    # the checkout defaults to .tmp/roc-boink, frames to 10000
```

| Check | Bar |
| --- | --- |
| Draws | 10,000 rocks and 1,000 shots in one frame, in two instanced draws |
| Display rate | one turn of the loop for each frame of the display |
| Input | a Space press fires one ring of 32 shots |
| Allocations, `--opt=speed` | after 120 warm-up frames, each of 10,000 frames with no input allocates the same number of times, at most 2 (the model box and the reports list of the check host) |
| Command list | it keeps its data pointer and capacity (frame counters `moved` 0, `shared` 0) |
| Captures and stale holes | no page error (the check host reports both as errors) |
| A wrong form ("break") | the rocks store kept from before a wave shows as a store copy in each frame that starts a wave |
| `--opt=dev` | the counts are logged; they are not a pass bar |

Timings come from a ReleaseFast compiler only. The pinned nightly is not one, so the speed of a
step is not measured here.
