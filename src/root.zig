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

pub fn StackArenaAllocator(comptime n: usize) type {
    return struct {
        const size = n; 
        initial_offset: usize,
        top_ptr: *usize,
        buffer: []u8,
        options: AllocatorOptions,
        pub fn init(buffer: *[n]u8, options: AllocatorOptions) @This() {
            const initial_offset = std.mem.alignForward(usize, @intFromPtr(buffer.ptr), @alignOf(usize)) - @intFromPtr(buffer.ptr);
            @memset(buffer[0..initial_offset], 255); // Kept as a sentinel.
            return .{
                .top_ptr = alignPtrCast(*usize, addBytes(buffer.ptr, initial_offset)),
                .buffer = buffer[0..n],
                .options = options,
                .initial_offset = initial_offset,
            }; 
        }
        pub fn allocator(self: *@This()) std.mem.Allocator {
            return std.mem.Allocator{
                .ptr = self,
                .vtable = &.{
                    .alloc = alloc,
                    .resize = resize,
                    .free = free,
                },
            };
        }
        pub fn deinit(self: *@This()) !void {
            if (self.topIndex() != self.initial_offset) {
                return error.MemoryLeak;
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
        pub fn alignTopPtr(self: *@This(), T: type) void {
            self.top_ptr = @ptrFromInt(
                std.mem.alignForward(usize, @intFromPtr(self.top_ptr), @alignOf(T))
            );
        }
        pub fn alloc(self: *@This(), T: type, count: usize) ![]T {
            const before_alloc = self.top_ptr;
            self.alignTopPtr(usize);
            const prev = self.top_ptr;
            errdefer {
                std.debug.print("Resetting top ptr to {d}\n", .{self.index(before_alloc)});
                self.top_ptr = before_alloc;
            }
            if (@intFromPtr(self.top_ptr) + @sizeOf(usize) > @intFromPtr(self.buffer.ptr) + self.buffer.len) {
                return error.OutOfMemory;
            }
            self.writeSizeHeader(count * @sizeOf(T));
            self.alignTopPtr(T);
            if (@intFromPtr(self.top_ptr) + @sizeOf(T) * count >= @intFromPtr(self.buffer.ptr) + self.buffer.len) {
                return error.OutOfMemory;
            }
            const ret_slice: []T = @as([*]T, @alignCast(@ptrCast(self.top_ptr)))[0 .. count];
            self.top_ptr = @ptrFromInt(std.mem.alignForward(usize, 
                @intFromPtr(self.top_ptr) + @sizeOf(T) * count, 
                @alignOf(usize)));
            // When trying to see from top, use top to point to the previous size header.
            if (@intFromPtr(self.top_ptr) + count > @intFromPtr(self.buffer.ptr) + self.buffer.len - 2) {
                return error.OutOfMemory;
            }
            self.writeSizeHeader(@intFromPtr(prev) - @intFromPtr(self.buffer.ptr));
            return ret_slice;
        }
        pub fn resize(self: *@This(), ptr: anytype, new_size: usize) bool {
            // const ptr_child_type = @typeInfo(@TypeOf(ptr)).pointer.child;
            const prev_data = self.topAllocHeaderIndex() orelse return false;
            if (new_size <= self.topAllocSize()) {
                if (self.isAtTop(ptr)) {
                    const size_diff = self.topAllocSize() - new_size;
                    @memset(@as([*]u8, @ptrCast(self.trueTop().?))[0..@sizeOf(usize)], 255);
                    self.top_ptr = @ptrFromInt(std.mem.alignBackward(usize, 
                        @intFromPtr(self.top_ptr) - size_diff, 
                        @alignOf(usize)));
                    self.writeSizeHeader(prev_data);
                }
                return true;
            }
            if (!self.isAtTop(ptr)) {
                return false;
            }
            const size_diff = new_size - self.topAllocSize();
            if (@intFromPtr(self.top_ptr) + size_diff <= @intFromPtr(self.buffer.ptr) + self.buffer.len) {
                sizePtrAlias(self.buffer.ptr)[self.topAllocHeaderIndex().? / @sizeOf(usize)] = new_size;
                self.top_ptr = @ptrFromInt(@intFromPtr(self.top_ptr) + size_diff - @sizeOf(usize));
                self.writeSizeHeader(prev_data);
                return true;
            }
            return false;
        }
        pub fn create(self: *@This(), T: type) !*T {
            return @ptrCast((try self.alloc(T, 1)).ptr); 
        }
        pub inline fn writeSizeHeader(self: *@This(), count: usize) void {
            self.top_ptr.* = count;
            self.top_ptr = @ptrFromInt(
                @intFromPtr(self.top_ptr) + 
                @sizeOf(usize)
            );
        }
        /// The thing being freed must be on the top of the stack.
        pub inline fn free(self: *@This(), ptr: anytype) void {
            if (!self.isAtTop(ptr)) {
                @panic("Invalid free!\n");
            } 
            const len = self.topAllocTotalSize();
            self.top_ptr = alignPtrCast(*usize, addBytes(self.buffer.ptr, self.topAllocHeaderIndex().?)); 
            if (self.options.poison_memory) {
                const prev_ptr: @TypeOf(ptr.ptr) = subBytes(ptr.ptr, @sizeOf(usize));
                @memset(alignPtrCast([*]u8, prev_ptr)[0..len], 255);
            }
        }
        pub inline fn destroy(self: *@This(), ptr: anytype) void {
            const ptr_child_type = @typeInfo(@TypeOf(ptr)).pointer.child;
            const slice = @as([*]ptr_child_type, @ptrCast(ptr))[0..1];
            self.free(slice);
        }
        pub inline fn topIndex(self: *const @This()) usize {
            return self.index(self.top_ptr);
        }
        pub inline fn index(self: *const @This(), ptr: anytype) usize {
            return @intFromPtr(ptr) - @intFromPtr(self.buffer.ptr);
        }
        pub inline fn isAtTop(self: *const @This(), ptr: anytype) bool {
            const current = self.index(ptr.ptr);
            if (self.topAllocHeaderIndex() == null) {
                return false;
            }
            const actual = self.topAllocHeaderIndex().? + @sizeOf(usize);
            return current == actual;
        }
        pub inline fn topAllocSize(self: *const @This()) usize {
            if (self.topAllocHeaderIndex() == null) {
                return 0;
            }
            return sizePtrAlias(self.buffer.ptr)[self.topAllocHeaderIndex().? / @sizeOf(usize)];
        } 
        pub inline fn topAllocTotalSize(self: *const @This()) usize {
            if (self.topAllocHeaderIndex() == null) {
                return 0;
            }
            return self.topIndex() - self.topAllocHeaderIndex().?;
        }
        pub inline fn topAllocHeaderIndex(self: *const @This()) ?usize {
            if (self.trueTop() == null) {
                return null;
            }
            return self.trueTop().?.*;
        }
        pub inline fn trueTop(self: *const @This()) ?*usize {
            const ptrint = @intFromPtr(self.top_ptr) - @sizeOf(usize);
            if (@intFromPtr(self.buffer.ptr) > ptrint) {
                return null;
            }
            return @ptrFromInt(ptrint);
        }
        
    };
}
