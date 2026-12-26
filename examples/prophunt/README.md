# prophunt

A prop hunt on a 2D side view. The hunter (you) looks for the hider among the props of a room
and shoots a hitscan ray. A hit on the hider counts as found and puts the hider at a new place.
A hit on a real prop costs one point of the hunter's 10. A bot plays the hider: it walks, hops
and locks in place (a locked hider stops).

The rules are in the package `examples/prophunt/hunt` (`Hunt`, and `Net`, a loopback channel
with a delay). The game uses `game` (`Loop`, `Link`, `Mirror`), `phys`, `phys-auto`,
`phys-gpu`, `draw` and `input`.

| Key | Action |
| --- | --- |
| ArrowLeft, ArrowRight, A, D | walk; the hunter looks to the side of the last walk |
| ArrowUp, ArrowDown | aim up or down |
| Space | jump |
| F (hold) | fire, one shot each 20 steps |

Click a mode button, then click the canvas, so that it has the keyboard focus.

## Modes

| Mode | Worlds | What it shows |
| --- | --- | --- |
| Local | one gameplay world in a Web Worker (`Port`, `Fixed(2)`) | local play |
| Lockstep | two peers, each in its own Worker, with `Lockstep` sync | each peer gets the pads of the other over a loopback 4 steps late; the HUD compares the state hashes of the two peers in each step |
| Server | a client (`Predict`) and a server (`Authority`) | the client predicts its hunter; each 15 steps the server sends a snapshot 4 frames late, and the client corrects from it; the HUD shows the corrections and the largest errors in mm |

In every mode an effects world (`Cosmetic`) holds debris and decoration, with mirrors of the
gameplay bodies. It runs on the GPU when WebGPU loads, else on the CPU (`Auto`).

## Run it in a browser

The game runs on the roc-boink web platform at the commit in `.roc-boink-version`. Get the checkout and
build it as the README of `examples/rocks` says, then:

```sh
.tmp/roc-boink/zig-out/bin/boink dev --roc=tools/roc/roc examples/prophunt/app.roc
```

Open the address that boink prints (`http://127.0.0.1:8788/`) in a browser with WebGPU.

## Check

`tests/prophunt/run.sh [checkout] [turns] [runs...]` builds the game with `--opt=speed` and runs
`tests/prophunt/prophunt_web.mjs` in headless Chromium (WebGPU on SwiftShader) with a key
script. The runs are `local`, `lockstep`, `server` and `nogpu` (local play with no WebGPU).

| Check | Bar |
| --- | --- |
| Steps and shots | the steps run and the hunter shoots |
| Lost results | 0 |
| Lockstep | the state hashes of the two peers are equal in every compared step |
| Server | snapshots come and the client corrects |
| Effects world | it steps with mirrors, on the GPU (or on the CPU in `nogpu`) |
| Allocations | every turn allocates at most 2 times, also a turn of more steps and in `nogpu`; in `server`, a snapshot turn once more |
| Warm-up | 240 steps, and with WebGPU until the effects world runs on the GPU (its load task can end later; its first turn fills it, about 75 allocations once) |
| Command list | it stays in its place (the example gives it 64 KB at the start of the worlds) |
| Page errors | none |
