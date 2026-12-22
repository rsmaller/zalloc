// An example program using zregex as a native zig module.
const std = @import("std");
const zalloc = @import("zalloc");
const builtin = @import("builtin");
const debug_enabled = builtin.mode == .debug;

pub fn main(init: std.process.Init) !void {
    const heap_size = comptime 101;
    var arr: [heap_size]u8 = @splat(255);
    var allocator: zalloc.StackArenaAllocator(heap_size) = .init(&arr, .{ .poison_memory = true });
    defer allocator.deinit() catch {
        @panic("Leak detected!\n");
    };
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    var my_str = try allocator.alloc(u8, 5);
    @memcpy(my_str, "hello");
    try allocator.printHeap(stdout);
    my_str[1] = 'a';
    const my_str2 = try allocator.alloc(u32, 2);
    @memcpy(my_str2, &[2]u32{123456, 7891011});
    try allocator.printHeap(stdout);
    allocator.free(my_str2);
    allocator.free(my_str);
    const my_str3 = try allocator.alloc(u8, 8);
    @memcpy(my_str3, "woahwoah");
    try allocator.printHeap(stdout);
    allocator.free(my_str3);
    try stdout.flush();
}
