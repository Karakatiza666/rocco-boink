# Mutants of the package packages/cull: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "packages/cull"

MUTANTS = [
    ("plane: the radius has the wrong sign", "Cull.roc", "$in = d >= -radius", "$in = d >= radius"),
    ("plane: the offset has the wrong sign", "Cull.roc", "param_f32(params, at + 2) * z + param_f32(params, at + 3)", "param_f32(params, at + 2) * z - param_f32(params, at + 3)"),
    ("plane: the far plane is skipped", "Cull.roc", "while $in and $k < 6 {", "while $in and $k < 5 {"),
    ("an empty slot is drawn", "Cull.roc", "radius >= 0.0 and inside(params", "radius >= -1.0 and inside(params"),
    ("the count is ignored", "Cull.roc", "if i >= Words.get(params, 108).to_u64() {", "if i > Words.get(params, 108).to_u64() {"),
    ("LOD 0 takes its edge", "Cull.roc", "if d2 < param_f32(params, 28) {", "if d2 <= param_f32(params, 28) {"),
    ("LOD 1 takes its edge", "Cull.roc", "} else if d2 < param_f32(params, 29) {", "} else if d2 <= param_f32(params, 29) {"),
    ("the LOD distance ignores y and z of the eye", "Cull.roc", "dy = y - param_f32(params, 25)", "dy = y - param_f32(params, 24)"),
    ("the LOD distance is not squared", "Cull.roc", "squared = |d| if (d <= 0.0) 0.0 else d * d", "squared = |d| if (d <= 0.0) 0.0 else d"),
    ("LOD 2 goes into list 1", "Cull.roc", "l1: Words.set(l1, 4 * i, if (lod == 1) id.x + 1 else 0),", "l1: Words.set(l1, 4 * i, if (lod == 1 or lod == 2) id.x + 1 else 0),"),
    ("the list holds the slot, not slot + 1", "Cull.roc", "l0: Words.set(l0, 4 * i, if (lod == 0) id.x + 1 else 0),", "l0: Words.set(l0, 4 * i, if (lod == 0) id.x else 0),"),
    ("args: stride of 16 bytes", "Cull.roc", "at = 20 * $k", "at = 16 * $k"),
    ("args: the count of list 0 for each LOD", "Cull.roc", "count = Words.get(win(windows, 1 + $k), 0)", "count = Words.get(win(windows, 1), 0)"),
    ("args: first_index and base_vertex swapped", "Cull.roc", "Words.set($args, at + 8, Words.get(params, mesh + 4))", "Words.set($args, at + 8, Words.get(params, mesh + 8))"),
    ("args: first_instance is the index count", "Cull.roc", "Words.set($args, at + 16, 0)", "Words.set($args, at + 16, Words.get(params, mesh))"),
    ("args: mesh records of 3 words", "Cull.roc", "mesh = 128 + 16 * $k", "mesh = 128 + 12 * $k"),
    ("params: the far plane written in place of the near one", "Cull.roc", "f.top), f.near), f.far)", "f.top), f.far), f.far)"),
    ("params: the written eye has y for z", "Cull.roc", ".u32(F32.to_bits(v.eye.z))", ".u32(F32.to_bits(v.eye.y))"),
    ("params: the written LOD distances swapped", "Cull.roc", ".u32(F32.to_bits(squared(v.lod1)))\n\t\t\t.u32(F32.to_bits(squared(v.lod2)))", ".u32(F32.to_bits(squared(v.lod2)))\n\t\t\t.u32(F32.to_bits(squared(v.lod1)))"),
    ("params: the written mesh has no base vertex", "Cull.roc", "u32(m.base_vertex.to_u32_wrap())", "u32(0)"),
    ("param_words: LOD distances swapped", "Cull.roc", ".append(F32.to_bits(squared(v.lod1)))\n\t\t\t.append(F32.to_bits(squared(v.lod2)))", ".append(F32.to_bits(squared(v.lod2)))\n\t\t\t.append(F32.to_bits(squared(v.lod1)))"),
    ("params: a short window", "Cull.roc", "store.params(pen, 0, 176)", "store.params(pen, 0, 160)"),
    ("bounds: one slot past the capacity", "Cull.roc", "first.to_u64() + n > Cull.slots(cfg).to_u64()", "first.to_u64() + n > Cull.slots(cfg).to_u64() + 1"),
    ("graph: LOD 2 is not compacted", "Cull.roc", ".concat(compact(2)).append(args)", ".append(args)"),
    ("graph: a list takes the wrong words", "Cull.roc", "records: 1 + lod, len: cap", "records: 1, len: cap"),
    ("graph: the compaction covers half", "Cull.roc", "records: 1 + lod, len: cap,", "records: 1 + lod, len: cap // 2,"),
    ("oracle: the count is ignored", "Cull.roc", "if $i < v.count and b.radius", "if b.radius"),
    ("counts: the word of LOD 1", "Cull.roc", "store.u32_at(at + 24)", "store.u32_at(at + 20)"),
    ("config: no minimum of 16 slots", "Cull.roc", "if (cfg.capacity < 16) 16 else cfg.capacity", "cfg.capacity"),
]
