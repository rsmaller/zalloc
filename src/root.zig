const std = @import("std");

/// Exports an allocation from the comptime memory space to runtime available memory space by serializing it into an array.
pub fn comptimeExport(comptime T: type, comptime allocation: []T) [allocation.len]T {
    var res: [allocation.len]T = undefined;
    for (allocation, 0..) |item, i| {
        res[i] = item;
    }
    return res;
}

pub inline fn sizePtrAlias(ptr: anytype) [*]usize {
    return alignPtrCast([*]usize, ptr);
}

/// Abbreviation from casting another pointer to a type which requires alignment changes.
pub inline fn alignPtrCast(T: type, ptr: anytype) T {
    return @as(T, @alignCast(@ptrCast(ptr)));
}

/// Does pointer arithmetic on a pointer type and returns the result.
pub inline fn addBytes(ptr: anytype, bytes: usize) @TypeOf(ptr) {
    return @ptrFromInt(
        @intFromPtr(ptr) +
        bytes
    );
}

/// Does pointer arithmetic on a pointer type and returns the result.
pub inline fn subBytes(ptr: anytype, bytes: usize) @TypeOf(ptr) {
    return @ptrFromInt(
        @intFromPtr(ptr) - 
        bytes
    );
}

pub const AllocatorOptions = struct {
    poison_memory: bool = false,
};

pub const APIAllocatorOptions = struct {
    force_reclaim: bool = false,
};

/// A simple bump allocator designed to work at comptime.
pub fn StackArenaAllocator(comptime n: usize) type {
    if (n == 0) {
        @compileError("StackArenaAllocator size must be greater than 0");
    }
    return struct {
        const size = n; 
        initial_offset: usize,
        top_ptr: *usize,
        buffer: []u8,
        options: AllocatorOptions,
        pub fn init(buffer: *[n]u8, options: AllocatorOptions) !@This() {
            const initial_offset = std.mem.alignForward(usize, @intFromPtr(buffer.ptr), @alignOf(usize)) - @intFromPtr(buffer.ptr);
            if (initial_offset >= buffer.len) {
                return error.InvalidInitializer;
            }
            @memset(buffer[0..initial_offset], 255); // Kept as a sentinel.
            return .{
                .top_ptr = alignPtrCast(*usize, addBytes(buffer.ptr, initial_offset)),
                .buffer = buffer[0..n],
                .options = options,
                .initial_offset = initial_offset,
            }; 
        }
        /// Deinitializes the allocator and errors
        pub fn deinit(self: *@This()) std.heap.Check {
            if (self.topIndex() != self.initial_offset) {
                return .leak;
            }
            return .ok;
        }
        pub fn customAllocator(self: *@This(), options: APIAllocatorOptions) std.mem.Allocator {
            if (options.force_reclaim) {
                return std.mem.Allocator {
                    .ptr = self,
                    .vtable = &.{
                        .alloc = alloc,
                        .resize = resize,
                        .free = stackFree,
                        .remap = remap,
                    },
                };
            } else {
                return std.mem.Allocator {
                    .ptr = self,
                    .vtable = &.{
                        .alloc = alloc,
                        .resize = resize,
                        .free = free,
                        .remap = remap,
                    },
                };
            }
        }
        /// Returns an allocator with all the default configurations.
        pub fn allocator(self: *@This()) std.mem.Allocator {
            return self.customAllocator(.{});
        }
        pub fn printHeap(self: *@This(), out_interface: anytype) !void {
            try out_interface.print("Heap: ", .{});
            for (self.buffer, 0..) |byte, i| {
                if (byte != 255) {
                    try out_interface.print("{d}", .{byte});
                } else {
                    try out_interface.print("|", .{});
                }
                if ((i + 1) % 8 == 0) {
                    try out_interface.print("^^", .{});
                } else if (byte != 255) {
                    try out_interface.print("_", .{});
                }
            }
            try out_interface.print("\n", .{});
        }

        // Implementation functions.
        
        fn alignTopPtr(self: *@This(), alignment: std.mem.Alignment) void {
            self.top_ptr = @ptrFromInt(
                std.mem.alignForward(usize, @intFromPtr(self.top_ptr), alignment.toByteUnits())
            );
        }
        inline fn writeSizeHeader(self: *@This(), count: usize) void {
            self.top_ptr.* = count;
            self.top_ptr = @ptrFromInt(
                @intFromPtr(self.top_ptr) + 
                @sizeOf(usize)
            );
        }
        inline fn topIndex(self: *const @This()) usize {
            return self.index(self.top_ptr);
        }
        inline fn index(self: *const @This(), ptr: anytype) usize {
            return @intFromPtr(ptr) - @intFromPtr(self.buffer.ptr);
        }
        inline fn isAtTop(self: *const @This(), ptr: anytype) bool {
            const current = self.index(ptr.ptr);
            if (self.topAllocHeaderIndex() == null) {
                return false;
            }
            const actual = self.topAllocHeaderIndex().? + @sizeOf(usize);
            return current == actual;
        }
        inline fn topAllocSize(self: *const @This()) usize {
            if (self.topAllocHeaderIndex() == null) {
                return 0;
            }
            return sizePtrAlias(addBytes(self.buffer.ptr, self.initial_offset))[self.topAllocHeaderIndex().? / @sizeOf(usize)];
        } 
        inline fn topAllocTotalSize(self: *const @This()) usize {
            if (self.topAllocHeaderIndex() == null) {
                return 0;
            }
            return self.topIndex() - self.topAllocHeaderIndex().?;
        }
        inline fn topAllocHeaderIndex(self: *const @This()) ?usize {
            if (self.trueTop() == null) {
                return null;
            }
            return self.trueTop().?.*;
        }
        inline fn trueTop(self: *const @This()) ?*usize {
            const ptrint = @intFromPtr(self.top_ptr) - @sizeOf(usize);
            if (@intFromPtr(self.buffer.ptr) > ptrint) {
                return null;
            }
            return @ptrFromInt(ptrint);
        }
        
        // std.mem.Allocator functions.
        /// alloc() from std.mem.Allocator API.
        pub fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            _ = ret_addr; // unused currently.
            var self = alignPtrCast(*@This(), ctx);
            const before_alloc = self.top_ptr;
            self.alignTopPtr(std.mem.Alignment.fromByteUnits(@alignOf(usize)));
            const prev = self.top_ptr;
            errdefer {
                std.debug.print("Resetting top ptr to {d}\n", .{self.index(before_alloc)});
            }
            if (@intFromPtr(self.top_ptr) + @sizeOf(usize) > @intFromPtr(self.buffer.ptr) + self.buffer.len) {
                self.top_ptr = before_alloc;
                return null;
            }
            self.writeSizeHeader(len);
            self.alignTopPtr(alignment);
            if (@intFromPtr(self.top_ptr) + len >= @intFromPtr(self.buffer.ptr) + self.buffer.len) {
                self.top_ptr = before_alloc;
                return null;
            }
            const ret_slice: [*]u8 = @as([*]u8, @alignCast(@ptrCast(self.top_ptr)));
            self.top_ptr = @ptrFromInt(std.mem.alignForward(usize, 
                @intFromPtr(self.top_ptr) + len, 
                @alignOf(usize)));
            // When trying to see from top, use top to point to the previous size header.
            if (@intFromPtr(self.top_ptr) + len > @intFromPtr(self.buffer.ptr) + self.buffer.len - 2) {
                self.top_ptr = before_alloc;
                return null;
            }
            self.writeSizeHeader(@intFromPtr(prev) - @intFromPtr(self.buffer.ptr));
            return ret_slice;
        }
        /// resize() from std.mem.Allocator API.
        pub fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
            _ = ret_addr;
            _ = alignment;
            var self = alignPtrCast(*@This(), ctx); 
            const prev_data = self.topAllocHeaderIndex() orelse return false;
            if (new_len <= self.topAllocSize()) {
                if (self.isAtTop(memory)) {
                    const size_diff = self.topAllocSize() - new_len;
                    @memset(@as([*]u8, @ptrCast(self.trueTop().?))[0..@sizeOf(usize)], 255);
                    self.top_ptr = @ptrFromInt(std.mem.alignBackward(usize, 
                        @intFromPtr(self.top_ptr) - size_diff, 
                        @alignOf(usize)));
                    self.writeSizeHeader(prev_data);
                }
                return true;
            }
            if (!self.isAtTop(memory)) {
                return false;
            }
            const size_diff = new_len - self.topAllocSize();
            if (@intFromPtr(self.top_ptr) + size_diff <= @intFromPtr(self.buffer.ptr) + self.buffer.len) {
                sizePtrAlias(addBytes(self.buffer.ptr, self.initial_offset))[self.topAllocHeaderIndex().? / @sizeOf(usize)] = new_len;
                self.top_ptr = @ptrFromInt(@intFromPtr(self.top_ptr) + size_diff - @sizeOf(usize));
                self.writeSizeHeader(prev_data);
                return true;
            }
            return false;
        }
        /// free() from std.mem.Allocator API.
        /// In this implementation, this function is a no-op.
        pub fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            _ = ctx;
            _ = memory;
            _ = alignment;
            _ = ret_addr;
        }
        /// free() from std.mem.Allocator API.
        /// This implementation will try to reclaim memory, but since this allocator is a stack-based bump 
        /// allocator, the most recent non-freed item must be freed or a panic will occur.
        pub fn stackFree(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            _ = alignment;
            _ = ret_addr;
            var self = alignPtrCast(*@This(), ctx);
            if (!self.isAtTop(memory)) {
                @panic("Invalid free!\n");
            } 
            const len = self.topAllocTotalSize();
            self.top_ptr = alignPtrCast(*usize, addBytes(self.buffer.ptr, self.topAllocHeaderIndex().?)); 
            if (self.options.poison_memory) {
                const prev_ptr: @TypeOf(memory.ptr) = subBytes(memory.ptr, @sizeOf(usize));
                @memset(alignPtrCast([*]u8, prev_ptr)[0..len], 255);
            }
        }
        /// remap() from std.mem.Allocator API.
        /// In this implementation, this function is a no-op and always returns null.
        pub fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
            _ = ctx;
            _ = memory;
            _ = alignment;
            _ = new_len;
            _ = ret_addr;
            return null;
        }
    };
}
