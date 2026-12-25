// One stage of a bitonic sort of pairs by key, then value: item i and item i xor mask keep the
// lower pair at the lower index. An item whose partner is at or above n keeps its own pair, so
// n does not have to be a power of two.
struct Params { mask : u32, n : u32 }
struct Pair { key : u32, value : u32 }

@group(0) @binding(0) var<storage, read> params : Params;
@group(0) @binding(1) var<storage, read> in_pairs : array<Pair>;
@group(0) @binding(2) var<storage, read_write> out_pairs : array<Pair>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) gid : vec3<u32>) {
	let i = gid.x;
	if (i >= params.n) {
		return;
	}
	let other = i ^ params.mask;
	var mine = in_pairs[i];
	if (other < params.n) {
		let theirs = in_pairs[other];
		let before = theirs.key < mine.key || (theirs.key == mine.key && theirs.value < mine.value);
		let after = mine.key < theirs.key || (mine.key == theirs.key && mine.value < theirs.value);
		if ((i < other && before) || (i > other && after)) {
			mine = theirs;
		}
	}
	out_pairs[i] = mine;
}
