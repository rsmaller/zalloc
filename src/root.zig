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
pub inline fn alignPtrCast(comptime T: type, ptr: anytype) T {
    return @as(T, @alignCast(@ptrCast(ptr)));
}

/// Abbreviation from casting another pointer to a type which requires alignment changes.
pub inline fn comptimeAlignPtrCast(comptime T: type, comptime ptr: anytype) T {
    return @as(T, @alignCast(@ptrCast(ptr)));
}

pub inline fn addOffsets(ptr: anytype, offset: usize) @TypeOf(ptr) {
    return @alignCast(ptr + offset);
}

pub inline fn subOffsets(ptr: anytype, offset: usize) @TypeOf(ptr) {
    return @alignCast(ptr - offset);
}

pub const AllocatorOptions = struct {
    /// Freed memory will be filled with binary zeroes if the 
    /// allocation is reclaimed when this value is true.
    poison_memory: bool = false,
    /// This value determines whether the free() function exposed 
    /// to the std.mem.Allocator API will be forced to attempt to 
    /// reclaim memory or not. If it is, the free() function will 
    /// fail if the allocation being freed is not on top of the 
    /// allocation stack.
    force_reclaim: bool = false,
};

/// A simple bump allocator designed to work at comptime.
pub fn StackArenaAllocator(comptime n: usize) type {
    if (n == 0) {
        @compileError("StackArenaAllocator size must be greater than 0");
    }
    return struct {
        const size = n; 
        /// An 8-byte offsetted current index into the buffer.
        top_index: usize,
        buffer: *align(@alignOf(usize)) [n]u8,
        options: AllocatorOptions,
        pub fn init(buffer: *align(@alignOf(usize)) [n]u8, options: AllocatorOptions) !@This() {
            return .{
                .top_index = 0,
                .buffer = buffer[0..n],
                .options = options,
            }; 
        }
        pub fn top_ptr(self: *@This()) [*]usize {
            return alignPtrCast([*]usize, self.buffer.ptr) + self.top_index;
        }
        pub fn top_byte(self: *@This()) usize {
            return self.top_index * @sizeOf(usize);
        }
        /// Deinitializes the allocator and errors
        pub fn deinit(self: *@This()) std.heap.Check {
            if (self.top_index != 0) {
                return .leak;
            }
            return .ok;
        }
        pub fn allocator(self: *@This()) std.mem.Allocator {
            if (self.options.force_reclaim) {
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
        
        // fn alignTopPtr(self: *@This(), alignment: std.mem.Alignment) void {
        //     self.top_index = std.mem.alignForward(usize, self.top_byte(), alignment.toByteUnits()) / @alignOf(usize);
        // }

        inline fn writeSizeFooter(self: *@This(), count: usize) void {
            self.top_ptr()[0] = count;
            self.top_index += 1;
        }

        inline fn isAtTop(self: *@This(), ptr: anytype) bool {
            const test_ptr = self.buffer.ptr + self.topAllocFooterIndex().? * @sizeOf(usize) + @sizeOf(usize);
            if (ptr.ptr == test_ptr) {
                return true;
            } else {
                std.debug.print("\nptr is {*} and test is {*}\n", .{ptr.ptr, test_ptr});
                std.debug.print("buf ptr is {*} and top alloc index is {d}\n", .{self.buffer.ptr, self.topAllocFooterIndex().?});
                return false;
            }
        }

        /// Returns the most recent allocation's size, excluding
        /// the header and footer.
        inline fn topAllocSize(self: *@This()) usize {
            if (self.topAllocFooterIndex() == null) {
                return 0;
            }
            return sizePtrAlias(self.buffer.ptr)[self.topAllocFooterIndex().?];
        } 

        /// Grabs the size of the most recent allocation, including 
        /// the header and footer.
        inline fn topAllocTotalSize(self: *@This()) usize {
            if (self.topAllocFooterIndex() == null) {
                return 0;
            }
            return self.top_byte() - self.topAllocFooterIndex().?;
        }

        /// Grabs the usize-aligned (therefore, use this with a [*]usize;
        /// DO NOT use this on a [*]u8) pointer to the most recent allocation's
        /// footer.
        inline fn topAllocFooterIndex(self: *@This()) ?usize {
            if (self.topAllocHeader() == null) {
                return null;
            }
            return self.topAllocHeader().?.*;
        }

        /// Grabs the pointer to the header of the entire heap 
        /// and that itself points to the most recent 
        /// allocation's footer, or the size of the allocation.
        inline fn topAllocHeader(self: *@This()) ?*usize {
            if (self.top_index == 0) {
                return null;
            }
            const ptrindex = self.top_index - 1;
            return &sizePtrAlias(self.buffer.ptr)[ptrindex];
        }
        
        // std.mem.Allocator functions.
        /// alloc() from std.mem.Allocator API.
        pub fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            _ = ret_addr; // unused currently.
            var self = alignPtrCast(*@This(), ctx);
            const before_alloc = self.top_index;
            if (self.top_byte() + @sizeOf(usize) > self.buffer.len) {
                return null;
            }
            self.writeSizeFooter(len);
            if (self.top_byte() + len >= self.buffer.len) {
                self.top_index = before_alloc;
                return null;
            }
            const next_byte = std.mem.alignForward(usize, @alignOf(@typeInfo(@TypeOf(self.buffer.ptr)).pointer.child) + self.top_byte(), alignment.toByteUnits()) 
                - @alignOf(@typeInfo(@TypeOf(self.buffer.ptr)).pointer.child);
            const ret_slice: [*]u8 = alignPtrCast([*]u8, self.buffer.ptr[next_byte..next_byte + len]);
            self.top_index = std.mem.alignForward(usize, 
                next_byte + len, 
                @alignOf(usize)) / @alignOf(usize);
            // When trying to see from top, use top to point to the previous size header.
            if (self.top_byte() + len > self.buffer.len - 2) {
                self.top_index = before_alloc;
                return null;
            }
            self.writeSizeFooter(before_alloc);
            return ret_slice;
        }

        /// resize() from std.mem.Allocator API.
        pub fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
            _ = ret_addr;
            _ = alignment;
            _ = ctx;
            _ = memory;
            _ = new_len;
            // var self = alignPtrCast(*@This(), ctx); 
            // const prev_data = self.topAllocFooterIndex() orelse return false;
            // if (new_len <= self.topAllocSize()) {
            //     if (self.isAtTop(memory)) {
            //         const size_diff = self.topAllocSize() - new_len;
            //         @memset(@as([*]u8, @ptrCast(self.topAllocHeader().?))[0..@sizeOf(usize)], 255);
            //         self.top_index = std.mem.alignBackward(usize, 
            //             self.top_index - size_diff, 
            //             @alignOf(usize));
            //         self.writeSizeFooter(prev_data);
            //     }
            //     return true;
            // }
            // if (!self.isAtTop(memory)) {
            //     return false;
            // }
            // const size_diff = new_len - self.topAllocSize();
            // if (self.top_byte() + size_diff <= self.buffer.len) {
            //     sizePtrAlias(self.buffer.ptr)[self.topAllocFooterIndex().?] = new_len;
            //     self.top_index = std.mem.alignForward(usize, self.top_byte() + size_diff - @sizeOf(usize) * 2, @alignOf(usize)) / @alignOf(usize);
            //     self.writeSizeFooter(prev_data);
            //     return true;
            // }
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
            self.top_index = self.topAllocFooterIndex().?; 
            if (self.options.poison_memory) { const prev_ptr: @TypeOf(memory.ptr) = alignPtrCast([*]u8, subOffsets(alignPtrCast([*]usize, memory.ptr), 1));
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
