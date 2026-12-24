## rb-gpu: GPU streams, compute graphs and their CPU executor. A store holds the buffers of a
## population (streams of fixed records, one per slot), a graph is the fixed list of passes of
## one step, and `Rg.step` walks it into any pen with the encoder methods of `core.Encoder`.
## `Cpu` is such a pen: it runs every pass with the Roc twin of its kernel, with no GPU.
## The answers of a step come back later, through the latency rules of `rb-core` `Late`.
## It imports neither core nor a platform.
package
	[Cpu, Rg, Words]
	{
		rbcore: "../rb-core/main.roc",
		roc: "nightly-2026-12-16-0107675",
	}
