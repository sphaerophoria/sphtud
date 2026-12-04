const std = @import("std");
const sphtud = @import("../sphtud.zig");
const BitSetLinear = @import("bit_set_linear.zig").BitSetLinear;
const IndexAlloc = sphtud.util.IndexAlloc(1);

pub fn ObjectPoolLinear(comptime T: type) type {
    return struct {
        // 1 = available (free), 0 = occupied (in use). See `init`: bits
        // past `items.len` are cleared to 0 so `acquire`'s scan for a set
        // bit never hands back an out-of-range index.
        available: IndexAlloc,
        items: []T,

        const Self = @This();

        pub fn Buffers(comptime num_elems: usize) type {
            return struct {
                available: IndexAlloc.Buffers(num_elems),
                items: [num_elems]T,

                pub fn makePool(self: *@This()) Self {
                    return .init(.initBuffers(num_elems, &self.available), &self.items);
                }
            };
        }

        pub fn initAlloc(arena: std.mem.Allocator, size: usize) !Self {
            return .init(
                try .initAlloc(arena, size),
                try sphtud.alloc.allocNoWrite(arena, T, size),
            );
        }

        pub fn init(available: IndexAlloc, items: []T) Self {
            return .{
                .available = available,
                .items = items,
            };
        }

        pub const WithHandle = struct {
            handle: usize,
            val: *T,
        };

        pub fn acquire(self: *Self) !WithHandle {
            const idx = try self.available.alloc();

            return .{
                .handle = idx,
                .val = &self.items[idx],
            };
        }

        pub fn get(self: *Self, handle: usize) *T {
            return &self.items[handle];
        }

        pub fn release(self: *Self, handle: usize) void {
            self.available.freeIdx(handle);
        }

        pub const Iter = struct {
            pool: *Self,
            inner: IndexAlloc.Iter,

            pub fn next(self: *Iter) ?WithHandle {
                const idx = self.inner.next() orelse return null;
                return .{
                    .handle = idx,
                    .val = &self.pool.items[idx],
                };
            }
        };

        pub fn iter(self: *Self) Iter {
            return .{ .pool = self, .inner = self.available.iter(.allocated) };
        }
    };
}

test "sanity" {
    const Pool = ObjectPoolLinear(u32);
    var buffers: Pool.Buffers(4) = undefined;
    var pool: Pool = buffers.makePool();

    const a = try pool.acquire();
    const b = try pool.acquire();
    const c = try pool.acquire();
    const d = try pool.acquire();

    const allocated = [_]Pool.WithHandle{ a, b, c, d };
    for (allocated, 0..) |p1, i| {
        for (allocated[i + 1 ..]) |p2| {
            try std.testing.expect(p1.handle != p2.handle);
        }
    }

    pool.release(b.handle);

    const e = try pool.acquire();
    try std.testing.expect(e.handle != a.handle);
    try std.testing.expect(e.handle != c.handle);
    try std.testing.expect(e.handle != d.handle);

    try std.testing.expectError(error.OutOfMemory, pool.acquire());
}

test "iter" {
    const Pool = ObjectPoolLinear(u32);
    var buffers: Pool.Buffers(4) = undefined;
    var pool: Pool = buffers.makePool();

    const a = try pool.acquire();
    const b = try pool.acquire();
    const c = try pool.acquire();
    const d = try pool.acquire();

    a.val.* = 1;
    b.val.* = 2;
    c.val.* = 3;
    d.val.* = 4;

    pool.release(b.handle);

    var seen: std.ArrayList(usize) = .empty;
    defer seen.deinit(std.testing.allocator);

    var it = pool.iter();
    while (it.next()) |elem| {
        try seen.append(std.testing.allocator, elem.handle);
        try std.testing.expectEqual(pool.get(elem.handle), elem.val);
    }

    try std.testing.expectEqualSlices(usize, &.{ a.handle, c.handle, d.handle }, seen.items);
}
