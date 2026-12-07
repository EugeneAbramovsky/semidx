//! Exact-path reader hints for Zig imports that name no live unit
//! ([ADR 031](../../docs/adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
//! rule 4).
//!
//! An importer whose `@import("relative.zig")` names a path no live Zig unit
//! has declares no dependency, because there is no unit to depend on. It is
//! recorded here instead, under a key made of that exact normalized path. Every
//! live Zig unit exposes one aspect under the key of its own path, so `Upkeep`
//! sees a key change when a unit is added at, moved into, or removed from a
//! path, and reanalyzes exactly the importers recorded under it. An importer's
//! reads are replaced each time it is analyzed and dropped when it is removed.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const reader_hints = @import("reader_hints.zig");

const model = core.model;
const Graph = core.Graph;

pub const Aspect = reader_hints.Aspect;

/// The hint key of a root-relative Zig path.
pub fn pathKey(allocator: Allocator, path: []const u8) Allocator.Error![]u8 {
    return std.fmt.allocPrint(allocator, "zig\x00{s}", .{path});
}

/// What a live Zig unit exposes to importers: its own path. The descriptor is
/// empty because only presence at the path matters; a content edit changes
/// nothing here.
pub fn aspectsOf(graph: *Graph, unit: model.SourceUnitId, gpa: Allocator, out: *std.ArrayList(Aspect)) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .zig) return;
    const key = try pathKey(gpa, record.path);
    defer gpa.free(key);
    try reader_hints.addAspect(gpa, out, key, "");
}

pub const Imports = struct {
    gpa: Allocator,
    /// Importers by owned hint key.
    readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
    /// Each importer's keys, borrowed from `readers`.
    reads: std.AutoHashMapUnmanaged(model.SourceUnitId, std.ArrayList([]const u8)),

    pub fn init(gpa: Allocator) Imports {
        return .{ .gpa = gpa, .readers = .empty, .reads = .empty };
    }

    pub fn deinit(self: *Imports) void {
        var lists = self.readers.iterator();
        while (lists.next()) |entry| {
            entry.value_ptr.deinit(self.gpa);
            self.gpa.free(entry.key_ptr.*);
        }
        self.readers.deinit(self.gpa);
        var keys = self.reads.valueIterator();
        while (keys.next()) |list| list.deinit(self.gpa);
        self.reads.deinit(self.gpa);
        self.* = undefined;
    }

    /// Replaces what `unit` reads with `paths`, the root-relative Zig paths its
    /// imports name and no live Zig unit has.
    ///
    /// Each path is recorded in both directions or in neither: everything a
    /// path needs is allocated before either list changes, so an allocation
    /// failure leaves the reads recorded so far consistent, and `forget` and a
    /// later `replace` find exactly them.
    pub fn replace(self: *Imports, unit: model.SourceUnitId, paths: []const []const u8) Allocator.Error!void {
        self.forget(unit);
        if (paths.len == 0) return;
        const slot = try self.reads.getOrPut(self.gpa, unit);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        const keys = slot.value_ptr;
        // An empty list left by a failure below is harmless: `forget` removes
        // it, and nothing reads it.
        try keys.ensureUnusedCapacity(self.gpa, paths.len);
        for (paths) |path| try self.note(unit, keys, path);
    }

    /// Records one read in both directions, or changes nothing on failure.
    fn note(self: *Imports, unit: model.SourceUnitId, keys: *std.ArrayList([]const u8), path: []const u8) Allocator.Error!void {
        const key = try pathKey(self.gpa, path);
        const entry = self.readers.getOrPut(self.gpa, key) catch |err| {
            self.gpa.free(key);
            return err;
        };
        if (entry.found_existing) {
            self.gpa.free(key);
        } else {
            entry.value_ptr.* = .empty;
        }
        if (std.mem.indexOfScalar(model.SourceUnitId, entry.value_ptr.items, unit) != null) return;
        entry.value_ptr.ensureUnusedCapacity(self.gpa, 1) catch |err| {
            // A key this call created has no reader yet; take it back.
            if (entry.value_ptr.items.len == 0) {
                entry.value_ptr.deinit(self.gpa);
                const owned = entry.key_ptr.*;
                _ = self.readers.remove(owned);
                self.gpa.free(owned);
            }
            return err;
        };
        // Both appends now fit: `replace` reserved a slot in `keys` per path.
        entry.value_ptr.appendAssumeCapacity(unit);
        keys.appendAssumeCapacity(entry.key_ptr.*);
    }

    /// Drops every read of `unit`, freeing a key no importer reads any more.
    pub fn forget(self: *Imports, unit: model.SourceUnitId) void {
        var removed = self.reads.fetchRemove(unit) orelse return;
        defer removed.value.deinit(self.gpa);
        for (removed.value.items) |key| {
            const list = self.readers.getPtr(key) orelse continue;
            if (std.mem.indexOfScalar(model.SourceUnitId, list.items, unit)) |at| _ = list.swapRemove(at);
            if (list.items.len != 0) continue;
            list.deinit(self.gpa);
            const owned = self.readers.getKey(key).?;
            _ = self.readers.remove(key);
            self.gpa.free(owned);
        }
    }

    /// The importers recorded under a hint key.
    pub fn readersOf(self: *const Imports, key: []const u8) []const model.SourceUnitId {
        const list = self.readers.getPtr(key) orelse return &.{};
        return list.items;
    }
};

const testing = std.testing;

test "an importer's reads are replaced on reanalysis and dropped on removal" {
    var imports = Imports.init(testing.allocator);
    defer imports.deinit();
    const a: model.SourceUnitId = @fromBackingInt(1);
    const b: model.SourceUnitId = @fromBackingInt(2);

    try imports.replace(a, &.{ "x/one.zig", "x/two.zig" });
    try imports.replace(b, &.{"x/one.zig"});
    const one = try pathKey(testing.allocator, "x/one.zig");
    defer testing.allocator.free(one);
    const two = try pathKey(testing.allocator, "x/two.zig");
    defer testing.allocator.free(two);
    try testing.expectEqual(@as(usize, 2), imports.readersOf(one).len);
    try testing.expectEqual(@as(usize, 1), imports.readersOf(two).len);

    // Reanalysis reads only `two.zig` now.
    try imports.replace(a, &.{"x/two.zig"});
    try testing.expectEqualSlices(model.SourceUnitId, &.{b}, imports.readersOf(one));
    try testing.expectEqualSlices(model.SourceUnitId, &.{a}, imports.readersOf(two));

    // Removal drops every read, and an unread key goes with it.
    imports.forget(a);
    imports.forget(b);
    try testing.expectEqual(@as(usize, 0), imports.readersOf(one).len);
    try testing.expectEqual(@as(usize, 0), imports.readersOf(two).len);
    try testing.expectEqual(@as(u32, 0), imports.readers.count());
    try testing.expectEqual(@as(u32, 0), imports.reads.count());
}

/// Every reader recorded under a key has that key among its reads, every read
/// names a key that records the reader, and no key is left without readers.
fn expectConsistent(imports: *const Imports) !void {
    var lists = imports.readers.iterator();
    while (lists.next()) |entry| {
        try testing.expect(entry.value_ptr.items.len != 0);
        for (entry.value_ptr.items) |unit| {
            const keys = imports.reads.getPtr(unit) orelse return error.TestReaderWithoutReads;
            for (keys.items) |key| {
                if (key.ptr == entry.key_ptr.ptr) break;
            } else return error.TestReaderWithoutReverseRead;
        }
    }
    var reads = imports.reads.iterator();
    while (reads.next()) |entry| {
        for (entry.value_ptr.items) |key| {
            const readers = imports.readers.getPtr(key) orelse return error.TestReadWithoutKey;
            if (std.mem.indexOfScalar(model.SourceUnitId, readers.items, entry.key_ptr.*) == null) return error.TestReadWithoutReader;
        }
    }
}

test "a replace interrupted by an allocation failure stays consistent, and a retry and forget leave nothing behind" {
    const a: model.SourceUnitId = @fromBackingInt(1);
    const b: model.SourceUnitId = @fromBackingInt(2);
    const paths = [_][]const u8{ "x/one.zig", "x/two.zig", "x/three.zig" };
    var induced: usize = 0;
    for ([_]bool{ false, true }) |on_resize| {
        var index: usize = 0;
        while (true) : (index += 1) {
            var failing = std.testing.FailingAllocator.init(
                testing.allocator,
                if (on_resize) .{ .resize_fail_index = index } else .{ .fail_index = index },
            );
            var imports = Imports.init(failing.allocator());
            defer imports.deinit();

            // `b` shares a key with `a`, so a failure can land on a new key or
            // on one another importer already reads.
            const outcome = if (imports.replace(b, paths[0..1])) |_| imports.replace(a, &paths) else |err| err;
            if (!failing.has_induced_failure) {
                try outcome;
                break;
            }
            induced += 1;
            try testing.expectError(error.OutOfMemory, outcome);
            try expectConsistent(&imports);

            // With failures switched off the retry records every read;
            // forgetting both importers then empties both maps.
            failing.fail_index = std.math.maxInt(usize);
            failing.resize_fail_index = std.math.maxInt(usize);
            try imports.replace(b, paths[0..1]);
            try imports.replace(a, &paths);
            try expectConsistent(&imports);
            const one = try pathKey(testing.allocator, "x/one.zig");
            defer testing.allocator.free(one);
            try testing.expectEqual(@as(usize, 2), imports.readersOf(one).len);
            imports.forget(a);
            imports.forget(b);
            try testing.expectEqual(@as(u32, 0), imports.readers.count());
            try testing.expectEqual(@as(u32, 0), imports.reads.count());
        }
    }
    try testing.expect(induced > 4);
}
