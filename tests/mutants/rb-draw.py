# Mutants of the package rb-draw: each edit must make an expect of it fail (or crash it).
# Run by tests/mutants.py, which reads PACKAGE and MUTANTS. An entry is (name, file, old, new);
# old must occur exactly once in the file.
PACKAGE = "rb-draw"

MUTANTS = [
    # Pen.roc
    ("sprite_of drops the size", "Pen.roc", "{ look: cell.min(255) + 256 * size.min(0xFF_FFFF) }", "{ look: cell.min(255) }"),
    ("sprite_of lets a cell past 255", "Pen.roc", "cell.min(255) + 256", "cell + 256"),
    ("sprite drops y", "Pen.roc", "|> word(at.y.to_bits()) |> word(at.angle.to_bits())", "|> word(at.angle.to_bits()) |> word(at.angle.to_bits())"),
    ("sprite past the limit", "Pen.roc", "\t\tif count < limit {", "\t\tif count <= limit {"),
    ("batch length without its header", "Pen.roc", "patch(open + 4, 6 + 4 * count)", "patch(open + 4, 4 + 4 * count)"),
    ("batch byte count in words", "Pen.roc", "patch(open + 20, 16 * count)", "patch(open + 20, 4 * count)"),
    ("batch offset in instances", "Pen.roc", "offset = 16 * first.to_u64()", "offset = first.to_u64()"),
    ("batch offset high word dropped", "Pen.roc", "word(offset.shr_zf_wrap(32).to_u32_wrap())", "word(0)"),
    ("pass draws an empty batch", "Pen.roc", "\t\t\tif n > 0 {", "\t\t\tif True {"),
    ("pass draws from instance 0", "Pen.roc", "|> word(n) |> word(0) |> word(first)", "|> word(n) |> word(0) |> word(0)"),
    ("pass draws 4 vertices", "Pen.roc", "|> word(0x0107 + 65536 * 5) |> word(6)", "|> word(0x0107 + 65536 * 5) |> word(4)"),
    ("pass keeps the target", "Pen.roc", "|> word(0)\n\t\t\t|> word(p.clear.r.to_bits())", "|> word(1)\n\t\t\t|> word(p.clear.r.to_bits())"),
    ("reset keeps the batches", "Pen.roc", "batches: batches.clear() }", "batches }"),
    ("reset drops the contract word", "Pen.roc", "{ bytes: bytes.clear() |> word(1), open: 0", "{ bytes: bytes.clear(), open: 0"),
    ("write4 length", "Pen.roc", "word(0x0201 + 65536 * 9)", "word(0x0201 + 65536 * 8)"),
    ("dangerous_record never long", "Pen.roc", "head = if (len <= 65535)", "head = if (True)"),
    ("patch skips the high byte", "Pen.roc", "\tb2.set(at + 3, w.shr_zf_wrap(24).to_u8_wrap()) ?? []", "\tb2"),
    # Draw.roc
    ("instance_bytes in words", "Draw.roc", "instance_bytes = |limits| 16 * limits", "instance_bytes = |limits| 4 * limits"),
    ("batches overlap", "Draw.roc", "first: first + limit, mute }", "first, mute }"),
    ("begin does not restart the batches", "Draw.roc", "ready: on, first: _, mute: _ } = draw\n\t\tkey = Key.make({})\n\t\tview = (size.width.to_f32().to_bits(), size.height.to_f32().to_bits(), scene.cells.to_f32().to_bits(), 0)\n\t\t{ pen: if (on) pen.reset(key).write4(key, scene.view, view) else pen.reset(key), scene, ready: on, first: 0, mute: False }", "ready: on, first, mute: _ } = draw\n\t\tkey = Key.make({})\n\t\tview = (size.width.to_f32().to_bits(), size.height.to_f32().to_bits(), scene.cells.to_f32().to_bits(), 0)\n\t\t{ pen: if (on) pen.reset(key).write4(key, scene.view, view) else pen.reset(key), scene, ready: on, first, mute: False }"),
    ("the view gets the height twice", "Draw.roc", "view = (size.width.to_f32().to_bits(), size.height", "view = (size.height.to_f32().to_bits(), size.height"),
    ("commands before ready", "Draw.roc", "if (draw.ready or list.len() > 4) list else []", "list"),
    ("retarget keeps the old target", "Draw.roc", "scene: { ..scene, target }, ready: on, first, mute }", "scene, ready: on, first, mute }"),
    # Sprites.roc
    ("atlas cells wrong", "Sprites.roc", "cell = $x // px", "cell = $x % px"),
    ("atlas byte order", "Sprites.roc", "$bytes.append(c.to_u8_wrap()).append(c.shr_zf_wrap(8)", "$bytes.append(c.shr_zf_wrap(8).to_u8_wrap()).append(c.shr_zf_wrap(8)"),
    ("disc edge is opaque", "Sprites.roc", "else if (r < 0.25) rgb.bitwise_or(0x8000_0000)", "else if (r < 0.25) rgb.bitwise_or(0xFF00_0000)"),
    ("shape blends by replace", "Sprites.roc", "color_targets: [{ format, blend: Alpha }],", "color_targets: [{ format, blend: Replace }],"),
    ("post without its stamp", "Pen.roc", "|> word(stamp.to_u32_wrap()) |> word(stamp.shr_zf_wrap(32).to_u32_wrap())", "|> word(0) |> word(0)"),
    ("post not padded", "Pen.roc", "while $out.len() % 4 != 0 {", "while Bool.False {"),
    ("post: long form too early", "Pen.roc", "if (n <= 65535) bytes |> word(0x0601", "if (n < 65535) bytes |> word(0x0601"),
    ("a post before ready is dropped", "Draw.roc", "if (draw.ready or list.len() > 4) list else []", "if (draw.ready) list else []"),
    ("an empty list before ready is sent", "Draw.roc", "list.len() > 4", "list.len() > 0"),
    ("a quiet frame draws its batches", "Draw.roc", "if on and !mute {\n\t\t\tkey = Key.make({})\n\t\t\topened", "if on {\n\t\t\tkey = Key.make({})\n\t\t\topened"),
    ("a quiet frame has a pass", "Draw.roc", "if on and !mute {\n\t\t\tkey = Key.make({})\n\t\t\t{ pen: pen.pass", "if on {\n\t\t\tkey = Key.make({})\n\t\t\t{ pen: pen.pass"),
    ("quiet stays after begin", "Draw.roc", "ready: on, first: 0, mute: False }", "ready: on, first: 0, mute: True }"),
]
