# draw

The draw encoder (`Pen`), sprite batches (`Draw`), the sprite pipeline (`Sprites`), lit meshes in 3D (`Solid`) and cells drawn as an image (`Field`).

## Limits

| Limit | Value |
| --- | --- |
| Sprites in a batch | the `limit` of the batch; a sprite past it is dropped |
| Sprite atlas | cells 0 to 255; a sprite size is below 16,777,216 pixels |
| `Solid` instances | the `limit` of each batch; `stream`, `mesh_stream` and `line` each take one instance record more |
| `Solid.indirect` | reads two storage buffers in the vertex stage, so it does not run where that device limit is 0 |
| Meshes | the built-in cube, sphere, capsule, plane and cylinder |
| Lights | one directional light and an ambient term |
| Objects on the GPU | made by a task; until `ready`, the command list is empty |

## Determinism

Drawing is output only. No game state reads it.
