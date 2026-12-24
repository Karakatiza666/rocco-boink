# rocco-boink

Game packages for roc-boink (https://github.com/Karakatiza666/roc-boink). They give a game entity
stores, systems, sprite and text drawing, physics queries, sound, asset packs, input actions and
the GPU compute path. The packages are pure Roc. They need roc-boink as the host and the Roc
compiler named in `.roc-version`.

## Packages

| Package | Contents |
| --- | --- |
| `rb-core` | entity stores (`Store`), the fixed-step game spec (`Game`), the latency rules (`Late`) |
| `rocco-math` | vectors, quaternions, poses, and `sin`, `cos`, `atan2`, `sqrt` with the same bits on every target |
| `rb-draw` | the draw encoder (`Pen`), sprite batches (`Draw`), the sprite pipeline (`Sprites`) |
| `rb-phys` | one physics API for every backend: `Sim`, the wire format, admission, queries against kept views, snapshots, the state hash (no backend) |
| `rb-phys-cpu` | the CPU backend of `rb-phys`: a 3D world of spheres, boxes, capsules and static meshes, with characters, bullets, history, corrections, the `Inline` backend and the `Golden` scene with its state hashes |
| `rb-phys-worker` | the default backend of `rb-phys`: `Port`, which runs the CPU world in a Worker service, and `Service`, the code of that service |
| `rb-sound` | speakers paired by id, gain and pan from a listener |
| `rb-assets` | asset packs, one load task per pack, handles |
| `rb-input` | input actions for keys, mouse buttons and mouse motion (`Mapper`, `Actions`), bindings in contexts with priorities, modifiers and triggers (`Source`), rebinding with conflicts and saved text (`Rebind`) |
| `rb-game` | the glue to the roc-boink frame loop: the fixed steps with the physics frame order (`Loop`, `Link`), mirrors of bodies in another world (`Mirror`) and the replay note of `WhenReady` worlds (`Replay`) |
| `rb-gpu` | GPU stores of streams, compute graphs walked into a command list, their checks, answers through `Late`, and a CPU executor of every graph |
| `rb-gpu-prims` | GPU primitives for graphs of `rb-gpu`, each with a WGSL kernel and a Roc twin: reduce, exclusive sum, compaction of event records into an event stream, uniform grid build, bitonic sort, stable radix sort |
| `rb-phys-gpu` | the GPU backend of `rb-phys`: a 2D world of circles and boxes on a uniform grid, with a Jacobi contact solve, one contact event per body and step, ray and overlap asks, and results at fixed offsets; each WGSL kernel has a Roc twin, so the same world runs on the CPU executor |
| `rb-phys-auto` | the backend chosen at run time: `Auto` runs the GPU world where a device loaded and the world fits its caps, else the Worker port where its posts reach the frame, else the inline CPU world; `Choose` is the pure rule of that choice |
| `rb-phys-conformance` | the suite that a backend of `rb-phys` passes to be a drop-in: scripted scenes (the same bits for `Inline`, `Port` and `Auto`; `GpuBack` within named tolerances, with its known differences pinned), latency through a fake host and admission; tests only |
| `rb-particles` | cosmetic particle populations on `rb-gpu`: a ring of slots, gravity, drag, walls, mirrors of gameplay bodies, contacts through the grid of `rb-gpu-prims`, a draw from the stream, and the same graph on the CPU executor |
| `rb-author` | optional roc-boink plugin for levels and scripts (build time only) |
| `rb-lint` | optional build-time checks of systems |

Each folder holds one package. Its `main.roc` is the entry point. Packages that are not yet
written hold only a placeholder. `examples/rocks` is the first game (its README says how to run
it). `examples/sparks` shows `rb-particles`; `examples/pile` is a game with physics.

## Checks

CI runs `roc check` and `roc test` of each package on the Roc nightly in `.roc-version`,
`python3 -I tests/mutants.py` (each listed edit of a package must fail a test),
`python3 -I tests/p5/run.py` (a user package cannot call the engine methods of `Pen`), and
`naga` on every committed `.wgsl` file. `tests/b0/run.sh` (the pass criteria of
`examples/rocks`) needs a roc-boink checkout with its web hosts built, so it runs only where one
is at hand.

`tests/determinism/run.sh [x64] [arm64] [wasm32]` checks that the CPU world gives the same bits on
x86_64, aarch64 and wasm32: it builds one scene program for each target and compares the state hash
of every step with `tests/determinism/golden.txt`. It needs Zig 0.17.0, Node, and `qemu-aarch64`
for arm64 on another host. CI runs x64 and wasm32.

The license is in `LICENSE`. Code from rocco is listed
in `NOTICE`.
