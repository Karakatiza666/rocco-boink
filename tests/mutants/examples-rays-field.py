# Mutants of the package of examples/rays (examples/rays/field): each edit must make an expect of
# it fail. Run by tests/mutants.py.
PACKAGE = "examples/rays/field"

MUTANTS = [
    ('the count counts every ray', 'Field.roc', 'if word(hits, 2 * $i.to_u64()) != Lbvh.none {', 'if Bool.True {'),
    ('one ray of a column', 'Field.roc', 'sampled = |size, k| k * size.side + (k * 37).rem_by(size.side)', 'sampled = |size, k| k * size.side'),
    ('a larger box', 'Field.roc', 'h = half_of(i)\n\t\t{ min: (x - h, y - h, z - h)', 'h = half_of(i) + 1\n\t\t{ min: (x - h, y - h, z - h)'),
    ('a marker for a miss', 'Field.roc', 'size = if (hit) 0.125 else 0.0', 'size = 0.125'),
]
