// The exclusive sum of words, block by block of 64 (sums wrap at 32 bits).
// `top` and `top_inplace`: the first block (the top level is at most 64 words), from 0. One
// thread does it, so the loop must not go on to the end of the bound buffer.
// `down` and `down_inplace`: block b starts at base[b], the sum of the blocks before it.

const BLOCK : u32 = 64u;

@group(0) @binding(0) var<storage, read> in_words : array<u32>;
@group(0) @binding(1) var<storage, read_write> out_words : array<u32>;
@group(0) @binding(2) var<storage, read> base : array<u32>;

@compute @workgroup_size(64)
fn top(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x != 0u) {
		return;
	}
	let n = min(BLOCK, min(arrayLength(&in_words), arrayLength(&out_words)));
	var acc = 0u;
	for (var i = 0u; i < n; i++) {
		let v = in_words[i];
		out_words[i] = acc;
		acc += v;
	}
}

@compute @workgroup_size(64)
fn top_inplace(@builtin(global_invocation_id) gid : vec3<u32>) {
	if (gid.x != 0u) {
		return;
	}
	let n = min(BLOCK, arrayLength(&out_words));
	var acc = 0u;
	for (var i = 0u; i < n; i++) {
		let v = out_words[i];
		out_words[i] = acc;
		acc += v;
	}
}

@compute @workgroup_size(64)
fn down(@builtin(global_invocation_id) gid : vec3<u32>) {
	let b = gid.x;
	if (b >= arrayLength(&base)) {
		return;
	}
	let end = min(b * BLOCK + BLOCK, min(arrayLength(&in_words), arrayLength(&out_words)));
	var acc = base[b];
	for (var i = b * BLOCK; i < end; i++) {
		let v = in_words[i];
		out_words[i] = acc;
		acc += v;
	}
}

@compute @workgroup_size(64)
fn down_inplace(@builtin(global_invocation_id) gid : vec3<u32>) {
	let b = gid.x;
	if (b >= arrayLength(&base)) {
		return;
	}
	let end = min(b * BLOCK + BLOCK, arrayLength(&out_words));
	var acc = base[b];
	for (var i = b * BLOCK; i < end; i++) {
		let v = out_words[i];
		out_words[i] = acc;
		acc += v;
	}
}
