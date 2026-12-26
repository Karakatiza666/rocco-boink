# gpu

GPU streams, compute graphs, their checks, answers through `Late`, and a CPU executor of every graph.

## Limits

| Limit | Value |
| --- | --- |
| Latency | `Fixed(k)` or `WhenReady` with `k` or `max` at least 1 |
| Params window | 256 bytes; one `put` writes at most 256 bytes |
| Device limits | a graph is checked against the limits of the device (default: the WebGPU defaults) before pipelines are made |
| Event streams | at most `cap` items; more gives `Overflow` |
| Readback tag | below 65536 |

## Determinism

The CPU executor runs each pass with the Roc twin of its kernel. The GPU twin check compares the buffers on WebGPU (SwiftShader): a word is equal, or two F32 are within 1e-4. `AppendSorted` and `PerSlot` event streams keep a fixed order; `Append` does not.
