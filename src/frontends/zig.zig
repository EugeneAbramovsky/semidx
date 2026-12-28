//! Zig frontend.
//!
//! Coverage starts narrow on purpose: it grows only where the grammar exposes a
//! construct with exact evidence. Everything outside it is reported as
//! unsupported rather than approximated, and Zig's own vocabulary stays in
//! extension payloads.
//!
//! Covered today:
//!
//! - a named top-level `fn` declaration, as a `function` definition;
//! - a top-level `const` whose value is written directly as a `struct`,
//!   `enum`, `union`, or `opaque` expression, as a `container` definition;
//! - a named `fn` declared directly inside such a container, as a `function`
//!   definition whose identity carries the container's name
//!   ([ADR 006](../../docs/adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)); and
//! - inside the body of every covered function, top-level or member, every
//!   call expression:
//!   - a bare callee `foo(...)` is a `CALLS` fact only when that name can mean
//!     nothing but the one top-level function of that name in the same unit;
//!   - a qualified callee `alias.foo(...)` is a `CALLS` fact only when `alias`
//!     is a local import alias and the unit it names currently exports exactly
//!     one function `foo`;
//!   - `S.f(...)`, `alias.S.f(...)`, and `p.f(...)` through a parameter whose
//!     written type is a struct `S`, `*S`, or `*const S` resolve to the struct's
//!     one direct `fn` member under the rules of
//!     [ADR 031](../../docs/adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md).
//!
//! A top-level `const alias = @import("relative/path.zig");` that names exactly
//! one indexed Zig unit is a local import alias. It is analysis context, not an
//! entity or a relationship, and establishing one declares a dependency on the
//! unit it names. Every other import is reported or left uncovered. A unit
//! exports a function when it is a covered top-level `pub fn` whose name the
//! unit's top level declares once, in a unit without `usingnamespace`; the
//! definition carries the label `zig.export = callable`. It exports a struct
//! written `pub const S = struct ...` under the same uniqueness rule
//! (`zig.export = container`), and the `pub fn` members of such a struct whose
//! name the struct declares once (`zig.export = callable`, with
//! `zig.parameters` and `zig.receiver` describing the signature).
//!
//! Not covered: other top-level constants and variables (imports, aliases,
//! values), tests, `comptime` blocks, `usingnamespace`, container fields and
//! every container member other than a named `fn`, containers nested in
//! containers or in function bodies, builtin calls, and names that are not
//! called. Nothing here resolves fields, value chains, locals, inferred or
//! aliased receiver types, enum, union, or opaque members, or package imports.

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .zig;

pub const version = std.fmt.comptimePrint("adr-038+ts-abi{d}", .{ts.runtime_abi_version});

pub const capabilities: contract.Capabilities = .{
    .language = .zig,
    .producer = .{ .name = "frontend.zig", .version = version },
    .entity_roles = &.{ "function", "container" },
    .relationship_kinds = &.{ .defines, .calls },
    .coverage_note = "named top-level `fn` declarations, top-level `const` " ++
        "declarations bound directly to a struct, enum, union, or opaque " ++
        "expression, and named `fn` declarations directly inside those " ++
        "containers or inside a container a top-level function returns " ++
        "directly; call expressions in those functions' bodies, under four " ++
        "rules: bare (a callee name resolves only to the unit's one top-level " ++
        "function of that name); relative-import (`alias.name` resolves only " ++
        "when `alias` is a top-level `@import` of a relative path naming one " ++
        "indexed Zig unit that exports exactly one top-level `pub fn` of that " ++
        "name); container-qualified (`S.f(...)` and `alias.S.f(...)` resolve to " ++
        "the one direct `fn` member `f` of the top-level struct `S` of the unit, " ++
        "or of the imported unit when both are `pub`, where `f` is the only " ++
        "declaration or field of that name in `S`); and typed-receiver " ++
        "(`p.f(...)` resolves when `p` is a parameter written `p: S`, `*S`, " ++
        "`*const S`, `alias.S`, `*alias.S`, or `*const alias.S` without a " ++
        "modifier, and `f` is such a member whose first parameter is written " ++
        "as `S`, `*S`, or `*const S`, accepts the receiver without dropping " ++
        "`const`, and takes one argument more than the call passes); an import " ++
        "of a path no indexed unit has is reanalyzed when a unit appears at that " ++
        "exact path; every other callee stays unresolved with the failed check " ++
        "as its explanation, including fields, value chains, locals, " ++
        "`@This()` aliases, `anytype`, optional, slice, and many-item pointer " ++
        "receivers, enum, union, and opaque members, nested containers, and " ++
        "package imports; other container members, nested containers, builtin " ++
        "calls, and every other declaration are unsupported",
};

/// What an `@import` string names, read lexically against the importing unit's
/// root-relative path. Nothing here touches the filesystem: a path is only ever
/// compared, byte for byte, with the paths of indexed source units, so case
/// folding, symbolic links, and package search cannot make a match.
pub const ImportPath = union(enum) {
    /// A normalized, root-relative, `/`-separated path to a Zig file.
    file: []const u8,
    /// A package or builtin module name such as `std`, which is not resolved.
    package,
    /// Written as a Zig file path, but it cannot name a unit under the root.
    rejected: []const u8,
};

pub fn resolveImportPath(
    allocator: Allocator,
    importer: []const u8,
    literal: []const u8,
) Allocator.Error!ImportPath {
    if (!std.mem.endsWith(u8, literal, ".zig")) return .package;
    if (std.mem.startsWith(u8, literal, "/")) return .{ .rejected = "the path is absolute" };
    if (std.mem.indexOfScalar(u8, literal, '\\') != null) {
        return .{ .rejected = "the path contains a backslash, which is not read as a separator" };
    }

    var segments: std.ArrayList([]const u8) = .empty;
    defer segments.deinit(allocator);
    if (std.mem.lastIndexOfScalar(u8, importer, '/')) |end| {
        var directories = std.mem.splitScalar(u8, importer[0..end], '/');
        while (directories.next()) |directory| try segments.append(allocator, directory);
    }
    var parts = std.mem.splitScalar(u8, literal, '/');
    while (parts.next()) |part| {
        if (part.len == 0) return .{ .rejected = "the path has an empty segment" };
        if (std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (segments.items.len == 0) return .{ .rejected = "the path escapes the indexed root" };
            _ = segments.pop();
            continue;
        }
        try segments.append(allocator, part);
    }
    return .{ .file = try std.mem.join(allocator, "/", segments.items) };
}

/// A function a provider unit exports, read from its current definition facts.
pub const Export = struct {
    name: []const u8,
    entity: model.EntityId,
};

/// How a parameter's written type, or a member's receiver slot, refers to a
/// struct: the struct itself, a pointer to it, or a const pointer to it.
pub const Receiver = enum { value, pointer, const_pointer };

/// A struct a provider unit exports, read from its current definition facts.
pub const ExportedContainer = struct {
    name: []const u8,
    entity: model.EntityId,
};

/// A `pub fn` member of an exported struct, read from its current definition
/// facts and labels.
pub const ExportedMember = struct {
    container: []const u8,
    name: []const u8,
    entity: model.EntityId,
    /// Null when the parameter list is variadic or the label is missing.
    parameters: ?u32,
    /// Null when the first parameter is not a receiver slot.
    receiver: ?Receiver,
};

/// The indexed Zig unit one local import path names, as the analyzer read it
/// from the graph before this unit was analyzed.
pub const Provider = struct {
    path: []const u8,
    unit: model.SourceUnitId,
    /// Whether the unit's analysis is current. A pending, stale, or failed
    /// provider still establishes the alias, but offers nothing to resolve to.
    current: bool,
    /// The provider's current exported functions. Empty unless `current`.
    exports: []const Export,
    /// The provider's current exported structs. Empty unless `current`.
    containers: []const ExportedContainer = &.{},
    /// The current exported members of those structs. Empty unless `current`.
    members: []const ExportedMember = &.{},
};

/// The label a definition carries when its unit exports it as a callable.
pub const export_label: model.ExtensionLabel = .{ .key = "zig.export", .value = "callable" };
/// The label a container definition carries when its unit exports it as a
/// struct other units may name ([ADR 031](../../docs/adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)).
pub const export_container_label: model.ExtensionLabel = .{ .key = "zig.export", .value = "container" };
/// The decimal parameter count of an exported member; absent when variadic.
pub const parameters_label_key = "zig.parameters";
/// The receiver slot of an exported member, a `Receiver` tag name; absent
/// when the first parameter is not a receiver slot.
pub const receiver_label_key = "zig.receiver";

/// What the analyzer hands the Zig frontend about the rest of the repository.
pub const Context = struct {
    /// False when the unit is analyzed without a graph to look providers up in.
    repository: bool,
    /// One entry per requested path that names an indexed, live Zig unit.
    providers: []const Provider,

    pub const empty: Context = .{ .repository = false, .providers = &.{} };

    fn provider(self: Context, path: []const u8) ?Provider {
        for (self.providers) |entry| {
            if (std.mem.eql(u8, entry.path, path)) return entry;
        }
        return null;
    }
};

/// The root-relative Zig file paths the unit's top-level import declarations
/// name, each once, so the analyzer can look them up before analysis.
pub fn localImportPaths(
    allocator: Allocator,
    root: ts.Node,
    source: []const u8,
    importer: []const u8,
) Allocator.Error![]const []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    var members = root.namedChildren();
    while (members.next()) |member| {
        if (!std.mem.eql(u8, member.kind(), "variable_declaration")) continue;
        const declaration = importDeclaration(member, source) orelse continue;
        const path = switch (try resolveImportPath(allocator, importer, declaration.literal)) {
            .file => |path| path,
            .package, .rejected => continue,
        };
        for (paths.items) |seen| {
            if (std.mem.eql(u8, seen, path)) break;
        } else try paths.append(allocator, path);
    }
    return paths.items;
}

/// Guards against unbounded recursion on pathological input. Exceeding it is
/// reported as an unsupported construct, never as an absence of calls.
const max_depth: u32 = 64;

/// The most distinct uncovered constructs reported one by one. The rest are
/// still reported, as one count.
const max_reported_kinds: usize = 16;

/// Where an uncovered construct was found.
const Placement = enum { top_level, container_member, returned_member, function_body };

/// Counts uncovered constructs by node kind and placement, so a unit full of
/// imports yields one diagnostic per kind rather than one per line.
const Uncovered = struct {
    const Entry = struct { kind: []const u8, placement: Placement, count: u32 };

    entries: [max_reported_kinds]Entry = undefined,
    len: usize = 0,
    overflow: u32 = 0,

    fn note(self: *Uncovered, kind: []const u8, placement: Placement) void {
        for (self.entries[0..self.len]) |*entry| {
            if (entry.placement == placement and std.mem.eql(u8, entry.kind, kind)) {
                entry.count += 1;
                return;
            }
        }
        if (self.len == max_reported_kinds) {
            self.overflow += 1;
            return;
        }
        self.entries[self.len] = .{ .kind = kind, .placement = placement, .count = 1 };
        self.len += 1;
    }

    fn report(self: *const Uncovered, builder: *contract.BatchBuilder) !void {
        for (self.entries[0..self.len]) |entry| {
            try builder.addDiagnostic(.unsupported_construct, switch (entry.placement) {
                .top_level => try builder.print(
                    "{d} top-level `{s}` outside this frontend's coverage",
                    .{ entry.count, entry.kind },
                ),
                .container_member => try builder.print(
                    "{d} `{s}` declared inside a top-level container, outside this frontend's coverage",
                    .{ entry.count, entry.kind },
                ),
                .returned_member => try builder.print(
                    "{d} `{s}` declared inside a container a function returns, outside this frontend's coverage",
                    .{ entry.count, entry.kind },
                ),
                .function_body => try builder.print(
                    "{d} `{s}` inside a function body, whose calls were not analyzed",
                    .{ entry.count, entry.kind },
                ),
            });
        }
        if (self.overflow > 0) {
            try builder.addDiagnostic(.unsupported_construct, try builder.print(
                "{d} further constructs of other kinds outside this frontend's coverage",
                .{self.overflow},
            ));
        }
    }
};

const container_kinds = [_]struct { node: []const u8, label: []const u8 }{
    .{ .node = "struct_declaration", .label = "struct" },
    .{ .node = "enum_declaration", .label = "enum" },
    .{ .node = "union_declaration", .label = "union" },
    .{ .node = "opaque_declaration", .label = "opaque" },
};

/// A top-level `const` whose value is a container expression, read token by
/// token so the name and the value are the ones the grammar places there.
const ContainerDeclaration = struct {
    name: ts.Node,
    value: ts.Node,
    label: []const u8,
};

/// One name declared at the top level of the unit, covered or not. Every one
/// counts when deciding what a bare name can mean.
const TopLevelName = struct {
    name: []const u8,
    /// The batch index of the covered function this name declares, if it is
    /// one.
    function: ?u32,
};

/// A top-level `[pub] const <alias> = @import("<literal>");`.
const ImportDeclaration = struct {
    node: ts.Node,
    /// As written.
    alias: []const u8,
    literal: []const u8,
    /// The alias as Zig reads it; set once an allocator is at hand.
    key: []const u8 = "",
};

/// Whether a top-level import declaration established a local import alias,
/// and if not, why.
const AliasState = union(enum) {
    established: Provider,
    /// A package or builtin import, which is not resolved and not reported
    /// beyond its uncovered declaration.
    package,
    declined: []const u8,
};

const Alias = struct {
    declaration: ImportDeclaration,
    state: AliasState,
};

/// A covered top-level container, whose direct members are read once every
/// top-level declaration has been.
const CoveredContainer = struct {
    index: u32,
    /// As written, for identity.
    name: []const u8,
    /// As Zig reads it, for lookup (`@"S"` is `S`).
    key: []const u8,
    value: ts.Node,
    /// Bound to a `struct` expression, so it may own call targets (ADR 031).
    is_struct: bool,
    /// Written `pub`, a struct, and declared once at the top level of a unit
    /// without `usingnamespace`: other units may name it.
    exported: bool,
};

/// The declarations of the container a member function sits in. A name in the
/// member's body may mean one of them rather than a top-level declaration.
const ContainerScope = struct {
    /// Every direct member name, fields included. The ADR 006 rules count
    /// these, which can only leave more names undecided.
    names: []const []const u8,
    /// Direct `fn`, `const`, and `var` declarations only: the names that are in
    /// lexical scope inside the container (ADR 031, Probe p08).
    declarations: []const []const u8,
    using_namespace: bool,
};

/// A named `fn` declared directly inside a covered top-level container.
const LocalMember = struct {
    container: []const u8,
    name: []const u8,
    /// The batch index of its definition.
    index: u32,
    /// The only declaration or field of its name in the container, with a
    /// body: a direct callable member (ADR 031).
    callable: bool,
    /// Null when the parameter list is variadic.
    parameters: ?u32,
    /// Null when the first parameter is not a receiver slot.
    receiver: ?Receiver,
};

/// One parameter of a function declaration.
const Parameter = struct {
    name: []const u8,
    /// Written `name: type` with no modifier such as `comptime`.
    plain: bool,
    type: ?ts.Node,
};

/// A function's parameter list.
const Signature = struct {
    parameters: []const Parameter,
    /// The list ends in `...`.
    variadic: bool,
};

/// A covered function whose body is walked for calls.
const FunctionBody = struct {
    index: u32,
    declaration: ts.Node,
    body: ts.Node,
    /// Set for a member function of a covered container.
    container: ?ContainerScope,
    /// The top-level function that returns that container, whose parameters
    /// and bindings are in scope in the member (ADR 038).
    enclosing: ?*const FunctionBody = null,
    /// The container this function returns, whose members are covered on
    /// their own and not as part of this body.
    returned: ?ts.Node = null,
    /// Read before the walk; empty until then.
    parameters: []const Parameter = &.{},
};

/// What the call walk of one unit needs to decide a callee.
const CallScope = struct {
    source: []const u8,
    names: []const TopLevelName,
    /// `usingnamespace` can bring declarations of any name into the unit's
    /// namespace, so no name is decided while one is present.
    using_namespace: bool,
    aliases: []const Alias,
    containers: []const CoveredContainer,
    members: []const LocalMember,
};

pub fn analyze(
    builder: *contract.BatchBuilder,
    input: contract.FrontendInput,
    tree: ts.Tree,
    context: Context,
) !void {
    const source = input.unit.bytes;
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(
            .analysis_failed,
            "the source unit does not parse cleanly, so no Zig assertions were derived from it",
        );
        return;
    }

    // Entities are scoped to the unit, not to where the unit currently sits.
    const scope: model.Scope = .{ .unit = input.unit.id };

    var uncovered: Uncovered = .{};
    var definitions: usize = 0;

    const gpa = builder.gpa;
    var names: std.ArrayList(TopLevelName) = .empty;
    defer names.deinit(gpa);
    var bodies: std.ArrayList(FunctionBody) = .empty;
    defer bodies.deinit(gpa);
    var containers: std.ArrayList(CoveredContainer) = .empty;
    defer containers.deinit(gpa);
    var imports: std.ArrayList(ImportDeclaration) = .empty;
    defer imports.deinit(gpa);
    var using_namespace = false;

    // Every name the top level declares, read before any definition is
    // recorded, so that an exported function is known to be the only
    // declaration of its name.
    var declared: std.ArrayList([]const u8) = .empty;
    defer declared.deinit(gpa);
    const arena = builder.allocator();
    const declares_using_namespace = try collectDeclaredNames(gpa, arena, root, source, &declared);

    var members = root.namedChildren();
    while (members.next()) |member| {
        const kind = member.kind();
        if (isComment(kind)) continue;

        if (std.mem.eql(u8, kind, "function_declaration")) {
            const name_node = member.childByFieldName("name") orelse {
                uncovered.note(kind, .top_level);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            const key = try nameOf(arena, name_node, source);
            const exported = isPub(member) and !declares_using_namespace and countOf(declared.items, key) == 1;
            const labels = [_]model.ExtensionLabel{ .{ .key = "zig.construct", .value = "function" }, export_label };
            const index = try addDefinition(
                builder,
                scope,
                member,
                name,
                "function",
                &.{},
                if (exported) &labels else labels[0..1],
                "named top-level `fn` declaration in the analyzed source unit",
            );
            try addDefines(builder, member, name, index);
            definitions += 1;
            try names.append(gpa, .{ .name = key, .function = index });
            if (member.childByFieldName("body")) |body| {
                try bodies.append(gpa, .{ .index = index, .declaration = member, .body = body, .container = null });
            }
            continue;
        }

        if (std.mem.eql(u8, kind, "variable_declaration")) {
            if (declaredIdentifier(member)) |identifier| {
                try names.append(gpa, .{ .name = try nameOf(arena, identifier, source), .function = null });
            }
            if (importDeclaration(member, source)) |found| {
                var declaration = found;
                declaration.key = try identifierKey(arena, declaration.alias);
                try imports.append(gpa, declaration);
            }
            const declaration = containerDeclaration(member) orelse {
                uncovered.note(kind, .top_level);
                continue;
            };
            const name = try builder.dupe(declaration.name.text(source));
            const key = try nameOf(arena, declaration.name, source);
            const is_struct = std.mem.eql(u8, declaration.label, "struct");
            const exported = is_struct and isPub(member) and !declares_using_namespace and countOf(declared.items, key) == 1;
            const labels = [_]model.ExtensionLabel{
                .{ .key = "zig.construct", .value = "container" },
                .{ .key = "zig.container", .value = declaration.label },
                export_container_label,
            };
            const index = try addDefinition(
                builder,
                scope,
                member,
                name,
                "container",
                &.{},
                if (exported) &labels else labels[0..2],
                "top-level `const` bound directly to a container expression in the analyzed source unit",
            );
            try addDefines(builder, member, name, index);
            definitions += 1;
            try containers.append(gpa, .{
                .index = index,
                .name = name,
                .key = key,
                .value = declaration.value,
                .is_struct = is_struct,
                .exported = exported,
            });
            continue;
        }

        if (std.mem.eql(u8, kind, "using_namespace_declaration")) using_namespace = true;
        uncovered.note(kind, .top_level);
    }

    const aliases = try builder.allocator().alloc(Alias, imports.items.len);
    for (imports.items, aliases) |declaration, *alias| {
        alias.* = .{
            .declaration = declaration,
            .state = try aliasState(builder, input.unit, context, names.items, using_namespace, declaration),
        };
        switch (alias.state) {
            .established => |provider| try builder.addDependency(provider.unit, try builder.print(
                "top-level `const {s} = @import(\"{s}\")` names this unit",
                .{ declaration.alias, declaration.literal },
            )),
            .package, .declined => {},
        }
    }

    // Members come after every top-level declaration, so a unit's top-level
    // definitions keep the batch order they had before members were covered.
    var local_members: std.ArrayList(LocalMember) = .empty;
    defer local_members.deinit(gpa);
    for (containers.items) |container| {
        const path = try builder.dupeSlice(&.{container.name});
        const container_scope = try containerScope(builder, source, container.value);
        var inner = container.value.namedChildren();
        while (inner.next()) |inner_member| {
            const kind = inner_member.kind();
            if (isComment(kind)) continue;
            if (!std.mem.eql(u8, kind, "function_declaration")) {
                uncovered.note(kind, .container_member);
                continue;
            }
            const name_node = inner_member.childByFieldName("name") orelse {
                uncovered.note(kind, .container_member);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            const key = try nameOf(arena, name_node, source);
            const summary = try memberSummary(builder, source, container, container_scope, inner_member, key);
            var labels: [5]model.ExtensionLabel = undefined;
            labels[0] = .{ .key = "zig.construct", .value = "function" };
            labels[1] = .{ .key = "zig.placement", .value = "container_member" };
            var label_count: usize = 2;
            if (container.exported and summary.callable and isPub(inner_member)) {
                labels[label_count] = export_label;
                label_count += 1;
                if (summary.parameters) |count| {
                    labels[label_count] = .{ .key = parameters_label_key, .value = try builder.print("{d}", .{count}) };
                    label_count += 1;
                }
                if (summary.receiver) |receiver| {
                    labels[label_count] = .{ .key = receiver_label_key, .value = @tagName(receiver) };
                    label_count += 1;
                }
            }
            const index = try addDefinition(
                builder,
                scope,
                inner_member,
                name,
                "function",
                path,
                labels[0..label_count],
                "named `fn` declared directly inside a covered top-level container in the analyzed source unit",
            );
            try local_members.append(gpa, .{
                .container = container.key,
                .name = key,
                .index = index,
                .callable = summary.callable,
                .parameters = summary.parameters,
                .receiver = summary.receiver,
            });
            try builder.addRelationship(.{
                .kind = .defines,
                .source = .{ .entity = container.index },
                .target = .{ .local = index },
                .evidence = evidenceOf(builder, inner_member, name),
                .resolution = .{ .fact = .{
                    .method = "declared directly inside this top-level container",
                } },
            });
            if (inner_member.childByFieldName("body")) |body| {
                try bodies.append(gpa, .{
                    .index = index,
                    .declaration = inner_member,
                    .body = body,
                    .container = container_scope,
                });
            }
        }
    }

    // A top-level function that returns a container is how Zig writes a generic
    // type, and the container's functions are that type's functions (ADR 038).
    // They come last, so every other definition keeps its batch order. They
    // are no call targets: nothing here evaluates the call that makes the type.
    var generics: std.ArrayList(FunctionBody) = .empty;
    defer generics.deinit(gpa);
    for (bodies.items) |*body| {
        if (body.container != null) continue;
        body.returned = returnedContainer(body.body) orelse continue;
        try generics.append(gpa, body.*);
    }
    for (generics.items) |*generic| {
        const value = generic.returned.?;
        const path = try builder.dupeSlice(&.{try builder.dupe(generic.declaration.childByFieldName("name").?.text(source))});
        const container_scope = try containerScope(builder, source, value);
        var inner = value.namedChildren();
        while (inner.next()) |member| {
            const kind = member.kind();
            if (isComment(kind)) continue;
            const name_node = (if (std.mem.eql(u8, kind, "function_declaration")) member.childByFieldName("name") else null) orelse {
                uncovered.note(kind, .returned_member);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            const index = try addDefinition(
                builder,
                scope,
                member,
                name,
                "function",
                path,
                &.{ .{ .key = "zig.construct", .value = "function" }, .{ .key = "zig.placement", .value = "returned_container_member" } },
                "named `fn` declared directly inside the container a top-level function of the analyzed source unit returns",
            );
            try builder.addRelationship(.{
                .kind = .defines,
                .source = .{ .entity = generic.index },
                .target = .{ .local = index },
                .evidence = evidenceOf(builder, member, name),
                .resolution = .{ .fact = .{
                    .method = "declared directly inside the container this top-level function returns",
                } },
            });
            if (member.childByFieldName("body")) |body| {
                try bodies.append(gpa, .{
                    .index = index,
                    .declaration = member,
                    .body = body,
                    .container = container_scope,
                    .enclosing = generic,
                });
            }
        }
    }

    const unit_scope: CallScope = .{
        .source = source,
        .names = names.items,
        .using_namespace = using_namespace,
        .aliases = aliases,
        .containers = containers.items,
        .members = local_members.items,
    };
    var too_deep = false;
    for (bodies.items) |body| {
        var function = body;
        function.parameters = (try signatureOf(builder.allocator(), source, function.declaration)).parameters;
        var locals: std.ArrayList([]const u8) = .empty;
        defer locals.deinit(gpa);
        try collectParameters(gpa, arena, source, function.declaration, &locals);
        try collectBindings(gpa, arena, source, function.body, &locals, 0);
        if (function.enclosing) |enclosing| {
            try collectParameters(gpa, arena, source, enclosing.declaration, &locals);
            // The container itself is left out: what its other functions bind
            // is not in scope here.
            var statements = enclosing.body.namedChildren();
            while (statements.next()) |statement| {
                if (returnedBy(statement) == null) try collectBindings(gpa, arena, source, statement, &locals, 0);
            }
        }
        try walkCalls(builder, unit_scope, function, locals.items, function.body, &uncovered, &too_deep, 0);
    }

    try uncovered.report(builder);
    try reportDeclinedAliases(builder, aliases);
    if (too_deep) {
        try builder.addDiagnostic(
            .unsupported_construct,
            "a function body nested deeper than this frontend traverses was not analyzed for calls",
        );
    }
    if (definitions == 0) {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no top-level function or container",
        );
    }
}

/// Appends every name the unit's top level declares, covered or not, and
/// returns whether the top level has a `usingnamespace` declaration.
fn collectDeclaredNames(
    gpa: Allocator,
    arena: Allocator,
    root: ts.Node,
    source: []const u8,
    out: *std.ArrayList([]const u8),
) Allocator.Error!bool {
    var using_namespace = false;
    var members = root.namedChildren();
    while (members.next()) |member| {
        const kind = member.kind();
        if (std.mem.eql(u8, kind, "function_declaration")) {
            if (member.childByFieldName("name")) |name| try out.append(gpa, try nameOf(arena, name, source));
        } else if (std.mem.eql(u8, kind, "variable_declaration")) {
            if (declaredIdentifier(member)) |identifier| try out.append(gpa, try nameOf(arena, identifier, source));
        } else if (std.mem.eql(u8, kind, "using_namespace_declaration")) {
            using_namespace = true;
        }
    }
    return using_namespace;
}

/// Every name a container declares directly, fields included, and whether it
/// has a `usingnamespace` declaration. Counting fields can only leave more
/// names undecided.
fn containerScope(builder: *contract.BatchBuilder, source: []const u8, value: ts.Node) !ContainerScope {
    const allocator = builder.allocator();
    var names: std.ArrayList([]const u8) = .empty;
    var declarations: std.ArrayList([]const u8) = .empty;
    var using_namespace = false;
    var members = value.namedChildren();
    while (members.next()) |member| {
        const kind = member.kind();
        if (std.mem.eql(u8, kind, "container_field")) {
            if (member.childByFieldName("name")) |name| try names.append(allocator, try nameOf(allocator, name, source));
        } else if (std.mem.eql(u8, kind, "function_declaration")) {
            if (member.childByFieldName("name")) |name| {
                const key = try nameOf(allocator, name, source);
                try names.append(allocator, key);
                try declarations.append(allocator, key);
            }
        } else if (std.mem.eql(u8, kind, "variable_declaration")) {
            if (declaredIdentifier(member)) |identifier| {
                const key = try nameOf(allocator, identifier, source);
                try names.append(allocator, key);
                try declarations.append(allocator, key);
            }
        } else if (std.mem.eql(u8, kind, "using_namespace_declaration")) {
            using_namespace = true;
        }
    }
    return .{ .names = names.items, .declarations = declarations.items, .using_namespace = using_namespace };
}

/// What the call rules of ADR 031 need to know about one direct member `fn`.
const MemberSummary = struct {
    callable: bool,
    parameters: ?u32,
    receiver: ?Receiver,
};

/// Reads a member `fn` of `container`, whose name as Zig reads it is `name`:
/// whether it is the container's only declaration or field of that name and
/// has a body, how many parameters it takes, and whether its first parameter
/// is a receiver slot written with the container's own name.
fn memberSummary(
    builder: *contract.BatchBuilder,
    source: []const u8,
    container: CoveredContainer,
    container_scope: ContainerScope,
    declaration: ts.Node,
    name: []const u8,
) !MemberSummary {
    const signature = try signatureOf(builder.allocator(), source, declaration);
    const callable = declaration.childByFieldName("body") != null and countOf(container_scope.names, name) == 1;
    var receiver: ?Receiver = null;
    // A declaration of the container's own name inside it would make the
    // slot's type ambiguous (Probe p07).
    if (signature.parameters.len > 0 and countOf(container_scope.declarations, container.key) == 0) {
        const first = signature.parameters[0];
        if (first.plain) {
            if (first.type) |written| {
                if (try typeShape(builder.allocator(), source, written)) |shape| {
                    if (shape.qualifier == null and sameName(shape.name, container.key)) receiver = shape.kind;
                }
            }
        }
    }
    return .{
        .callable = callable,
        .parameters = if (signature.variadic) null else @intCast(signature.parameters.len),
        .receiver = receiver,
    };
}

/// The parameters a function declaration writes, in order. A trailing `...`
/// is not a parameter; it makes the list variadic.
fn signatureOf(allocator: Allocator, source: []const u8, declaration: ts.Node) !Signature {
    var parameters: std.ArrayList(Parameter) = .empty;
    var variadic = false;
    var children = declaration.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "parameters")) continue;
        var list = child.namedChildren();
        while (list.next()) |parameter| {
            if (!std.mem.eql(u8, parameter.kind(), "parameter")) continue;
            const name = parameter.childByFieldName("name") orelse {
                variadic = true;
                continue;
            };
            try parameters.append(allocator, .{
                .name = try nameOf(allocator, name, source),
                .plain = isPlainParameter(parameter),
                .type = parameter.childByFieldName("type"),
            });
        }
    }
    return .{ .parameters = parameters.items, .variadic = variadic };
}

/// Whether a parameter is written exactly `name: type`, with no `comptime`,
/// `noalias`, or other token.
fn isPlainParameter(parameter: ts.Node) bool {
    const count = parameter.childCount();
    var index: u32 = 0;
    var named: u32 = 0;
    while (index < count) : (index += 1) {
        const token = parameter.childAt(index) orelse continue;
        const kind = token.kind();
        if (isComment(kind)) continue;
        if (token.isNamed()) {
            named += 1;
        } else if (!std.mem.eql(u8, kind, ":")) {
            return false;
        }
    }
    return named == 2;
}

/// A written type that names a struct directly or through one pointer. Names
/// are as Zig reads them.
const TypeShape = struct {
    kind: Receiver,
    /// The import alias in `alias.S`, `*alias.S`, or `*const alias.S`.
    qualifier: ?[]const u8,
    name: []const u8,
};

/// Reads the six written type shapes ADR 031 rule 3 admits, as the pinned
/// grammar parses them. `*alias.S` parses as `(*alias).S`; Zig reads it as a
/// pointer to `alias.S`, and so does this. Anything else is null.
fn typeShape(allocator: Allocator, source: []const u8, node: ts.Node) Allocator.Error!?TypeShape {
    const kind = node.kind();
    if (std.mem.eql(u8, kind, "identifier")) {
        return .{ .kind = .value, .qualifier = null, .name = try nameOf(allocator, node, source) };
    }
    if (std.mem.eql(u8, kind, "pointer_type")) {
        const pointer = pointerShape(node) orelse return null;
        if (!std.mem.eql(u8, pointer.target.kind(), "identifier")) return null;
        return .{ .kind = pointer.kind, .qualifier = null, .name = try nameOf(allocator, pointer.target, source) };
    }
    if (std.mem.eql(u8, kind, "field_expression")) {
        const object = node.childByFieldName("object") orelse return null;
        const member = node.childByFieldName("member") orelse return null;
        if (!std.mem.eql(u8, member.kind(), "identifier")) return null;
        const object_kind = object.kind();
        if (std.mem.eql(u8, object_kind, "identifier")) {
            return .{ .kind = .value, .qualifier = try nameOf(allocator, object, source), .name = try nameOf(allocator, member, source) };
        }
        if (std.mem.eql(u8, object_kind, "pointer_type")) {
            const pointer = pointerShape(object) orelse return null;
            if (!std.mem.eql(u8, pointer.target.kind(), "identifier")) return null;
            return .{ .kind = pointer.kind, .qualifier = try nameOf(allocator, pointer.target, source), .name = try nameOf(allocator, member, source) };
        }
    }
    return null;
}

/// A `pointer_type` whose anonymous tokens are exactly `*` or `*` `const`,
/// over one named node. `[*]`, `volatile`, `align`, and `allowzero` are not.
fn pointerShape(node: ts.Node) ?struct { kind: Receiver, target: ts.Node } {
    var target: ?ts.Node = null;
    var star = false;
    var is_const = false;
    const count = node.childCount();
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const token = node.childAt(index) orelse continue;
        const kind = token.kind();
        if (isComment(kind)) continue;
        if (token.isNamed()) {
            if (target != null) return null;
            target = token;
            continue;
        }
        if (target != null) return null;
        if (!star and std.mem.eql(u8, kind, "*")) {
            star = true;
        } else if (star and !is_const and std.mem.eql(u8, kind, "const")) {
            is_const = true;
        } else {
            return null;
        }
    }
    if (!star) return null;
    return .{ .kind = if (is_const) .const_pointer else .pointer, .target = target orelse return null };
}

/// How many arguments a call passes.
fn argumentCount(call: ts.Node) u32 {
    const arguments = call.childByFieldName("arguments") orelse return 0;
    var count: u32 = 0;
    var values = arguments.namedChildren();
    while (values.next()) |value| {
        if (!isComment(value.kind())) count += 1;
    }
    return count;
}

/// How many of `names` may mean `name`, every name as Zig reads it. A name
/// this frontend could not decode may mean any name, so it counts against
/// every other; an undecodable `name` collides with everything. Either way a
/// check for uniqueness or absence fails rather than proves.
fn countOf(names: []const []const u8, name: []const u8) usize {
    if (isUnknown(name)) return names.len + 1;
    var count: usize = 0;
    for (names) |entry| {
        if (isUnknown(entry) or sameName(entry, name)) count += 1;
    }
    return count;
}

/// Stands for a quoted identifier `@"..."` whose string literal does not
/// decode. Recognized by address, so no decoded name can equal it.
const unknown_name: []const u8 = "@\"?\"";

fn isUnknown(name: []const u8) bool {
    return name.ptr == unknown_name.ptr and name.len == unknown_name.len;
}

/// Whether two names, as Zig reads them, are provably the same.
fn sameName(a: []const u8, b: []const u8) bool {
    return !isUnknown(a) and !isUnknown(b) and std.mem.eql(u8, a, b);
}

/// The name an identifier written `text` declares or refers to: `@"f"` and `f`
/// are the same name to Zig. Null when a quoted identifier's string literal
/// does not decode, or decodes to nothing.
pub fn identifierName(allocator: Allocator, text: []const u8) Allocator.Error!?[]const u8 {
    if (!std.mem.startsWith(u8, text, "@\"")) return text;
    if (text.len < 3 or text[text.len - 1] != '"') return null;
    const decoded = std.zig.string_literal.parseAlloc(allocator, text[1..]) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLiteral => return null,
    };
    if (decoded.len == 0) return null;
    return decoded;
}

/// `identifierName` of a written name, with `unknown_name` for one that does
/// not decode.
fn identifierKey(allocator: Allocator, text: []const u8) Allocator.Error![]const u8 {
    return (try identifierName(allocator, text)) orelse unknown_name;
}

fn nameOf(allocator: Allocator, node: ts.Node, source: []const u8) Allocator.Error![]const u8 {
    return identifierKey(allocator, node.text(source));
}

/// Whether a declaration is written with `pub`.
fn isPub(node: ts.Node) bool {
    const count = node.childCount();
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const token = node.childAt(index) orelse continue;
        if (token.isNamed()) continue;
        if (std.mem.eql(u8, token.kind(), "pub")) return true;
    }
    return false;
}

/// Decides whether one import declaration establishes a local import alias
/// ([ADR 006](../../docs/adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)).
fn aliasState(
    builder: *contract.BatchBuilder,
    unit: contract.SourceUnit,
    context: Context,
    names: []const TopLevelName,
    using_namespace: bool,
    declaration: ImportDeclaration,
) !AliasState {
    const path = switch (try resolveImportPath(builder.allocator(), unit.path, declaration.literal)) {
        .package => return .package,
        .rejected => |reason| return .{ .declined = reason },
        .file => |path| path,
    };
    if (!context.repository) {
        return .{ .declined = "the unit was analyzed without repository context to find the imported unit in" };
    }
    const provider = context.provider(path) orelse return .{ .declined = try builder.print(
        "no indexed Zig source unit has the path `{s}`",
        .{path},
    ) };
    if (provider.unit == unit.id) return .{ .declined = "the path names the analyzed unit itself" };

    if (isUnknown(declaration.key)) {
        return .{ .declined = "the alias is a quoted identifier whose string literal does not decode" };
    }
    var declared: usize = 0;
    for (names) |entry| {
        if (isUnknown(entry.name) or sameName(entry.name, declaration.key)) declared += 1;
    }
    if (declared != 1) return .{ .declined = "the unit's top level declares this name more than once" };
    if (using_namespace) {
        return .{ .declined = "the unit has a `usingnamespace` declaration, which can bring another declaration of this name into scope" };
    }
    return .{ .established = provider };
}

fn reportDeclinedAliases(builder: *contract.BatchBuilder, aliases: []const Alias) !void {
    var reported: usize = 0;
    var overflow: usize = 0;
    for (aliases) |alias| {
        const reason = switch (alias.state) {
            .declined => |reason| reason,
            .established, .package => continue,
        };
        if (reported == max_reported_kinds) {
            overflow += 1;
            continue;
        }
        reported += 1;
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "`const {s} = @import(\"{s}\")` establishes no local import alias: {s}",
            .{ alias.declaration.alias, alias.declaration.literal, reason },
        ));
    }
    if (overflow > 0) {
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "{d} further Zig file imports establish no local import alias",
            .{overflow},
        ));
    }
}

/// Reads `[pub] const <identifier> = @import("<literal>");` from the
/// declaration's tokens in order. Returns null for anything else: `var`, a type
/// annotation, `extern` or `export`, an argument that is not one plain string
/// literal, or an import used inside a larger expression.
fn importDeclaration(node: ts.Node, source: []const u8) ?ImportDeclaration {
    var is_const = false;
    var alias: ?ts.Node = null;
    var value: ?ts.Node = null;

    const count = node.childCount();
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const token = node.childAt(index) orelse continue;
        const kind = token.kind();
        if (isComment(kind)) continue;
        if (!token.isNamed()) {
            if (std.mem.eql(u8, kind, "const")) {
                is_const = true;
            } else if (!std.mem.eql(u8, kind, "pub") and !std.mem.eql(u8, kind, "=") and !std.mem.eql(u8, kind, ";")) {
                return null;
            }
            continue;
        }
        if (alias == null) {
            if (!std.mem.eql(u8, kind, "identifier")) return null;
            alias = token;
            continue;
        }
        if (value != null) return null;
        value = token;
    }
    if (!is_const) return null;
    const call = value orelse return null;
    if (!std.mem.eql(u8, call.kind(), "builtin_function")) return null;

    var builtin: ?ts.Node = null;
    var arguments: ?ts.Node = null;
    var parts = call.namedChildren();
    while (parts.next()) |part| {
        const kind = part.kind();
        if (std.mem.eql(u8, kind, "builtin_identifier")) {
            builtin = part;
        } else if (std.mem.eql(u8, kind, "arguments")) {
            arguments = part;
        } else if (!isComment(kind)) {
            return null;
        }
    }
    if (!std.mem.eql(u8, (builtin orelse return null).text(source), "@import")) return null;

    var string: ?ts.Node = null;
    var values = (arguments orelse return null).namedChildren();
    while (values.next()) |argument| {
        if (isComment(argument.kind())) continue;
        if (string != null or !std.mem.eql(u8, argument.kind(), "string")) return null;
        string = argument;
    }

    var literal: []const u8 = "";
    var content = (string orelse return null).namedChildren();
    while (content.next()) |piece| {
        // An escape sequence spells a path differently from its bytes, and a
        // second content node can only follow one.
        if (!std.mem.eql(u8, piece.kind(), "string_content") or literal.len != 0) return null;
        literal = piece.text(source);
    }
    return .{ .node = node, .alias = alias.?.text(source), .literal = literal };
}

/// The names a function's own parameters bind.
fn collectParameters(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    source: []const u8,
    declaration: ts.Node,
    locals: *std.ArrayList([]const u8),
) !void {
    var children = declaration.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "parameters")) continue;
        var parameters = child.namedChildren();
        while (parameters.next()) |parameter| {
            const name = parameter.childByFieldName("name") orelse continue;
            try locals.append(gpa, try nameOf(arena, name, source));
        }
    }
}

/// Every name a function body binds anywhere: `const` and `var` declarations
/// (including destructuring), capture payloads, and parameters of nested
/// function types. Scope is ignored on purpose. Treating a binding as visible
/// everywhere in the body can only leave more calls unresolved, never resolve
/// one wrongly.
fn collectBindings(
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    source: []const u8,
    node: ts.Node,
    locals: *std.ArrayList([]const u8),
    depth: u32,
) !void {
    // Calls below the depth limit are not recorded either, and a binding can
    // only shadow calls in its own block or deeper.
    if (depth >= max_depth) return;

    const kind = node.kind();
    if (std.mem.eql(u8, kind, "payload")) {
        var captures = node.namedChildren();
        while (captures.next()) |capture| {
            if (std.mem.eql(u8, capture.kind(), "identifier")) try locals.append(gpa, try nameOf(arena, capture, source));
        }
        return;
    }
    if (std.mem.eql(u8, kind, "parameter")) {
        if (node.childByFieldName("name")) |name| try locals.append(gpa, try nameOf(arena, name, source));
    }

    // A `const` or `var` keyword binds the identifier that follows it.
    const count = node.childCount();
    var binds_next = false;
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const child = node.childAt(index) orelse continue;
        const child_kind = child.kind();
        if (isComment(child_kind)) continue;
        if (!child.isNamed()) {
            binds_next = std.mem.eql(u8, child_kind, "const") or std.mem.eql(u8, child_kind, "var");
            continue;
        }
        if (binds_next and std.mem.eql(u8, child_kind, "identifier")) {
            try locals.append(gpa, try nameOf(arena, child, source));
        } else {
            try collectBindings(gpa, arena, source, child, locals, depth + 1);
        }
        binds_next = false;
    }
}

fn walkCalls(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    node: ts.Node,
    uncovered: *Uncovered,
    too_deep: *bool,
    depth: u32,
) !void {
    if (depth >= max_depth) {
        too_deep.* = true;
        return;
    }

    const kind = node.kind();
    if (containerLabel(kind) != null) {
        // A container opens its own namespace, where a bare name may mean one
        // of its members instead.
        if (function.returned) |returned| if (returned.startByte() == node.startByte()) return;
        uncovered.note(kind, .function_body);
        return;
    }
    if (std.mem.eql(u8, kind, "call_expression")) {
        if (node.childByFieldName("function")) |callee| {
            try emitCall(builder, scope, function, locals, node, callee);
        }
    }

    var children = node.namedChildren();
    while (children.next()) |child| {
        try walkCalls(builder, scope, function, locals, child, uncovered, too_deep, depth + 1);
    }
}

fn emitCall(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    call: ts.Node,
    callee: ts.Node,
) !void {
    // The callee as the source wrote it: the evidence for this claim, and the
    // thing the designator is read out of rather than the designator itself.
    const written = try builder.dupe(callee.text(scope.source));
    if (written.len == 0) return;

    const decision = try decideCallee(builder, scope, function, locals, callee, argumentCount(call));
    try builder.addRelationship(.{
        .kind = .calls,
        .source = .{ .entity = function.index },
        .target = switch (decision) {
            .local => |local| .{ .local = local.index },
            .external => |external| .{ .external = external.target },
            .unresolved => .{ .designator = try calleeDesignator(builder, scope, function, locals, callee) },
        },
        .evidence = evidenceOf(builder, call, written),
        .resolution = switch (decision) {
            .local => |local| .{ .fact = .{ .method = local.method } },
            .external => |external| .{ .fact = .{ .method = external.method } },
            .unresolved => |explanation| .{ .unresolved = .{
                .missing = .target_entity,
                .explanation = explanation,
            } },
        },
    });
}

/// The resolution method of each call rule. Each names its rule, so a fact's
/// evidence says which rule produced it.
const bare_method = "bare rule: bare callee naming the one top-level declaration of that name in the analyzed source unit, a function";
const alias_method = "relative-import rule: callee qualified by a top-level `@import` alias of a relative Zig file path, naming the one exported top-level `pub fn` of that name in the imported source unit";
const container_method = "container-qualified rule (ADR 031 rule 1): callee qualified by a top-level struct of the analyzed source unit, naming that struct's one direct `fn` member of that name";
const imported_container_method = "container-qualified rule (ADR 031 rule 2): callee qualified by a top-level `@import` alias of a relative Zig file path and an exported struct of the imported unit, naming that struct's one exported `pub fn` member of that name";
const receiver_method = "typed-receiver rule (ADR 031 rule 3): call through a parameter written as a struct, a pointer to it, or a const pointer to it, naming the struct's one direct `fn` member whose receiver slot accepts the receiver and whose parameter count matches the call";

/// The name an unresolved callee designates, and the scope the source wrote in
/// front of it.
///
/// A qualifier is recorded only for a path rooted in a top-level `@import`
/// alias, because that is the one prefix this frontend knows to name a scope. A
/// call through a value — `self.bucket()` — keeps the member name and records
/// no qualifier, because `self` is a value and naming it a scope would be a
/// claim this frontend cannot make. A computed callee reaches no identifier at
/// all and records an empty name: nothing can find it by name, which is the
/// answer, rather than the call's text standing in for one.
fn calleeDesignator(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    callee: ts.Node,
) !model.Designator {
    const kind = callee.kind();
    if (std.mem.eql(u8, kind, "identifier")) {
        return .{ .name = try builder.dupe(callee.text(scope.source)) };
    }
    if (std.mem.eql(u8, kind, "field_expression")) {
        if (callee.childByFieldName("member")) |member| {
            if (std.mem.eql(u8, member.kind(), "identifier")) {
                const name = try builder.dupe(member.text(scope.source));
                const prefix = callee.childByFieldName("object") orelse return .{ .name = name };
                if (!try namesAnImportedScope(builder.allocator(), scope, function, locals, prefix)) return .{ .name = name };
                return .{ .name = name, .qualifier = try builder.dupe(prefix.text(scope.source)) };
            }
        }
    }
    return .{ .name = "" };
}

/// Whether a callee's prefix is a path of names rooted in a top-level `@import`
/// alias that nothing in scope may give another meaning.
///
/// The conditions are the ones `decideQualified` asks before it resolves
/// through an alias, for the same reason: a local, a container member, or a
/// `usingnamespace` can make the root name mean something that is not the
/// import.
fn namesAnImportedScope(
    allocator: Allocator,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    prefix: ts.Node,
) Allocator.Error!bool {
    const written = pathRoot(scope.source, prefix) orelse return false;
    const root = (try identifierName(allocator, written)) orelse return false;
    if (countOf(locals, root) != 0) return false;
    if (function.container) |container| {
        if (container.using_namespace) return false;
        if (countOf(container.names, root) != 0) return false;
    }
    if (scope.using_namespace) return false;
    for (scope.aliases) |alias| {
        if (sameName(alias.declaration.key, root)) return true;
    }
    return false;
}

/// The identifier `a`, given `a`, `a.b`, or `a.b.c`. Null for anything else,
/// including a path rooted in a call, an index, or a parenthesized expression.
fn pathRoot(source: []const u8, node: ts.Node) ?[]const u8 {
    var current = node;
    while (true) {
        const kind = current.kind();
        if (std.mem.eql(u8, kind, "identifier")) return current.text(source);
        if (!std.mem.eql(u8, kind, "field_expression")) return null;
        const member = current.childByFieldName("member") orelse return null;
        if (!std.mem.eql(u8, member.kind(), "identifier")) return null;
        current = current.childByFieldName("object") orelse return null;
    }
}

/// A fact to a definition of the analyzed unit, and the rule that produced it.
const Resolved = struct { index: u32, method: []const u8 };
/// A fact to a definition of another unit, and the rule that produced it.
const Reached = struct { target: contract.ExternalTarget, method: []const u8 };

const CallDecision = union(enum) {
    local: Resolved,
    external: Reached,
    unresolved: []const u8,
};

const undecodable_callee = "a name in the callee is a quoted identifier `@\"...\"` whose string literal does not decode, so what it names cannot be established";

fn decideCallee(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    callee: ts.Node,
    arguments: u32,
) !CallDecision {
    const arena = builder.allocator();
    const kind = callee.kind();
    if (std.mem.eql(u8, kind, "identifier")) {
        const name = try nameOf(arena, callee, scope.source);
        if (isUnknown(name)) return .{ .unresolved = undecodable_callee };
        return decideName(scope, function, locals, name);
    }
    if (std.mem.eql(u8, kind, "field_expression")) {
        const object = callee.childByFieldName("object");
        const member = callee.childByFieldName("member");
        if (object != null and member != null and std.mem.eql(u8, member.?.kind(), "identifier")) {
            const name = try nameOf(arena, member.?, scope.source);
            if (isUnknown(name)) return .{ .unresolved = undecodable_callee };
            const object_kind = object.?.kind();
            if (std.mem.eql(u8, object_kind, "identifier")) {
                const qualifier = try nameOf(arena, object.?, scope.source);
                if (isUnknown(qualifier)) return .{ .unresolved = undecodable_callee };
                if (countOf(locals, qualifier) != 0) {
                    if (parameterNamed(function, qualifier)) |parameter| {
                        return decideReceiver(builder, scope, function, locals, parameter, name, arguments);
                    }
                    return .{ .unresolved = "the qualifier is a parameter or local binding in the enclosing function, and calls through values are not resolved" };
                }
                if (coveredStruct(scope, qualifier) or nestedOnly(scope, function, qualifier)) {
                    return decideContainer(scope, function, locals, qualifier, name);
                }
                return decideQualified(builder, scope, function, locals, qualifier, name);
            }
            if (try importedOwner(arena, scope.source, object.?)) |owner| {
                if (isUnknown(owner.alias) or isUnknown(owner.container)) return .{ .unresolved = undecodable_callee };
                if (countOf(locals, owner.alias) != 0) {
                    return .{ .unresolved = "the callee is reached through a member of a parameter or local binding, and calls through values and field chains are not resolved" };
                }
                return decideImportedContainer(builder, scope, function, locals, owner.alias, owner.container, name);
            }
        }
    }
    return .{ .unresolved = "the callee is not a bare name, a name qualified by a local import alias or a struct, or a call through a typed parameter; longer field chains, values, and computed callees are not resolved" };
}

fn decideName(scope: CallScope, function: FunctionBody, locals: []const []const u8, name: []const u8) CallDecision {
    if (countOf(locals, name) != 0) {
        return .{ .unresolved = "a parameter or local binding in the enclosing function has this name" };
    }
    if (function.container) |container| {
        if (container.using_namespace) {
            return .{ .unresolved = "the enclosing container has a `usingnamespace` declaration, which can bring another declaration of this name into scope" };
        }
        if (countOf(container.names, name) != 0) {
            return .{ .unresolved = "the enclosing container declares a member of this name, and container members are not resolved as call targets" };
        }
    }
    if (scope.using_namespace) {
        return .{ .unresolved = "the unit has a `usingnamespace` declaration, which can bring another declaration of this name into scope" };
    }

    var matches: u32 = 0;
    var target: ?u32 = null;
    for (scope.names) |entry| {
        if (!isUnknown(entry.name) and !sameName(entry.name, name)) continue;
        matches += 1;
        target = entry.function;
    }
    return switch (matches) {
        0 => .{ .unresolved = "no top-level declaration of this name exists in the analyzed source unit" },
        1 => if (target) |index|
            .{ .local = .{ .index = index, .method = bare_method } }
        else
            .{ .unresolved = "the one top-level declaration of this name is not a covered function" },
        else => .{ .unresolved = "more than one top-level declaration in the analyzed source unit has this name" },
    };
}

/// Decides `qualifier.member(...)` under ADR 006: only a local import alias
/// qualifies a name another unit's analysis established.
fn decideQualified(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    qualifier: []const u8,
    member: []const u8,
) !CallDecision {
    const provider = switch (try lookUpAlias(builder, scope, function, locals, qualifier)) {
        .provider => |provider| provider,
        .unresolved => |reason| return .{ .unresolved = reason },
    };
    if (!provider.current) {
        return .{ .unresolved = "the imported source unit's analysis is not current, so it offers no target" };
    }

    var matches: u32 = 0;
    var target: ?model.EntityId = null;
    for (provider.exports) |candidate| {
        if (!sameName(candidate.name, member)) continue;
        matches += 1;
        target = candidate.entity;
    }
    return switch (matches) {
        0 => .{ .unresolved = "the imported source unit has no current top-level `pub fn` of this name that its top level declares once" },
        1 => .{ .external = .{ .target = .{ .entity = target.?, .provider = provider.unit }, .method = alias_method } },
        else => .{ .unresolved = "the imported source unit exports more than one current function of this name" },
    };
}

const AliasLookup = union(enum) {
    provider: Provider,
    unresolved: []const u8,
};

/// Whether `qualifier` is an established local import alias nothing in scope
/// gives another meaning, under ADR 006's checks.
fn lookUpAlias(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    qualifier: []const u8,
) !AliasLookup {
    if (countOf(locals, qualifier) != 0) {
        return .{ .unresolved = "the qualifier is a parameter or local binding in the enclosing function, and calls through values are not resolved" };
    }
    if (function.container) |container| {
        if (container.using_namespace) {
            return .{ .unresolved = "the enclosing container has a `usingnamespace` declaration, which can bring another declaration of the qualifier's name into scope" };
        }
        if (countOf(container.names, qualifier) != 0) {
            return .{ .unresolved = "the enclosing container declares a member with the qualifier's name" };
        }
    }
    if (scope.using_namespace) {
        return .{ .unresolved = "the unit has a `usingnamespace` declaration, which can bring another declaration of the qualifier's name into scope" };
    }

    const alias = for (scope.aliases) |alias| {
        if (sameName(alias.declaration.key, qualifier)) break alias;
    } else return .{ .unresolved = "the qualifier is not a top-level `@import` alias of a Zig file" };

    return switch (alias.state) {
        .package => .{ .unresolved = "the qualifier is bound to a package or builtin `@import`, which is not resolved" },
        .declined => |reason| .{ .unresolved = try builder.print(
            "the qualifier's `@import` establishes no local import alias: {s}",
            .{reason},
        ) },
        .established => |provider| .{ .provider = provider },
    };
}

/// Whether `name` denotes the one top-level declaration of that name from
/// inside `function`, under ADR 031's shared checks. Null when it does;
/// otherwise the reason it does not.
fn denotesTopLevel(scope: CallScope, function: FunctionBody, locals: []const []const u8, name: []const u8) ?[]const u8 {
    if (countOf(locals, name) != 0) {
        return "a parameter or local binding in the enclosing function has the struct's name";
    }
    if (function.container) |container| {
        if (container.using_namespace) {
            return "the enclosing container has a `usingnamespace` declaration, which can bring another declaration of the struct's name into scope";
        }
        // Fields are not in lexical scope (Probe p08); declarations are.
        if (countOf(container.declarations, name) != 0) {
            return if (topLevelCount(scope, name) != 0)
                "the enclosing container and the unit's top level both declare the struct's name, which Zig rejects as an ambiguous reference"
            else
                "the struct's name names a declaration nested in the enclosing container, which these rules do not resolve";
        }
    }
    if (scope.using_namespace) {
        return "the unit has a `usingnamespace` declaration, which can bring another declaration of the struct's name into scope";
    }
    return switch (topLevelCount(scope, name)) {
        0 => "no top-level declaration of the analyzed source unit has the struct's name",
        1 => null,
        else => "more than one top-level declaration in the analyzed source unit has the struct's name",
    };
}

/// How many top-level declarations may mean `name`, as `countOf` counts.
fn topLevelCount(scope: CallScope, name: []const u8) usize {
    if (isUnknown(name)) return scope.names.len + 1;
    var count: usize = 0;
    for (scope.names) |entry| {
        if (isUnknown(entry.name) or sameName(entry.name, name)) count += 1;
    }
    return count;
}

/// Whether a covered top-level container of the unit named `name` is a struct.
fn coveredStruct(scope: CallScope, name: []const u8) bool {
    for (scope.containers) |container| {
        if (container.is_struct and sameName(container.key, name)) return true;
    }
    return false;
}

/// Whether `name` is declared by the enclosing container and not at the top
/// level, so it can only mean a nested declaration.
fn nestedOnly(scope: CallScope, function: FunctionBody, name: []const u8) bool {
    const container = function.container orelse return false;
    return countOf(container.declarations, name) != 0 and topLevelCount(scope, name) == 0;
}

/// The direct `fn` member `name` of the unit's container `container`.
fn localMember(scope: CallScope, container: []const u8, name: []const u8) ?LocalMember {
    for (scope.members) |member| {
        if (sameName(member.container, container) and sameName(member.name, name)) return member;
    }
    return null;
}

fn parameterNamed(function: FunctionBody, name: []const u8) ?Parameter {
    for (function.parameters) |parameter| {
        if (sameName(parameter.name, name)) return parameter;
    }
    return null;
}

/// `alias.S` as the qualifier of a callee `alias.S.f`.
fn importedOwner(allocator: Allocator, source: []const u8, node: ts.Node) Allocator.Error!?struct { alias: []const u8, container: []const u8 } {
    if (!std.mem.eql(u8, node.kind(), "field_expression")) return null;
    const object = node.childByFieldName("object") orelse return null;
    const member = node.childByFieldName("member") orelse return null;
    if (!std.mem.eql(u8, object.kind(), "identifier") or !std.mem.eql(u8, member.kind(), "identifier")) return null;
    return .{ .alias = try nameOf(allocator, object, source), .container = try nameOf(allocator, member, source) };
}

/// Decides `S.f(...)` under ADR 031 rule 1.
fn decideContainer(
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    container: []const u8,
    name: []const u8,
) CallDecision {
    if (denotesTopLevel(scope, function, locals, container)) |reason| return .{ .unresolved = reason };
    const member = localMember(scope, container, name) orelse {
        return .{ .unresolved = "the struct has no direct `fn` member of this name" };
    };
    if (!member.callable) {
        return .{ .unresolved = "the struct's `fn` member of this name is not its only declaration or field of that name, or has no body" };
    }
    return .{ .local = .{ .index = member.index, .method = container_method } };
}

/// Decides `alias.S.f(...)` under ADR 031 rule 2.
fn decideImportedContainer(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    alias: []const u8,
    container: []const u8,
    name: []const u8,
) !CallDecision {
    const provider = switch (try lookUpAlias(builder, scope, function, locals, alias)) {
        .provider => |provider| provider,
        .unresolved => |reason| return .{ .unresolved = reason },
    };
    if (!provider.current) {
        return .{ .unresolved = "the imported source unit's analysis is not current, so it offers no target" };
    }
    return switch (try importedMember(provider, container, name)) {
        .member => |member| .{ .external = .{
            .target = .{ .entity = member.entity, .provider = provider.unit },
            .method = imported_container_method,
        } },
        .unresolved => |reason| .{ .unresolved = reason },
    };
}

const MemberLookup = union(enum) {
    member: ExportedMember,
    unresolved: []const u8,
};

/// The one exported member `name` of the provider's exported struct
/// `container`.
fn importedMember(provider: Provider, container: []const u8, name: []const u8) !MemberLookup {
    var containers: usize = 0;
    for (provider.containers) |candidate| {
        if (sameName(candidate.name, container)) containers += 1;
    }
    if (containers != 1) {
        return .{ .unresolved = "the imported source unit has no current struct of this name written `pub const` and declared once at its top level" };
    }
    var matches: usize = 0;
    var found: ?ExportedMember = null;
    for (provider.members) |candidate| {
        if (!sameName(candidate.container, container) or !sameName(candidate.name, name)) continue;
        matches += 1;
        found = candidate;
    }
    if (matches != 1) {
        return .{ .unresolved = "the imported struct has no current `pub fn` member of this name that it declares once" };
    }
    return .{ .member = found.? };
}

/// Decides `p.f(...)` through a parameter of the enclosing function under ADR
/// 031 rule 3.
fn decideReceiver(
    builder: *contract.BatchBuilder,
    scope: CallScope,
    function: FunctionBody,
    locals: []const []const u8,
    parameter: Parameter,
    name: []const u8,
    arguments: u32,
) !CallDecision {
    if (countOf(locals, parameter.name) != 1) {
        return .{ .unresolved = "the receiver parameter's name is bound more than once in the enclosing function" };
    }
    if (!parameter.plain) {
        return .{ .unresolved = "the receiver parameter is written with a modifier such as `comptime`, which the typed-receiver rule does not admit" };
    }
    if (topLevelCount(scope, parameter.name) != 0) {
        return .{ .unresolved = "a top-level declaration has the receiver parameter's name" };
    }
    if (function.container) |container| {
        if (countOf(container.declarations, parameter.name) != 0) {
            return .{ .unresolved = "the enclosing container declares the receiver parameter's name" };
        }
    }
    const written = parameter.type orelse {
        return .{ .unresolved = "the receiver parameter has no written type" };
    };
    const shape = (try typeShape(builder.allocator(), scope.source, written)) orelse {
        return .{ .unresolved = "the qualifier is a parameter whose written type is not a struct `S`, `*S`, or `*const S`, directly or through an import alias, so calls through it are not resolved" };
    };
    if (isUnknown(shape.name) or (shape.qualifier != null and isUnknown(shape.qualifier.?))) {
        return .{ .unresolved = "the receiver's written type has a quoted identifier `@\"...\"` whose string literal does not decode" };
    }

    if (shape.qualifier) |alias| {
        const provider = switch (try lookUpAlias(builder, scope, function, locals, alias)) {
            .provider => |provider| provider,
            .unresolved => |reason| return .{ .unresolved = try builder.print(
                "the receiver's type is qualified by `{s}`: {s}",
                .{ alias, reason },
            ) },
        };
        if (!provider.current) {
            return .{ .unresolved = "the imported source unit's analysis is not current, so it offers no target" };
        }
        const member = switch (try importedMember(provider, shape.name, name)) {
            .member => |member| member,
            .unresolved => |reason| return .{ .unresolved = reason },
        };
        if (try slotRefusal(builder, member.parameters, member.receiver, shape.kind, arguments)) |reason| {
            return .{ .unresolved = reason };
        }
        return .{ .external = .{
            .target = .{ .entity = member.entity, .provider = provider.unit },
            .method = receiver_method,
        } };
    }

    if (denotesTopLevel(scope, function, locals, shape.name)) |reason| {
        return .{ .unresolved = try builder.print("the receiver's type does not denote a top-level struct: {s}", .{reason}) };
    }
    if (!coveredStruct(scope, shape.name)) {
        return .{ .unresolved = "the receiver's type does not name a top-level struct of the analyzed source unit" };
    }
    const member = localMember(scope, shape.name, name) orelse {
        return .{ .unresolved = "the receiver's struct has no direct `fn` member of this name" };
    };
    if (!member.callable) {
        return .{ .unresolved = "the struct's `fn` member of this name is not its only declaration or field of that name, or has no body" };
    }
    if (try slotRefusal(builder, member.parameters, member.receiver, shape.kind, arguments)) |reason| {
        return .{ .unresolved = reason };
    }
    return .{ .local = .{ .index = member.index, .method = receiver_method } };
}

/// Why a member cannot take this receiver and these arguments, as Zig 0.17.1
/// accepts them (Probes p03, n06, n07, n08, n10); null when it can.
fn slotRefusal(
    builder: *contract.BatchBuilder,
    parameters: ?u32,
    receiver: ?Receiver,
    kind: Receiver,
    arguments: u32,
) !?[]const u8 {
    const slot = receiver orelse {
        return "the member's first parameter is not a receiver slot written as the struct's own name, a pointer to it, or a const pointer to it";
    };
    if (slot == .pointer and kind != .pointer) {
        return "the receiver is a value or a const pointer and the member's receiver slot is a mutable pointer, which Zig rejects";
    }
    const count = parameters orelse return "the member's parameter list is variadic";
    if (count != arguments + 1) {
        return try builder.print(
            "the call passes {d} argument(s) and the member takes {d} after its receiver",
            .{ arguments, count - 1 },
        );
    }
    return null;
}

fn addDefinition(
    builder: *contract.BatchBuilder,
    scope: model.Scope,
    node: ts.Node,
    name: []const u8,
    role: []const u8,
    container_path: []const []const u8,
    labels: []const model.ExtensionLabel,
    method: []const u8,
) !u32 {
    return builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = scope,
            .language = .zig,
            .role = role,
            .name = name,
            // Zig has no overloading: a name is unique among the declarations
            // of one container, so a parameter edit is not a new definition.
            .signature = null,
            .container_path = container_path,
        },
        .evidence = evidenceOf(builder, node, name),
        .extension = .{
            .namespace = "zig",
            .labels = try builder.labels(labels),
        },
        .resolution = .{ .fact = .{ .method = method } },
    });
}

fn addDefines(builder: *contract.BatchBuilder, node: ts.Node, name: []const u8, index: u32) !void {
    try builder.addRelationship(.{
        .kind = .defines,
        .source = .unit_container,
        .target = .{ .local = index },
        .evidence = evidenceOf(builder, node, name),
        .resolution = .{ .fact = .{
            .method = "declared directly at the top level of this source unit",
        } },
    });
}

/// Reads `[pub] const <identifier> [: type] = <container expression>;` from
/// the declaration's tokens in order. Returns null for anything else: `var`,
/// `extern` declarations without a value, and values that only evaluate to a
/// container (a call, an `if`, an alias) are not declarations of one.
fn containerDeclaration(node: ts.Node) ?ContainerDeclaration {
    var is_const = false;
    var name: ?ts.Node = null;
    var after_equals = false;

    const count = node.childCount();
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const token = node.childAt(index) orelse continue;
        const kind = token.kind();
        if (isComment(kind)) continue;

        if (after_equals) {
            // The first node after `=` is the whole value expression.
            if (!token.isNamed()) return null;
            const label = containerLabel(kind) orelse return null;
            if (!is_const) return null;
            return .{ .name = name orelse return null, .value = token, .label = label };
        }

        if (!token.isNamed()) {
            if (std.mem.eql(u8, kind, "const")) {
                is_const = true;
            } else if (std.mem.eql(u8, kind, "=")) {
                after_equals = true;
            }
            continue;
        }
        if (name == null and std.mem.eql(u8, kind, "identifier")) name = token;
    }
    return null;
}

/// The identifier a `const` or `var` declaration binds: the first identifier
/// child, which the grammar places directly after the keyword. Anything before
/// it is a keyword or an `extern` library string.
fn declaredIdentifier(node: ts.Node) ?ts.Node {
    var children = node.namedChildren();
    while (children.next()) |child| {
        const kind = child.kind();
        if (std.mem.eql(u8, kind, "identifier")) return child;
        if (isComment(kind) or std.mem.eql(u8, kind, "string")) continue;
        return null;
    }
    return null;
}

/// The container a function body returns as one of its own statements:
/// `return struct { ... };`. A container returned from a nested block or an
/// `if` is one of several the function may return, and is not covered.
fn returnedContainer(body: ts.Node) ?ts.Node {
    var statements = body.namedChildren();
    while (statements.next()) |statement| if (returnedBy(statement)) |container| return container;
    return null;
}

fn returnedBy(statement: ts.Node) ?ts.Node {
    const expression = if (std.mem.eql(u8, statement.kind(), "expression_statement")) statement.namedChild(0) orelse return null else statement;
    if (!std.mem.eql(u8, expression.kind(), "return_expression")) return null;
    const value = expression.namedChild(0) orelse return null;
    return if (containerLabel(value.kind()) != null) value else null;
}

fn containerLabel(kind: []const u8) ?[]const u8 {
    for (container_kinds) |entry| {
        if (std.mem.eql(u8, entry.node, kind)) return entry.label;
    }
    return null;
}

fn isComment(kind: []const u8) bool {
    return std.mem.eql(u8, kind, "comment");
}

fn evidenceOf(
    builder: *contract.BatchBuilder,
    node: ts.Node,
    text: []const u8,
) model.SourceEvidence {
    const range = node.range();
    return .{
        .unit = builder.unit,
        .range = .{
            .start_byte = range.start_byte,
            .end_byte = range.end_byte,
            .start_row = range.start_row,
            .start_column = range.start_column,
            .end_row = range.end_row,
            .end_column = range.end_column,
        },
        .text = text,
    };
}
