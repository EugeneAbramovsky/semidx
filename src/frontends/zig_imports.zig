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
    pub fn replace(self: *Imports, unit: model.SourceUnitId, paths: []const []const u8) Allocator.Error!void {
        self.forget(unit);
        if (paths.len == 0) return;
        const slot = try self.reads.getOrPut(self.gpa, unit);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        for (paths) |path| {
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
            if (std.mem.indexOfScalar(model.SourceUnitId, entry.value_ptr.items, unit) != null) continue;
            try entry.value_ptr.append(self.gpa, unit);
            try slot.value_ptr.append(self.gpa, entry.key_ptr.*);
        }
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
