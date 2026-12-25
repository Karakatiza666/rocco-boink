# Mutants of the package rb-crowd: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "rb-crowd"

MUTANTS = [
    ("a diagonal costs as a straight step", "Field.roc", "weight = |d| if (d >= 4) 7 else 5", "weight = |d| if (d >= 4) 5 else 5"),
    ("a diagonal squeezes past the cell beside in x", "Field.roc", "open(g, x + dx, y + dy) and open(g, x + dx, y) and open(g, x, y + dy)", "open(g, x + dx, y + dy) and open(g, x, y + dy)"),
    ("a diagonal squeezes past the cell beside in y", "Field.roc", "open(g, x + dx, y + dy) and open(g, x + dx, y) and open(g, x, y + dy)", "open(g, x + dx, y + dy) and open(g, x + dx, y)"),
    ("the walls leak", "Field.roc", "word(g.cells, y.to_u64_wrap() * g.width + x.to_u64_wrap()).bitwise_and(255) != Field.wall", "word(g.cells, y.to_u64_wrap() * g.width + x.to_u64_wrap()).bitwise_and(255) <= Field.wall"),
    ("a wall is relaxed", "Field.roc", "if !blocked {", "if !blocked or restart == 0 {"),
    ("the neighbour row is wrong", "Field.roc", "Ok((y + dy).to_u64_wrap() * g.width + (x + dx).to_u64_wrap())", "Ok(y.to_u64_wrap() * g.width + (x + dx).to_u64_wrap())"),
    ("the grid edge wraps", "Field.roc", "if x < 0 or y < 0 or x >= g.width.to_i64_wrap() or y >= g.height.to_i64_wrap() {", "if y < 0 or y >= g.height.to_i64_wrap() {"),
    ("no neighbour to the north-west", "Field.roc", "_ => (-1, -1)", "_ => (1, 1)"),
    ("only the straight neighbours", "Field.roc", "while $d < 8 {\n\t\t\t\t\t\tmatch step_to(g, x, y, $d) {\n\t\t\t\t\t\t\tOk(n) => {\n\t\t\t\t\t\t\t\tv = word(input, n * sets + $k)", "while $d < 4 {\n\t\t\t\t\t\tmatch step_to(g, x, y, $d) {\n\t\t\t\t\t\t\tOk(n) => {\n\t\t\t\t\t\t\t\tv = word(input, n * sets + $k)"),
    ("the cost is not used", "Field.roc", "$best = $best.min(v + weight($d) * cost)", "$best = $best.min(v + weight($d))"),
    ("cost 0 stays 0", "Field.roc", "cost = own.bitwise_and(255).max(1)", "cost = own.bitwise_and(255)"),
    ("unreached plus a step wraps", "Field.roc", "if v != Field.unreached {", "if v != 0x1234 {"),
    ("every set reads the goal bit of set 0", "Field.roc", "(256.U32).shl_wrap($k.to_u8_wrap())) != 0 {\n\t\t\t\t\t$best = 0", "(256.U32).shl_wrap(0)) != 0 {\n\t\t\t\t\t$best = 0"),
    ("a restart keeps the old distances", "Field.roc", "} else if restart == 0 {", "} else if restart != 2 {"),
    ("a restart step can count as settled", "Field.roc", "var $flag = restart", "var $flag = 0.U32"),
    ("a change does not count", "Field.roc", "if $best != old {", "if $best > old {"),
    ("the rest passes are one short", "Field.roc", "repeat: p.iterations - 1", "repeat: p.iterations"),
    ("the second window restarts too", "Field.roc", "store.params(first, 1, 16).u32(c.width).u32(c.height).u32(c.sets).u32(0)", "store.params(first, 1, 16).u32(c.width).u32(c.height).u32(c.sets).u32(flag)"),
    ("direction: the least distance, not distance plus step", "Field.roc", "through = v + weight($d) * cost", "through = v"),
    ("direction: a tie goes to the later neighbour", "Field.roc", "if through < $best {", "if through <= $best {"),
    ("direction: toward any open neighbour", "Field.roc", "if v < own {", "if v != Field.unreached {"),
    ("direction: diagonals are not unit", "Field.roc", "scale = if ($d >= 4) 0.70710677.F32 else 1.F32", "scale = 1.F32"),
    ("direction: x and y swapped", "Field.roc", "$vx = dx.to_f32() * scale\n\t\t\t\t\t\t\t\t\t$vy = dy.to_f32() * scale", "$vx = dy.to_f32() * scale\n\t\t\t\t\t\t\t\t\t$vy = dx.to_f32() * scale"),
    ("the count folds with max", "Field.roc", "Reduce.kernel(Reduce.sum)", "Reduce.kernel(Reduce.max)"),
    ("goal bits over the cost", "Field.roc", "goals.bitwise_and(15).shl_wrap(8)", "goals.bitwise_and(15).shl_wrap(7)"),
    ("a cost above 255 is kept", "Field.roc", "cost.min(Field.wall).bitwise_or", "cost.bitwise_or"),
    ("a side of 257 is taken", "Field.roc", "c.width > Field.max_side or c.height > Field.max_side", "c.width > Field.max_side + 1 or c.height > Field.max_side + 1"),
    ("settle: any answer settles", "Settle.roc", "if store.u32_at(at) == 0 {", "if store.u32_at(at) != 0 {"),
    ("settle: a touch does not restart", "Settle.roc", "touch = |s| { ..s, dirty: Bool.True, done: Bool.False }", "touch = |s| { ..s, done: Bool.False }"),
    ("settle: an answer before the restart counts", "Settle.roc", "if !s.dirty and $step >= s.since {", "if !s.dirty {"),
]
