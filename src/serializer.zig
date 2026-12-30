const std = @import("std");
const lang = std.lang;

// -------------------- Experimental: Extern Struct Factory Functions --------------------

/// Inspects a type and returns true if it must be transformed to be used as an extern type.
/// Returns false if the type is extern-able as is, and returns null if the type does not 
/// have a meaningful extern representation.
pub fn needsSerialization(comptime T: type) ?bool {
    const t_type_info = @typeInfo(T);
    switch (t_type_info) {
        .@"struct" => |info| {
            if (info.layout == .@"packed") {
                return null;
            }
            return info.layout != .@"extern";
        },
        .@"enum" => {
            return true;
        },
        .@"union" => |info| {
            if (info.layout == .@"packed") {
                return null;
            }
            return info.layout != .@"extern" and info.tag_type != null;
        },
        .pointer => |info| {
            return info.size == .slice;
        },
        .bool, .comptime_float, .comptime_int, .int, .float, .enum_literal, .void => {
            return false;
        }, 
        .optional => |opt| {
            if (@typeInfo(opt.child) == .pointer and @typeInfo(opt.child).pointer.size != .slice) {
                return false;
            }
            return true;
        },
        else => {
            return null;
        }
    }
}

/// Converts a structure type into an extern-compatible representation.
/// This is only meant for converting a structure type into a known-memory
/// representation, and it therefore does no conversion across pointer indirection.
/// Pointer slices will be restructured, but the child type of the pointer will not
/// be touched.
pub fn SerializedStruct(comptime T: type) type { comptime {
    const t_type_info = @typeInfo(T);
    if (!(needsSerialization(T) orelse @compileError("Type " ++ @typeName(T) ++ " has no meaningful extern representation"))) return T;
    switch (t_type_info) {
        .@"struct" => |str| {
            var field_type_list: [str.field_types.len]type = undefined;
            for (str.field_types, 0..) |field_type, i| {
                field_type_list[i] = SerializedStruct(field_type);
            }
            return @Struct(
                .@"extern", str.backing_integer, str.field_names, &field_type_list, str.field_attrs
            );
        },
        .@"union" => |uni| {
            if (uni.tag_type) |_| {
                var union_field_type_list: [uni.field_types.len]type = undefined;
                for (uni.field_types, 0..) |field_type, i| {
                    union_field_type_list[i] = SerializedStruct(field_type);
                }
                const union_type = @Union(
                    .@"extern", null, uni.field_names, &union_field_type_list, uni.field_attrs
                );
                var num_arr: [uni.field_names.len]u64 = @splat(0);
                for (0..uni.field_names.len) |i| {
                    num_arr[i] = i;    
                }
                const enum_type = @Enum(u64, .nonexhaustive, uni.field_names, &num_arr);
                const field_type_list: [2]type = .{enum_type, union_type};
                const field_name_list: [2][:0]const u8 = .{"tag", "union_data"};
                const field_attr_list: [2]lang.Type.Struct.FieldAttributes = .{ .{ .@"align" = null }, .{ .@"align" = null } };
                return @Struct(
                    .@"extern", null, &field_name_list, &field_type_list, &field_attr_list
                );
            } else {
                var field_type_list: [uni.field_types.len]type = undefined;
                for (uni.field_types, 0..) |field_type, i| {
                    field_type_list[i] = SerializedStruct(field_type);
                }
                return @Union(
                    .@"extern", null, uni.field_names, &field_type_list, uni.field_attrs
                );
            }
        },
        .pointer => |ptr| { // Pointer area only reached if ptr is a slice.
            var field_type_list: [2]type = .{@Pointer(.many, ptr.attrs, ptr.child, ptr.sentinel()), usize};
            const field_name_list: [2][:0] const u8 = .{"ptr", "len"};
            const field_attr_list: [2]lang.Type.Struct.FieldAttributes = .{ .{ .@"align" = null }, .{ .@"align" = null } };
            return @Struct(
                .@"extern", null, &field_name_list, &field_type_list, &field_attr_list
            );
        },
        .optional => |opt| { // This is only reached if the child is a slice ptr or non ptr.
            var field_type_list: [2]type = .{SerializedStruct(opt.child), bool};
            const field_name_list: [2][:0] const u8 = .{"data", "present"};
            const field_attr_list: [2]lang.Type.Struct.FieldAttributes = .{ .{ .@"align" = null }, .{ .@"align" = null } };
            return @Struct(
                .@"extern", null, &field_name_list, &field_type_list, &field_attr_list
            );
        },
        .@"enum" => |enu| {
            var new_enum_vals: [enu.field_values.len]u64 = undefined;
            for (0..enu.field_values.len) |i| {
                new_enum_vals[i] = @intCast(enu.field_values[i]);
            }
            return @Enum(u64, enu.mode, enu.field_names, &new_enum_vals);
        },
        .bool, .comptime_float, .comptime_int, .int, .float, .enum_literal, .void => {
            return T;
        }, 
        else => {
            @compileError("Type " ++ @typeName(T) ++ " cannot be converted to an extern representation");
        },
    }}
}

pub fn serialize(data: anytype) SerializedStruct(@TypeOf(data)) {
     var result: SerializedStruct(@TypeOf(data)) = undefined;
     switch (comptime @typeInfo(@TypeOf(data))) {
        .@"struct" => |str| {
            inline for (str.field_names) |name| {
                if (comptime !@hasField(@TypeOf(result), name)) {
                    @compileError("Type " ++ @typeName(@TypeOf(data)) ++ " does not have field " ++ name);
                }
                @field(result, name) = serialize(@field(data,name));
            }
        },
        .@"union" => {
            switch (data) { 
                inline else => |payload, tag| {
                    @field(result.union_data, @tagName(tag)) = serialize(payload);
                }
            }
            result.tag = @enumFromInt(@as(u64, @intFromEnum(std.meta.activeTag(data))));
        },
        .pointer => |ptr| {
            switch(ptr.size) {
                .slice => {
                    // result.ptr = data.ptr; // This operation is unsafe and causes the compiler to become very confused, and it will
                                              // continue to do so until a runtime-ifier operation is implemented.
                    result.len = data.len;
                }, 
                else => {
                    result = data;
                },
            } 
        },
        .optional => |opt| {
            switch(@typeInfo(opt.child)) {
                .pointer => |ptr| {
                    switch (ptr.size) {
                        .slice => {
                            result.present = data != null;
                            if (data) |non_null_data| {
                                result.data = serialize(non_null_data);
                            } else {
                                result.data = undefined;
                            }
                        },
                        else => {
                            result = data;
                        }
                    }
                },
                else => {
                    result.present = data != null;
                    result.data = data orelse undefined;
                }
            }
        },
        .@"enum" => {
            result = @intFromEnum(data);
        },
        .bool, .comptime_float, .comptime_int, .int, .float, .enum_literal, .void => {
            result = data;
        }, 
        inline else => {
            unreachable;
        }
     }
     return result;
}

