// An example program using zregex as a native zig module.
const std = @import("std");
const zalloc = @import("zalloc");
const builtin = @import("builtin");
const debug_enabled = builtin.mode == .debug;
const serialize = zalloc.serializer.serialize;
const SerializedStruct = zalloc.serializer.SerializedStruct;

const MyType = struct {
    a: i32,
    b: i32,
};

pub fn main(init: std.process.Init) !void {
    comptime var my_str_runtime: SerializedStruct(MyType) = undefined;
    comptime {
        const heap_size = 1024;
        const max_align = 32;
        var arr: [heap_size]u8 align(max_align) = @splat(255);
        const reclaim = true;
        var AllocatorBackend: zalloc.StackArenaAllocator(heap_size, max_align) = try .init(&arr, .{ .poison_memory = true, .force_reclaim = reclaim });
        var allocator = AllocatorBackend.allocator();
        const my_struct = try allocator.create(SerializedStruct(MyType));
        my_struct.* = serialize(MyType{ .a = 1, .b = 2 });
        my_str_runtime = my_struct.*;
    }
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    try stdout.print("Testing comptime allocated string: {any}\n", .{my_str_runtime});
    try stdout.flush();
}
