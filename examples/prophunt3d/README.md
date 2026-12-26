# prophunt3d

A prop hunt in 3D. The hunter (you) looks for the hider among the props of a room and shoots a
hitscan ray along the look. A hit on the hider counts as found and puts the hider at a new
place. A hit on a real prop costs one point of the hunter's 10. A bot plays the hider: it walks,
hops and locks in place (a locked hider stops). It looks like a large crate.

The rules are in the package `examples/prophunt3d/hunt3` (`Hunt3`); the loopback channel is
`Net` of `examples/prophunt/hunt`. The game uses `game` (`Loop`, `Link`, `Mirror`), `phys`,
`phys-cpu` (the 3D worlds), `phys-worker` (`Port`), `phys-auto`, `phys-gpu`,
`cloth`, `draw` (`Solid`), `input` and `math` (`Camera`).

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

A motion of the mouse to the right lowers the yaw, a motion down lowers the pitch (`math`
`Camera`). A pad holds the absolute yaw and pitch, so the same pads give the same steps on each
peer.

Click a mode button, then click the canvas.

## Modes

| Mode | Worlds | What it shows |
| --- | --- | --- |
| Local | one gameplay world in a Web Worker (`Port`, `Fixed(2)`) | local play |
| Lockstep | two peers, each in its own Worker, with `Lockstep` sync | each peer gets the pads of the other over a loopback 4 steps late; the HUD compares the state hashes of the two peers in each step. The camera turns at once; the pad takes effect in its booked step |
| Server | a client (`Predict`) and a server (`Authority`) | the client predicts its hunter; each 15 steps the server sends a snapshot 4 frames late, and the client corrects from it; the shot is checked against the view that the client saw |
| no WebGPU | Local | the worlds step and the HUD counts; nothing is drawn; the note says why |

## Cosmetic effects

No game rule reads these. They are outside the lockstep hashes and the server.

| Effect | Content |
| --- | --- |
| Effects world | `Cosmetic`, `D3`, on `GpuBack` (else on the CPU, `Auto`): 40 pieces of debris with restitution, the room, mirrors of the props and the hider (`Mirror.update_as`; a capsule becomes a box), and a box that follows the hunter |
| Hit | 8 pieces of debris come out before the hit and fly back toward the shooter |
| Curtains | two `cloth` sheets of 24 by 24 vertices in a wind, which mirror the near bodies (`Cloth.mirror_all`), drawn by `Solid.mesh_stream`; only with WebGPU |

The mirrors move only in a step that the effects world can seal. A slow GPU holds the world for
some steps, and the game does not wait.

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
key and mouse script. The runs are `local`, `lockstep`, `server` (the look under the pointer
lock) and `nogpu` (no WebGPU; the look by a drag with the secondary button).

| Check | Bar |
| --- | --- |
| Depth probe (WebGPU) | at the start the near lamp hides the divider behind it, which is drawn after it; the divider shows beside the lamp; the sky in a corner |
| Curtains (WebGPU) | both curtain meshes are drawn in each drawing turn (the command lists); a dark red point shows in one of some frames at the start |
| Steps, shots, look | the steps run, the hunter shoots, the mouse turns the look |
| Lost results | 0 |
| Lockstep | the state hashes of the two peers are equal in every compared step |
| Server | snapshots come, the client corrects, the server gets the shots |
| Effects world | it steps with mirrors, on the GPU (on the CPU in `nogpu`) |
| Draws (WebGPU) | 9 indexed draws in each drawing turn, 10 in third person; none in `nogpu` |
| Allocations | every turn allocates at most 2 times, also a turn of more steps; in `server`, a snapshot turn once more |
| Warm-up | 240 steps, and with WebGPU until the effects world runs on the GPU and the curtains are loaded (its load task can end later; its first turn fills it, about 75 allocations once) |
| Command list | it stays in its place (the example gives it 64 KB at the start of the worlds) |
| Page errors | none |
