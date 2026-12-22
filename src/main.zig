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
    var my_str = try allocator.alloc(u8, 16);
    @memcpy(my_str[0..13], "hello, world!");
    my_str[1] = 'a';
    try allocator.printHeap(stdout);
    const resized = allocator.resize(my_str, 2);
    // if (resized) {
    //     my_str.len = 32;
    //     @memcpy(my_str, "aaaabbbbccccddddeeeeffffgggghhhh");
    // }
    if (resized) {
        my_str.len = 2;
        @memcpy(my_str, "no");
    }
    try allocator.printHeap(stdout);
    allocator.free(my_str);
    try allocator.printHeap(stdout);
    try stdout.flush();
}
