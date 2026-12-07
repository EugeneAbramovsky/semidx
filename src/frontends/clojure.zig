//! Fixture-scoped Clojure frontend.
//!
//! The grammar is deliberately shallow: every form is a list, and what a form
//! means is the frontend's interpretation, not the parser's. That makes this
//! the useful second language family for the slice — namespaces, vars, and
//! forms must stay Clojure's own vocabulary in extension payloads while the
//! shared core still answers what exists and what refers to what.

const std = @import("std");

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .clojure;

pub const version = std.fmt.comptimePrint("plan-034+ts-abi{d}", .{ts.runtime_abi_version});

pub const capabilities: contract.Capabilities = .{
    .language = .clojure,
    .producer = .{ .name = "frontend.clojure", .version = version },
    .entity_roles = &.{ "namespace", "def", "defn" },
    .relationship_kinds = &.{ .defines, .references, .calls },
    .coverage_note = "a single `ns` form, top-level `def` and `defn` forms, " ++
        "and the symbols their bodies designate; a symbol resolves to the unit's " ++
        "one definition of that name only where no parameter, duplicate " ++
        "declaration, or form that could be a binding macro may give it another " ++
        "meaning; with an opt-in closed source root, `(alias/f ...)` resolves to the " ++
        "one public fixed-arity `defn` of the required namespace's `.clj` resource " ++
        "under ADR 028",
};

/// Guards against unbounded recursion on pathological input. Exceeding it is
/// reported as an unsupported construct, never as an absence of references.
const max_depth: u32 = 64;

/// The number of values a single form may carry before this frontend stops
/// reading it. Forms are small; a larger one is reported, not truncated
/// silently.
const max_values: u32 = 4096;

const DefInfo = struct {
    index: u32,
    name: []const u8,
    role: []const u8,
    /// The form's head symbol: `def`, `defn`, or `defn-`.
    head: []const u8,
    node: ts.Node,
    /// An ordinary single-arity `defn` whose parameters are plain symbols
    /// (ADR 028), so an alias call in its body can be decided.
    alias_caller: bool,
    /// Names the definition's parameter vector binds, at any destructuring
    /// depth.
    params: []const []const u8,
    /// False for a multi-arity `defn`, whose per-arity parameters are not read,
    /// so no name in its body can be ruled out as a parameter.
    body_known: bool,
};

/// What a symbol in a definition body can be resolved against.
const UnitNames = struct {
    defs: []const DefInfo,
    /// The admitted `ns` aliases, or null when the unit's surface is not
    /// the admitted shape.
    aliases: ?[]const Alias,
    context: Context,
    /// Providers an alias call was decided against.
    providers: *std.ArrayList(model.SourceUnitId),
    /// The name of every top-level `def`-like form, covered or not, so a
    /// `defmacro` or a second `defn` of a name is not skipped over to reach a
    /// covered definition.
    declared: []const []const u8,
};

/// Iterates the named children of a form that carry values, dropping comments
/// and reader metadata.
const ValueIterator = struct {
    children: ts.Node.NamedChildIterator,

    fn next(self: *ValueIterator) ?ts.Node {
        while (self.children.next()) |child| {
            const kind = child.kind();
            if (std.mem.indexOf(u8, kind, "comment") != null) continue;
            if (std.mem.indexOf(u8, kind, "meta") != null) continue;
            return child;
        }
        return null;
    }
};

fn values(node: ts.Node) ValueIterator {
    return .{ .children = node.namedChildren() };
}

fn valueAt(node: ts.Node, position: u32) ?ts.Node {
    var iterator = values(node);
    var index: u32 = 0;
    while (iterator.next()) |value| : (index += 1) {
        if (index == position) return value;
    }
    return null;
}

fn valueCount(node: ts.Node) u32 {
    var iterator = values(node);
    var count: u32 = 0;
    while (iterator.next()) |_| count += 1;
    return count;
}

/// Extension labels the closed-root alias rule reads (ADR 028).
pub const surface_label = "clojure.surface";
pub const arity_label = "clojure.arity";

/// One `defn` a provider resource currently declares, as its facts and labels
/// record it.
pub const ProviderFunction = struct {
    name: []const u8,
    /// `defn` rather than `defn-`.
    public: bool,
    /// The one fixed arity of a simple parameter vector; null otherwise.
    arity: ?u32,
    entity: model.EntityId,
};

/// What the canonical `.clj` resource of a required namespace holds.
pub const ProviderState = union(enum) {
    missing,
    /// A `.cljc` unit of the same resource name is indexed too.
    ambiguous,
    not_current,
    other_namespace,
    unsupported_surface,
    /// Another unit of the root declares the same namespace, which loading it
    /// would redefine; carries that unit's path.
    redeclared: []const u8,
    available: []const ProviderFunction,
};

pub const Provider = struct {
    namespace: []const u8,
    /// The root-relative path of the canonical `.clj` resource.
    resource: []const u8,
    unit: ?model.SourceUnitId = null,
    state: ProviderState,
};

/// What the closed source root supplies to one unit's alias calls.
pub const Context = struct {
    /// A closed root is configured and contains the unit.
    enabled: bool = false,
    /// The scan could not establish which resources the root holds.
    blocked: bool = false,
    providers: []const Provider = &.{},

    pub const empty: Context = .{};
};

/// One `[namespace :as alias]` libspec of the unit's `ns` form.
const Alias = struct { alias: []const u8, namespace: []const u8 };

/// Whether the unit's file surface is the admitted shape of ADR 028: one plain
/// `ns` form, first, whose clauses are `(:require [ns :as alias] ...)` with
/// literal symbols, followed only by ordinary `defn` and `defn-` forms, with no
/// metadata anywhere and no definition named `ns`, `defn`, or `defn-`.
const Surface = struct {
    admitted: bool,
    aliases: []const Alias = &.{},
};

/// Whether `node` carries metadata anywhere below it. A form nested deeper
/// than `max_depth` is not read and counts as carrying it, so the surface that
/// asked is withheld rather than admitted unread.
fn hasMeta(node: ts.Node) bool {
    return metaBelow(node, 0);
}

fn metaBelow(node: ts.Node, depth: u32) bool {
    if (depth >= max_depth) return true;
    if (std.mem.indexOf(u8, node.kind(), "meta") != null) return true;
    var children = node.namedChildren();
    while (children.next()) |child| {
        if (metaBelow(child, depth + 1)) return true;
    }
    return false;
}

fn isKind(node: ts.Node, kind: []const u8) bool {
    return std.mem.eql(u8, node.kind(), kind);
}

/// A plain symbol: no namespace part and no metadata.
fn plainSymbol(node: ts.Node, source: []const u8) ?[]const u8 {
    if (!isKind(node, "sym_lit") or hasMeta(node)) return null;
    const text = node.text(source);
    if (std.mem.indexOfScalar(u8, text, '/') != null) return null;
    return text;
}

/// The parameter vector of an ordinary `defn`: the name, an optional
/// docstring, then the vector. Null for an attribute map, several arities, or
/// anything else.
fn ordinaryParams(form: ts.Node) ?ts.Node {
    const third = valueAt(form, 2) orelse return null;
    if (isKind(third, "vec_lit")) return third;
    if (!isKind(third, "str_lit")) return null;
    const fourth = valueAt(form, 3) orelse return null;
    return if (isKind(fourth, "vec_lit")) fourth else null;
}

/// The fixed arity of a parameter vector of plain symbols, none of them `&`.
fn fixedArity(vector: ts.Node, source: []const u8) ?u32 {
    var count: u32 = 0;
    var items = values(vector);
    while (items.next()) |item| {
        const name = plainSymbol(item, source) orelse return null;
        if (std.mem.eql(u8, name, "&")) return null;
        count += 1;
    }
    return count;
}

fn readSurface(builder: *contract.BatchBuilder, root: ts.Node, source: []const u8) !Surface {
    var aliases: std.ArrayList(Alias) = .empty;
    var forms = root.namedChildren();
    var first = true;
    while (forms.next()) |form| {
        if (std.mem.indexOf(u8, form.kind(), "comment") != null) continue;
        if (!isKind(form, "list_lit") or hasMeta(form)) return .{ .admitted = false };
        const head = headSymbol(form, source) orelse return .{ .admitted = false };
        if (first) {
            first = false;
            if (!std.mem.eql(u8, head, "ns")) return .{ .admitted = false };
            _ = plainSymbol(valueAt(form, 1) orelse return .{ .admitted = false }, source) orelse return .{ .admitted = false };
            var index: u32 = 2;
            while (valueAt(form, index)) |clause| : (index += 1) {
                if (!isKind(clause, "list_lit")) return .{ .admitted = false };
                const keyword = valueAt(clause, 0) orelse return .{ .admitted = false };
                if (!isKind(keyword, "kwd_lit") or !std.mem.eql(u8, keyword.text(source), ":require")) return .{ .admitted = false };
                var spec_index: u32 = 1;
                while (valueAt(clause, spec_index)) |libspec| : (spec_index += 1) {
                    if (!isKind(libspec, "vec_lit") or valueCount(libspec) != 3) return .{ .admitted = false };
                    const namespace = plainSymbol(valueAt(libspec, 0).?, source) orelse return .{ .admitted = false };
                    const as = valueAt(libspec, 1).?;
                    if (!isKind(as, "kwd_lit") or !std.mem.eql(u8, as.text(source), ":as")) return .{ .admitted = false };
                    const alias = plainSymbol(valueAt(libspec, 2).?, source) orelse return .{ .admitted = false };
                    try aliases.append(builder.allocator(), .{ .alias = alias, .namespace = namespace });
                }
            }
            continue;
        }
        if (!std.mem.eql(u8, head, "defn") and !std.mem.eql(u8, head, "defn-")) return .{ .admitted = false };
        const name = plainSymbol(valueAt(form, 1) orelse return .{ .admitted = false }, source) orelse return .{ .admitted = false };
        for ([_][]const u8{ "ns", "defn", "defn-" }) |reserved| {
            if (std.mem.eql(u8, name, reserved)) return .{ .admitted = false };
        }
        _ = ordinaryParams(form) orelse return .{ .admitted = false };
    }
    if (first) return .{ .admitted = false };
    return .{ .admitted = true, .aliases = aliases.items };
}

/// The namespaces the unit's `ns` form requires through `[ns :as alias]`, read
/// before analysis so the reader can be hinted under their resources.
pub fn requiredNamespaces(allocator: std.mem.Allocator, root: ts.Node, source: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    if (root.hasError()) return names.items;
    var forms = root.namedChildren();
    while (forms.next()) |form| {
        if (!isKind(form, "list_lit")) continue;
        const head = headSymbol(form, source) orelse continue;
        if (!std.mem.eql(u8, head, "ns")) continue;
        var index: u32 = 2;
        while (valueAt(form, index)) |clause| : (index += 1) {
            if (!isKind(clause, "list_lit")) continue;
            var spec_index: u32 = 1;
            while (valueAt(clause, spec_index)) |libspec| : (spec_index += 1) {
                if (!isKind(libspec, "vec_lit")) continue;
                const namespace = plainSymbol(valueAt(libspec, 0) orelse continue, source) orelse continue;
                try names.append(allocator, namespace);
            }
        }
        break;
    }
    return names.items;
}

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
            "the source unit does not parse cleanly, so no Clojure assertions were derived from it",
        );
        return;
    }

    const gpa = builder.gpa;
    const surface = try readSurface(builder, root, source);
    // Entities are scoped to the unit, not to where the unit currently sits.
    const scope: model.Scope = .{ .unit = input.unit.id };

    // The namespace is resolved first so that a definition's containment does
    // not depend on the order forms happen to appear in.
    var namespace_name: []const u8 = "";
    var namespace_node: ?ts.Node = null;
    {
        var forms = root.namedChildren();
        while (forms.next()) |form| {
            if (!std.mem.eql(u8, form.kind(), "list_lit")) continue;
            const head = headSymbol(form, source) orelse continue;
            if (!std.mem.eql(u8, head, "ns")) continue;
            const name_node = valueAt(form, 1) orelse continue;
            namespace_name = try builder.dupe(name_node.text(source));
            namespace_node = form;
            break;
        }
    }

    var namespace_index: ?u32 = null;
    if (namespace_node) |form| {
        namespace_index = try builder.addEntity(.{
            .kind = .definition,
            .identity = .{
                .scope = scope,
                .language = .clojure,
                .role = "namespace",
                .name = namespace_name,
                .signature = null,
                .container_path = &.{},
            },
            .evidence = evidenceOf(builder, form, namespace_name),
            .extension = .{
                .namespace = "clojure",
                .labels = try builder.labels(&.{
                    .{ .key = "clojure.form", .value = "ns" },
                    .{ .key = "clojure.namespace", .value = namespace_name },
                    .{ .key = surface_label, .value = if (surface.admitted) "admitted" else "unsupported" },
                }),
            },
            .resolution = .{ .fact = .{
                .method = "`ns` form in the analyzed source unit",
            } },
        });
    } else {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no `ns` form",
        );
    }

    var defs: std.ArrayList(DefInfo) = .empty;
    defer defs.deinit(gpa);

    var declared: std.ArrayList([]const u8) = .empty;
    defer declared.deinit(gpa);
    {
        var candidates = root.namedChildren();
        while (candidates.next()) |form| {
            if (!std.mem.eql(u8, form.kind(), "list_lit")) continue;
            const head = headSymbol(form, source) orelse continue;
            if (!std.mem.startsWith(u8, head, "def")) continue;
            const name_node = valueAt(form, 1) orelse continue;
            if (!std.mem.eql(u8, name_node.kind(), "sym_lit")) continue;
            try declared.append(gpa, name_node.text(source));
        }
    }

    const container_path = if (namespace_index != null)
        try builder.dupeSlice(&.{namespace_name})
    else
        &.{};

    // Pass 1: definitions.
    var forms = root.namedChildren();
    while (forms.next()) |form| {
        const kind = form.kind();
        if (std.mem.eql(u8, kind, "comment")) continue;
        if (!std.mem.eql(u8, kind, "list_lit")) {
            try builder.addDiagnostic(.unsupported_construct, try builder.print(
                "a top-level `{s}` is outside this frontend's coverage",
                .{kind},
            ));
            continue;
        }

        if (valueCount(form) >= max_values) {
            try builder.addDiagnostic(
                .unsupported_construct,
                "a form with more values than this frontend reads was not analyzed",
            );
            continue;
        }

        const head = headSymbol(form, source) orelse {
            try builder.addDiagnostic(
                .unsupported_construct,
                "a top-level form whose head is not a symbol is outside this frontend's coverage",
            );
            continue;
        };

        if (std.mem.eql(u8, head, "ns")) continue;

        const role = definitionRole(head) orelse {
            try builder.addDiagnostic(.unsupported_construct, try builder.print(
                "the top-level form `({s} ...)` is outside this frontend's coverage",
                .{head},
            ));
            continue;
        };

        const name_node = valueAt(form, 1) orelse {
            try builder.addDiagnostic(.unsupported_construct, try builder.print(
                "a `{s}` form without a name is outside this frontend's coverage",
                .{head},
            ));
            continue;
        };
        const name = try builder.dupe(name_node.text(source));
        const signature = try definitionSignature(builder, form, role, name);
        const ordinary = if (std.mem.eql(u8, role, "defn")) ordinaryParams(form) else null;
        const arity = if (ordinary) |vector| fixedArity(vector, source) else null;
        var label_buffer: [4]model.ExtensionLabel = .{
            .{ .key = "clojure.form", .value = head },
            .{ .key = "clojure.namespace", .value = namespace_name },
            .{ .key = "clojure.var", .value = "true" },
            undefined,
        };
        var label_count: usize = 3;
        if (arity) |count| {
            label_buffer[3] = .{ .key = arity_label, .value = try builder.print("{d}", .{count}) };
            label_count = 4;
        }

        const index = try builder.addEntity(.{
            .kind = .definition,
            .identity = .{
                .scope = scope,
                .language = .clojure,
                .role = role,
                .name = name,
                .signature = signature,
                .container_path = container_path,
            },
            .evidence = evidenceOf(builder, form, name),
            .extension = .{
                .namespace = "clojure",
                .labels = try builder.labels(label_buffer[0..label_count]),
            },
            .resolution = .{ .fact = .{
                .method = "top-level definition form in the analyzed source unit",
            } },
        });

        const body = bodyStart(form, role);
        var params: std.ArrayList([]const u8) = .empty;
        if (body.params) |vector| try collectSymbols(builder, source, vector, &params, 0);
        try defs.append(gpa, .{
            .index = index,
            .name = name,
            .role = role,
            .head = head,
            .alias_caller = std.mem.eql(u8, head, "defn") and arity != null,
            .node = form,
            .params = params.items,
            .body_known = !std.mem.eql(u8, role, "defn") or body.params != null,
        });
    }

    if (defs.items.len == 0) {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no `def` or `defn` form",
        );
    }

    // Pass 2: relationships.
    var providers: std.ArrayList(model.SourceUnitId) = .empty;
    defer providers.deinit(gpa);
    if (namespace_index) |index| {
        try builder.addRelationship(.{
            .kind = .defines,
            .source = .unit_container,
            .target = .{ .local = index },
            .evidence = evidenceOf(builder, namespace_node.?, namespace_name),
            .resolution = .{ .fact = .{
                .method = "declared directly in this source unit",
            } },
        });
    }

    for (defs.items) |def| {
        try builder.addRelationship(.{
            .kind = .defines,
            .source = if (namespace_index) |index|
                .{ .entity = index }
            else
                .unit_container,
            .target = .{ .local = def.index },
            .evidence = evidenceOf(builder, def.node, def.name),
            .resolution = .{ .fact = .{
                .method = if (namespace_index != null)
                    "declared directly in this namespace"
                else
                    "declared directly in this source unit",
            } },
        });

        const names: UnitNames = .{
            .defs = defs.items,
            .declared = declared.items,
            .aliases = if (surface.admitted) surface.aliases else null,
            .context = context,
            .providers = &providers,
        };
        var body_index = bodyStart(def.node, def.role).index;
        while (valueAt(def.node, body_index)) |form| : (body_index += 1) {
            try walkForm(builder, source, def, form, names, true, 0);
        }
    }

    // A reader depends on every resource an alias call was decided against,
    // so a change there reanalyzes it (ADR 028).
    for (providers.items, 0..) |provider, index| {
        if (std.mem.indexOfScalar(model.SourceUnitId, providers.items[0..index], provider) != null) continue;
        try builder.addDependency(provider, "Clojure alias call through a closed source root (ADR 028)");
    }
}

fn definitionRole(head: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, head, "def")) return "def";
    if (std.mem.eql(u8, head, "defn")) return "defn";
    if (std.mem.eql(u8, head, "defn-")) return "defn";
    return null;
}

const BodyStart = struct {
    index: u32,
    /// The `defn`'s parameter vector, when it has a single one.
    params: ?ts.Node,
};

/// Where a definition's body begins. A `defn`'s parameter vector introduces
/// bindings rather than designating anything, so it is not walked.
fn bodyStart(node: ts.Node, role: []const u8) BodyStart {
    if (!std.mem.eql(u8, role, "defn")) return .{ .index = 2, .params = null };
    var index: u32 = 2;
    while (valueAt(node, index)) |value| : (index += 1) {
        if (std.mem.eql(u8, value.kind(), "vec_lit")) return .{ .index = index + 1, .params = value };
    }
    return .{ .index = 2, .params = null };
}

/// Every symbol inside a parameter vector, at any depth: destructuring binds
/// names inside nested vectors and maps.
fn collectSymbols(
    builder: *contract.BatchBuilder,
    source: []const u8,
    node: ts.Node,
    out: *std.ArrayList([]const u8),
    depth: u32,
) !void {
    if (depth >= max_depth) return;
    if (std.mem.eql(u8, node.kind(), "sym_lit")) {
        try out.append(builder.allocator(), try builder.dupe(node.text(source)));
        return;
    }
    var children = node.namedChildren();
    while (children.next()) |child| try collectSymbols(builder, source, child, out, depth + 1);
}

/// Special forms that bind no names and cannot be redefined, so the forms
/// under them are evaluated as written.
fn bindsNothing(head: []const u8) bool {
    return std.mem.eql(u8, head, "do") or std.mem.eql(u8, head, "if");
}

fn definitionSignature(
    builder: *contract.BatchBuilder,
    node: ts.Node,
    role: []const u8,
    name: []const u8,
) !?[]const u8 {
    if (!std.mem.eql(u8, role, "defn")) return null;
    var index: u32 = 2;
    while (valueAt(node, index)) |value| : (index += 1) {
        if (!std.mem.eql(u8, value.kind(), "vec_lit")) continue;
        return try builder.print("{s}/{d}", .{ name, value.namedChildCount() });
    }
    return null;
}

/// `known` is whether every form enclosing `node` inside the body is one this
/// frontend knows binds no names: a call of the unit's own definition, `do`,
/// `if`, a collection literal, or an application whose head is not a symbol
/// (only a symbol can name a macro). Under any other form, such as `let`, `fn`,
/// or a macro from another namespace, a symbol may be a local binding.
fn walkForm(
    builder: *contract.BatchBuilder,
    source: []const u8,
    def: DefInfo,
    node: ts.Node,
    names: UnitNames,
    known: bool,
    depth: u32,
) !void {
    if (depth >= max_depth) {
        try builder.addDiagnostic(
            .unsupported_construct,
            "a form nested deeper than this frontend traverses was not analyzed for references",
        );
        return;
    }

    const kind = node.kind();

    if (std.mem.eql(u8, kind, "sym_lit")) {
        _ = try emitDesignation(builder, source, def, node, names, .references, known, null);
        return;
    }

    if (std.mem.eql(u8, kind, "list_lit")) {
        var iterator = values(node);
        var position: u32 = 0;
        var inner = known;
        while (iterator.next()) |value| : (position += 1) {
            if (position == 0 and std.mem.eql(u8, value.kind(), "sym_lit")) {
                // Head position invokes; every other symbol only designates.
                const head_is_fact = try emitDesignation(builder, source, def, value, names, .calls, known, valueCount(node) - 1);
                inner = known and (head_is_fact or bindsNothing(value.text(source)));
                continue;
            }
            try walkForm(builder, source, def, value, names, inner, depth + 1);
        }
        return;
    }

    if (std.mem.eql(u8, kind, "vec_lit") or
        std.mem.eql(u8, kind, "map_lit") or
        std.mem.eql(u8, kind, "set_lit"))
    {
        var children = node.namedChildren();
        while (children.next()) |child| {
            try walkForm(builder, source, def, child, names, known, depth + 1);
        }
    }
}

fn emitDesignation(
    builder: *contract.BatchBuilder,
    source: []const u8,
    def: DefInfo,
    node: ts.Node,
    names: UnitNames,
    kind: model.RelationshipKind,
    known: bool,
    argc: ?u32,
) !bool {
    const name = try builder.dupe(node.text(source));
    if (name.len == 0) return false;
    const designator = designatorOf(name);
    if (kind == .calls and designator.qualifier != null and names.context.enabled) {
        const decision = try decideAlias(builder, def, names, designator, known, argc orelse 0);
        try builder.addRelationship(.{
            .kind = kind,
            .source = .{ .entity = def.index },
            .target = switch (decision) {
                .fact => |target| .{ .external = target },
                .unresolved => .{ .designator = designator },
            },
            .evidence = evidenceOf(builder, node, name),
            .resolution = switch (decision) {
                .fact => .{ .fact = .{
                    .method = "`alias/name` call naming the one public fixed-arity `defn` of the aliased namespace's `.clj` resource in the closed source root (ADR 028)",
                } },
                .unresolved => |explanation| .{ .unresolved = .{ .missing = .target_entity, .explanation = explanation } },
            },
        });
        return decision == .fact;
    }
    const resolved = decideSymbol(def, names, name, known);

    try builder.addRelationship(.{
        .kind = kind,
        .source = .{ .entity = def.index },
        .target = if (resolved.index) |index| .{ .local = index } else .{ .designator = designator },
        .evidence = evidenceOf(builder, node, name),
        .resolution = if (resolved.index != null)
            .{ .fact = .{
                .method = "symbol naming the unit's one definition of that name, where nothing may bind it locally",
            } }
        else
            .{ .unresolved = .{ .missing = .target_entity, .explanation = resolved.unresolved } },
    });
    return resolved.index != null;
}

const AliasDecision = union(enum) {
    fact: contract.ExternalTarget,
    unresolved: []const u8,
};

/// ADR 028: `(alias/name ...)` in an ordinary single-arity `defn` of an
/// admitted unit names the one public `defn` of that name and the call's
/// arity in the `.clj` resource of the namespace the alias requires, inside
/// the closed source root. Every failing condition names its own reason.
fn decideAlias(
    builder: *contract.BatchBuilder,
    def: DefInfo,
    names: UnitNames,
    designator: model.Designator,
    known: bool,
    argc: u32,
) !AliasDecision {
    const qualifier = designator.qualifier.?;
    if (names.context.blocked) return .{ .unresolved = "the scan of the Clojure closed root is incomplete, so which resources it holds is not established" };
    const aliases = names.aliases orelse return .{ .unresolved = "this unit's file surface is not the admitted shape (one plain `ns` requiring `[namespace :as alias]` libspecs, then ordinary `defn` and `defn-` forms, without metadata), so its aliases are not resolved" };
    var namespace: []const u8 = "";
    var bindings: usize = 0;
    for (aliases) |alias| {
        if (!std.mem.eql(u8, alias.alias, qualifier)) continue;
        bindings += 1;
        namespace = alias.namespace;
    }
    if (bindings == 0) return .{ .unresolved = "the qualifier is not an alias this unit's `ns` form requires" };
    if (bindings > 1) return .{ .unresolved = "this unit's `ns` form binds the alias more than once" };
    if (!def.alias_caller) return .{ .unresolved = "the calling definition is not an ordinary single-arity `defn` with plain-symbol parameters" };
    if (!known) return .{ .unresolved = "the call is inside a form this frontend cannot rule out as a macro that rewrites it" };
    const provider = for (names.context.providers) |candidate| {
        if (std.mem.eql(u8, candidate.namespace, namespace)) break candidate;
    } else return .{ .unresolved = "the required namespace's resource was not looked up" };

    switch (provider.state) {
        .missing => return .{ .unresolved = try builder.print(
            "no `{s}` resource for namespace `{s}` exists in the Clojure closed root",
            .{ provider.resource, namespace },
        ) },
        .ambiguous => return .{ .unresolved = try builder.print(
            "both `{s}` and a `.cljc` resource of the same name exist in the closed root",
            .{provider.resource},
        ) },
        .not_current => {
            // Read so that its analysis later in the batch reaches this unit.
            if (provider.unit) |unit| try names.providers.append(builder.gpa, unit);
            return .{ .unresolved = try builder.print("the resource `{s}` is not current", .{provider.resource}) };
        },
        .other_namespace => return .{ .unresolved = try builder.print(
            "the resource `{s}` does not declare namespace `{s}`",
            .{ provider.resource, namespace },
        ) },
        .unsupported_surface => return .{ .unresolved = try builder.print(
            "the resource `{s}` has a file surface outside the admitted shape",
            .{provider.resource},
        ) },
        .redeclared => |path| return .{ .unresolved = try builder.print(
            "`{s}` also declares namespace `{s}`, and loading it would redefine its vars",
            .{ path, namespace },
        ) },
        .available => |functions| {
            var found: ?ProviderFunction = null;
            var count: usize = 0;
            for (functions) |function| {
                if (!std.mem.eql(u8, function.name, designator.name)) continue;
                count += 1;
                found = function;
            }
            if (count == 0) return .{ .unresolved = try builder.print(
                "`{s}` declares no `defn` named `{s}`",
                .{ namespace, designator.name },
            ) };
            if (count > 1) return .{ .unresolved = try builder.print(
                "`{s}` declares `{s}` more than once",
                .{ namespace, designator.name },
            ) };
            const function = found.?;
            if (!function.public) return .{ .unresolved = try builder.print(
                "`{s}/{s}` is private (`defn-`), so the call does not compile",
                .{ namespace, designator.name },
            ) };
            const arity = function.arity orelse return .{ .unresolved = try builder.print(
                "`{s}/{s}` has no single fixed arity",
                .{ namespace, designator.name },
            ) };
            if (arity != argc) return .{ .unresolved = try builder.print(
                "`{s}/{s}` takes {d} arguments and the call passes {d}",
                .{ namespace, designator.name, arity, argc },
            ) };
            const unit = provider.unit.?;
            if (unit == builder.unit) return .{ .unresolved = "the alias names this unit's own namespace" };
            try names.providers.append(builder.gpa, unit);
            return .{ .fact = .{ .entity = function.entity, .provider = unit } };
        },
    }
}

/// The parts of a symbol this frontend could not resolve.
///
/// A Clojure symbol writes its scope in front of a `/`, and that scope is a
/// namespace or a namespace alias — never a value expression — so `str/join` is
/// recorded as the name `join` qualified by `str`. The slash is taken as a
/// separator only when names stand on both sides of it, which leaves the symbol
/// `/` itself, and anything shaped like it, a name.
///
/// No substring of a name is re-read anywhere else: this is the producer saying
/// what it read, once ([ADR 010](../../docs/adr/010_designator_is_a_structured_name.md)).
fn designatorOf(symbol: []const u8) model.Designator {
    const cut = std.mem.indexOfScalar(u8, symbol, '/') orelse return .{ .name = symbol };
    if (cut == 0 or cut + 1 == symbol.len) return .{ .name = symbol };
    return .{ .name = symbol[cut + 1 ..], .qualifier = symbol[0..cut] };
}

const SymbolDecision = struct {
    index: ?u32,
    unresolved: []const u8 = "",
};

/// A symbol names a same-unit definition only when nothing else can give it
/// meaning. Clojure binds names through parameters, special forms, and macros;
/// macros may bind with any syntax, so every form this frontend does not know
/// to bind nothing leaves the names under it unresolved. Incomplete, never a
/// guess.
fn decideSymbol(def: DefInfo, names: UnitNames, name: []const u8, known: bool) SymbolDecision {
    var declarations: usize = 0;
    for (names.declared) |declared| {
        if (std.mem.eql(u8, declared, name)) declarations += 1;
    }
    if (declarations == 0) return .{ .index = null, .unresolved = "the symbol names nothing defined in the analyzed source unit" };
    for (def.params) |param| {
        if (std.mem.eql(u8, param, name)) return .{ .index = null, .unresolved = "a parameter of the enclosing definition binds this name" };
    }
    if (!def.body_known) return .{ .index = null, .unresolved = "the enclosing definition has several arities, " ++
        "whose parameters this frontend does not read" };
    if (!known) return .{ .index = null, .unresolved = "the symbol is inside a form this frontend cannot rule out " ++
        "as a macro that binds the name locally" };
    if (declarations > 1) return .{ .index = null, .unresolved = "the source unit declares this name more than once" };
    for (names.defs) |candidate| {
        if (std.mem.eql(u8, candidate.name, name)) return .{ .index = candidate.index };
    }
    return .{ .index = null, .unresolved = "the name is declared by a top-level form outside this frontend's coverage" };
}

fn headSymbol(node: ts.Node, source: []const u8) ?[]const u8 {
    const head = valueAt(node, 0) orelse return null;
    if (!std.mem.eql(u8, head.kind(), "sym_lit")) return null;
    return head.text(source);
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
