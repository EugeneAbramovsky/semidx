//! The allocator behind the server's index and snapshots.
//!
//! Every changed sync builds a new snapshot out of a few arrays of many
//! megabytes and then frees the previous one. The C allocator of macOS keeps
//! such freed blocks mapped and charges them to the process, so a server
//! holding 198 MB of live data reached 1.7 GB
//! ([evidence](../../docs/reports/017_adoption_baseline_and_priority_selection_progress.md#follow-up-where-the-memory-went)).
//! `std.heap.smp_allocator` maps large blocks directly and unmaps them on free.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

/// Replaces only the C allocator, and only on macOS, where the retention was
/// measured. The checking allocator of debug and safe builds stays in place.
pub fn choose(default: Allocator) Allocator {
    if (comptime builtin.os.tag != .macos or builtin.single_threaded) return default;
    return if (default.vtable == std.heap.c_allocator.vtable) std.heap.smp_allocator else default;
}

const testing = std.testing;

test "only the C allocator is replaced, and only on macOS" {
    const chosen = choose(std.heap.c_allocator);
    const expected = if (builtin.os.tag == .macos) std.heap.smp_allocator else std.heap.c_allocator;
    try testing.expectEqual(expected.vtable, chosen.vtable);
    try testing.expectEqual(testing.allocator.vtable, choose(testing.allocator).vtable);
}

/// `proc_pidinfo(PROC_PIDTASKINFO)`: the resident size is the second `u64` of
/// the 96-byte `proc_taskinfo`.
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: ?*anyopaque, size: c_int) c_int;
extern "c" fn getpid() c_int;

fn residentBytes() !u64 {
    var info: [12]u64 = undefined;
    const size: c_int = @sizeOf(@TypeOf(info));
    if (proc_pidinfo(getpid(), 4, 0, &info, size) != size) return error.ResidentSizeUnavailable;
    return info[1];
}

test "large blocks leave the process when they are freed" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    const gpa = choose(std.heap.c_allocator);
    const mib = 1024 * 1024;
    const before = try residentBytes();
    // Growing sizes, as with snapshots, so that no freed block fits the next
    // request exactly. In total 40 rounds touch 1,180 MiB.
    for (0..40) |round| {
        const block = try gpa.alloc(u8, (10 + round) * mib);
        defer gpa.free(block);
        @memset(block, 0xa5);
        std.mem.doNotOptimizeAway(block.ptr);
    }
    const after = try residentBytes();
    try testing.expect(after -| before < 64 * mib);
}
