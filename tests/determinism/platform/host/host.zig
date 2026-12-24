//! The host of the determinism program (tests/determinism), for x64musl, arm64musl and
//! wasm32. It gives Roc memory and writes each emitted word. The seed is a run-time value
//! (native: argument count - 1; wasm: the argument of `det_run`), so the Roc compiler cannot
//! evaluate the scene at build time.
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

const wasm = builtin.cpu.arch == .wasm32;

extern "env" fn js_emit(word: u64) void;
extern "env" fn js_fail(ptr: [*]const u8, len: usize) void;

/// A panic of the host is a failure of the run; the std handler needs a C library.
pub const panic = std.debug.FullPanic(struct {
    fn f(msg: []const u8, _: ?usize) noreturn {
        fail(msg);
    }
}.f);

extern fn roc_det_main(seed: u32) callconv(.c) i32;

fn write(fd: i32, b: []const u8) void {
    var rest = b;
    while (rest.len > 0) {
        const n: isize = @bitCast(linux.write(fd, rest.ptr, rest.len));
        if (n <= 0) return;
        rest = rest[@intCast(n)..];
    }
}

fn fail(text: []const u8) noreturn {
    if (wasm) {
        js_fail(text.ptr, text.len);
        @trap();
    }
    write(2, text);
    write(2, "\n");
    linux.exit_group(3);
}

export fn roc_det_emit(word: u64) callconv(.c) void {
    if (wasm) return js_emit(word);
    var line: [17]u8 = undefined;
    for (0..16) |i| line[i] = "0123456789abcdef"[@intCast((word >> @intCast(60 - 4 * i)) & 15)];
    line[16] = '\n';
    write(1, &line);
}

// ---- memory ----
// Blocks of 32 << k bytes from free lists; a new block comes from the end of the last pages.
// Each block has a 16-byte header with its class. Roc asks for alignments of at most 16.

const header = 16;
const page = 1 << 22;

var free_lists: [27]?*Free = @splat(null);
var at: usize = 0;
var left: usize = 0;

const Free = struct { next: ?*Free };

fn pages(len: usize) usize {
    if (wasm) {
        const old = @wasmMemoryGrow(0, len / 65536);
        if (old < 0) fail("out of memory");
        return @as(usize, @intCast(old)) * 65536;
    }
    const r = linux.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    if (@as(isize, @bitCast(r)) < 0) fail("out of memory");
    return r;
}

fn alloc(len: usize) [*]u8 {
    if (len > (1 << 30)) fail("out of memory");
    var k: u5 = 0;
    while ((@as(usize, 32) << k) < len + header) k += 1;
    const size = @as(usize, 32) << k;
    var base: usize = undefined;
    if (free_lists[k]) |b| {
        free_lists[k] = b.next;
        base = @intFromPtr(b);
    } else {
        if (left < size) {
            const want = std.mem.alignForward(usize, size, page);
            at = pages(want);
            left = want;
        }
        base = at;
        at += size;
        left -= size;
    }
    @as(*usize, @ptrFromInt(base)).* = k;
    return @ptrFromInt(base + header);
}

fn classOf(p: [*]u8) u5 {
    return @intCast(@as(*usize, @ptrFromInt(@intFromPtr(p) - header)).*);
}

fn dealloc(p: [*]u8) void {
    const k = classOf(p);
    const b: *Free = @ptrFromInt(@intFromPtr(p) - header);
    b.next = free_lists[k];
    free_lists[k] = b;
}

export fn roc_alloc(len: usize, alignment: usize) callconv(.c) *anyopaque {
    _ = alignment;
    return alloc(len);
}
export fn roc_dealloc(p: *anyopaque, alignment: usize) callconv(.c) void {
    _ = alignment;
    dealloc(@ptrCast(p));
}
export fn roc_realloc(p: *anyopaque, len: usize, alignment: usize) callconv(.c) *anyopaque {
    _ = alignment;
    const old: [*]u8 = @ptrCast(p);
    const have = (@as(usize, 32) << classOf(old)) - header;
    if (len <= have) return p;
    const new = alloc(len);
    @memcpy(new[0..have], old[0..have]);
    dealloc(old);
    return new;
}
export fn roc_dbg(b: [*]const u8, l: usize) callconv(.c) void {
    if (!wasm) write(2, b[0..l]);
}
export fn roc_expect_failed(b: [*]const u8, l: usize) callconv(.c) void {
    fail(b[0..l]);
}
export fn roc_crashed(b: [*]const u8, l: usize) callconv(.c) void {
    fail(b[0..l]);
}

// ---- entry ----

fn det_run(seed: u32) callconv(.c) i32 {
    return roc_det_main(seed);
}

/// The static PIE has no loader, so the start code applies the relocations (std.pie).
fn start(sp: [*]const usize) callconv(.c) noreturn {
    relocate(sp);
    const code = roc_det_main(@intCast(sp[0] -| 1));
    linux.exit_group(@intCast(code & 0xff));
}

fn relocate(sp: [*]const usize) void {
    @setRuntimeSafety(false);
    var p = sp + 1 + sp[0] + 1;
    while (p[0] != 0) p += 1;
    const auxv: [*]const std.elf.Auxv = @ptrCast(@alignCast(p + 1));
    var at_phdr: usize = 0;
    var at_phnum: usize = 0;
    var i: usize = 0;
    while (auxv[i].a_type != std.elf.AT.NULL) : (i += 1) {
        switch (auxv[i].a_type) {
            std.elf.AT.PHDR => at_phdr = auxv[i].a_un.a_val,
            std.elf.AT.PHNUM => at_phnum = auxv[i].a_un.a_val,
            else => {},
        }
    }
    const phdrs = @as([*]const std.elf.ElfN.Phdr, @ptrFromInt(at_phdr))[0..at_phnum];
    for (phdrs) |*ph| if (ph.type == .INTERP) return;
    std.pie.relocate(phdrs);
}

fn entryX64() callconv(.naked) noreturn {
    asm volatile (
        \\ xorl %%ebp, %%ebp
        \\ movq %%rsp, %%rdi
        \\ andq $-16, %%rsp
        \\ callq %[start:P]
        :
        : [start] "X" (&start),
    );
}

fn entryArm64() callconv(.naked) noreturn {
    asm volatile (
        \\ mov x29, #0
        \\ mov x30, #0
        \\ mov x0, sp
        \\ and sp, x0, #-16
        \\ bl %[start]
        :
        : [start] "X" (&start),
    );
}

comptime {
    switch (builtin.cpu.arch) {
        .wasm32 => @export(&det_run, .{ .name = "det_run" }),
        .x86_64 => @export(&entryX64, .{ .name = "_start" }),
        .aarch64 => @export(&entryArm64, .{ .name = "_start" }),
        else => @compileError("no determinism host for this target"),
    }
}
