// Folds blocks of 64 words: out[b] is op over IDENTITY and in[64 b .. 64 b + 64), from the left.
// The last block may be short. One invocation per block; a chain of passes folds any length to 1.

const BLOCK : u32 = 64u;
const IDENTITY : u32 = 0u; //@identity
fn op(a : u32, b : u32) -> u32 { return a + b; } //@op

@group(0) @binding(0) var<storage, read> in_words : array<u32>;
@group(0) @binding(1) var<storage, read_write> out_words : array<u32>;

@compute @workgroup_size(64)
fn reduce(@builtin(global_invocation_id) gid : vec3<u32>) {
	let b = gid.x;
	if (b >= arrayLength(&out_words)) {
		return;
	}
	let end = min(b * BLOCK + BLOCK, arrayLength(&in_words));
	var acc = IDENTITY;
	for (var i = b * BLOCK; i < end; i++) {
		acc = op(acc, in_words[i]);
	}
	out_words[b] = acc;
}
