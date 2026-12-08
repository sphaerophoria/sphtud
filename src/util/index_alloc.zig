const std = @import("std");

// Note: We get a real performance improvement from knowing the outer array size at comptime
pub fn IndexAlloc(comptime num_levels: usize) type {
    // 8 u64s is one cache line which is an ideal decimation size, but it's way
    // easier to test with smaller batches
    return IndexAllocImpl(num_levels, 8);
}

fn IndexAllocImpl(comptime num_levels: usize, comptime batch_size: usize) type {
    const Batch = [batch_size]u64;
    const batch_size_bits = batch_size * 64;

    return struct {
        levels: [num_levels][]Batch,
        num_elems: usize,

        const Self = @This();

        pub fn Buffers(comptime num_elems: usize) type {
            return [batchBufSize(num_elems)]Batch;
        }

        pub fn initAlloc(allocator: std.mem.Allocator, size: usize) !Self {
            const buf = try allocator.alloc(Batch, batchBufSize(size));
            return initBuffers(size, buf);
        }

        pub fn initAllocFull(allocator: std.mem.Allocator, size: usize) !Self {
            const buf = try allocator.alloc(Batch, batchBufSize(size));
            return initBuffersFull(size, buf);
        }

        pub fn initBuffers(size: usize, buf: []Batch) Self {
            return initBuffersImpl(size, buf, 0);
        }

        pub fn initBuffersFull(size: usize, buf: []Batch) Self {
            return initBuffersImpl(size, buf, std.math.maxInt(u64));
        }

        fn initBuffersImpl(size: usize, buf: []Batch, fill: u64) Self {
            const sizes = levelSizes(size);
            const empty_batch: Batch = @splat(fill);

            @memset(buf, empty_batch);

            var levels: [num_levels][]Batch = undefined;
            var start: usize = 0;
            for (sizes, 0..) |batch_count, i| {
                levels[i] = buf[start .. start + batch_count];
                start += batch_count;
            }
            std.debug.assert(buf.len == start);

            const self = Self{ .levels = levels, .num_elems = size };

            // A level's last batch may have bits that don't correspond to a
            // real child (because its child count isn't an exact multiple of
            // batch_size_bits). Mark those phantom bits allocated up front so
            // scanning never descends into/returns a non-existent child, and
            // so a truly full allocator reports error.OutOfMemory instead of
            // reading out of bounds.
            //
            // Note: each level's overflow is independent of the others' -
            // e.g. the bottom and middle levels can be exactly aligned while
            // the top level still has phantom bits (or vice versa) - so this
            // has to be computed and marked per level, not just at the
            // bottom with cascading.
            for (0..num_levels) |level| {
                const real_children = if (level == num_levels - 1) size else sizes[level + 1];
                const capacity = sizes[level] * batch_size_bits;

                var idx = real_children;
                while (idx < capacity) : (idx += 1) {
                    const bidx = BatchIdx(batch_size).calc(idx);
                    self.levels[level][bidx.outer][bidx.inner] |= @as(u64, 1) << bidx.offs;
                }
            }

            return self;
        }

        pub fn markAllocated(self: Self, in_idx: usize) void {
            var bidx = BatchIdx(batch_size).calc(in_idx);
            var level: usize = self.levels.len - 1;

            while (true) {
                // FIXME: This feels like the abstraction is wrong
                self.levels[level][bidx.outer][bidx.inner] |= @as(u64, 1) << bidx.offs;

                const batch_is_fully_allocated = blk: for (self.levels[level][bidx.outer]) |v| {
                    if (v != std.math.maxInt(u64)) {
                        break :blk false;
                    }
                } else true;

                if (!batch_is_fully_allocated or level == 0) break;

                level -= 1;
                bidx = BatchIdx(batch_size).calc(bidx.outer);
            }
        }

        pub fn alloc(self: Self) !usize {
            var idx: usize = scanFreeIdx(self.levels[0]) orelse return error.OutOfMemory;
            // FIXME: Maybe we are double doing some math, but fuck it idc
            inline for (1..self.levels.len) |level| {
                idx = idx * batch_size_bits + (scanBatchFreeIdx(&self.levels[level][idx]) orelse unreachable);
            }
            self.markAllocated(idx);
            return idx;
        }

        pub fn freeIdx(self: Self, item_idx: usize) void {
            var idx = BatchIdx(batch_size).calc(item_idx);
            var level: usize = self.levels.len - 1;

            while (true) {
                self.levels[level][idx.outer][idx.inner] &= ~(@as(u64, 1) << idx.offs);
                if (level == 0) break;

                level -= 1;
                idx = BatchIdx(batch_size).calc(idx.outer);
            }
        }

        pub const Iter = struct {
            level: []Batch,
            style: IterStyle,
            size: usize,
            idx: usize,

            pub fn next(self: *Iter) ?usize {
                while (true) {
                    if (self.idx >= self.size) return null;

                    const bidx = BatchIdx(batch_size).calc(self.idx);
                    defer self.idx += 1;

                    const allocated: u1 = @truncate(self.level[bidx.outer][bidx.inner] >> bidx.offs);
                    if (allocated == @intFromEnum(self.style)) {
                        return self.idx;
                    }
                }
            }
        };

        const IterStyle = enum(u1) {
            available = 0,
            allocated = 1,
        };

        pub fn iter(self: *Self, style: IterStyle) Iter {
            return .{
                .level = self.levels[num_levels - 1],
                .style = style,
                .size = self.num_elems,
                .idx = 0,
            };
        }

        fn levelSizes(size: usize) [num_levels]usize {
            var level_size = size;
            var sizes: [num_levels]usize = undefined;
            for (0..num_levels) |i| {
                level_size = (level_size + batch_size_bits - 1) / batch_size_bits;
                sizes[num_levels - 1 - i] = level_size;
            }
            return sizes;
        }

        fn batchBufSize(size: usize) usize {
            const sizes = levelSizes(size);
            var total: usize = 0;
            for (sizes) |s| total += s;
            return total;
        }

        fn scanFreeIdx(elems: []Batch) ?usize {
            for (elems, 0..) |*batch, batch_idx| {
                if (scanBatchFreeIdx(batch)) |batch_offs| return batch_idx * batch_size_bits + batch_offs;
            }

            return null;
        }
    };
}

fn BatchIdx(comptime batch_size: usize) type {
    const batch_size_bits = batch_size * 64;
    return struct {
        outer: usize,
        inner: usize,
        offs: u6,

        fn calc(idx: usize) @This() {
            const outer = idx / batch_size_bits; // -> 1
            const inner = (idx % batch_size_bits) / 64; // 2 ;
            const offs: u6 = @intCast(idx % 64);

            return .{
                .outer = outer,
                .inner = inner,
                .offs = offs,
            };
        }
    };
}

fn scanBatchFreeIdx(batch: []const u64) ?usize {
    for (batch, 0..) |v, sub_idx| {
        // FIXME double check that this is necessary
        if (v == std.math.maxInt(u64)) continue;

        // FIXME kinda implies that we should invert our representation
        // (look into what this compiles to)
        const offs = @ctz(~v);

        return sub_idx * 64 + offs;
    }

    return null;
}

//test "TMP worst case timing" {
//    var io = std.Io.Threaded.init_single_threaded;
//
//    {
//        // Page allocator with 128G of ram and 4k pages
//        const num_items = 128 * 1024 * 1024 * 1024 / 4096;
//        var bufs: IndexAlloc(3).Buffers(num_items) = undefined;
//        const pa = IndexAlloc(3).initBuffers(num_items, &bufs);
//
//        const last_page = 128 * 1024 * 1024 * 1024 / 4096 - 1;
//        for (0..last_page) |idx| {
//            pa.markAllocated(idx);
//        }
//
//        const start = std.Io.Clock.Timestamp.now(io.io(), .boot);
//        const page_idx = try pa.alloc();
//        const end = std.Io.Clock.Timestamp.now(io.io(), .boot);
//        std.debug.print("{d} {f}\n", .{page_idx, start.durationTo(end).raw});
//
//    }
//}

test "batch idx calculation" {
    // 512 + 64 * 2  + 5
    // outer idx 1
    // inner idx 2
    // offs 5

    // second batch (idx 1)
    // 3rd u64 in that batch (idx 2)
    // 6th bit in that u64 (idx 5)
    const idx = BatchIdx(8).calc(512 + 64 * 2 + 5);
    try std.testing.expectEqual(1, idx.outer);
    try std.testing.expectEqual(2, idx.inner);
    try std.testing.expectEqual(5, idx.offs);
}

test "single level alloc/free" {
    const Alloc = IndexAllocImpl(1, 1);
    var bufs: Alloc.Buffers(10) = undefined;
    const ia = Alloc.initBuffers(10, &bufs);

    try std.testing.expectEqual(0, try ia.alloc());
    try std.testing.expectEqual(1, try ia.alloc());
    try std.testing.expectEqual(2, try ia.alloc());

    ia.freeIdx(1);
    try std.testing.expectEqual(1, try ia.alloc());
    try std.testing.expectEqual(3, try ia.alloc());
}

test "iter yields allocated and available indices, ignoring phantom bits past num_elems" {
    // batch_size 1 => 64 bits/batch; size 5 leaves phantom bits 5-63 marked
    // allocated by initBuffers, which iter must not surface since it bounds
    // itself by num_elems rather than batch capacity
    const Alloc = IndexAllocImpl(1, 1);
    var bufs: Alloc.Buffers(5) = undefined;
    var ia = Alloc.initBuffers(5, &bufs);

    ia.markAllocated(1);
    ia.markAllocated(3);

    var allocated: std.ArrayList(usize) = .empty;
    defer allocated.deinit(std.testing.allocator);
    var allocated_it = ia.iter(.allocated);
    while (allocated_it.next()) |idx| try allocated.append(std.testing.allocator, idx);
    try std.testing.expectEqualSlices(usize, &.{ 1, 3 }, allocated.items);

    var available: std.ArrayList(usize) = .empty;
    defer available.deinit(std.testing.allocator);
    var available_it = ia.iter(.available);
    while (available_it.next()) |idx| try available.append(std.testing.allocator, idx);
    try std.testing.expectEqualSlices(usize, &.{ 0, 2, 4 }, available.items);
}

test "two level alloc propagates fully allocated batches up" {
    // batch_size 1 => 64 bits/batch; 4096 = 64 * 64 means the bottom level
    // has exactly 64 batches and the top level has exactly 64 real
    // children, so there are no overflow/phantom bits anywhere
    const Alloc = IndexAllocImpl(2, 1);
    var bufs: Alloc.Buffers(4096) = undefined;
    const ia = Alloc.initBuffers(4096, &bufs);

    for (0..64) |idx| {
        ia.markAllocated(idx);
    }

    // Bottom batch 0 (indices 0-63) is fully allocated
    try std.testing.expectEqual(std.math.maxInt(u64), ia.levels[1][0][0]);
    // Bottom batch 1 (indices 64-127) is untouched
    try std.testing.expectEqual(0, ia.levels[1][1][0]);
    // Top level bit 0 set because bottom batch 0 is now full
    try std.testing.expectEqual(1, ia.levels[0][0][0]);

    // Next allocation must skip batch 0 entirely and land in batch 1
    try std.testing.expectEqual(64, try ia.alloc());

    ia.freeIdx(0);
    // Freeing a page un-fills the bottom batch, which must also clear the
    // top-level bit that claimed the whole batch was full
    try std.testing.expectEqual(0, ia.levels[0][0][0]);
    try std.testing.expectEqual(0, try ia.alloc());
}

test "three level alloc cascades to top and detects exhaustion" {
    // batch_size 1 => 64 bits/batch; 4096 = 64 * 64 means the bottom and
    // middle levels are exactly saturated, but the top level only has one
    // real child (the single middle batch) out of 64 possible bits - the
    // remaining 63 are phantom/overflow bits that initBuffers must mark
    // allocated up front
    const Alloc = IndexAllocImpl(3, 1);
    var bufs: Alloc.Buffers(4096) = undefined;
    const ia = Alloc.initBuffers(4096, &bufs);

    // Phantom bits 1-63 of the top level's only batch are pre-allocated
    try std.testing.expectEqual(~@as(u64, 1), ia.levels[0][0][0]);

    for (0..4096) |idx| {
        ia.markAllocated(idx);
    }

    // All 64 bottom batches are full
    for (ia.levels[2]) |batch| {
        try std.testing.expectEqual(std.math.maxInt(u64), batch[0]);
    }
    // The single middle batch has all 64 of its bits set (one per bottom batch)
    try std.testing.expectEqual(std.math.maxInt(u64), ia.levels[1][0][0]);
    // Top level's real bit (0) is now set too, on top of the phantom bits
    try std.testing.expectEqual(std.math.maxInt(u64), ia.levels[0][0][0]);

    try std.testing.expectError(error.OutOfMemory, ia.alloc());

    ia.freeIdx(0);
    // The real bit clears, but the phantom bits stay allocated forever
    try std.testing.expectEqual(~@as(u64, 1), ia.levels[0][0][0]);
    // Only bottom batch 0's bit clears in the middle level; the other 63
    // bottom batches are still fully allocated
    try std.testing.expectEqual(~@as(u64, 1), ia.levels[1][0][0]);
    try std.testing.expectEqual(0, try ia.alloc());
}
