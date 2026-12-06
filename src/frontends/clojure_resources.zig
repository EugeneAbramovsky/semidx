//! Clojure closed-root resource projection (ADR 028): which unit is the
//! canonical `.clj` resource of a required namespace inside the one closed
//! source root the operator declared, and what that resource currently
//! declares.
//!
//! Like `swift_modules`, it re-reads current graph facts and `clojure.*`
//! labels and never parses another unit. It keeps the normalized root, whether
//! the last scan could establish which resources the root holds, and superset
//! reader hints keyed by resource path.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const clojure = @import("clojure.zig");
const closed_roots = @import("closed_roots.zig");
const kotlin_scope = @import("kotlin_scope.zig");
const reader_hints = @import("reader_hints.zig");

const model = core.model;
const Graph = core.Graph;
const eql = std.mem.eql;

/// The same path rules as the Kotlin closed roots: relative, no `..`, no
/// excluded directory, `.` for the whole scan root.
pub const ConfigError = kotlin_scope.ConfigError;

pub const Aspect = reader_hints.Aspect;
pub const freeAspects = reader_hints.freeAspects;

fn isClojureFact(graph: *Graph, id: model.EntityId) bool {
    const fact = graph.currentDefinitionFact(id) orelse return false;
    return eql(u8, fact.producer.name, clojure.capabilities.producer.name);
}

pub const Resources = struct {
    gpa: Allocator,
    /// Zero or one normalized root.
    roots: kotlin_scope.Roots = .empty,
    /// The last scan reported a diagnostic under the root, so the set of
    /// resources it holds is not established.
    scan_blocked: bool = false,
    /// Why `scan_blocked` is set, with an owned path where one is known.
    scan_block: ?closed_roots.Open = null,
    hints: reader_hints.Readers,

    pub fn init(gpa: Allocator) Resources {
        return .{ .gpa = gpa, .hints = reader_hints.Readers.init(gpa) };
    }

    pub fn initWithRoot(gpa: Allocator, raw: ?[]const u8, excluded_directories: []const []const u8) ConfigError!Resources {
        var resources = init(gpa);
        errdefer resources.deinit();
        if (raw) |path| resources.roots = try kotlin_scope.Roots.init(gpa, &.{path}, excluded_directories);
        return resources;
    }

    pub fn deinit(self: *Resources) void {
        if (self.scan_block) |block| if (block.path) |path| self.gpa.free(path);
        self.roots.deinit(self.gpa);
        self.hints.deinit();
        self.* = undefined;
    }

    /// The normalized root, `.` for the whole scan root; null when disabled.
    pub fn root(self: *const Resources) ?[]const u8 {
        if (self.roots.items.len == 0) return null;
        return self.roots.items[0];
    }

    /// Takes a new scan's verdict on the root, `null` when the scan
    /// established its resources, and reports whether `scan_blocked` changed.
    pub fn setScanBlock(self: *Resources, next: ?closed_roots.Open) Allocator.Error!bool {
        var owned = next;
        if (next) |block| {
            if (block.path) |path| owned.?.path = try self.gpa.dupe(u8, path);
        }
        if (self.scan_block) |block| if (block.path) |path| self.gpa.free(path);
        self.scan_block = owned;
        const changed = self.scan_blocked != (next != null);
        self.scan_blocked = next != null;
        return changed;
    }

    /// The root as `semidx_health` reports it, borrowing from this value;
    /// null when no root is configured.
    pub fn rootState(self: *const Resources) ?closed_roots.RootState {
        const base = self.root() orelse return null;
        return .{ .path = base, .open = self.scan_block };
    }

    pub fn contains(self: *const Resources, path: []const u8) bool {
        return self.roots.scopeForPath(path) != null;
    }

    /// Whether a path the scan did not ingest, a file or a directory behind a
    /// diagnostic or skipped by the exclusion policy, may hide a resource of the
    /// root: the root lies in it, or it is the root, or it lies in the root
    /// where a `require` can reach. `require` derives a resource path by
    /// writing every `.` of the namespace as `/` and every `-` as `_`, so no
    /// resource path has a segment that starts with `.` or holds `-`; loading
    /// any other path is custom loading, which the operator's assertion
    /// excludes (ADR 028).
    pub fn mayHideResource(self: *const Resources, path: []const u8) bool {
        const base = self.root() orelse return false;
        if (eql(u8, path, base)) return true;
        const below = if (eql(u8, base, "."))
            path
        else if (path.len > base.len and std.mem.startsWith(u8, path, base) and path[base.len] == '/')
            path[base.len + 1 ..]
        else
            return base.len > path.len and std.mem.startsWith(u8, base, path) and base[path.len] == '/';
        var segments = std.mem.splitScalar(u8, below, '/');
        while (segments.next()) |segment| {
            if (segment.len == 0 or segment[0] == '.') return false;
            if (std.mem.indexOfScalar(u8, segment, '-') != null) return false;
        }
        return true;
    }

    /// The root-relative path of a namespace's canonical `.clj` resource, or
    /// null when the namespace symbol needs munging beyond `.` to `/` and `-`
    /// to `_`.
    pub fn resourcePath(self: *const Resources, allocator: Allocator, namespace: []const u8) Allocator.Error!?[]const u8 {
        const base = self.root() orelse return null;
        if (namespace.len == 0) return null;
        var out: std.ArrayList(u8) = .empty;
        if (!eql(u8, base, ".")) {
            try out.appendSlice(allocator, base);
            try out.append(allocator, '/');
        }
        var previous_dot = true;
        for (namespace) |byte| {
            switch (byte) {
                '.' => {
                    if (previous_dot) return null;
                    try out.append(allocator, '/');
                    previous_dot = true;
                    continue;
                },
                '-' => try out.append(allocator, '_'),
                else => {
                    if (!(std.ascii.isAlphanumeric(byte) or byte == '_')) return null;
                    try out.append(allocator, byte);
                },
            }
            previous_dot = false;
        }
        if (previous_dot) return null;
        try out.appendSlice(allocator, ".clj");
        return out.items;
    }

    /// The hint key of a resource path.
    pub fn resourceKey(allocator: Allocator, resource: []const u8) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(allocator, "clj\x00{s}", .{resource});
    }

    /// The `.clj` resource path a unit's own path occupies, `.cljc` read as its
    /// `.clj` twin.
    fn occupiedResource(allocator: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
        if (std.mem.endsWith(u8, path, ".clj")) return try allocator.dupe(u8, path);
        if (std.mem.endsWith(u8, path, ".cljc")) return try allocator.dupe(u8, path[0 .. path.len - 1]);
        return null;
    }

    /// The cross-unit `clojure.Context` for the unit at `path`, over the
    /// namespaces its `ns` form requires. Each lookup is hinted by resource
    /// path before its availability is checked, so the resource appearing
    /// later reaches this reader.
    pub fn contextFor(
        self: *Resources,
        graph: *Graph,
        unit: model.SourceUnitId,
        path: []const u8,
        namespaces: []const []const u8,
        allocator: Allocator,
    ) Allocator.Error!clojure.Context {
        if (self.root() == null or !self.contains(path)) return .empty;
        var providers: std.ArrayList(clojure.Provider) = .empty;
        for (namespaces) |namespace| {
            const resource = (try self.resourcePath(allocator, namespace)) orelse continue;
            try self.hints.note(unit, try resourceKey(allocator, resource));
            try providers.append(allocator, try self.lookUp(graph, unit, namespace, resource, allocator));
        }
        return .{ .enabled = true, .blocked = self.scan_blocked, .providers = providers.items };
    }

    /// The units hinted under a key.
    pub fn readersOf(self: *const Resources, key: []const u8) []const model.SourceUnitId {
        return self.hints.of(key);
    }

    /// Every unit that read through the root, for a change of the scan's
    /// completeness.
    pub fn allReaders(self: *const Resources, gpa: Allocator, out: *std.ArrayList(model.SourceUnitId)) Allocator.Error!void {
        var lists = self.hints.readers.valueIterator();
        while (lists.next()) |list| {
            for (list.items) |unit| {
                if (std.mem.indexOfScalar(model.SourceUnitId, out.items, unit) == null) try out.append(gpa, unit);
            }
        }
    }

    /// What a Clojure unit inside the root exposes to alias readers, filed
    /// under the resource path it occupies: its analysis state, namespace,
    /// surface, and `defn` facts.
    pub fn aspectsOf(self: *const Resources, graph: *Graph, unit: model.SourceUnitId, gpa: Allocator, out: *std.ArrayList(Aspect)) Allocator.Error!void {
        if (self.root() == null) return;
        const record = graph.unit(unit) orelse return;
        if (!record.isLive() or record.language != .clojure or !self.contains(record.path)) return;
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const arena = scratch.allocator();
        const resource = (try occupiedResource(arena, record.path)) orelse return;
        var descriptor: std.ArrayList(u8) = .empty;
        try descriptor.print(arena, "{s}\x00{t}", .{ record.path, record.analysis() });
        var declared: ?[]const u8 = null;
        if (record.analysis() == .current) {
            var definitions: std.ArrayList(model.EntityId) = .empty;
            try graph.definitionsInUnit(unit, &definitions, arena);
            for (definitions.items) |id| {
                const entity = graph.entity(id) orelse continue;
                if (entity.identity.language != .clojure or !isClojureFact(graph, id)) continue;
                const labels = entity.extension;
                if (eql(u8, entity.identity.role, "namespace")) declared = entity.identity.name;
                try descriptor.print(arena, "\x00{s}:{s}:{s}:{s}:{s}:{d}", .{
                    entity.identity.role,
                    entity.identity.name orelse "",
                    labels.get("clojure.form") orelse "",
                    labels.get(clojure.surface_label) orelse "",
                    labels.get(clojure.arity_label) orelse "",
                    @backingInt(id),
                });
            }
        }
        try reader_hints.addAspect(gpa, out, try resourceKey(arena, resource), descriptor.items);
        // A unit declaring a namespace away from that namespace's resource can
        // redefine its vars, so readers of that resource are told too.
        if (declared) |namespace| {
            if (try self.resourcePath(arena, namespace)) |canonical| {
                if (!eql(u8, canonical, resource)) try reader_hints.addAspect(gpa, out, try resourceKey(arena, canonical), descriptor.items);
            }
        }
    }

    /// The hint keys a unit's aspects are filed under at its current path,
    /// for a move.
    pub fn keysOf(self: *const Resources, graph: *Graph, unit: model.SourceUnitId, gpa: Allocator, out: *std.ArrayList([]u8)) Allocator.Error!void {
        var aspects: std.ArrayList(Aspect) = .empty;
        defer {
            freeAspects(gpa, &aspects);
            aspects.deinit(gpa);
        }
        try self.aspectsOf(graph, unit, gpa, &aspects);
        for (aspects.items) |aspect| {
            const key = try gpa.dupe(u8, aspect.key);
            errdefer gpa.free(key);
            try out.append(gpa, key);
        }
    }

    /// The namespace a unit's current `ns` fact declares, if any.
    fn declaredNamespace(graph: *Graph, unit: model.SourceUnitId, allocator: Allocator) Allocator.Error!?[]const u8 {
        var definitions: std.ArrayList(model.EntityId) = .empty;
        defer definitions.deinit(allocator);
        try graph.definitionsInUnit(unit, &definitions, allocator);
        for (definitions.items) |id| {
            const entity = graph.entity(id) orelse continue;
            if (entity.identity.language != .clojure or !eql(u8, entity.identity.role, "namespace")) continue;
            if (!isClojureFact(graph, id)) continue;
            return entity.identity.name;
        }
        return null;
    }

    /// What the resource of `namespace` at `resource` currently holds, for
    /// the reader `reader`.
    fn lookUp(self: *const Resources, graph: *Graph, reader: model.SourceUnitId, namespace: []const u8, resource: []const u8, allocator: Allocator) Allocator.Error!clojure.Provider {
        var provider = try lookUpResource(graph, namespace, resource, allocator);
        if (provider.state != .available) return provider;
        // Any other unit of the root declaring the namespace could redefine its
        // vars when loaded, so the declaration is no longer the only one.
        var known: std.ArrayList(core.graph.SourceUnitRecord) = .empty;
        try graph.knownUnits(&known, allocator);
        for (known.items) |record| {
            if (record.language != .clojure or record.id == provider.unit.? or record.id == reader) continue;
            if (!self.contains(record.path)) continue;
            const declared = (try declaredNamespace(graph, record.id, allocator)) orelse continue;
            if (!eql(u8, declared, namespace)) continue;
            provider.state = .{ .redeclared = record.path };
            return provider;
        }
        return provider;
    }
};

/// What the resource of `namespace` at `resource` currently holds.
fn lookUpResource(graph: *Graph, namespace: []const u8, resource: []const u8, allocator: Allocator) Allocator.Error!clojure.Provider {
    var provider: clojure.Provider = .{ .namespace = namespace, .resource = resource, .state = .missing };
    const twin = try std.fmt.allocPrint(allocator, "{s}c", .{resource});
    if (graph.unitByPath(twin)) |id| {
        if ((graph.unit(id) orelse return provider).isLive()) {
            provider.state = .ambiguous;
            return provider;
        }
    }
    const id = graph.unitByPath(resource) orelse return provider;
    const record = graph.unit(id) orelse return provider;
    if (!record.isLive() or record.language != .clojure) return provider;
    provider.unit = id;
    if (record.analysis() != .current) {
        provider.state = .not_current;
        return provider;
    }
    var definitions: std.ArrayList(model.EntityId) = .empty;
    try graph.definitionsInUnit(id, &definitions, allocator);
    var declared: ?[]const u8 = null;
    var admitted = false;
    for (definitions.items) |entity_id| {
        const entity = graph.entity(entity_id) orelse continue;
        if (entity.identity.language != .clojure or !eql(u8, entity.identity.role, "namespace")) continue;
        if (!isClojureFact(graph, entity_id)) continue;
        declared = entity.identity.name;
        admitted = eql(u8, entity.extension.get(clojure.surface_label) orelse "", "admitted");
    }
    if (declared == null or !eql(u8, declared.?, namespace)) {
        provider.state = .other_namespace;
        return provider;
    }
    if (!admitted) {
        provider.state = .unsupported_surface;
        return provider;
    }
    var functions: std.ArrayList(clojure.ProviderFunction) = .empty;
    for (definitions.items) |entity_id| {
        const entity = graph.entity(entity_id) orelse continue;
        if (entity.identity.language != .clojure or !eql(u8, entity.identity.role, "defn")) continue;
        if (!isClojureFact(graph, entity_id)) continue;
        const labels = entity.extension;
        try functions.append(allocator, .{
            .name = entity.identity.name orelse continue,
            .public = eql(u8, labels.get("clojure.form") orelse "", "defn"),
            .arity = if (labels.get(clojure.arity_label)) |text| std.fmt.parseInt(u32, text, 10) catch null else null,
            .entity = entity_id,
        });
    }
    provider.state = .{ .available = functions.items };
    return provider;
}

test "a gap may hide a resource where a require can reach it" {
    var at_root = try Resources.initWithRoot(std.testing.allocator, ".", &.{});
    defer at_root.deinit();
    try std.testing.expect(at_root.mayHideResource("demo/target"));
    try std.testing.expect(at_root.mayHideResource("build"));
    try std.testing.expect(at_root.mayHideResource("demo/provider.clj"));
    // `require` writes `.` as `/` and `-` as `_`, so it never reaches these.
    try std.testing.expect(!at_root.mayHideResource(".git"));
    try std.testing.expect(!at_root.mayHideResource("demo/.cache"));
    try std.testing.expect(!at_root.mayHideResource("zig-out"));

    var below = try Resources.initWithRoot(std.testing.allocator, "src", &.{});
    defer below.deinit();
    try std.testing.expect(below.mayHideResource("src/demo/target"));
    try std.testing.expect(below.mayHideResource("src"));
    try std.testing.expect(!below.mayHideResource("target"));
    try std.testing.expect(!below.mayHideResource("srcx/target"));

    var deep = try Resources.initWithRoot(std.testing.allocator, "app/src", &.{});
    defer deep.deinit();
    try std.testing.expect(deep.mayHideResource("app"));

    var disabled = Resources.init(std.testing.allocator);
    defer disabled.deinit();
    try std.testing.expect(!disabled.mayHideResource("demo/target"));
}
