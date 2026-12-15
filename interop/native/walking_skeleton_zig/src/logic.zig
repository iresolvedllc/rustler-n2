const std = @import("std");

pub const AddResult = union(enum) {
    value: i64,
    overflow,
};

pub fn checkedAdd(a: i64, b: i64) AddResult {
    const result = @addWithOverflow(a, b);
    if (result[1] != 0) return .overflow;
    return .{ .value = result[0] };
}

test "checkedAdd reports in-range results" {
    try std.testing.expectEqual(AddResult{ .value = 42 }, checkedAdd(20, 22));
    try std.testing.expectEqual(AddResult{ .value = 0 }, checkedAdd(std.math.maxInt(i64), std.math.minInt(i64) + 1));
    try std.testing.expectEqual(AddResult{ .value = std.math.maxInt(i64) }, checkedAdd(std.math.maxInt(i64), 0));
    try std.testing.expectEqual(AddResult{ .value = std.math.minInt(i64) }, checkedAdd(std.math.minInt(i64), 0));
}

test "checkedAdd reports both overflow directions without wrapping" {
    try std.testing.expectEqual(AddResult.overflow, checkedAdd(std.math.maxInt(i64), 1));
    try std.testing.expectEqual(AddResult.overflow, checkedAdd(std.math.minInt(i64), -1));
    try std.testing.expectEqual(AddResult.overflow, checkedAdd(std.math.maxInt(i64), std.math.maxInt(i64)));
    try std.testing.expectEqual(AddResult.overflow, checkedAdd(std.math.minInt(i64), std.math.minInt(i64)));
}
