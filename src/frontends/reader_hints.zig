//! Reader hints and aspects shared by projections whose readers are reached
//! through string keys (Swift target scopes, Clojure resources).
//!
//! A hint records that a unit read, or may read, what a key names. An aspect
//! records what a unit exposes under a key. `Upkeep` compares a unit's aspects
//! before and after a change and reanalyzes the readers hinted under every key
//! whose aspects differ. A hint is a superset and answers nothing: every
//! reanalyzed reader re-reads the graph.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const model = core.model;

/// One thing a unit exposes under one hint key. Two aspects are the same when
/// their keys, descriptors, and counts are.
pub const Aspect = struct {
    key: []u8,
    descriptor: []u8,
    count: u32 = 1,

    pub fn eql(a: Aspect, b: Aspect) bool {
        return std.mem.eql(u8, a.key, b.key) and std.mem.eql(u8, a.descriptor, b.descriptor) and a.count == b.count;
    }
};

pub fn freeAspects(gpa: Allocator, aspects: *std.ArrayList(Aspect)) void {
    for (aspects.items) |aspect| {
        gpa.free(aspect.key);
        gpa.free(aspect.descriptor);
    }
    aspects.clearRetainingCapacity();
}

pub fn addAspect(gpa: Allocator, out: *std.ArrayList(Aspect), key: []const u8, descriptor: []const u8) Allocator.Error!void {
    for (out.items) |*existing| {
        if (std.mem.eql(u8, existing.key, key) and std.mem.eql(u8, existing.descriptor, descriptor)) {
            existing.count += 1;
            return;
        }
    }
    const owned_key = try gpa.dupe(u8, key);
    errdefer gpa.free(owned_key);
    const owned_descriptor = try gpa.dupe(u8, descriptor);
    errdefer gpa.free(owned_descriptor);
    try out.append(gpa, .{ .key = owned_key, .descriptor = owned_descriptor });
}

/// Which units were hinted under which key.
pub const Readers = struct {
    gpa: Allocator,
    keys: std.heap.ArenaAllocator,
    readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),

    pub fn init(gpa: Allocator) Readers {
        return .{ .gpa = gpa, .keys = std.heap.ArenaAllocator.init(gpa), .readers = .empty };
    }

    pub fn deinit(self: *Readers) void {
        var lists = self.readers.valueIterator();
        while (lists.next()) |list| list.deinit(self.gpa);
        self.readers.deinit(self.gpa);
        self.keys.deinit();
        self.* = undefined;
    }

    pub fn note(self: *Readers, unit: model.SourceUnitId, key: []const u8) Allocator.Error!void {
        const slot = try self.readers.getOrPut(self.gpa, key);
        if (!slot.found_existing) {
            slot.key_ptr.* = self.keys.allocator().dupe(u8, key) catch |err| {
                _ = self.readers.remove(key);
                return err;
            };
            slot.value_ptr.* = .empty;
        }
        if (std.mem.indexOfScalar(model.SourceUnitId, slot.value_ptr.items, unit) == null) {
            try slot.value_ptr.append(self.gpa, unit);
        }
    }

    pub fn of(self: *const Readers, key: []const u8) []const model.SourceUnitId {
        const list = self.readers.getPtr(key) orelse return &.{};
        return list.items;
    }
};
