# phys-conformance

The suite that a backend of `phys` passes to be a drop-in. It is for tests only.

## Limits

| Limit | Value |
| --- | --- |
| GPU backend | tested on its CPU executor, within named tolerances; a pile with many contacts is chaotic, so only its bounds are checked |
| Scenes | the 3D scenes of `solid` run on the CPU world only |
| Not covered | a real GPU device; `tests/gpu` compares kernels on WebGPU |

## Determinism

`Inline`, `Port` and `Auto` must give the same bits. The GPU world must agree within the tolerances in `Compare`.
