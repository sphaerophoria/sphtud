const std = @import("std");

pub const BitSetLinear = struct {
    words: []u64,

    const word_bits = @bitSizeOf(u64);

    pub fn wordsNeeded(num_bits: usize) usize {
        return (num_bits + word_bits - 1) / word_bits;
    }

    pub fn bitLen(self: BitSetLinear) usize {
        return self.words.len * word_bits;
    }

    pub fn Buffers(comptime num_bits: usize) type {
        return struct {
            words: [wordsNeeded(num_bits)]u64,

            pub fn makeFull(self: *@This()) BitSetLinear {
                return .initFull(&self.words);
            }

            pub fn makeEmpty(self: *@This()) BitSetLinear {
                return .initEmpty(&self.words);
            }
        };
    }

    pub fn initFull(words: []u64) BitSetLinear {
        @memset(words, ~@as(u64, 0));
        return .{ .words = words };
    }

    pub fn initEmpty(words: []u64) BitSetLinear {
        @memset(words, 0);
        return .{ .words = words };
    }

    const BitPosition = struct { word_idx: usize, mask: u64 };

    fn bitPosition(idx: usize) BitPosition {
        const bit_idx: u6 = @intCast(idx % word_bits);
        return .{
            .word_idx = idx / word_bits,
            .mask = @as(u64, 1) << bit_idx,
        };
    }

    pub fn isSet(self: BitSetLinear, idx: usize) bool {
        const pos = bitPosition(idx);
        return self.words[pos.word_idx] & pos.mask != 0;
    }

    pub fn set(self: *BitSetLinear, idx: usize) void {
        self.setValue(idx, true);
    }

    pub fn unset(self: *BitSetLinear, idx: usize) void {
        self.setValue(idx, false);
    }

    pub fn setValue(self: *BitSetLinear, idx: usize, value: bool) void {
        const pos = bitPosition(idx);
        if (value) {
            self.words[pos.word_idx] |= pos.mask;
        } else {
            self.words[pos.word_idx] &= ~pos.mask;
        }
    }

    pub fn count(self: BitSetLinear) usize {
        var total: usize = 0;
        for (self.words) |w| total += @popCount(w);
        return total;
    }

    // Index of the first set bit, if any. Does not clear it; pair with
    // `unset` for an acquire-style operation (see ObjectPoolLinear.acquire).
    pub fn findFirstSet(self: BitSetLinear) ?usize {
        for (self.words, 0..) |w, word_idx| {
            if (w == 0) continue;
            const bit_idx: u6 = @intCast(@ctz(w));
            return word_idx * word_bits + bit_idx;
        }
        return null;
    }

    // Clears every bit at or beyond `bit_len`. For callers like
    // `ObjectPoolLinear` that scan for the first *set* bit via `findFirstSet`:
    // without this, padding bits past the caller's real element count
    // could be scanned into and handed back as a valid (but out-of-range)
    // index.
    pub fn clearTrailingBits(self: *BitSetLinear, bit_len: usize) void {
        const total_bits = self.bitLen();
        std.debug.assert(bit_len <= total_bits);
        if (bit_len == total_bits) return;

        const pos = bitPosition(bit_len);
        self.words[pos.word_idx] &= pos.mask - 1;
        for (self.words[pos.word_idx + 1 ..]) |*w| w.* = 0;
    }

    pub const IteratorOptions = struct {
        kind: enum { set, unset } = .set,
    };

    pub fn Iterator(comptime options: IteratorOptions) type {
        return struct {
            bitset: *const BitSetLinear,
            idx: usize = 0,

            pub fn next(self: *@This()) ?usize {
                const total_bits = self.bitset.bitLen();
                while (self.idx < total_bits) {
                    const idx = self.idx;
                    self.idx += 1;

                    if (self.bitset.isSet(idx) == (options.kind == .set)) return idx;
                }
                return null;
            }
        };
    }

    // Walks every bit across the bitset's full word capacity (not bounded
    // by any caller-tracked element count); see `clearTrailingBits` if
    // padding bits past a real element count need to be excluded first.
    pub fn iterator(self: *const BitSetLinear, comptime options: IteratorOptions) Iterator(options) {
        return .{ .bitset = self };
    }
};

const testing = std.testing;

test "BitSetLinear Buffers full/empty" {
    var full_buf: BitSetLinear.Buffers(10) = undefined;
    var full = full_buf.makeFull();
    for (0..10) |i| try testing.expect(full.isSet(i));

    var empty_buf: BitSetLinear.Buffers(10) = undefined;
    var empty = empty_buf.makeEmpty();
    for (0..10) |i| try testing.expect(!empty.isSet(i));
}

test "BitSetLinear set/unset/setValue" {
    var buf: BitSetLinear.Buffers(70) = undefined;
    var bs = buf.makeEmpty();

    bs.set(0);
    bs.set(63);
    bs.set(64);
    bs.set(69);
    try testing.expect(bs.isSet(0));
    try testing.expect(bs.isSet(63));
    try testing.expect(bs.isSet(64));
    try testing.expect(bs.isSet(69));
    try testing.expect(!bs.isSet(1));
    try testing.expect(!bs.isSet(65));

    bs.unset(64);
    try testing.expect(!bs.isSet(64));

    bs.setValue(1, true);
    try testing.expect(bs.isSet(1));
    bs.setValue(1, false);
    try testing.expect(!bs.isSet(1));
}

test "BitSetLinear count" {
    var buf: BitSetLinear.Buffers(70) = undefined;
    var bs = buf.makeEmpty();
    try testing.expectEqual(0, bs.count());

    bs.set(0);
    bs.set(63);
    bs.set(64);
    bs.set(69);
    try testing.expectEqual(4, bs.count());
}

test "BitSetLinear findFirstSet" {
    var buf: BitSetLinear.Buffers(70) = undefined;
    var bs = buf.makeEmpty();
    try testing.expectEqual(null, bs.findFirstSet());

    bs.set(65);
    try testing.expectEqual(65, bs.findFirstSet());

    bs.set(3);
    try testing.expectEqual(3, bs.findFirstSet());
}

test "BitSetLinear clearTrailingBits" {
    var buf: BitSetLinear.Buffers(70) = undefined;
    var bs = buf.makeFull();

    bs.clearTrailingBits(66);

    for (0..66) |i| try testing.expect(bs.isSet(i));
    for (66..128) |i| try testing.expect(!bs.isSet(i));
}

test "BitSetLinear clearTrailingBits word boundary" {
    var buf: BitSetLinear.Buffers(128) = undefined;
    var bs = buf.makeFull();

    bs.clearTrailingBits(64);

    for (0..64) |i| try testing.expect(bs.isSet(i));
    for (64..128) |i| try testing.expect(!bs.isSet(i));
}

test "BitSetLinear iterator" {
    var buf: BitSetLinear.Buffers(70) = undefined;
    var bs = buf.makeEmpty();
    bs.set(2);
    bs.set(5);
    bs.set(64);

    var set_seen: std.ArrayList(usize) = .empty;
    defer set_seen.deinit(testing.allocator);

    var it = bs.iterator(.{ .kind = .set });
    while (it.next()) |idx| try set_seen.append(testing.allocator, idx);
    try testing.expectEqualSlices(usize, &.{ 2, 5, 64 }, set_seen.items);

    var unset_count: usize = 0;
    var unset_it = bs.iterator(.{ .kind = .unset });
    while (unset_it.next()) |_| unset_count += 1;
    try testing.expectEqual(128 - 3, unset_count);
}
