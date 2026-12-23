// An example program using zregex as a native zig module.
const std = @import("std");
const zalloc = @import("zalloc");
const builtin = @import("builtin");
const debug_enabled = builtin.mode == .debug;

pub fn main(init: std.process.Init) !void {
    comptime var my_str_runtime: [17]u8 = undefined;
    comptime {
        const heap_size = 1024;
        const max_align = 32;
        var arr: [heap_size]u8 align(max_align) = @splat(255);
        const reclaim = true;
        var AllocatorBackend: zalloc.StackArenaAllocator(heap_size, max_align) = try .init(&arr, .{ .poison_memory = true, .force_reclaim = reclaim });
        var allocator = AllocatorBackend.allocator();
        var my_str = try allocator.alloc(u8, 17);
        @memcpy(my_str[0..13], "hello, world!");
        my_str[1] = 'a';
        my_str_runtime = zalloc.comptimeExport(u8, my_str);
    }
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    try stdout.print("Testing comptime allocated string: {s}\n", .{my_str_runtime});
    try stdout.flush();
}
