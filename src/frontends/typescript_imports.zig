//! Exact-path reader hints and working-copy sibling/gap observations for
//! TypeScript relative ES imports
//! ([ADR 032](../../docs/adr/032_add_minimal_typescript_frontend.md) rules 2
//! and 4).
//!
//! A TypeScript relative specifier (`./foo`, `./foo.js`, `./foo.ts`) tests a
//! fixed set of normalized root-relative candidate unit paths and unindexed
//! `.js` / `.jsx` / `.d.ts` sibling paths. Every importer records all paths its
//! relative imports probe under `ts\x00<path>` keys, and every live TypeScript
//! unit exposes one aspect under `ts\x00<own_path>`. Consequently:
//! - adding, moving, or deleting a candidate `.ts` / `.tsx` unit wakes only the
//!   importers that probed that exact path (turning a missing import into a
//!   fact, or turning a unique extensionless import into
//!   `ambiguous_relative_module` when a second candidate appears);
//! - adding or removing an unindexed `.js`, `.jsx`, or `.d.ts` sibling on disk
//!   wakes only the importers that probed that exact sibling path;
//! - a `package.json` in the directory an extensionless specifier may name is
//!   tracked the same way, because its `main` or `types` can redirect the
//!   import past the index module; and
//! - scan gaps (omitted directories, scan diagnostics, or an exhausted unit
//!   budget) prevent false uniqueness across unseen files and wake affected
//!   importers when cleared.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const reader_hints = @import("reader_hints.zig");

const model = core.model;
const Graph = core.Graph;

pub const Aspect = reader_hints.Aspect;

/// The hint key of a root-relative TypeScript candidate or sibling path.
pub fn pathKey(allocator: Allocator, path: []const u8) Allocator.Error![]u8 {
    return std.fmt.allocPrint(allocator, "ts\x00{s}", .{path});
}

const key_prefix = "ts\x00";

fn pathFromKey(key: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, key, key_prefix)) return null;
    return key[key_prefix.len..];
}

fn pathCoveredByGap(candidate_path: []const u8, gap_path: []const u8) bool {
    if (gap_path.len == 0) return true;
    if (std.mem.eql(u8, candidate_path, gap_path)) return true;
    return candidate_path.len > gap_path.len and
        std.mem.startsWith(u8, candidate_path, gap_path) and
        candidate_path[gap_path.len] == '/';
}

/// What a live TypeScript unit exposes to importers: its own root-relative
/// path. Content edits propagate via explicit `DraftDependency` declarations on
/// resolved providers; presence/absence at candidate paths propagates here.
pub fn aspectsOf(graph: *Graph, unit: model.SourceUnitId, gpa: Allocator, out: *std.ArrayList(Aspect)) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .typescript) return;
    const key = try pathKey(gpa, record.path);
    defer gpa.free(key);
    try reader_hints.addAspect(gpa, out, key, "");
}

pub const Imports = struct {
    gpa: Allocator,
    /// Importers by owned hint key (`ts\x00<path>`).
    readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),
    /// Each importer's keys, borrowed from `readers`.
    reads: std.AutoHashMapUnmanaged(model.SourceUnitId, std.ArrayList([]const u8)),
    /// Owned root-relative paths of `.js`, `.jsx`, `.d.ts`, and `package.json`
    /// files observed by the latest scan.
    siblings: std.StringHashMapUnmanaged(void),
    /// Owned root-relative paths of omitted directories and scan diagnostics
    /// from the latest scan.
    gaps: std.StringHashMapUnmanaged(void),
    /// Whether the latest scan hit its unit budget (`max_units`).
    units_exhausted: bool = false,

    pub fn init(gpa: Allocator) Imports {
        return .{
            .gpa = gpa,
            .readers = .empty,
            .reads = .empty,
            .siblings = .empty,
            .gaps = .empty,
            .units_exhausted = false,
        };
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

        freeOwnedSet(self.gpa, &self.siblings);
        freeOwnedSet(self.gpa, &self.gaps);
        self.* = undefined;
    }

    fn freeOwnedSet(gpa: Allocator, set: *std.StringHashMapUnmanaged(void)) void {
        var it = set.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        set.deinit(gpa);
    }

    pub fn hasSibling(self: *const Imports, path: []const u8) bool {
        return self.siblings.contains(path);
    }

    /// Returns a blocking scan-gap path if `candidate_path` equals or lies
    /// below an omitted directory or scan diagnostic path.
    pub fn blockingGap(self: *const Imports, candidate_path: []const u8) ?[]const u8 {
        var best: ?[]const u8 = null;
        var it = self.gaps.keyIterator();
        while (it.next()) |gap_ptr| {
            const gap = gap_ptr.*;
            if (!pathCoveredByGap(candidate_path, gap)) continue;
            if (best == null or std.mem.lessThan(u8, gap, best.?)) best = gap;
        }
        return best;
    }

    /// Replaces the scan-observed non-unit siblings, omitted/diagnostic gap
    /// paths, and `units_exhausted` flag, appending owned `ts\x00<path>` hint
    /// keys to `changed_keys` for every change that can alter an importer's
    /// resolution.
    pub fn updateScanObservations(
        self: *Imports,
        next_siblings: []const []const u8,
        omitted_directories: []const []const u8,
        diagnostic_paths: []const []const u8,
        next_exhausted: bool,
        changed_keys: *std.ArrayList([]u8),
    ) Allocator.Error!void {
        var new_siblings = try buildOwnedSet(self.gpa, &.{next_siblings});
        errdefer freeOwnedSet(self.gpa, &new_siblings);

        var new_gaps = try buildOwnedSet(self.gpa, &.{ omitted_directories, diagnostic_paths });
        errdefer freeOwnedSet(self.gpa, &new_gaps);

        if (self.units_exhausted != next_exhausted) {
            var r_it = self.readers.keyIterator();
            while (r_it.next()) |k_ptr| {
                try appendUniqueKey(self.gpa, changed_keys, k_ptr.*);
            }
        } else {
            // Diff siblings: exact path keys.
            var old_sib = self.siblings.keyIterator();
            while (old_sib.next()) |k_ptr| {
                if (!new_siblings.contains(k_ptr.*)) {
                    const key = try pathKey(self.gpa, k_ptr.*);
                    errdefer self.gpa.free(key);
                    try appendOwnedUniqueKey(self.gpa, changed_keys, key);
                }
            }
            var added_sib = new_siblings.keyIterator();
            while (added_sib.next()) |k_ptr| {
                if (!self.siblings.contains(k_ptr.*)) {
                    const key = try pathKey(self.gpa, k_ptr.*);
                    errdefer self.gpa.free(key);
                    try appendOwnedUniqueKey(self.gpa, changed_keys, key);
                }
            }

            // Diff scan gaps against active reader keys.
            var old_gap = self.gaps.keyIterator();
            while (old_gap.next()) |g_ptr| {
                if (!new_gaps.contains(g_ptr.*)) {
                    try self.collectReaderKeysUnderGap(g_ptr.*, changed_keys);
                }
            }
            var added_gap = new_gaps.keyIterator();
            while (added_gap.next()) |g_ptr| {
                if (!self.gaps.contains(g_ptr.*)) {
                    try self.collectReaderKeysUnderGap(g_ptr.*, changed_keys);
                }
            }
        }

        freeOwnedSet(self.gpa, &self.siblings);
        self.siblings = new_siblings;
        freeOwnedSet(self.gpa, &self.gaps);
        self.gaps = new_gaps;
        self.units_exhausted = next_exhausted;
    }

    fn collectReaderKeysUnderGap(
        self: *const Imports,
        gap: []const u8,
        changed_keys: *std.ArrayList([]u8),
    ) Allocator.Error!void {
        var r_it = self.readers.keyIterator();
        while (r_it.next()) |k_ptr| {
            const cand = pathFromKey(k_ptr.*) orelse continue;
            if (pathCoveredByGap(cand, gap)) {
                try appendUniqueKey(self.gpa, changed_keys, k_ptr.*);
            }
        }
    }

    fn buildOwnedSet(gpa: Allocator, slices: []const []const []const u8) Allocator.Error!std.StringHashMapUnmanaged(void) {
        var set: std.StringHashMapUnmanaged(void) = .empty;
        errdefer freeOwnedSet(gpa, &set);
        for (slices) |slice| {
            for (slice) |item| {
                if (set.contains(item)) continue;
                const owned = try gpa.dupe(u8, item);
                set.put(gpa, owned, {}) catch |err| {
                    gpa.free(owned);
                    return err;
                };
            }
        }
        return set;
    }

    fn appendUniqueKey(gpa: Allocator, list: *std.ArrayList([]u8), key: []const u8) Allocator.Error!void {
        for (list.items) |existing| {
            if (std.mem.eql(u8, existing, key)) return;
        }
        const duped = try gpa.dupe(u8, key);
        list.append(gpa, duped) catch |err| {
            gpa.free(duped);
            return err;
        };
    }

    fn appendOwnedUniqueKey(gpa: Allocator, list: *std.ArrayList([]u8), owned_key: []u8) Allocator.Error!void {
        for (list.items) |existing| {
            if (std.mem.eql(u8, existing, owned_key)) {
                gpa.free(owned_key);
                return;
            }
        }
        try list.append(gpa, owned_key);
    }

    /// Replaces what `unit` reads with `paths`, the root-relative candidate and
    /// sibling paths its relative imports probe.
    pub fn replace(self: *Imports, unit: model.SourceUnitId, paths: []const []const u8) Allocator.Error!void {
        self.forget(unit);
        if (paths.len == 0) return;
        const slot = try self.reads.getOrPut(self.gpa, unit);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        const keys = slot.value_ptr;
        try keys.ensureUnusedCapacity(self.gpa, paths.len);
        for (paths) |path| try self.note(unit, keys, path);
    }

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
            if (entry.value_ptr.items.len == 0) {
                entry.value_ptr.deinit(self.gpa);
                const owned = entry.key_ptr.*;
                _ = self.readers.remove(owned);
                self.gpa.free(owned);
            }
            return err;
        };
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

test "TypeScript reader hints replace on reanalysis, drop on removal, and diff siblings and gaps" {
    var imports = Imports.init(testing.allocator);
    defer imports.deinit();
    const a: model.SourceUnitId = @fromBackingInt(1);
    const b: model.SourceUnitId = @fromBackingInt(2);

    try imports.replace(a, &.{ "lib/db.ts", "lib/db.js", "lib/db/index.ts" });
    try imports.replace(b, &.{"lib/db.ts"});

    const db_ts = try pathKey(testing.allocator, "lib/db.ts");
    defer testing.allocator.free(db_ts);
    const db_js = try pathKey(testing.allocator, "lib/db.js");
    defer testing.allocator.free(db_js);

    try testing.expectEqual(@as(usize, 2), imports.readersOf(db_ts).len);
    try testing.expectEqual(@as(usize, 1), imports.readersOf(db_js).len);

    var changed: std.ArrayList([]u8) = .empty;
    defer {
        for (changed.items) |k| testing.allocator.free(k);
        changed.deinit(testing.allocator);
    }

    try imports.updateScanObservations(&.{"lib/db.js"}, &.{"lib/db"}, &.{}, false, &changed);
    try testing.expect(imports.hasSibling("lib/db.js"));
    try testing.expectEqualStrings("lib/db", imports.blockingGap("lib/db/index.ts").?);
    try testing.expect(changed.items.len >= 2);

    for (changed.items) |k| testing.allocator.free(k);
    changed.clearRetainingCapacity();

    // Unchanged observations emit no changed keys.
    try imports.updateScanObservations(&.{"lib/db.js"}, &.{"lib/db"}, &.{}, false, &changed);
    try testing.expectEqual(@as(usize, 0), changed.items.len);

    imports.forget(a);
    imports.forget(b);
    try testing.expectEqual(@as(u32, 0), imports.readers.count());
    try testing.expectEqual(@as(u32, 0), imports.reads.count());
}

test "TypeScript reader hints remain consistent across allocation failures" {
    const a: model.SourceUnitId = @fromBackingInt(1);
    const b: model.SourceUnitId = @fromBackingInt(2);
    const paths = [_][]const u8{ "lib/one.ts", "lib/two.ts", "lib/two.js" };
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

            const outcome = if (imports.replace(b, paths[0..1])) |_| imports.replace(a, &paths) else |err| err;
            if (!failing.has_induced_failure) {
                try outcome;
                break;
            }
            induced += 1;
            try testing.expectError(error.OutOfMemory, outcome);
            try expectConsistent(&imports);

            failing.fail_index = std.math.maxInt(usize);
            failing.resize_fail_index = std.math.maxInt(usize);
            try imports.replace(b, paths[0..1]);
            try imports.replace(a, &paths);
            try expectConsistent(&imports);
            imports.forget(a);
            imports.forget(b);
            try testing.expectEqual(@as(u32, 0), imports.readers.count());
            try testing.expectEqual(@as(u32, 0), imports.reads.count());
        }
    }
    try testing.expect(induced > 4);
}
