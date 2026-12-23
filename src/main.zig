// An example program using zregex as a native zig module.
const std = @import("std");
const zalloc = @import("zalloc");
const builtin = @import("builtin");
const debug_enabled = builtin.mode == .debug;

pub fn main(init: std.process.Init) !void {
    // comptime {
    //     const heap_size = 101;
    //     @compileLog(zalloc.comptimePtrToInt(&heap_size));
    // }
    const heap_size = comptime 1024;
    var arr: [heap_size]u8 align(@alignOf(usize)) = @splat(255);
    const reclaim = true;
    var AllocatorBackend: zalloc.StackArenaAllocator(heap_size) = try .init(&arr, .{ .poison_memory = true, .force_reclaim = reclaim });
    var allocator = AllocatorBackend.allocator();
    defer {
        if (AllocatorBackend.deinit() == .leak and reclaim) { 
            @panic("Leak detected!\n");
        }
    }
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    var my_str = try allocator.alloc(u8, 17);
    @memcpy(my_str[0..13], "hello, world!");
    my_str[1] = 'a';
    try AllocatorBackend.printHeap(stdout);
    const resize_len = 47;
    const resized = allocator.resize(my_str, resize_len);
    //const my_str2 = (try allocator.allocBytesAligned(std.mem.Alignment.fromByteUnits(@alignOf(u8)), 8, 0))[0..8];
    if (resized) {
        my_str.len = resize_len;
        @memset(my_str[0..my_str.len], 'a');
    }
    // if (resized) {
    //     my_str.len = 2;
    //     @memcpy(my_str, "no");
    // }
    try AllocatorBackend.printHeap(stdout);
    // allocator.free(my_str2);
    allocator.free(my_str);
    try AllocatorBackend.printHeap(stdout);
    try stdout.flush();
}
