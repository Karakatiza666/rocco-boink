// Compaction of per-slot records of WORDS words whose first word is `kind` (0: no event).
// Passes: `flag`, then an exclusive sum of the flags (scan.wgsl), then `scatter`, which copies
// the kept records in slot order and writes their count. The count may be over the capacity of
// `kept`; the records past it are left out.

const WORDS : u32 = 1u; //@words

@group(0) @binding(0) var<storage, read> records : array<u32>;
@group(0) @binding(1) var<storage, read_write> flags_out : array<u32>;
@group(0) @binding(2) var<storage, read> flags : array<u32>;
@group(0) @binding(3) var<storage, read> positions : array<u32>;
@group(0) @binding(4) var<storage, read_write> count : array<u32>;
@group(0) @binding(5) var<storage, read_write> kept : array<u32>;

@compute @workgroup_size(64)
fn flag(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= arrayLength(&flags_out)) {
		return;
	}
	flags_out[i] = select(0u, 1u, records[i * WORDS] != 0u);
}

@compute @workgroup_size(64)
fn scatter(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	let n = arrayLength(&flags);
	if (i >= n) {
		return;
	}
	let at = positions[i];
	if (i == n - 1u) {
		count[0] = at + flags[i];
	}
	if (flags[i] != 0u && at < arrayLength(&kept) / WORDS) {
		for (var w = 0u; w < WORDS; w++) {
			kept[at * WORDS + w] = records[i * WORDS + w];
		}
	}
}
