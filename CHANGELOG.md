# Changelog

## 0.1.0 (unreleased)

The first release of rocconstein: a game engine for Roc as a set of pure packages. It needs the
Roc compiler `nightly-2026-12-16-0107675`. No package imports a host. Each package is one bundle
with its own `package.toml`, and its `README.md` states its limits and determinism notes.

### Packages

| Package | Content |
| --- | --- |
| `core` | entity stores with 3D poses, the fixed-step game spec, the latency rules |
| `math` | vectors, quaternions, poses, matrices, camera, std140 packers, trigonometry with the same bits on every target |
| `draw` | sprites, lit 3D meshes, draws from GPU buffers, debug lines, a 2D HUD, cells as an image |
| `input` | actions, contexts, modifiers, triggers, rebinding |
| `game` | the fixed-step loop with the physics frame order, mirrors, replay notes |
| `phys` | one physics API for all backends: wire format, admission, queries, snapshots, state hash |
| `phys-cpu` | the deterministic 3D CPU world and the main-thread backend |
| `phys-worker` | the CPU world in a Worker service |
| `phys-gpu` | the GPU world, 2D or 3D with rotation |
| `phys-auto` | the backend chosen at run time |
| `phys-conformance` | the suite that a backend passes (tests only) |
| `gpu` | GPU streams, compute graphs and their CPU executor |
| `gpu-prims` | reduce, scan, compaction, grid, sorts, linear BVH |
| `particles` | cosmetic GPU particles with contacts and mirrors |
| `cloth` | XPBD cloth with colliders |
| `fluid` | particle fluids (`Sph`) and a 2D grid fluid with dye (`Smoke`) |
| `crowd` | flow fields and steering of up to 8,192 agents |
| `cull` | GPU frustum culling, distance LOD and indirect draw arguments |

`assets`, `lint` and `sound` are stubs and are not built yet.

### Examples

| Example | Shows |
| --- | --- |
| `rocks` | the first game, 10,000 rocks |
| `pile` | the physics glue of `game` |
| `phys` | physics in a Worker |
| `prophunt` | a 2D prop hunt: local, lockstep and server modes |
| `prophunt3d` | a 3D prop hunt with the same modes, GPU effects and cloth curtains |
| `solid` | lit 3D meshes |
| `sparks` | GPU particles |
| `fluid` | a dam break |
| `smoke` | the grid fluid |
| `cloth` | a curtain in a wind |
| `crowd` | two crowds in a maze |
| `rays` | rays through a linear BVH |
| `cull` | 262,144 shapes with GPU culling and indirect draws |

### Hosts and interop

| Item | State |
| --- | --- |
| Host | roc-boink is the one host that runs rocconstein. The adapter `roc-boink/rocco` and the plugin `roc-boink/plugin-rocco` belong to roc-boink |
| rocco-engine | `math` has the record shapes of rocco-engine `linalg`. CI passes values of v0.18.0 `linalg` and `camera` to `math` and `draw` |
