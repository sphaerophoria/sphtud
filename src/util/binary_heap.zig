const std = @import("std");
const sphtud = @import("../sphtud.zig");

pub const Order = enum {
    earlier,
    same,
    later,
};

pub fn BinaryHeapLinear(comptime T: type) type {
    const Impl = BinaryHeapImpl(T, LinearStorage(T));

    return struct {
        list: std.ArrayList(T),

        const Self = @This();

        pub fn init(buf: []T) Self {
            return .{ .list = .initBuffer(buf) };
        }

        fn impl(self: *Self) Impl {
            return .{ .storage = .{ .list = &self.list } };
        }

        pub fn push(self: *Self, ctx: anytype, elem: T) !void {
            return self.impl().push(ctx, elem);
        }

        pub fn peek(self: *Self) ?T {
            return self.impl().peek();
        }

        pub fn pop(self: *Self, ctx: anytype) ?T {
            return self.impl().pop(ctx);
        }

        pub fn len(self: *Self) usize {
            return self.impl().len();
        }

        pub const Iter = Impl.Iter;

        pub fn iter(self: *Self) Iter {
            return self.impl().iter();
        }

        pub fn popIdx(self: *Self, ctx: anytype, idx: usize) ?T {
            return self.impl().popIdx(ctx, idx);
        }
    };
}

pub fn BinaryHeapSegmented(comptime T: type) type {
    const StorageView = SegmentedStorageView(T);
    const Impl = BinaryHeapImpl(T, StorageView);

    return struct {
        storage: sphtud.util.RuntimeSegmentedListUnmanaged(T),

        const Self = @This();

        pub fn init(
            arena: std.mem.Allocator,
            expansion: sphtud.util.ExpansionAlloc,
            typical_size: usize,
            max_size: usize,
        ) !Self {
            return .{
                .storage = try .init(arena, expansion, typical_size, max_size),
            };
        }

        pub fn push(self: *Self, expansion: sphtud.util.ExpansionAlloc, ctx: anytype, elem: T) !void {
            return self.impl(expansion).push(ctx, elem);
        }

        pub fn peek(self: *Self) ?T {
            return self.impl(.invalid).peek();
        }

        pub fn pop(self: *Self, expansion: sphtud.util.ExpansionAlloc, ctx: anytype) ?T {
            return self.impl(expansion).pop(ctx);
        }

        pub fn len(self: *Self) usize {
            return self.storage.len;
        }

        pub const Iter = Impl.Iter;

        pub fn iter(self: *Self) Iter {
            return self.impl(.invalid).iter();
        }

        pub fn popIdx(self: *Self, expansion: sphtud.util.ExpansionAlloc, ctx: anytype, idx: usize) ?T {
            return self.impl(expansion).popIdx(ctx, idx);
        }

        fn impl(self: *Self, expansion: sphtud.util.ExpansionAlloc) Impl {
            return .{
                .storage = .{
                    .storage = &self.storage,
                    .expansion = expansion,
                },
            };
        }
    };
}

fn BinaryHeapImpl(comptime T: type, comptime Storage: type) type {
    return struct {
        storage: Storage,

        const Self = @This();

        pub fn push(self: Self, ctx: anytype, elem: T) !void {
            try self.storage.append(elem);
            self.siftUp(ctx, self.storage.len() - 1);
        }

        pub fn peek(self: Self) ?T {
            if (self.storage.len() == 0) return null;
            return self.storage.getPtr(0).*;
        }

        pub fn len(self: Self) usize {
            return self.storage.len();
        }

        pub fn pop(self: Self, ctx: anytype) ?T {
            if (self.storage.len() == 0) return null;

            return self.popIdx(ctx, 0);
        }

        pub const Iter = Storage.Iter;

        pub fn iter(self: Self) Iter {
            return self.storage.iter();
        }

        pub fn popIdx(self: Self, ctx: anytype, idx: usize) ?T {
            if (idx >= self.storage.len()) return null;

            const ret = self.storage.swapRemove(idx);

            if (idx < self.storage.len()) {
                self.siftUp(ctx, idx);
                self.siftDown(ctx, idx);
            }

            return ret;
        }

        fn siftUp(self: Self, ctx: anytype, start_idx: usize) void {
            var pos = TreePosition.fromIdx(start_idx);

            while (pos.calcParent()) |parent_pos| {
                const parent = self.storage.getPtr(parent_pos.idx);
                const current = self.storage.getPtr(pos.idx);

                if (ctx.compare(current.*, parent.*) == .earlier) {
                    std.mem.swap(T, parent, current);
                } else {
                    break;
                }

                pos = parent_pos;
            }
        }

        fn siftDown(self: Self, ctx: anytype, start_idx: usize) void {
            var pos = TreePosition.fromIdx(start_idx);

            while (pos.idx < self.storage.len()) {
                const ca_pos = pos.calcFirstChild();

                if (ca_pos.idx >= self.storage.len()) break;
                const cb_idx = ca_pos.idx + 1;

                const ca = self.storage.getPtr(ca_pos.idx);
                const cb = if (cb_idx < self.storage.len()) self.storage.getPtr(ca_pos.idx + 1) else null;
                const current = self.storage.getPtr(pos.idx);

                const target = blk: switch (calcSiftDownTarget(ctx, current, ca, cb)) {
                    .a => {
                        pos = ca_pos;
                        break :blk ca;
                    },
                    .b => {
                        pos = .fromIdx(cb_idx);
                        break :blk cb.?;
                    },
                    .none => break,
                };

                std.mem.swap(T, current, target);
            }
        }

        const SiftDownTarget = enum {
            a,
            b,
            none,
        };

        fn calcSiftDownTarget(ctx: anytype, current: *T, ca: *T, cb: ?*T) SiftDownTarget {
            // c[a/b] == child a/b
            const rel_ca = ctx.compare(current.*, ca.*);
            const rel_cb = if (cb) |val| ctx.compare(current.*, val.*) else .earlier;

            if (rel_ca == rel_cb and rel_ca == .later) {
                const a_earlier = ctx.compare(ca.*, cb.?.*) == .earlier;
                return if (a_earlier) .a else .b;
            } else if (rel_ca == .later) {
                return .a;
            } else if (rel_cb == .later) {
                return .b;
            } else {
                return .none;
            }
        }
    };
}

fn LinearStorage(comptime T: type) type {
    return struct {
        list: *std.ArrayList(T),

        const Self = @This();

        pub const Iter = struct {
            items: []T,
            pos: usize = 0,

            pub fn next(self: *Iter) ?*T {
                if (self.pos >= self.items.len) return null;
                defer self.pos += 1;
                return &self.items[self.pos];
            }
        };

        pub fn len(self: Self) usize {
            return self.list.items.len;
        }

        pub fn getPtr(self: Self, idx: usize) *T {
            return &self.list.items[idx];
        }

        pub fn append(self: Self, elem: T) !void {
            try self.list.appendBounded(elem);
        }

        pub fn swapRemove(self: Self, idx: usize) T {
            return self.list.swapRemove(idx);
        }

        pub fn iter(self: Self) Iter {
            return .{ .items = self.list.items };
        }
    };
}

fn SegmentedStorageView(comptime T: type) type {
    return struct {
        storage: *sphtud.util.RuntimeSegmentedListUnmanaged(T),
        expansion: sphtud.util.ExpansionAlloc,

        const Self = @This();
        pub const Iter = sphtud.util.RuntimeSegmentedListUnmanaged(T).Iter;

        pub fn len(self: Self) usize {
            return self.storage.len;
        }

        pub fn getPtr(self: Self, idx: usize) *T {
            return self.storage.getPtr(idx);
        }

        pub fn append(self: Self, elem: T) !void {
            try self.storage.append(self.expansion, elem);
        }

        pub fn swapRemove(self: Self, idx: usize) T {
            const ret = self.storage.get(idx);
            self.storage.swapRemove(self.expansion, idx);
            return ret;
        }

        pub fn iter(self: Self) Iter {
            return self.storage.iter();
        }
    };
}

const HeapCtx = struct {
    fn compare(a: i32, b: i32) Order {
        if (a < b) return .earlier;
        if (a == b) return .same;
        return .later;
    }
};

fn testSanity(fixture: anytype) !void {
    var elems = std.ArrayList(i32).initBuffer(try fixture.allocator().alloc(i32, 1000));
    for (0..1000) |_| {
        const val = fixture.random().intRangeAtMost(i32, -1000, 1000);
        try elems.appendBounded(val);
        try fixture.push(val);
    }

    std.mem.sort(i32, elems.items, {}, struct {
        fn f(_: void, a: i32, b: i32) bool {
            return a < b;
        }
    }.f);

    for (elems.items) |e| {
        try std.testing.expectEqual(e, fixture.pop());
    }
}

fn testRandomInsertionsAndRemovals(fixture: anytype) !void {
    const StdHeap = std.PriorityQueue(i32, void, struct {
        fn f(_: void, a: i32, b: i32) std.math.Order {
            return std.math.order(a, b);
        }
    }.f);

    var std_heap = StdHeap.empty;

    for (0..20) |_| {
        const add_amount = fixture.random().intRangeAtMost(usize, 0, 100);
        for (0..add_amount) |_| {
            const val = fixture.random().intRangeAtMost(i32, -100, 100);
            try std_heap.push(fixture.allocator(), val);
            try fixture.push(val);
        }

        const remove_amount = fixture.random().intRangeAtMost(usize, 0, add_amount -| 1);

        for (0..remove_amount) |_| {
            const std_val = std_heap.pop();
            const sphtud_val = fixture.pop();

            try std.testing.expectEqual(std_val, sphtud_val);
            if (std_val == null) break;
        }

        const random_remove_amount = fixture.random().intRangeAtMost(usize, 0, std_heap.items.len -| 1);
        for (0..random_remove_amount) |_| {
            const sphtud_idx = fixture.random().intRangeAtMost(usize, 0, fixture.len() -| 1);
            const popped = fixture.popIdx(sphtud_idx);

            try checkHeapInvariant(fixture);

            var it = std_heap.iterator();
            var std_idx: usize = 0;
            while (it.next()) |val| {
                if (val == popped) {
                    _ = std_heap.popIndex(std_idx);
                    break;
                }
                std_idx += 1;
            }
        }
    }
}

fn checkHeapInvariant(fixture: anytype) !void {
    var buf: [1000]i32 = undefined;
    var n: usize = 0;

    var it = fixture.iter();
    while (it.next()) |v| {
        buf[n] = v.*;
        n += 1;
    }

    for (buf[0..n], 0..) |item, idx| {
        const parent_pos = TreePosition.fromIdx(idx).calcParent() orelse continue;
        try std.testing.expect(buf[parent_pos.idx] <= item);
    }
}

const LinearFixture = struct {
    rng_impl: std.Random.DefaultPrng,
    alloc_buf: [1 * 1024 * 1024]u8 = undefined,
    buf_alloc: sphtud.alloc.BufAllocator,
    heap_buf: [1000]i32,
    heap: BinaryHeapLinear(i32),

    pub fn initPinned(self: *LinearFixture) !void {
        self.* = .{
            .rng_impl = .init(0),
            .buf_alloc = sphtud.alloc.BufAllocator.init(&self.alloc_buf),
            .heap_buf = undefined,
            .heap = .init(&self.heap_buf),
        };
    }

    fn allocator(self: *LinearFixture) std.mem.Allocator {
        return self.buf_alloc.allocator();
    }

    fn random(self: *LinearFixture) std.Random {
        return self.rng_impl.random();
    }

    fn push(self: *LinearFixture, elem: i32) !void {
        try self.heap.push(HeapCtx, elem);
    }

    fn pop(self: *LinearFixture) ?i32 {
        return self.heap.pop(HeapCtx);
    }

    fn popIdx(self: *LinearFixture, idx: usize) ?i32 {
        return self.heap.popIdx(HeapCtx, idx);
    }

    fn len(self: *LinearFixture) usize {
        return self.heap.len();
    }

    fn iter(self: *LinearFixture) BinaryHeapLinear(i32).Iter {
        return self.heap.iter();
    }
};

const SegmentedFixture = struct {
    rng_impl: std.Random.DefaultPrng,
    alloc_buf: [1 * 1024 * 1024]u8 = undefined,
    buf_alloc: sphtud.alloc.BufAllocator,
    heap: BinaryHeapSegmented(i32),

    pub fn initPinned(self: *SegmentedFixture) !void {
        self.* = .{
            .rng_impl = .init(0),
            .buf_alloc = sphtud.alloc.BufAllocator.init(&self.alloc_buf),
            .heap = undefined,
        };
        self.heap = try .init(
            self.buf_alloc.allocator(),
            self.buf_alloc.expansion(),
            32,
            1000,
        );
    }

    fn allocator(self: *SegmentedFixture) std.mem.Allocator {
        return self.buf_alloc.allocator();
    }

    fn expansion(self: *SegmentedFixture) sphtud.util.ExpansionAlloc {
        return self.buf_alloc.expansion();
    }

    fn random(self: *SegmentedFixture) std.Random {
        return self.rng_impl.random();
    }

    fn push(self: *SegmentedFixture, elem: i32) !void {
        try self.heap.push(self.expansion(), HeapCtx, elem);
    }

    fn pop(self: *SegmentedFixture) ?i32 {
        return self.heap.pop(self.expansion(), HeapCtx);
    }

    fn popIdx(self: *SegmentedFixture, idx: usize) ?i32 {
        return self.heap.popIdx(self.expansion(), HeapCtx, idx);
    }

    fn len(self: *SegmentedFixture) usize {
        return self.heap.len();
    }

    fn iter(self: *SegmentedFixture) BinaryHeapSegmented(i32).Iter {
        return self.heap.iter();
    }
};

test "BinaryHeapLinear sanity" {
    var fixture: LinearFixture = undefined;
    try fixture.initPinned();
    try testSanity(&fixture);
}

test "BinaryHeapLinear random insertions and removals" {
    var fixture: LinearFixture = undefined;
    try fixture.initPinned();
    try testRandomInsertionsAndRemovals(&fixture);
}

test "BinaryHeapSegmented sanity" {
    var fixture: SegmentedFixture = undefined;
    try fixture.initPinned();
    try testSanity(&fixture);
}

test "BinaryHeapSegmented random insertions and removals" {
    var fixture: SegmentedFixture = undefined;
    try fixture.initPinned();
    try testRandomInsertionsAndRemovals(&fixture);
}

const TreePosition = struct {
    idx: usize,

    pub fn fromIdx(idx: usize) TreePosition {
        return .{ .idx = idx };
    }

    pub fn calcParent(self: TreePosition) ?TreePosition {
        if (self.idx == 0) return null;

        return .{ .idx = (self.idx - 1) / 2 };
    }

    pub fn calcFirstChild(self: TreePosition) TreePosition {
        return .{ .idx = self.idx * 2 + 1 };
    }
};

test "TreePosition parent" {
    {
        const x = TreePosition.fromIdx(0);
        try std.testing.expectEqual(null, x.calcParent());
    }

    {
        const x = TreePosition.fromIdx(1);
        try std.testing.expectEqual(TreePosition{ .idx = 0 }, x.calcParent());
    }

    {
        const x = TreePosition.fromIdx(2);
        try std.testing.expectEqual(TreePosition{ .idx = 0 }, x.calcParent());
    }

    {
        const x = TreePosition.fromIdx(3);
        try std.testing.expectEqual(TreePosition{ .idx = 1 }, x.calcParent());
    }

    {
        const x = TreePosition.fromIdx(4);
        try std.testing.expectEqual(TreePosition{ .idx = 1 }, x.calcParent());
    }

    {
        const x = TreePosition.fromIdx(5);
        try std.testing.expectEqual(TreePosition{ .idx = 2 }, x.calcParent());
    }

    {
        const x = TreePosition.fromIdx(6);
        try std.testing.expectEqual(TreePosition{ .idx = 2 }, x.calcParent());
    }
}

test "TreePosition child" {
    {
        const x = TreePosition.fromIdx(0);
        try std.testing.expectEqual(TreePosition{ .idx = 1 }, x.calcFirstChild());
    }

    {
        const x = TreePosition.fromIdx(1);
        try std.testing.expectEqual(TreePosition{ .idx = 3 }, x.calcFirstChild());
    }

    {
        const x = TreePosition.fromIdx(2);
        try std.testing.expectEqual(TreePosition{ .idx = 5 }, x.calcFirstChild());
    }

    {
        const x = TreePosition.fromIdx(3);
        try std.testing.expectEqual(TreePosition{ .idx = 7 }, x.calcFirstChild());
    }

    {
        const x = TreePosition.fromIdx(4);
        try std.testing.expectEqual(TreePosition{ .idx = 9 }, x.calcFirstChild());
    }

    {
        const x = TreePosition.fromIdx(5);
        try std.testing.expectEqual(TreePosition{ .idx = 11 }, x.calcFirstChild());
    }

    {
        const x = TreePosition.fromIdx(6);
        try std.testing.expectEqual(TreePosition{ .idx = 13 }, x.calcFirstChild());
    }
}
