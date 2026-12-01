const std = @import("std");

pub fn BigUnion(comptime T: type) type {
    const ti = @typeInfo(T);
    const ui = switch (ti) {
        .@"union" => |ui| ui,
        else => @compileError("T is not a union"),
    };
    const TagType = ui.tag_type orelse @compileError("T has no tag type");

    const max_size, const max_align = calcBufParams(ui);

    return struct {
        tag: TagType,
        storage: [max_size]u8 align(max_align),

        pub fn initUndefined(self: *@This(), comptime tag: TagType) *FieldType(T, tag) {
            self.tag = tag;
            @memset(&self.storage, undefined);
            return @ptrCast(@alignCast(&self.storage));
        }

        pub fn asPtr(self: *@This()) UnionPtr(T) {
            switch (self.tag) {
                inline else => |tag| return @unionInit(UnionPtr(T), @tagName(tag), @ptrCast(@alignCast(&self.storage))),
            }
        }
    };
}

// The payload type of `Union`'s variant tagged `tag`. Relies on
// `@typeInfo(Union).@"union".fields` being in the same order as `TagType`'s
// own fields, which holds for any plain `union(enum) {...}` declaration.
fn FieldType(comptime Union: type, comptime tag: anytype) type {
    const ui = @typeInfo(Union).@"union";
    return ui.fields[@intFromEnum(tag)].type;
}

fn UnionPtr(comptime T: type) type {
    const info = switch (@typeInfo(T)) {
        .@"union" => |ui| ui,
        else => @compileError("T is not a union"),
    };

    var field_names: [info.fields.len][]const u8 = undefined;
    var field_types: [info.fields.len]type = undefined;
    var field_attrs: [info.fields.len]std.builtin.Type.UnionField.Attributes = undefined;
    for (info.fields, 0..) |f, i| {
        field_names[i] = f.name;
        field_types[i] = *f.type;
        field_attrs[i] = .{ .@"align" = null };
    }

    return @Union(.auto, info.tag_type, &field_names, &field_types, &field_attrs);
}

fn calcBufParams(ui: std.builtin.Type.Union) struct { usize, usize } {
    var max_align: usize = 0;
    var max_size: usize = 0;
    for (ui.fields) |f| {
        max_align = @max(max_align, @alignOf(f.type));
        max_size = @max(max_size, @sizeOf(f.type));
    }
    return .{ max_size, max_align };
}
