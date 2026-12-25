# prophunt3d

A prop hunt in 3D. The hunter (you) looks for the hider among the props of a room and shoots a
hitscan ray along the look. A hit on the hider counts as found and puts the hider at a new
place. A hit on a real prop costs one point of the hunter's 10. A bot plays the hider: it walks,
hops and locks in place (a locked hider stops). It looks like a large crate.

The rules are in the package `examples/prophunt3d/hunt3` (`Hunt3`). The game uses `rb-game`
(`Loop`, `Link`), `rb-phys`, `rb-phys-cpu` (the 3D world), `rb-phys-worker` (`Port`), `rb-draw`
(`Solid`), `rb-input` and `rocco-math` (`Camera`).

| Part | Content |
| --- | --- |
| Room | 11 static boxes: the floor, four walls, a lamp, a divider, two tables, two pillars |
| Props | 36 dynamic bodies: boxes, spheres and capsules in three sizes, on the floor and on the tables |
| Hunter | a character capsule; the camera is at its eye (first person) or 3.5 m behind it (third person) |
| Hider | a dynamic box that a bot drives with kicks and hops; `Place` locks it |
| Shot | a ray from the eye along the look (`Sim.ray_at`), 40 m, through the hunter; a sphere marks the hit (yellow: found, red: wrong) |
| HUD | HTML over the canvas: a crosshair and the numbers of the game |

| Input | Action |
| --- | --- |
| W, A, S, D or the arrows | walk along the look and to its sides |
| mouse | look, under the pointer lock (a click on the canvas takes it; Escape gives it back) |
| mouse with the secondary button held | look, with no pointer lock |
| Space | jump |
| primary button or F (hold) | fire, one shot each 20 steps |
| V | first person or third person |

A motion of the mouse to the right lowers the yaw, a motion down lowers the pitch (`rocco-math`
`Camera`). A pad holds the absolute yaw and pitch, so the same pads give the same steps on each
peer.

## Modes

| Mode | Worlds | What it shows |
| --- | --- | --- |
| Local | one gameplay world in a Web Worker (`Port`, `Fixed(2)`) | local play |
| no WebGPU | the same | the world steps and the HUD counts; nothing is drawn; the note says why |

Lockstep and Server modes, the effects world on the GPU and the cloth curtains are not in this
version. Their places in the code:

| Hook | Where |
| --- | --- |
| more modes | `Mode` and `react` of `app.roc`; `Hunt3.play_at` takes the view of a shot (server), `Hunt3.predict` places the hider from the server (client) |
| a second world, snapshots | `Worlds` of `app.roc`; the config hashes each step and keeps 32 views |
| the effects world and mirrors | `seal` of `app.roc`; `Score.burst` and `Score.hit` give the place of a hit |

## Run it in a browser

The game runs on the roc-boink web platform. Get the checkout and build it as the README of
`examples/rocks` says, then:

```sh
.tmp/roc-boink/zig-out/bin/boink dev --roc=tools/roc/roc examples/prophunt3d/app.roc
```

Open the address that boink prints (`http://127.0.0.1:8788/`) in a browser with WebGPU. Click
Local, then click the canvas.

## Check

`tests/prophunt3d/run.sh [checkout] [turns] [runs...]` builds the game with `--opt=speed` and
runs `tests/prophunt3d/prophunt3d_web.mjs` in headless Chromium (WebGPU on SwiftShader) with a
key and mouse script. The runs are `local` (the look under the pointer lock) and `nogpu` (no
WebGPU; the look by a drag with the secondary button).

| Check | Bar |
| --- | --- |
| Depth probe (local) | at the start the near lamp hides the divider behind it, which is drawn after it; the divider shows beside the lamp; the sky in a corner |
| Steps, shots, look | the steps run, the hunter shoots, the mouse turns the look |
| Lost results | 0 |
| Draws (local) | 5 indexed draws in each drawing turn, 6 in third person; none in `nogpu` |
| Allocations | every turn allocates at most 2 times, also a turn of more steps |
| Command list | it stays in its place |
| Page errors | none |
