# rocconstein

A game engine for [Roc](https://www.roc-lang.org), as a set of pure Roc packages: entity stores,
a fixed-step game spec, deterministic physics, GPU compute, drawing and input. The packages are
engine-neutral: no package imports a host. They match and complement the ecosystem of
[rocco-engine](https://github.com/Pixelsprout/rocco-engine).

Sound, asset packs and build-time lint are not built yet. No release is published yet.

## What rocconstein adds

| Area | Packages | What you get |
| --- | --- | --- |
| Deterministic simulation | `core`, `game`, `phys`, `phys-cpu`, `math` | fixed steps, the same result bits from the CPU world on x86_64, aarch64 and wasm32, snapshots and a state hash |
| Lockstep | `phys` | a `Lockstep` sync mode that accepts only an exact backend for a gameplay world |
| Physics backends | `phys-cpu`, `phys-worker`, `phys-gpu`, `phys-auto` | one API, with a conformance suite in `phys-conformance` |
| GPU compute | `gpu`, `gpu-prims` | compute graphs, sort, scan, grid and linear BVH; each WGSL kernel has a Roc twin |
| GPU effects and crowds | `particles`, `cloth`, `fluid`, `crowd`, `cull` | particles, cloth, fluids, flow-field crowds, culling and LOD |
| Drawing | `draw` | sprites, lit 3D meshes, debug lines and a 2D HUD |
| Input | `input` | actions, contexts, modifiers and rebinding |

## rocco-engine

`math` has the same `Vec3`, `Quat` and `Pose` record shapes as `linalg` of rocco-engine.
The records are structural, so values pass between the two with no conversion.

| rocco-engine package | In rocconstein | Relation |
| --- | --- | --- |
| `linalg` | `math` | same `Vec3`, `Quat` and `Pose` shapes. Adds `Vec2`, `Vec4`, `Mat3`, `Mat4`, std140 packers and `sin`, `cos`, `atan2`, `sqrt` with the same bits on every target |
| `camera` | `math` (`Camera`, `Frustum`) | a perspective camera with culling planes; `look_at`, `orbit_step` and `project` follow the names of rocco |
| `collide` | `phys`, `phys-cpu` | `phys` holds a port of code from `collide`; the CPU backend adds a 3D world of bodies with contacts |
| `controller` | `phys-cpu` | characters in the physics world |
| `mesh` | none | `assets` is not built |
| `stream` | none | |
| `ui` | none | `draw` has a 2D HUD, not a widget set |

Limits today:

- `tests/interop` builds rocco-engine v0.18.0 `linalg` and `camera` (by URL) with `math` and `draw` in one app, and CI runs it. Only these two packages are covered.
- rocco-engine v0.18.0 is built with Roc `0.1.0`. rocconstein uses the nightly in `.roc-version`.
- `draw` and `gpu` write GPU commands as words in the format of the Boink command list. The
  rocco-engine platform does not read these words.

## Measured capacity

The item counts that fit 2 ms of GPU compute time per step on one device: an AMD Radeon
integrated GPU (RDNA3, GFX1150, Mesa RADV), Chromium with WebGPU on Vulkan, 60 steps each second.
The time is the median of GPU timestamps around the compute pass. Drawing is not included. The
scenes are those of the examples. A different GPU or driver gives different numbers.

| Package | Items at 2 ms per step | Scene and settings |
| --- | --- | --- |
| `cloth` | about 14,000 vertices | 8 substeps of 1 iteration |
| `fluid` `Sph` | about 7,000 particles | the dam break of `examples/fluid` |
| `fluid` `Smoke` | about 80,000 cells | 30 pressure iterations |
| `crowd` | 8,192 agents (the limit): 0.4 ms with a settled field, 0.9 ms with the field relaxed each step | grid of the same agent density as `examples/crowd`, 8 relax passes |
| `cull` | 262,144 instances (the limit) | 3 levels of detail |
| `particles` | about 600,000 particles, about 40,000 with contacts | radius 3, bounds that grow with the count |
| `Lbvh` of `gpu-prims`, refit and 4,096 rays | about 65,000 boxes | the moving boxes of `examples/rays` |
| `Lbvh` of `gpu-prims`, build and 4,096 rays | about 30,000 boxes | the same |
| `phys-gpu`, 3D | none: 6 to 7 ms from 64 to 1,000 bodies, 9 ms at 4,000, 16 ms at 10,000 | boxes and spheres that fall between walls, 8 substeps |

Other programs used the GPU at times while `Sph`, `crowd`, the contacts and `Lbvh` were
measured. Read those counts as approximate.

## Hosts

A host runs the app: the window or page, the frame loop, input, workers and the GPU. A host for
rocconstein must give the values that the packages ask for in their `where` clauses and record
shapes, and must read the GPU command words.

[roc-boink](https://github.com/Karakatiza666/roc-boink) is the one host that runs rocconstein
today. Its parts for rocconstein belong to the roc-boink repository
(planned for roc-boink 0.0.9):

| Part | Role | State |
| --- | --- | --- |
| `roc-boink/rocco` | adapter from the packages to the Boink `Frame`, GPU, `Render` and `Worker` APIs | in the repository, not released; the examples use it from the pinned checkout |
| `roc-boink/plugin-rocco` | build plugin for authoring formats and imports | not built yet |

The examples and browser checks of this repository currently run on Boink, through a pinned
roc-boink checkout. This checkout is for tests only.

## Packages

Each package is a folder of `packages/`; the names below are the folder names.

| Package | Contents |
| --- | --- |
| `core` | entity stores (`Store`, with a track of 3D poses), the fixed-step game spec (`Game`), the latency rules (`Late`) |
| `math` | vectors, quaternions, poses, matrices, a camera with its culling planes, std140 packers, and `sin`, `cos`, `atan2`, `sqrt` with the same bits on every target |
| `draw` | the draw encoder (`Pen`), sprite batches (`Draw`), the sprite pipeline (`Sprites`), lit meshes in 3D with a depth texture (`Solid`), with draws from GPU buffers (streams, cloth meshes, indirect), debug lines and a 2D HUD over the 3D pass, and a buffer of cells drawn as an image (`Field`) |
| `phys` | one physics API for every backend: `Sim`, the wire format, admission, queries against kept views, snapshots, the state hash (no backend) |
| `phys-cpu` | the CPU backend of `phys`: a 3D world of spheres, boxes, capsules and static meshes, with characters, bullets, history, corrections, the `Inline` backend and the `Golden` scene with its state hashes |
| `phys-worker` | the default backend of `phys`: `Port`, which runs the CPU world in a Worker service, and `Service`, the code of that service |
| `sound` | Not built yet. Planned: speakers paired by id, gain and pan from a listener. The speaker model stays here. The glue to Boink `Audio` goes to the adapter `roc-boink/rocco` |
| `assets` | Not built yet. Planned: asset packs, one load task per pack, handles. The packs and handles stay here. The Boink load tasks go to the adapter `roc-boink/rocco`, and the Boink asset bundling goes to the build plugin `roc-boink/plugin-rocco` |
| `input` | input actions for keys, mouse buttons and mouse motion (`Mapper`, `Actions`), bindings in contexts with priorities, modifiers and triggers (`Source`), rebinding with conflicts and saved text (`Rebind`) |
| `game` | the glue to the frame loop of a host (it takes the shapes of the roc-boink frame input): the fixed steps with the physics frame order (`Loop`, `Link`), mirrors of bodies in another world (`Mirror`) and the replay note of `WhenReady` worlds (`Replay`) |
| `gpu` | GPU stores of streams, compute graphs walked into a command list, their checks, answers through `Late`, and a CPU executor of every graph |
| `gpu-prims` | GPU primitives for graphs of `gpu`, each with a WGSL kernel and a Roc twin: reduce, exclusive sum, compaction of event records into an event stream, uniform grid build, bitonic sort, stable radix sort, and a linear BVH over boxes (`Lbvh`: a build each step, a refit, and ray and box queries with no stack) |
| `phys-gpu` | the GPU backend of `phys`: a 2D world of circles and boxes, or a 3D world of spheres and boxes that turn (substeps; the points of each partner and their friction solved together, with mass splitting over partners; kinematic bodies move to their place in the substeps; world options for restitution and linear and angular damping; kinematic bodies carry what stands on them), on a uniform grid, with at most one contact event per slot and step, ray and overlap asks, and results at fixed offsets; each WGSL kernel has a Roc twin, so the same world runs on the CPU executor |
| `phys-auto` | the backend chosen at run time: `Auto` runs the Worker port for a world of at most 1024 bodies, else the GPU world where a device loaded and the world fits its caps, else the Worker port where its posts reach the frame, else the inline CPU world; `Choose` is the pure rule of that choice |
| `phys-conformance` | the suite that a backend of `phys` passes to be a drop-in: scripted scenes (the same bits for `Inline`, `Port` and `Auto`; `GpuBack` within named tolerances, 2D and 3D scenes with contacts, with its known differences pinned), latency through a fake host and admission; tests only |
| `particles` | cosmetic particle populations on `gpu`: a ring of slots, gravity, drag, walls, mirrors of gameplay bodies, contacts through the grid of `gpu-prims`, a draw from the stream, and the same graph on the CPU executor |
| `cull` | frustum culling and distance LOD of instances on `gpu`: one index list per LOD (compaction of `gpu-prims`) and the arguments of an indirect indexed draw per LOD, so the CPU does not read the count; the same graph on the CPU executor; no occlusion test |
| `cloth` | a grid of cloth up to 128 by 128 vertices on `gpu`: XPBD stretch, shear and bend constraints, pins, gravity, damping, wind, sphere, capsule and box colliders (also from bodies of a world), a ground plane, normals, and the same graph on the CPU executor; the index buffer of the mesh for `Solid.mesh_stream` |
| `crowd` | crowds on a 2D grid: flow fields to 1 to 4 goal sets (integer distance relaxation and a direction per cell) with a settle count, and steering of up to 8,192 agents along them (separation, alignment, cohesion, speed limit, walls), on `gpu`, and the same graphs on the CPU executor |
| `fluid` | particle fluids on `gpu` (`Sph`: density, pressure and viscosity of smoothed particle hydrodynamics through the grid of `gpu-prims`): a ring of slots with block emitters, a box of walls, mirrors of gameplay spheres and boxes as colliders, a 3D or a flat fluid, and the same graph on the CPU executor; the particles draw with `Solid.stream` of `draw`. Also a 2D grid fluid with dye (`Smoke`: stable fluids, pressure by Jacobi turns, on storage buffers), which `Field` of `draw` draws |
| `lint` | Not built yet. Planned: optional checks of systems. The check is engine-neutral and stays here. Its run at build time goes to `roc-boink/plugin-rocco` |

Each folder holds one package. Its `main.roc` is the entry point. The three packages that are not
built yet (`assets`, `lint`, `sound`) hold only a `README.md` that says so. Each other package
has a `README.md` with its limits and determinism notes. Authoring and asset bundling are not a
package of this repository: they belong to the roc-boink build plugin `roc-boink/plugin-rocco`.

## Examples

Each example is a folder of `examples/` with a `README.md` that says how to run it.

| Example | What it shows |
| --- | --- |
| `rocks` | the first game: 10,000 rocks and 1,000 shots |
| `pile` | a game with physics: the glue of `game` |
| `phys` | a physics world in a Worker, compared with one on the main thread |
| `prophunt` | a prop hunt with local play, lockstep peers, a server and a client, and an effects world on the GPU |
| `prophunt3d` | a prop hunt in 3D: the same three modes, mouse look, `Solid`, a `D3` effects world on the GPU and cloth curtains |
| `solid` | the 3D meshes of `Solid` |
| `sparks` | `particles` |
| `fluid` | the dam break of `fluid` `Sph` |
| `smoke` | the grid fluid of `fluid` |
| `cloth` | a curtain of `cloth` |
| `crowd` | `crowd`: two crowds that cross a maze |
| `rays` | rays through a linear BVH (`Lbvh`) on the GPU |
| `cull` | 262,144 shapes culled on the GPU with `cull` and drawn with indirect draws |

## Use

Not released yet: the commands and URLs below do not work until the release 0.1.0 is published.

Each package is one release bundle, `<name>-<hash>.tar.zst`. `<name>` is the folder name in
`packages/`. The packages are pure Roc and need the Roc compiler named in `.roc-version`.

With [Talon](https://github.com/roc-talon/talon), add each package that your app uses. Talon adds
the packages that it depends on.

```sh
tln add Karakatiza666/rocconstein/core@0.1.0
tln add Karakatiza666/rocconstein/draw@0.1.0
```

Without Talon, name each package by its URL in the app header. The release has all URLs in
`urls.txt` and a header in `header.roc`.

```roc
app [Model, main] {
	pf: platform "<URL of the platform of your host>",
	rb: "https://github.com/Karakatiza666/rocconstein/releases/download/0.1.0/core-<hash>.tar.zst",
	draw: "https://github.com/Karakatiza666/rocconstein/releases/download/0.1.0/draw-<hash>.tar.zst",
}
```

The adapter of the packages to Boink is `roc-boink/rocco`. It is planned for the roc-boink
0.0.9 release, as the artifact `rocco`. An app on Boink adds it beside the packages.

```sh
tln add Karakatiza666/roc-boink/rocco@0.0.9
```

Without Talon, name it by its URL:
`https://github.com/Karakatiza666/roc-boink/releases/download/0.0.9/rocco-<hash>.tar.zst`.

| Release script | What it does |
| --- | --- |
| `scripts/release.sh VERSION [BASE_URL] [OUT_DIR]` | makes the bundles, `urls.txt`, `manifest.json`, `header.roc` and `SHA256SUMS` in `dist/VERSION`, then runs the check; it uploads and tags nothing |
| `scripts/release-check.sh DIR` | checks each bundle and runs `roc check` of a package that imports every module by release URL; no platform and no host build |
| `BOINK_DIR=DIR2 scripts/release-check.sh DIR` | also checks the examples; `DIR2` is a release folder of roc-boink that fits these examples |

## The roc-boink checkout (tests only)

The examples run on the web platform of roc-boink and import its `core` and its adapter `rocco`.
The platform and `core` come from the checkout at `.tmp/roc-boink` of this repository. `.roc-boink-version` pins the commit. No package imports the
`core` of roc-boink: `Mapper.eval` of `input` reads any controls value with the methods of its `where`
clause, such as core's `Controls`.

```sh
scripts/fetch-roc-boink.sh                                  # clone the pinned commit there
ROC_BOINK_DIR=/path/to/roc-boink scripts/fetch-roc-boink.sh # or link a checkout you have
```

The script does nothing when the checkout is at the pin already, and moves it after a new pin.
It does not change a linked checkout; it prints a note when that one is at another commit.

The adapter `packages/rocco` of the checkout names the rocconstein packages of its own checkout
`.tmp/rocconstein`. An app that used both those and `packages/` of this repository would hold two
copies of each type. So the script ends with `scripts/rocco-adapter.sh`, which copies the adapter to
`.tmp/rocco` and writes its header paths again: `core` of the checkout at `.tmp/roc-boink`, and
`packages/<name>` of this repository. The examples import that copy as `rocco`. A second run changes
nothing, and the checkout itself is not changed. The browser checks run the script too, so that the
copy follows a checkout that they link.

### What the examples take from the adapter

`RoccoFrame` is the frame spec and output, `RoccoGpu` the GPU scene, resize loop and error line,
`RoccoInput` the input actions, `RoccoWorker` the physics service. Each example keeps the parts
that are its own: its pipelines, buffers and GPU stores.

| Example | From `rocco` | Glue that stays, and why |
| --- | --- | --- |
| `rocks` | Frame, Gpu (`sprites!`), Input | none |
| `pile` | Frame (spec), Gpu (`sprites!`), Worker | `Loop.out` of `game` gives the frame output; `with_draw` reaches the draw inside `Loop.State` |
| `solid` | Frame, Gpu (`solid!`, `sprites!`) | the stream, mesh, line and list pipelines and their buffers: the example shows these draws |
| `phys` | Frame (output), Worker | the frame spec: no canvas, and the view is not held to one refresh each 250 ms |
| `sparks` | Frame, Gpu (open, resize, error) | the atlas, sampler, view buffer and bind groups: the spark pipeline binds the same view buffer and texture, and `sprites!` gives only their numbers |
| `smoke` | Frame, Gpu (open, resize, error) | the pipeline and bind groups of `Field`: the adapter has no scene for it |
| `fluid` | Frame, Gpu (`solid!`) | the `Sph` store and the stream pipeline |
| `cloth` | Frame, Gpu (`solid!`) | the `Cloth` store, the mesh pipeline and the `Inline` world of the ball |
| `rays` | Frame, Gpu (`solid!`) | the graph store, its two compiled graphs and the line pipeline |
| `cull` | Frame, Gpu (`solid!`) | the `Cull` store, its graph and the list pipeline with its bind groups |
| `crowd` | Frame, Gpu (`solid!`) | the graph store, its two compiled graphs and the stream pipeline |
| `prophunt` | Frame, Gpu (`sprites!`), Input, Worker | the effects world on the device (`GpuBack`, `Auto`) and the helpers that reach into the model |
| `prophunt3d` | Frame, Gpu (`solid!`), Input, Worker | the same, and the two `Cloth` curtains |

## Checks

| CI job | What it runs |
| --- | --- |
| `package` | a matrix with one entry per package (the list is made from the folders): `roc check`, `roc test` on the Roc nightly in `.roc-version`, and `python3 -I tests/mutants.py packages/<name>` (each edit listed in `tests/mutants/packages-<name>.py` must fail a test of its package) |
| `repo` | one pin of Roc in every header; `roc test` of the adapter copy `.tmp/rocco` against these packages; `scripts/package-toml.py`; `python3 -I tests/docs.py` (limits of each package, README rows, "Use", `CHANGELOG.md`); `python3 -I tests/p5/run.py` (a user package cannot call the engine methods of `Pen`); `tests/determinism/run.sh x64 wasm32`. |
| `gpu-twin` | `tests/gpu/run.sh`: each WGSL kernel of a case gives the buffers of its Roc twin |
| `web` | a matrix with one entry per browser check, on a web host built from the pinned roc-boink checkout: `b0` (the pass criteria of `examples/rocks`), `prophunt`, `prophunt3d`, `solid` (the depth test of `examples/solid`), `phys`, `pile`, `sparks`, `fluid`, `smoke`, `cloth`, `crowd`, `rays`, `cull` (the indirect draws of `cull`) |
| `naga` | `naga` on every committed `.wgsl` file |

Run `scripts/fetch-roc-boink.sh` before the checks on your machine. For the browser checks and
`tests/gpu/run.sh`, run `scripts/fetch-tools.sh` in the checkout first. The browser checks also
need `zig build -Droc=tools/roc/roc host` there. Each runs as `tests/<name>/run.sh .tmp/roc-boink`.

The GPU twin check runs on WebGPU (SwiftShader, headless Chromium). A module
`tests/gpu/<Name>Cases.roc` runs a graph on the CPU executor with the recording pen of
`tests/gpu/Rec.roc` and prints one case per `dbg`. `tests/gpu/run.mjs` replays the commands on the
GPU and compares each buffer after each step: a word is equal, or two F32 are within 1e-4.
`GPU=hw tests/gpu/run.sh` runs the same cases on the Vulkan device of the machine.
`CONTROL='from=>to' tests/gpu/run.sh` changes that text in each kernel, to see that the check fails.

| To add | Change |
| --- | --- |
| a twin case | one `dbg` line in the module of its package |
| a twin module for a new package | the new `<Name>Cases.roc`, and its name and dependency in `tests/gpu/main.roc` |
| a package | nothing: the `package` matrix finds its folder |
| a browser check of an example | `tests/<name>/run.sh`, and one line in the `web` matrix of `.github/workflows/ci.yml` |

`tests/determinism/run.sh [x64] [arm64] [wasm32]` checks that the CPU world gives the same bits on
x86_64, aarch64 and wasm32: it builds one scene program for each target and compares the state hash
of every step with `tests/determinism/golden.txt`. It needs Zig 0.17.0, Node, and `qemu-aarch64`
for arm64 on another host. CI runs x64 and wasm32.

## License

Universal Permissive License 1.0, see `LICENSE`. Code from rocco is listed in `NOTICE`.
