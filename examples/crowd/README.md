# crowd

Two crowds of 4,092 agents cross a maze to their goals, the demo of `crowd`. The flow field
and the steering run on the GPU. `Solid.stream_below` of `draw` draws the agents from their
stream, and the maze is one store of boxes.

| Input | Effect |
| --- | --- |
| left click | move the goal of the orange crowd (magenta plate) to the cell |
| Shift and left click | move the goal of the blue crowd (green plate) |
| right click | put a block of wall on open cells, or take a wall away |

A change of the maze restarts the field through `Settle`. When the field is settled, a step
runs only the steering passes. The line below the canvas shows the restarts and the state.

The grid is in the `xy` plane and the camera looks down `z`: the stream layout `Xy` of `Solid`
then needs no other mapping. A dead agent has a goal set at or above the sets of the field.
`stream_below` draws nothing for it. The example keeps 8 such agents left of the grid.

Each fixed step reads one count back (`Settle`). The readbacks add no allocation: a frame makes
2 (the baseline of the check host), with a step or with none.

It needs a roc-boink checkout with its web host built at `.tmp/roc-boink` of this repository:

```sh
scripts/fetch-roc-boink.sh
(cd .tmp/roc-boink && scripts/fetch-tools.sh && tools/zig/zig build -Droc=tools/roc/roc host)
.tmp/roc-boink/tools/roc/roc build --specialize=yes --opt=speed --target=wasm32 --wasm-stack-size=1048576 examples/crowd/app.roc
```
