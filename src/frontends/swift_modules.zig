//! Swift target-scope projection (ADR 022 sections 1 and 5): which units form
//! a unit's SwiftPM target scope, whether they close it, and which types,
//! extensions, typealiases, and methods they record.
//!
//! Like `elixir_modules`, this is an analyzer projection, not a shared-core
//! entity or edge. Everything returned in `swift.Context` is re-read from
//! current graph facts and `swift.*` labels without parsing another unit.
//! Between analyses it keeps only superset reader hints.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const swift = @import("swift.zig");

const model = core.model;
const Graph = core.Graph;

const eql = std.mem.eql;

/// The directory part of a root-relative path, or "" at the root.
pub fn directoryOf(path: []const u8) []const u8 {
    const cut = std.mem.lastIndexOfScalar(u8, path, '/') orelse return "";
    return path[0..cut];
}

fn baseName(path: []const u8) []const u8 {
    const cut = std.mem.lastIndexOfScalar(u8, path, '/') orelse return path;
    return path[cut + 1 ..];
}

fn joinPath(allocator: Allocator, directory: []const u8, name: []const u8) Allocator.Error![]const u8 {
    if (directory.len == 0) return allocator.dupe(u8, name);
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ directory, name });
}

fn isLiveSwift(graph: *Graph, id: model.SourceUnitId) bool {
    const record = graph.unit(id) orelse return false;
    return record.isLive() and record.language == .swift;
}

/// Whether `directory` holds a live `Package.swift` unit.
fn hasManifest(graph: *Graph, directory: []const u8, allocator: Allocator) Allocator.Error!?model.SourceUnitId {
    const path = try joinPath(allocator, directory, "Package.swift");
    defer allocator.free(path);
    const id = graph.unitByPath(path) orelse return null;
    return if (isLiveSwift(graph, id)) id else null;
}

/// The directory of the nearest ancestor of `path` that holds a
/// `Package.swift` unit. The nearest manifest decides even when it
/// establishes nothing, so no further ancestor is consulted.
pub fn nearestManifest(graph: *Graph, path: []const u8, allocator: Allocator) Allocator.Error!?[]const u8 {
    var directory = directoryOf(path);
    while (true) {
        if (try hasManifest(graph, directory, allocator) != null) return directory;
        if (directory.len == 0) return null;
        directory = directoryOf(directory);
    }
}

/// A unit's target scope as its path alone gives it.
pub const ScopePath = struct {
    /// The directory of the nearest manifest, "" at the root.
    package_dir: []const u8,
    /// `<package>/Sources/<X>` or `<package>/Tests/<X>`.
    scope_dir: []const u8,
    /// `<X>`.
    target_name: []const u8,
};

/// The scope `path` has below the manifest directory `package_dir`: the unit
/// sits at `Sources/<X>/...` or `Tests/<X>/...`, with `...` at least a file
/// name.
pub fn scopePath(package_dir: []const u8, path: []const u8) ?ScopePath {
    const offset = if (package_dir.len == 0) 0 else package_dir.len + 1;
    if (path.len <= offset) return null;
    const below = path[offset..];
    var parts = std.mem.splitScalar(u8, below, '/');
    const root = parts.next() orelse return null;
    if (!eql(u8, root, "Sources") and !eql(u8, root, "Tests")) return null;
    const target = parts.next() orelse return null;
    if (target.len == 0) return null;
    const rest = parts.rest();
    if (rest.len == 0) return null;
    // SwiftPM compiles no hidden file and nothing in a hidden directory
    // (ADR 022 Probe H), so such a unit is in no target.
    if (target[0] == '.') return null;
    var segments = std.mem.splitScalar(u8, rest, '/');
    while (segments.next()) |segment| {
        if (segment.len == 0 or segment[0] == '.') return null;
    }
    return .{
        .package_dir = package_dir,
        .scope_dir = path[0 .. offset + root.len + 1 + target.len],
        .target_name = target,
    };
}

fn isSwiftFact(graph: *Graph, id: model.EntityId) bool {
    const fact = graph.currentDefinitionFact(id) orelse return false;
    return eql(u8, fact.producer.name, swift.capabilities.producer.name);
}

fn split(allocator: Allocator, value: []const u8) Allocator.Error![]const []const u8 {
    var items: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, value, ',');
    while (parts.next()) |part| {
        if (part.len != 0) try items.append(allocator, part);
    }
    return items.items;
}

fn isTypeRole(role: []const u8) bool {
    for ([_][]const u8{ "class", "struct", "enum", "actor", "protocol" }) |type_role| {
        if (eql(u8, role, type_role)) return true;
    }
    return false;
}

/// The manifest's `swift.target_layout`, or null when the manifest records no
/// current `package` entity.
fn packageLayout(graph: *Graph, manifest: model.SourceUnitId, allocator: Allocator) Allocator.Error!?[]const u8 {
    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(allocator);
    try graph.definitionsInUnit(manifest, &definitions, allocator);
    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (entity.identity.language != .swift or !eql(u8, entity.identity.role, "package")) continue;
        if (!isSwiftFact(graph, id)) continue;
        return entity.extension.get(swift.target_layout_label) orelse continue;
    }
    return null;
}

/// Whether the nearest manifest of `path` is the one in `package_dir`: no
/// directory strictly between them holds a `Package.swift` unit.
fn belongsTo(graph: *Graph, path: []const u8, package_dir: []const u8, allocator: Allocator) Allocator.Error!bool {
    var directory = directoryOf(path);
    while (directory.len > package_dir.len) {
        if (try hasManifest(graph, directory, allocator) != null) return false;
        directory = directoryOf(directory);
    }
    return true;
}

fn hasConfirmedAbsence(graph: *const Graph, unit: model.SourceUnitId) bool {
    for (graph.unitDiagnostics(unit)) |diagnostic| {
        if (diagnostic.kind == .confirmed_absence) return true;
    }
    return false;
}

/// What one other unit of the scope records, or why it keeps the scope open.
fn readUnit(
    graph: *Graph,
    record: core.graph.SourceUnitRecord,
    allocator: Allocator,
    owners: *std.ArrayList(swift.ExternalOwner),
    aliases: *std.ArrayList(swift.ExternalAlias),
) Allocator.Error!?[]const u8 {
    if (record.analysis() != .current) {
        return try std.fmt.allocPrint(allocator, "`{s}` is not current", .{record.path});
    }
    var definitions: std.ArrayList(model.EntityId) = .empty;
    defer definitions.deinit(allocator);
    try graph.definitionsInUnit(record.id, &definitions, allocator);

    var recorded: usize = 0;
    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (entity.identity.language != .swift) continue;
        if (!isSwiftFact(graph, id)) continue;
        recorded += 1;
        const file_scope = entity.extension.get(swift.file_scope_label) orelse
            return try std.fmt.allocPrint(allocator, "`{s}` records no file-scope label", .{record.path});
        if (!eql(u8, file_scope, "closed")) {
            return try std.fmt.allocPrint(allocator, "`{s}` has an open file scope", .{record.path});
        }
    }
    if (recorded == 0) {
        if (hasConfirmedAbsence(graph, record.id)) return null;
        return try std.fmt.allocPrint(allocator, "`{s}` records no Swift entity and no confirmed absence", .{record.path});
    }

    for (definitions.items) |id| {
        const entity = graph.entity(id) orelse continue;
        if (entity.identity.language != .swift) continue;
        const role = entity.identity.role;
        const name = entity.identity.name orelse continue;
        const labels = entity.extension;
        if (eql(u8, role, "typealias")) {
            if (!isSwiftFact(graph, id)) continue;
            try aliases.append(allocator, .{
                .name = name,
                .aliased = try split(allocator, labels.get(swift.aliased_label) orelse ""),
                .file_scope = entity.identity.container_path.len == 0,
                .unit = record.id,
            });
            continue;
        }
        const is_extension = eql(u8, role, "extension");
        if (entity.identity.container_path.len != 0) continue;
        if (!is_extension and !isTypeRole(role)) continue;
        if (!isSwiftFact(graph, id)) continue;
        const header = entity.identity.signature orelse "";
        const container = if (is_extension)
            try std.fmt.allocPrint(allocator, "extension {s}", .{header})
        else
            name;

        var methods: std.ArrayList(swift.ExternalMethod) = .empty;
        for (definitions.items) |member_id| {
            const member = graph.entity(member_id) orelse continue;
            if (member.identity.language != .swift or !eql(u8, member.identity.role, "method")) continue;
            const path = member.identity.container_path;
            if (path.len != 1 or !eql(u8, path[0], container)) continue;
            if (!isSwiftFact(graph, member_id)) continue;
            const member_labels = member.extension;
            try methods.append(allocator, .{
                .name = member.identity.name orelse continue,
                .is_static = eql(u8, member_labels.get(swift.static_label) orelse "", "true"),
                .access = member_labels.get(swift.access_label) orelse "internal",
                .attributed = eql(u8, member_labels.get(swift.attributed_label) orelse "", "true"),
                .target = .{ .entity = member_id, .provider = record.id },
            });
        }
        try owners.append(allocator, .{
            .role = role,
            .name = name,
            .access = labels.get(swift.access_label) orelse "internal",
            .supertypes = !eql(u8, labels.get(swift.supertypes_label) orelse "declared", "none"),
            .member_scope_closed = eql(u8, labels.get(swift.member_scope_label) orelse "open", "closed"),
            .members = try split(allocator, labels.get(swift.members_label) orelse ""),
            .extended = try split(allocator, labels.get(swift.extended_label) orelse ""),
            .constrained = is_extension and std.mem.indexOf(u8, header, " where ") != null,
            .methods = methods.items,
            .unit = record.id,
        });
    }
    return null;
}

const ScopeUnits = struct {
    members: []const core.graph.SourceUnitRecord,
    /// A `Package.swift` below the scope directory: SwiftPM compiles the
    /// files under it as sources of this target too (ADR 022 Probe P).
    nested_manifest: ?core.graph.SourceUnitRecord = null,
};

/// The units of `scope` other than `analyzed`: live, non-hidden Swift units
/// under the scope directory whose nearest manifest is the scope's.
fn scopeUnits(
    graph: *Graph,
    scope: ScopePath,
    analyzed: model.SourceUnitId,
    allocator: Allocator,
) Allocator.Error!ScopeUnits {
    var known: std.ArrayList(core.graph.SourceUnitRecord) = .empty;
    try graph.knownUnits(&known, allocator);
    var members: std.ArrayList(core.graph.SourceUnitRecord) = .empty;
    for (known.items) |record| {
        if (record.language != .swift or record.id == analyzed) continue;
        if (record.path.len <= scope.scope_dir.len + 1) continue;
        if (!std.mem.startsWith(u8, record.path, scope.scope_dir) or record.path[scope.scope_dir.len] != '/') continue;
        if (scopePath(scope.package_dir, record.path) == null) continue;
        if (isManifestPath(record.path)) return .{ .members = members.items, .nested_manifest = record };
        if (!try belongsTo(graph, record.path, scope.package_dir, allocator)) continue;
        try members.append(allocator, record);
    }
    return .{ .members = members.items };
}

/// Whether the manifest directory holds a version-specific manifest, which
/// SwiftPM may read instead of `Package.swift`.
fn hasVersionedManifest(graph: *Graph, package_dir: []const u8, allocator: Allocator) Allocator.Error!bool {
    var known: std.ArrayList(core.graph.SourceUnitRecord) = .empty;
    defer known.deinit(allocator);
    try graph.knownUnits(&known, allocator);
    for (known.items) |record| {
        if (record.language != .swift) continue;
        if (!eql(u8, directoryOf(record.path), package_dir)) continue;
        if (std.mem.startsWith(u8, baseName(record.path), "Package@swift")) return true;
    }
    return false;
}

/// The cross-unit `swift.Context` for the unit `analyzed` at `path`. Strings
/// are borrowed from the graph or allocated in `allocator`.
pub fn contextFor(
    graph: *Graph,
    analyzed: model.SourceUnitId,
    path: []const u8,
    allocator: Allocator,
) Allocator.Error!swift.Context {
    var context: swift.Context = .{ .repository = true };
    const package_dir = (try nearestManifest(graph, path, allocator)) orelse {
        context.no_scope = "no `Package.swift` manifest is above the unit";
        return context;
    };
    const scope_path = scopePath(package_dir, path) orelse {
        context.no_scope = "the unit is not under `Sources/<target>/` or `Tests/<target>/` of its nearest manifest";
        return context;
    };
    if (try hasVersionedManifest(graph, package_dir, allocator)) {
        context.no_scope = "a version-specific `Package@swift-*.swift` manifest may replace `Package.swift`";
        return context;
    }
    const manifest = (try hasManifest(graph, package_dir, allocator)).?;
    var scope: swift.TargetScope = .{ .target_name = scope_path.target_name, .manifest = manifest };
    const manifest_record = graph.unit(manifest).?;
    if (manifest_record.analysis() != .current) {
        scope.open_reason = try std.fmt.allocPrint(allocator, "the manifest `{s}` is not current", .{manifest_record.path});
        scope.blocking = manifest;
        context.scope = scope;
        return context;
    }
    const layout = (try packageLayout(graph, manifest, allocator)) orelse {
        context.no_scope = "the nearest manifest records no `let package = Package(name: ...)` binding";
        return context;
    };
    if (!eql(u8, layout, "conventional")) {
        context.no_scope = "the nearest manifest's target layout is custom, so a directory need not be one target";
        return context;
    }

    var owners: std.ArrayList(swift.ExternalOwner) = .empty;
    var aliases: std.ArrayList(swift.ExternalAlias) = .empty;
    const units = try scopeUnits(graph, scope_path, analyzed, allocator);
    if (units.nested_manifest) |nested| {
        scope.open_reason = try std.fmt.allocPrint(
            allocator,
            "`{s}` lies inside the target directory, and SwiftPM compiles it and its directory's files as sources of this target",
            .{nested.path},
        );
        scope.blocking = nested.id;
        context.scope = scope;
        return context;
    }
    for (units.members) |record| {
        if (try readUnit(graph, record, allocator, &owners, &aliases)) |why| {
            scope.open_reason = why;
            scope.blocking = record.id;
            context.scope = scope;
            return context;
        }
    }
    scope.owners = owners.items;
    scope.aliases = aliases.items;
    context.scope = scope;
    return context;
}

/// Superset hints of which units read which part of the Swift module surface.
/// Every hinted unit is reanalyzed and re-reads the graph; a hint answers
/// nothing.
///
/// Keys: `pkg\x00<dir>` for every directory above a reader, which a manifest
/// added, edited, or removed there can change; `scope\x00<scope dir>` for a
/// scope's closure and typealiases; `name\x00<scope dir>\x00<name>` for the
/// types and extensions of one name.
pub const Modules = struct {
    gpa: Allocator,
    keys: std.heap.ArenaAllocator,
    readers: std.StringHashMapUnmanaged(std.ArrayList(model.SourceUnitId)),

    pub fn init(gpa: Allocator) Modules {
        return .{ .gpa = gpa, .keys = std.heap.ArenaAllocator.init(gpa), .readers = .empty };
    }

    pub fn deinit(self: *Modules) void {
        var lists = self.readers.valueIterator();
        while (lists.next()) |list| list.deinit(self.gpa);
        self.readers.deinit(self.gpa);
        self.keys.deinit();
        self.* = undefined;
    }

    pub fn noteReader(self: *Modules, unit: model.SourceUnitId, key: []const u8) Allocator.Error!void {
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

    pub fn readersOf(self: *const Modules, key: []const u8) []const model.SourceUnitId {
        const list = self.readers.getPtr(key) orelse return &.{};
        return list.items;
    }

    /// Records what the unit at `path` reads: every manifest directory above
    /// it, and, when it has a scope, the scope and the names it may ask about.
    pub fn noteReads(
        self: *Modules,
        graph: *Graph,
        unit: model.SourceUnitId,
        path: []const u8,
        context: swift.Context,
        names: []const []const u8,
        allocator: Allocator,
    ) Allocator.Error!void {
        var directory = directoryOf(path);
        while (true) {
            try self.noteReader(unit, try packageKey(allocator, directory));
            if (directory.len == 0) break;
            directory = directoryOf(directory);
        }
        const scope = context.scope orelse return;
        const package_dir = (try nearestManifest(graph, path, allocator)) orelse return;
        const scope_path = scopePath(package_dir, path) orelse return;
        try self.noteReader(unit, try scopeKey(allocator, scope_path.scope_dir));
        for (names) |name| try self.noteReader(unit, try nameKey(allocator, scope_path.scope_dir, name));
        for (scope.aliases) |alias| try self.noteReader(unit, try nameKey(allocator, scope_path.scope_dir, alias.name));
    }
};

pub fn packageKey(allocator: Allocator, directory: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(allocator, "pkg\x00{s}", .{directory});
}

pub fn scopeKey(allocator: Allocator, scope_dir: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(allocator, "scope\x00{s}", .{scope_dir});
}

pub fn nameKey(allocator: Allocator, scope_dir: []const u8, name: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(allocator, "name\x00{s}\x00{s}", .{ scope_dir, name });
}

/// One thing a Swift unit exposes to target-scope readers, under the reader
/// hint key it changes (ADR 022 section 5). Two aspects are the same when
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

fn addAspect(gpa: Allocator, out: *std.ArrayList(Aspect), key: []const u8, descriptor: []const u8) Allocator.Error!void {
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

/// Whether `path` names a manifest SwiftPM may read: `Package.swift` or a
/// version-specific `Package@swift-*.swift`.
pub fn isManifestPath(path: []const u8) bool {
    const base = baseName(path);
    return eql(u8, base, "Package.swift") or std.mem.startsWith(u8, base, "Package@swift");
}

/// Everything `unit` exposes to target-scope readers. A manifest changes the
/// package of its own directory and may carve units out of every package
/// above it, so it is keyed by all of those directories. Any other unit is
/// keyed by its scope: its closure when it keeps the scope open, its
/// typealiases, and by name its file-scope types and extensions with their
/// labels and methods.
pub fn aspectsOf(graph: *Graph, unit: model.SourceUnitId, gpa: Allocator, out: *std.ArrayList(Aspect)) Allocator.Error!void {
    const record = graph.unit(unit) orelse return;
    if (!record.isLive() or record.language != .swift) return;
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();

    if (isManifestPath(record.path)) {
        const layout = if (record.analysis() == .current) (try packageLayout(graph, unit, arena)) orelse "none" else "not current";
        const descriptor = try std.fmt.allocPrint(arena, "manifest\x00{s}\x00{s}", .{ baseName(record.path), layout });
        var directory = directoryOf(record.path);
        while (true) {
            try addAspect(gpa, out, try packageKey(arena, directory), descriptor);
            if (directory.len == 0) break;
            directory = directoryOf(directory);
        }
        return;
    }

    const package_dir = (try nearestManifest(graph, record.path, arena)) orelse return;
    const scope = scopePath(package_dir, record.path) orelse return;
    const scope_key = try scopeKey(arena, scope.scope_dir);
    var owners: std.ArrayList(swift.ExternalOwner) = .empty;
    var aliases: std.ArrayList(swift.ExternalAlias) = .empty;
    if (try readUnit(graph, record, arena, &owners, &aliases)) |_| {
        // Which hazard keeps the scope open does not change a reader's answer.
        try addAspect(gpa, out, scope_key, "open");
        return;
    }
    for (aliases.items) |alias| {
        var descriptor: std.ArrayList(u8) = .empty;
        try descriptor.print(arena, "alias\x00{s}\x00{}", .{ alias.name, alias.file_scope });
        for (alias.aliased) |name| try descriptor.print(arena, "\x00{s}", .{name});
        try addAspect(gpa, out, scope_key, descriptor.items);
    }
    for (owners.items) |owner| {
        var descriptor: std.ArrayList(u8) = .empty;
        try descriptor.print(arena, "{s}\x00{s}\x00{s}\x00{}\x00{}\x00{}", .{
            owner.role,
            owner.name,
            owner.access,
            owner.supertypes,
            owner.member_scope_closed,
            owner.constrained,
        });
        for (owner.members) |name| try descriptor.print(arena, "\x00m:{s}", .{name});
        const methods = try arena.dupe(swift.ExternalMethod, owner.methods);
        std.mem.sort(swift.ExternalMethod, methods, {}, lessMethod);
        for (methods) |method| {
            try descriptor.print(arena, "\x00f:{s}/{}/{s}/{}/{d}", .{
                method.name,
                method.is_static,
                method.access,
                method.attributed,
                @backingInt(method.target.entity),
            });
        }
        if (eql(u8, owner.role, "extension")) {
            for (owner.extended) |name| try addAspect(gpa, out, try nameKey(arena, scope.scope_dir, name), descriptor.items);
        } else {
            try addAspect(gpa, out, try nameKey(arena, scope.scope_dir, owner.name), descriptor.items);
        }
    }
}

fn lessMethod(_: void, a: swift.ExternalMethod, b: swift.ExternalMethod) bool {
    return @backingInt(a.target.entity) < @backingInt(b.target.entity);
}

/// The hint keys a unit's aspects are filed under at its current path, for a
/// move: the keys it leaves behind need their readers told too.
pub fn keysOf(graph: *Graph, unit: model.SourceUnitId, gpa: Allocator, out: *std.ArrayList([]u8)) Allocator.Error!void {
    var aspects: std.ArrayList(Aspect) = .empty;
    defer {
        freeAspects(gpa, &aspects);
        aspects.deinit(gpa);
    }
    try aspectsOf(graph, unit, gpa, &aspects);
    const record = graph.unit(unit) orelse return;
    // A unit with a scope always tells the scope it left, even when it kept
    // nothing open there.
    if (!isManifestPath(record.path)) {
        if (try nearestManifest(graph, record.path, gpa)) |package_dir| {
            if (scopePath(package_dir, record.path)) |scope| {
                const key = try scopeKey(gpa, scope.scope_dir);
                errdefer gpa.free(key);
                try out.append(gpa, @constCast(key));
            }
        }
    }
    for (aspects.items) |aspect| {
        const key = try gpa.dupe(u8, aspect.key);
        errdefer gpa.free(key);
        try out.append(gpa, key);
    }
}
