//! TypeScript frontend (`.ts` and `.tsx`), Stages 1–2 under
//! [ADR 032](../../docs/adr/032_add_minimal_typescript_frontend.md).
//!
//! Covered in Stages 1–2:
//! - definitions, `DEFINES` edges, `typescript.*` extension labels, overload
//!   signature merging, and diagnostics (`analysis_failed`,
//!   `unsupported_construct`, and `confirmed_absence`);
//! - same-file bare value `CALLS` inside covered callables and methods under
//!   ADR 032 Rule 1 (separating TypeScript's value and type spaces, attributing
//!   nested closures to the enclosing covered callable, and over-approximating
//!   local bindings including inner `function_expression` names); and
//! - same-file simple `type_identifier` (and `class extends` identifier)
//!   `REFERENCES` in parameter/return annotations, `class` `extends` /
//!   `implements`, `interface` `extends`, and `type` alias values under
//!   ADR 032 Rule 3.
//!
//! Cross-file relative ES imports and `Upkeep` reader hints enter in Stage 3 of
//! [Plan 039](../../docs/plans/039_minimal_typescript_frontend.md).

const std = @import("std");
const Allocator = std.mem.Allocator;

const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");

const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .typescript;

pub fn grammarForPath(path: []const u8) ts.Grammar {
    if (std.mem.endsWith(u8, path, ".tsx")) return .tsx;
    return .typescript;
}

pub const version = std.fmt.comptimePrint("plan-039+ts-abi{d}", .{ts.runtime_abi_version});

const max_traversal_depth: u32 = 64;

pub const capabilities: contract.Capabilities = .{
    .language = .typescript,
    .producer = .{ .name = "frontend.typescript", .version = version },
    .entity_roles = &.{ "function", "class", "method", "interface", "typealias", "enum" },
    .relationship_kinds = &.{ .defines, .calls, .references },
    .coverage_note = "top-level named `function` and generator declarations, " ++
        "top-level `const` bindings initialized directly to an arrow function or " ++
        "function expression, top-level `class` and `abstract class` declarations " ++
        "and their direct ordinary named methods (excluding constructors, " ++
        "getters/setters, fields, `#private` names, and computed property names), " ++
        "and top-level `interface`, `type` alias, and `enum` declarations across " ++
        "`.ts` (excluding `.d.ts`) and `.tsx` units; same-file bare value `CALLS` " ++
        "to unique immutable covered top-level callables where unshadowed and " ++
        "untainted by `with`/`eval`, and same-file simple `REFERENCES` in type " ++
        "annotations, `extends`/`implements`, and `type` aliases (Plan 039 Stage 2)",
};

pub const Context = struct {
    pub const empty: Context = .{};
};

const Space = enum {
    value,
    type,
    value_and_type,
};

const ExportKind = enum {
    none,
    named,
    default,
    invalid,
};

const UncoveredPlace = enum {
    top_level,
    class_member,
    callable_body,
};

const UncoveredEntry = struct {
    kind: []const u8,
    place: UncoveredPlace,
};

const Uncovered = struct {
    items: std.ArrayList(UncoveredEntry) = .empty,

    fn deinit(self: *Uncovered, gpa: Allocator) void {
        self.items.deinit(gpa);
    }

    fn note(self: *Uncovered, gpa: Allocator, kind: []const u8, place: UncoveredPlace) Allocator.Error!void {
        for (self.items.items) |existing| {
            if (existing.place == place and std.mem.eql(u8, existing.kind, kind)) return;
        }
        try self.items.append(gpa, .{ .kind = kind, .place = place });
    }

    fn report(self: *const Uncovered, builder: *contract.BatchBuilder) Allocator.Error!void {
        for (self.items.items) |entry| {
            const where = switch (entry.place) {
                .top_level => "top-level",
                .class_member => "class-body",
                .callable_body => "callable-body",
            };
            try builder.addDiagnostic(
                .unsupported_construct,
                try builder.print("TypeScript {s} `{s}` is outside this frontend's coverage", .{ where, entry.kind }),
            );
        }
    }
};

const CoveredClass = struct {
    index: u32,
    name: []const u8,
    decl: ts.Node,
    body: ts.Node,
};

const LocalTarget = struct {
    name: []const u8,
    index: u32,
    is_class: bool = false,
};

const CallableWork = struct {
    index: u32,
    /// `function_declaration`, `generator_function_declaration`, `arrow_function`,
    /// `function_expression`, `generator_function`, or `method_definition`.
    node: ts.Node,
    /// Optional `type_annotation` on an enclosing `variable_declarator`
    /// (`const f: FnType = () => ...`).
    declarator_type: ?ts.Node = null,
    /// Optional inner name on `const f = function innerName() {}` (Probe n09).
    inner_fn_name: ?[]const u8 = null,
    /// Enclosing class node for a method, so class `type_parameters` hide
    /// module types in method signatures.
    enclosing_class: ?ts.Node = null,
};

const TypeOwnerWork = struct {
    index: u32,
    kind: enum { class_decl, interface_decl, type_alias_decl },
    node: ts.Node,
};

const TopScan = struct {
    value_names: std.ArrayList([]const u8) = .empty,
    type_names: std.ArrayList([]const u8) = .empty,
    impl_functions: std.ArrayList([]const u8) = .empty,
    pending_signatures: std.ArrayList([]const u8) = .empty,
    local_named_exports: std.ArrayList([]const u8) = .empty,
    exported_names_seen: std.ArrayList([]const u8) = .empty,
    has_export_star: bool = false,
    has_with_or_eval: bool = false,

    fn deinit(self: *TopScan, gpa: Allocator) void {
        self.value_names.deinit(gpa);
        self.type_names.deinit(gpa);
        self.impl_functions.deinit(gpa);
        self.pending_signatures.deinit(gpa);
        self.local_named_exports.deinit(gpa);
        self.exported_names_seen.deinit(gpa);
    }

    fn valueCount(self: *const TopScan, name: []const u8) usize {
        return countExact(self.value_names.items, name);
    }

    fn typeCount(self: *const TopScan, name: []const u8) usize {
        return countExact(self.type_names.items, name);
    }

    fn hasFunctionImpl(self: *const TopScan, name: []const u8) bool {
        return countExact(self.impl_functions.items, name) > 0;
    }

    fn isSpaceUnique(self: *const TopScan, name: []const u8, space: Space) bool {
        return switch (space) {
            .value => self.valueCount(name) == 1,
            .type => self.typeCount(name) == 1,
            .value_and_type => self.valueCount(name) == 1 and self.typeCount(name) == 1,
        };
    }

    fn exportStatus(
        self: *const TopScan,
        name: []const u8,
        space: Space,
        direct_export: ExportKind,
        decorated: bool,
    ) ?[]const u8 {
        if (decorated) return null;
        if (direct_export == .default) return "default";
        const via_clause = countExact(self.local_named_exports.items, name) == 1;
        const is_named = direct_export == .named or via_clause;
        if (!is_named) return null;
        if (self.has_export_star) return null;
        if (!self.isSpaceUnique(name, space)) return null;
        const max_exports: usize = if (self.valueCount(name) == 1 and self.typeCount(name) == 1 and space != .value_and_type) 2 else 1;
        if (countExact(self.exported_names_seen.items, name) > max_exports) return null;
        return "named";
    }
};

pub fn analyze(
    builder: *contract.BatchBuilder,
    input: contract.FrontendInput,
    tree: ts.Tree,
    context: Context,
) !void {
    _ = context;
    const gpa = builder.gpa;
    const source = input.unit.bytes;
    const scope: model.Scope = .{ .unit = input.unit.id };
    const root = tree.root();

    if (root.hasError()) {
        try builder.addDiagnostic(
            .analysis_failed,
            "the TypeScript source unit contains a syntax error and could not be analyzed",
        );
        return;
    }

    var scan: TopScan = .{};
    defer scan.deinit(gpa);
    try preScanTopLevel(gpa, root, source, &scan);

    var uncovered: Uncovered = .{};
    defer uncovered.deinit(gpa);
    var classes: std.ArrayList(CoveredClass) = .empty;
    defer classes.deinit(gpa);
    var local_callables: std.ArrayList(LocalTarget) = .empty;
    defer local_callables.deinit(gpa);
    var local_types: std.ArrayList(LocalTarget) = .empty;
    defer local_types.deinit(gpa);
    var callables: std.ArrayList(CallableWork) = .empty;
    defer callables.deinit(gpa);
    var type_owners: std.ArrayList(TypeOwnerWork) = .empty;
    defer type_owners.deinit(gpa);

    var definitions: usize = 0;
    var withheld_definitions = false;

    var top_children = root.namedChildren();
    while (top_children.next()) |stmt| {
        const raw_kind = stmt.kind();
        if (isIgnorableTopLevel(raw_kind)) continue;

        var decl = stmt;
        var export_kind: ExportKind = .none;
        if (std.mem.eql(u8, raw_kind, "export_statement")) {
            const unpacked = unpackExportStatement(stmt, source);
            switch (unpacked) {
                .declaration => |d| {
                    decl = d.node;
                    export_kind = d.export_kind;
                },
                .local_clause => continue,
                .export_star => {
                    try uncovered.note(gpa, "export_star", .top_level);
                    continue;
                },
                .reexport_or_aliased_clause => {
                    try uncovered.note(gpa, "export_clause", .top_level);
                    continue;
                },
                .anonymous_default => {
                    withheld_definitions = true;
                    try uncovered.note(gpa, "export_default_expression", .top_level);
                    continue;
                },
            }
        }

        const kind = decl.kind();
        if (hasAnonymousToken(decl, "declare") or std.mem.eql(u8, kind, "ambient_declaration")) {
            withheld_definitions = true;
            try uncovered.note(gpa, "ambient_declaration", .top_level);
            continue;
        }

        if (std.mem.eql(u8, kind, "function_signature")) {
            if (decl.childByFieldName("name")) |name_node| {
                if (scan.hasFunctionImpl(name_node.text(source))) continue;
            }
            withheld_definitions = true;
            try uncovered.note(gpa, "function_signature", .top_level);
            continue;
        }

        if (std.mem.eql(u8, kind, "function_declaration") or std.mem.eql(u8, kind, "generator_function_declaration")) {
            const name_node = decl.childByFieldName("name") orelse {
                withheld_definitions = true;
                try uncovered.note(gpa, kind, .top_level);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            const is_gen = std.mem.eql(u8, kind, "generator_function_declaration") or hasAnonymousToken(decl, "*");
            const is_async = hasAnonymousToken(decl, "async");
            var labels_buf: [5]model.ExtensionLabel = undefined;
            var n: usize = 0;
            labels_buf[n] = .{ .key = "typescript.construct", .value = "function" };
            n += 1;
            labels_buf[n] = .{ .key = "typescript.space", .value = "value" };
            n += 1;
            if (is_async) {
                labels_buf[n] = .{ .key = "typescript.async", .value = "true" };
                n += 1;
            }
            if (is_gen) {
                labels_buf[n] = .{ .key = "typescript.generator", .value = "true" };
                n += 1;
            }
            if (scan.exportStatus(name, .value, export_kind, false)) |exp| {
                labels_buf[n] = .{ .key = "typescript.exported", .value = exp };
                n += 1;
            }
            const evidence_node = if (export_kind != .none) stmt else decl;
            const index = try addDefinition(
                builder,
                scope,
                evidence_node,
                name,
                "function",
                &.{},
                labels_buf[0..n],
                "named top-level `function` declaration in the analyzed source unit",
            );
            try addDefines(builder, evidence_node, name, index);
            definitions += 1;
            try local_callables.append(gpa, .{ .name = name, .index = index });
            try callables.append(gpa, .{ .index = index, .node = decl });
            continue;
        }

        if (std.mem.eql(u8, kind, "lexical_declaration")) {
            if (!hasAnonymousToken(decl, "const")) {
                try uncovered.note(gpa, "lexical_declaration", .top_level);
                continue;
            }
            var saw_uncovered_declarator = false;
            var decl_children = decl.namedChildren();
            while (decl_children.next()) |declarator| {
                if (!std.mem.eql(u8, declarator.kind(), "variable_declarator")) continue;
                const name_node = declarator.childByFieldName("name") orelse {
                    saw_uncovered_declarator = true;
                    continue;
                };
                if (!std.mem.eql(u8, name_node.kind(), "identifier")) {
                    saw_uncovered_declarator = true;
                    continue;
                }
                const value_node = declarator.childByFieldName("value") orelse {
                    saw_uncovered_declarator = true;
                    continue;
                };
                const val_kind = value_node.kind();
                const is_arrow = std.mem.eql(u8, val_kind, "arrow_function");
                const is_fn_expr = std.mem.eql(u8, val_kind, "function_expression") or std.mem.eql(u8, val_kind, "generator_function");
                if (!is_arrow and !is_fn_expr) {
                    saw_uncovered_declarator = true;
                    continue;
                }
                const construct: []const u8 = if (is_arrow) "arrow_function" else "function_expression";
                const name = try builder.dupe(name_node.text(source));
                const is_async = hasAnonymousToken(value_node, "async");
                const is_gen = std.mem.eql(u8, val_kind, "generator_function") or hasAnonymousToken(value_node, "*");
                var labels_buf: [5]model.ExtensionLabel = undefined;
                var n: usize = 0;
                labels_buf[n] = .{ .key = "typescript.construct", .value = construct };
                n += 1;
                labels_buf[n] = .{ .key = "typescript.space", .value = "value" };
                n += 1;
                if (is_async) {
                    labels_buf[n] = .{ .key = "typescript.async", .value = "true" };
                    n += 1;
                }
                if (is_gen) {
                    labels_buf[n] = .{ .key = "typescript.generator", .value = "true" };
                    n += 1;
                }
                if (scan.exportStatus(name, .value, export_kind, false)) |exp| {
                    labels_buf[n] = .{ .key = "typescript.exported", .value = exp };
                    n += 1;
                }
                const evidence_node = if (export_kind != .none and decl.namedChildCount() == 1) stmt else declarator;
                const index = try addDefinition(
                    builder,
                    scope,
                    evidence_node,
                    name,
                    "function",
                    &.{},
                    labels_buf[0..n],
                    "top-level `const` bound directly to a function or arrow expression in the analyzed source unit",
                );
                try addDefines(builder, evidence_node, name, index);
                definitions += 1;
                try local_callables.append(gpa, .{ .name = name, .index = index });
                const inner_name: ?[]const u8 = if (is_fn_expr)
                    if (value_node.childByFieldName("name")) |in_node| in_node.text(source) else null
                else
                    null;
                try callables.append(gpa, .{
                    .index = index,
                    .node = value_node,
                    .declarator_type = declarator.childByFieldName("type"),
                    .inner_fn_name = inner_name,
                });
            }
            if (saw_uncovered_declarator) {
                try uncovered.note(gpa, "lexical_declaration", .top_level);
            }
            continue;
        }

        if (std.mem.eql(u8, kind, "class_declaration") or std.mem.eql(u8, kind, "abstract_class_declaration")) {
            const name_node = decl.childByFieldName("name") orelse {
                withheld_definitions = true;
                try uncovered.note(gpa, kind, .top_level);
                continue;
            };
            const body_node = decl.childByFieldName("body") orelse {
                withheld_definitions = true;
                try uncovered.note(gpa, kind, .top_level);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            const is_abstract = std.mem.eql(u8, kind, "abstract_class_declaration") or hasAnonymousToken(decl, "abstract");
            const decorated = hasNamedChildKind(decl, "decorator") or (export_kind != .none and hasNamedChildKind(stmt, "decorator"));
            var labels_buf: [5]model.ExtensionLabel = undefined;
            var n: usize = 0;
            labels_buf[n] = .{ .key = "typescript.construct", .value = "class" };
            n += 1;
            labels_buf[n] = .{ .key = "typescript.space", .value = "value_and_type" };
            n += 1;
            if (is_abstract) {
                labels_buf[n] = .{ .key = "typescript.abstract", .value = "true" };
                n += 1;
            }
            if (decorated) {
                labels_buf[n] = .{ .key = "typescript.decorated", .value = "true" };
                n += 1;
            }
            if (scan.exportStatus(name, .value_and_type, export_kind, decorated)) |exp| {
                labels_buf[n] = .{ .key = "typescript.exported", .value = exp };
                n += 1;
            }
            const evidence_node = if (export_kind != .none) stmt else decl;
            const index = try addDefinition(
                builder,
                scope,
                evidence_node,
                name,
                "class",
                &.{},
                labels_buf[0..n],
                "named top-level `class` declaration in the analyzed source unit",
            );
            try addDefines(builder, evidence_node, name, index);
            definitions += 1;
            try local_types.append(gpa, .{ .name = name, .index = index, .is_class = true });
            try classes.append(gpa, .{ .index = index, .name = name, .decl = decl, .body = body_node });
            try type_owners.append(gpa, .{ .index = index, .kind = .class_decl, .node = decl });
            continue;
        }

        if (std.mem.eql(u8, kind, "interface_declaration")) {
            const name_node = decl.childByFieldName("name") orelse {
                withheld_definitions = true;
                try uncovered.note(gpa, kind, .top_level);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            var labels_buf: [3]model.ExtensionLabel = undefined;
            var n: usize = 0;
            labels_buf[n] = .{ .key = "typescript.construct", .value = "interface" };
            n += 1;
            labels_buf[n] = .{ .key = "typescript.space", .value = "type" };
            n += 1;
            if (scan.exportStatus(name, .type, export_kind, false)) |exp| {
                labels_buf[n] = .{ .key = "typescript.exported", .value = exp };
                n += 1;
            }
            const evidence_node = if (export_kind != .none) stmt else decl;
            const index = try addDefinition(
                builder,
                scope,
                evidence_node,
                name,
                "interface",
                &.{},
                labels_buf[0..n],
                "top-level `interface` declaration in the analyzed source unit",
            );
            try addDefines(builder, evidence_node, name, index);
            definitions += 1;
            try local_types.append(gpa, .{ .name = name, .index = index });
            try type_owners.append(gpa, .{ .index = index, .kind = .interface_decl, .node = decl });
            continue;
        }

        if (std.mem.eql(u8, kind, "type_alias_declaration")) {
            const name_node = decl.childByFieldName("name") orelse {
                withheld_definitions = true;
                try uncovered.note(gpa, kind, .top_level);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            var labels_buf: [3]model.ExtensionLabel = undefined;
            var n: usize = 0;
            labels_buf[n] = .{ .key = "typescript.construct", .value = "type_alias" };
            n += 1;
            labels_buf[n] = .{ .key = "typescript.space", .value = "type" };
            n += 1;
            if (scan.exportStatus(name, .type, export_kind, false)) |exp| {
                labels_buf[n] = .{ .key = "typescript.exported", .value = exp };
                n += 1;
            }
            const evidence_node = if (export_kind != .none) stmt else decl;
            const index = try addDefinition(
                builder,
                scope,
                evidence_node,
                name,
                "typealias",
                &.{},
                labels_buf[0..n],
                "top-level `type` alias declaration in the analyzed source unit",
            );
            try addDefines(builder, evidence_node, name, index);
            definitions += 1;
            try local_types.append(gpa, .{ .name = name, .index = index });
            try type_owners.append(gpa, .{ .index = index, .kind = .type_alias_decl, .node = decl });
            continue;
        }

        if (std.mem.eql(u8, kind, "enum_declaration")) {
            const name_node = decl.childByFieldName("name") orelse {
                withheld_definitions = true;
                try uncovered.note(gpa, kind, .top_level);
                continue;
            };
            const name = try builder.dupe(name_node.text(source));
            var labels_buf: [3]model.ExtensionLabel = undefined;
            var n: usize = 0;
            labels_buf[n] = .{ .key = "typescript.construct", .value = "enum" };
            n += 1;
            labels_buf[n] = .{ .key = "typescript.space", .value = "value_and_type" };
            n += 1;
            if (scan.exportStatus(name, .value_and_type, export_kind, false)) |exp| {
                labels_buf[n] = .{ .key = "typescript.exported", .value = exp };
                n += 1;
            }
            const evidence_node = if (export_kind != .none) stmt else decl;
            const index = try addDefinition(
                builder,
                scope,
                evidence_node,
                name,
                "enum",
                &.{},
                labels_buf[0..n],
                "top-level `enum` declaration in the analyzed source unit",
            );
            try addDefines(builder, evidence_node, name, index);
            definitions += 1;
            try local_types.append(gpa, .{ .name = name, .index = index });
            continue;
        }

        try uncovered.note(gpa, kind, .top_level);
    }

    // Class direct methods come after top-level declarations for stable batch order.
    for (classes.items) |cls| {
        const container_path = try builder.dupeSlice(&.{cls.name});
        var impl_methods: std.ArrayList(MethodKey) = .empty;
        defer impl_methods.deinit(gpa);
        try collectImplMethods(gpa, cls.body, source, &impl_methods);

        var members = cls.body.namedChildren();
        while (members.next()) |member| {
            const mkind = member.kind();
            if (isComment(mkind)) continue;

            if (std.mem.eql(u8, mkind, "method_signature")) {
                if (methodSignatureMatchesImpl(member, source, impl_methods.items)) continue;
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }

            if (!std.mem.eql(u8, mkind, "method_definition")) {
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }

            if (hasAnonymousToken(member, "get") or hasAnonymousToken(member, "set")) {
                try uncovered.note(gpa, "method_accessor", .class_member);
                continue;
            }

            const name_node = member.childByFieldName("name") orelse {
                try uncovered.note(gpa, "method_definition", .class_member);
                continue;
            };
            if (!std.mem.eql(u8, name_node.kind(), "property_identifier")) {
                try uncovered.note(gpa, name_node.kind(), .class_member);
                continue;
            }
            const raw_name = name_node.text(source);
            if (std.mem.eql(u8, raw_name, "constructor")) {
                try uncovered.note(gpa, "constructor", .class_member);
                continue;
            }
            const is_static = hasAnonymousToken(member, "static");
            if (member.childByFieldName("body") == null) {
                if (hasMethodImpl(impl_methods.items, raw_name, is_static)) continue;
                try uncovered.note(gpa, "method_signature", .class_member);
                continue;
            }

            const name = try builder.dupe(raw_name);
            const is_async = hasAnonymousToken(member, "async");
            const is_gen = hasAnonymousToken(member, "*");
            const decorated = hasNamedChildKind(member, "decorator");
            var labels_buf: [5]model.ExtensionLabel = undefined;
            var n: usize = 0;
            labels_buf[n] = .{ .key = "typescript.construct", .value = "method" };
            n += 1;
            if (is_static) {
                labels_buf[n] = .{ .key = "typescript.static", .value = "true" };
                n += 1;
            }
            if (is_async) {
                labels_buf[n] = .{ .key = "typescript.async", .value = "true" };
                n += 1;
            }
            if (is_gen) {
                labels_buf[n] = .{ .key = "typescript.generator", .value = "true" };
                n += 1;
            }
            if (decorated) {
                labels_buf[n] = .{ .key = "typescript.decorated", .value = "true" };
                n += 1;
            }
            const index = try addDefinition(
                builder,
                scope,
                member,
                name,
                "method",
                container_path,
                labels_buf[0..n],
                "ordinary named method declared directly inside a covered top-level class",
            );
            try builder.addRelationship(.{
                .kind = .defines,
                .source = .{ .entity = cls.index },
                .target = .{ .local = index },
                .evidence = evidenceOf(builder, member, name),
                .resolution = .{ .fact = .{
                    .method = "declared directly inside this top-level class",
                } },
            });
            definitions += 1;
            try callables.append(gpa, .{
                .index = index,
                .node = member,
                .enclosing_class = cls.decl,
            });
        }
    }

    const type_ctx: TypeScope = .{
        .source = source,
        .scan = &scan,
        .local_types = local_types.items,
    };

    for (type_owners.items) |owner| {
        try analyzeTypeOwnerReferences(gpa, builder, type_ctx, owner);
    }

    var too_deep = false;
    for (callables.items) |callable| {
        try analyzeCallableTypeReferences(gpa, builder, type_ctx, callable);
        try analyzeCallableBodyCalls(
            gpa,
            builder,
            source,
            &scan,
            local_callables.items,
            callable,
            &uncovered,
            &too_deep,
        );
    }

    try uncovered.report(builder);
    if (too_deep) {
        try builder.addDiagnostic(
            .unsupported_construct,
            "a TypeScript body or type expression nested deeper than this frontend traverses was not completely analyzed",
        );
    }
    if (definitions == 0 and !withheld_definitions) {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no covered TypeScript definition",
        );
    }
}

const TypeScope = struct {
    source: []const u8,
    scan: *const TopScan,
    local_types: []const LocalTarget,
};

fn analyzeTypeOwnerReferences(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    scope: TypeScope,
    owner: TypeOwnerWork,
) Allocator.Error!void {
    var type_params: std.ArrayList([]const u8) = .empty;
    defer type_params.deinit(gpa);
    if (owner.node.childByFieldName("type_parameters")) |tp| {
        try collectTypeParameterNames(gpa, tp, scope.source, &type_params);
        try walkTypeParametersConstraintsAndDefaults(gpa, builder, scope, owner.index, tp, &type_params, 0);
    }

    switch (owner.kind) {
        .class_decl => {
            var children = owner.node.namedChildren();
            while (children.next()) |child| {
                if (!std.mem.eql(u8, child.kind(), "class_heritage")) continue;
                var clauses = child.namedChildren();
                while (clauses.next()) |clause| {
                    const ckind = clause.kind();
                    if (std.mem.eql(u8, ckind, "extends_clause")) {
                        if (clause.childByFieldName("value")) |val| {
                            try emitClassExtendsValueRef(builder, scope, owner.index, val, type_params.items);
                        }
                        if (clause.childByFieldName("type_arguments")) |ta| {
                            try walkTypeTree(gpa, builder, scope, owner.index, ta, &type_params, 0);
                        }
                    } else if (std.mem.eql(u8, ckind, "implements_clause")) {
                        var types = clause.namedChildren();
                        while (types.next()) |t| {
                            try walkTypeTree(gpa, builder, scope, owner.index, t, &type_params, 0);
                        }
                    }
                }
            }
        },
        .interface_decl => {
            var children = owner.node.namedChildren();
            while (children.next()) |child| {
                if (!std.mem.eql(u8, child.kind(), "extends_type_clause")) continue;
                var types = child.namedChildren();
                while (types.next()) |t| {
                    try walkTypeTree(gpa, builder, scope, owner.index, t, &type_params, 0);
                }
            }
        },
        .type_alias_decl => {
            if (owner.node.childByFieldName("value")) |val| {
                try walkTypeTree(gpa, builder, scope, owner.index, val, &type_params, 0);
            }
        },
    }
}

fn emitClassExtendsValueRef(
    builder: *contract.BatchBuilder,
    scope: TypeScope,
    owner_index: u32,
    val: ts.Node,
    type_params: []const []const u8,
) Allocator.Error!void {
    const vkind = val.kind();
    if (std.mem.eql(u8, vkind, "identifier")) {
        const name = try builder.dupe(val.text(scope.source));
        if (countExact(type_params, name) > 0) {
            try addUnresolvedRef(builder, owner_index, val, scope.source, name, "the `extends` identifier matches an enclosing type parameter");
            return;
        }
        if (scope.scan.valueCount(name) == 1 and scope.scan.typeCount(name) == 1) {
            if (findLocalClass(scope.local_types, name)) |cls_target| {
                try builder.addRelationship(.{
                    .kind = .references,
                    .source = .{ .entity = owner_index },
                    .target = .{ .local = cls_target.index },
                    .evidence = evidenceOf(builder, val, name),
                    .resolution = .{ .fact = .{
                        .method = "same-file `class extends` reference to the unit's unique covered top-level class",
                    } },
                });
                return;
            }
        }
        const reason: []const u8 = if (scope.scan.valueCount(name) == 0)
            "no class or value binding in this source unit declares the `extends` target"
        else if (scope.scan.valueCount(name) > 1 or scope.scan.typeCount(name) > 1)
            "the `extends` target name is bound more than once in module scope"
        else
            "the module-level binding of the `extends` target is not a covered local class";
        try addUnresolvedRef(builder, owner_index, val, scope.source, name, reason);
        return;
    }
    if (std.mem.eql(u8, vkind, "member_expression")) {
        if (val.childByFieldName("property")) |prop| {
            if (std.mem.eql(u8, prop.kind(), "property_identifier")) {
                const name = try builder.dupe(prop.text(scope.source));
                try addUnresolvedRef(builder, owner_index, val, scope.source, name, "qualified `class extends` expressions are not resolved");
                return;
            }
        }
    }
    try addUnresolvedRef(builder, owner_index, val, scope.source, "", "computed `class extends` expressions are not resolved");
}

fn analyzeCallableTypeReferences(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    scope: TypeScope,
    callable: CallableWork,
) Allocator.Error!void {
    var type_params: std.ArrayList([]const u8) = .empty;
    defer type_params.deinit(gpa);
    if (callable.enclosing_class) |cls_node| {
        if (cls_node.childByFieldName("type_parameters")) |cls_tp| {
            try collectTypeParameterNames(gpa, cls_tp, scope.source, &type_params);
        }
    }
    if (callable.declarator_type) |dt| {
        try walkTypeTree(gpa, builder, scope, callable.index, dt, &type_params, 0);
    }
    if (callable.node.childByFieldName("type_parameters")) |tp| {
        try collectTypeParameterNames(gpa, tp, scope.source, &type_params);
        try walkTypeParametersConstraintsAndDefaults(gpa, builder, scope, callable.index, tp, &type_params, 0);
    }
    if (callable.node.childByFieldName("parameters")) |params| {
        var list = params.namedChildren();
        while (list.next()) |param| {
            if (param.childByFieldName("type")) |pt| {
                try walkTypeTree(gpa, builder, scope, callable.index, pt, &type_params, 0);
            }
        }
    }
    if (callable.node.childByFieldName("return_type")) |rt| {
        try walkTypeTree(gpa, builder, scope, callable.index, rt, &type_params, 0);
    }
}

fn collectTypeParameterNames(
    gpa: Allocator,
    tp_node: ts.Node,
    source: []const u8,
    out: *std.ArrayList([]const u8),
) Allocator.Error!void {
    var children = tp_node.namedChildren();
    while (children.next()) |param| {
        if (!std.mem.eql(u8, param.kind(), "type_parameter")) continue;
        if (param.childByFieldName("name")) |n| {
            try out.append(gpa, n.text(source));
        }
    }
}

fn walkTypeParametersConstraintsAndDefaults(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    scope: TypeScope,
    owner_index: u32,
    tp_node: ts.Node,
    type_params: *std.ArrayList([]const u8),
    depth: u32,
) Allocator.Error!void {
    var children = tp_node.namedChildren();
    while (children.next()) |param| {
        if (!std.mem.eql(u8, param.kind(), "type_parameter")) continue;
        if (param.childByFieldName("constraint")) |c| {
            try walkTypeTree(gpa, builder, scope, owner_index, c, type_params, depth + 1);
        }
        if (param.childByFieldName("value")) |v| {
            try walkTypeTree(gpa, builder, scope, owner_index, v, type_params, depth + 1);
        }
    }
}

fn collectInferTypeNames(
    gpa: Allocator,
    node: ts.Node,
    source: []const u8,
    out: *std.ArrayList([]const u8),
    depth: u32,
) Allocator.Error!void {
    if (depth >= max_traversal_depth) return;
    if (std.mem.eql(u8, node.kind(), "infer_type")) {
        var children = node.namedChildren();
        while (children.next()) |c| {
            if (std.mem.eql(u8, c.kind(), "type_identifier")) {
                try out.append(gpa, c.text(source));
            }
        }
        return;
    }
    var children = node.namedChildren();
    while (children.next()) |c| {
        try collectInferTypeNames(gpa, c, source, out, depth + 1);
    }
}

fn walkTypeTree(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    scope: TypeScope,
    owner_index: u32,
    node: ts.Node,
    type_params: *std.ArrayList([]const u8),
    depth: u32,
) Allocator.Error!void {
    if (depth >= max_traversal_depth) return;
    const kind = node.kind();
    if (isComment(kind) or std.mem.eql(u8, kind, "predefined_type") or std.mem.eql(u8, kind, "literal_type") or std.mem.eql(u8, kind, "this_type")) return;
    // Value query (`typeof x`) reads a value expression rather than a type declaration.
    if (std.mem.eql(u8, kind, "type_query")) return;
    // `infer U` introduces a local type variable rather than referencing an existing type.
    if (std.mem.eql(u8, kind, "infer_type")) return;

    if (std.mem.eql(u8, kind, "nested_type_identifier")) {
        const name_text: []const u8 = if (node.childByFieldName("name")) |n|
            try builder.dupe(n.text(scope.source))
        else
            "";
        try addUnresolvedRef(builder, owner_index, node, scope.source, name_text, "qualified type paths are not resolved");
        return;
    }

    if (std.mem.eql(u8, kind, "type_identifier")) {
        const raw = node.text(scope.source);
        const name = try builder.dupe(raw);
        if (countExact(type_params.items, raw) > 0) {
            try addUnresolvedRef(builder, owner_index, node, scope.source, name, "the written type name is bound by an enclosing type parameter");
            return;
        }
        const tcount = scope.scan.typeCount(raw);
        if (tcount == 0) {
            try addUnresolvedRef(builder, owner_index, node, scope.source, name, "no type-space declaration in this source unit defines this name");
            return;
        }
        if (tcount > 1) {
            try addUnresolvedRef(builder, owner_index, node, scope.source, name, "the type name is declared more than once in module type scope");
            return;
        }
        if (findLocalTarget(scope.local_types, raw)) |target| {
            try builder.addRelationship(.{
                .kind = .references,
                .source = .{ .entity = owner_index },
                .target = .{ .local = target.index },
                .evidence = evidenceOf(builder, node, name),
                .resolution = .{ .fact = .{
                    .method = "same-file simple type reference to the unit's unique covered type declaration",
                } },
            });
            return;
        }
        try addUnresolvedRef(builder, owner_index, node, scope.source, name, "the module-level type binding of this name is not a covered local type declaration");
        return;
    }

    const saved_len = type_params.items.len;
    defer type_params.shrinkRetainingCapacity(saved_len);

    if (std.mem.eql(u8, kind, "conditional_type")) {
        if (node.childByFieldName("right")) |extends_rhs| {
            try collectInferTypeNames(gpa, extends_rhs, scope.source, type_params, depth + 1);
        }
    }

    if (std.mem.eql(u8, kind, "index_signature")) {
        var children = node.namedChildren();
        while (children.next()) |child| {
            if (std.mem.eql(u8, child.kind(), "mapped_type_clause")) {
                if (child.childByFieldName("name")) |n| {
                    try type_params.append(gpa, n.text(scope.source));
                }
                if (child.childByFieldName("type")) |in_type| {
                    try walkTypeTree(gpa, builder, scope, owner_index, in_type, type_params, depth + 1);
                }
            } else {
                try walkTypeTree(gpa, builder, scope, owner_index, child, type_params, depth + 1);
            }
        }
        return;
    }

    if (node.childByFieldName("type_parameters")) |inner_tp| {
        try collectTypeParameterNames(gpa, inner_tp, scope.source, type_params);
        try walkTypeParametersConstraintsAndDefaults(gpa, builder, scope, owner_index, inner_tp, type_params, depth + 1);
        var children = node.namedChildren();
        while (children.next()) |child| {
            if (std.mem.eql(u8, child.kind(), "type_parameters")) continue;
            try walkTypeTree(gpa, builder, scope, owner_index, child, type_params, depth + 1);
        }
        return;
    }

    var children = node.namedChildren();
    while (children.next()) |child| {
        try walkTypeTree(gpa, builder, scope, owner_index, child, type_params, depth + 1);
    }
}

fn addUnresolvedRef(
    builder: *contract.BatchBuilder,
    owner_index: u32,
    node: ts.Node,
    source: []const u8,
    name: []const u8,
    explanation: []const u8,
) Allocator.Error!void {
    const ev_text = if (name.len != 0) name else try builder.dupe(node.text(source));
    try builder.addRelationship(.{
        .kind = .references,
        .source = .{ .entity = owner_index },
        .target = .{ .designator = .{ .name = name } },
        .evidence = evidenceOf(builder, node, ev_text),
        .resolution = .{ .unresolved = .{
            .missing = .target_entity,
            .explanation = explanation,
        } },
    });
}

fn analyzeCallableBodyCalls(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    source: []const u8,
    scan: *const TopScan,
    local_callables: []const LocalTarget,
    callable: CallableWork,
    uncovered: *Uncovered,
    too_deep: *bool,
) Allocator.Error!void {
    var locals: std.ArrayList([]const u8) = .empty;
    defer locals.deinit(gpa);
    var local_tainted = false;
    var local_too_deep = false;

    if (callable.inner_fn_name) |inner| {
        try locals.append(gpa, inner);
    }
    try collectCallableParameterLocals(gpa, callable.node, source, &locals);
    if (callable.node.childByFieldName("parameters")) |params| {
        try collectLocalsInSubtree(gpa, params, source, &locals, &local_tainted, &local_too_deep, 0);
    }
    if (callable.node.childByFieldName("body")) |body| {
        try collectLocalsInSubtree(gpa, body, source, &locals, &local_tainted, &local_too_deep, 0);
    }
    if (local_too_deep) too_deep.* = true;

    const tainted = scan.has_with_or_eval or local_tainted or local_too_deep;

    if (callable.node.childByFieldName("parameters")) |params| {
        try walkParameterDefaultCalls(
            gpa,
            builder,
            source,
            scan,
            local_callables,
            callable.index,
            locals.items,
            tainted,
            params,
            uncovered,
            too_deep,
        );
    }
    if (callable.node.childByFieldName("body")) |body| {
        try walkCallsInSubtree(
            gpa,
            builder,
            source,
            scan,
            local_callables,
            callable.index,
            locals.items,
            tainted,
            body,
            uncovered,
            too_deep,
            0,
        );
    }
}

fn collectCallableParameterLocals(
    gpa: Allocator,
    callable_node: ts.Node,
    source: []const u8,
    out: *std.ArrayList([]const u8),
) Allocator.Error!void {
    if (callable_node.childByFieldName("parameter")) |single| {
        try collectPatternIdentifiers(gpa, single, source, out);
    }
    if (callable_node.childByFieldName("parameters")) |params| {
        var list = params.namedChildren();
        while (list.next()) |param| {
            const pkind = param.kind();
            if (std.mem.eql(u8, pkind, "required_parameter") or std.mem.eql(u8, pkind, "optional_parameter")) {
                if (param.childByFieldName("pattern")) |pat| {
                    try collectPatternIdentifiers(gpa, pat, source, out);
                }
            } else if (std.mem.eql(u8, pkind, "rest_pattern")) {
                try collectPatternIdentifiers(gpa, param, source, out);
            }
        }
    }
}

fn collectLocalsInSubtree(
    gpa: Allocator,
    node: ts.Node,
    source: []const u8,
    out: *std.ArrayList([]const u8),
    tainted: *bool,
    too_deep: *bool,
    depth: u32,
) Allocator.Error!void {
    if (depth >= max_traversal_depth) {
        too_deep.* = true;
        return;
    }
    const kind = node.kind();
    if (isTypeOnlySubtree(kind)) return;

    if (std.mem.eql(u8, kind, "with_statement")) {
        tainted.* = true;
    } else if (std.mem.eql(u8, kind, "call_expression")) {
        if (node.childByFieldName("function")) |fn_node| {
            if (std.mem.eql(u8, fn_node.kind(), "identifier") and std.mem.eql(u8, fn_node.text(source), "eval")) {
                tainted.* = true;
            }
        }
    } else if (std.mem.eql(u8, kind, "class_declaration") or std.mem.eql(u8, kind, "abstract_class_declaration")) {
        if (node.childByFieldName("name")) |n| {
            try out.append(gpa, n.text(source));
        }
        // Nested class bodies are not walked.
        return;
    } else if (std.mem.eql(u8, kind, "class")) {
        return;
    } else if (std.mem.eql(u8, kind, "function_declaration") or std.mem.eql(u8, kind, "generator_function_declaration") or std.mem.eql(u8, kind, "function_signature")) {
        if (node.childByFieldName("name")) |n| {
            try out.append(gpa, n.text(source));
        }
        try collectCallableParameterLocals(gpa, node, source, out);
    } else if (std.mem.eql(u8, kind, "arrow_function") or std.mem.eql(u8, kind, "function_expression") or std.mem.eql(u8, kind, "generator_function")) {
        if (node.childByFieldName("name")) |n| {
            try out.append(gpa, n.text(source));
        }
        try collectCallableParameterLocals(gpa, node, source, out);
    } else if (std.mem.eql(u8, kind, "method_definition")) {
        // Nested object methods bind their parameters, but their property
        // names do not introduce local bindings in the enclosing callable.
        try collectCallableParameterLocals(gpa, node, source, out);
    } else if (std.mem.eql(u8, kind, "lexical_declaration") or std.mem.eql(u8, kind, "variable_declaration")) {
        var decls = node.namedChildren();
        while (decls.next()) |declarator| {
            if (!std.mem.eql(u8, declarator.kind(), "variable_declarator")) continue;
            if (declarator.childByFieldName("name")) |pat| {
                try collectPatternIdentifiers(gpa, pat, source, out);
            }
        }
    } else if (std.mem.eql(u8, kind, "catch_clause")) {
        if (node.childByFieldName("parameter")) |param| {
            try collectPatternIdentifiers(gpa, param, source, out);
        }
    } else if (std.mem.eql(u8, kind, "for_in_statement")) {
        if (node.childByFieldName("left")) |left| {
            const lkind = left.kind();
            if (!std.mem.eql(u8, lkind, "lexical_declaration") and !std.mem.eql(u8, lkind, "variable_declaration")) {
                try collectPatternIdentifiers(gpa, left, source, out);
            }
        }
    }

    var children = node.namedChildren();
    while (children.next()) |child| {
        try collectLocalsInSubtree(gpa, child, source, out, tainted, too_deep, depth + 1);
    }
}

fn walkParameterDefaultCalls(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    source: []const u8,
    scan: *const TopScan,
    local_callables: []const LocalTarget,
    caller_index: u32,
    locals: []const []const u8,
    tainted: bool,
    params: ts.Node,
    uncovered: *Uncovered,
    too_deep: *bool,
) Allocator.Error!void {
    var list = params.namedChildren();
    while (list.next()) |param| {
        if (param.childByFieldName("value")) |default_val| {
            try walkCallsInSubtree(
                gpa,
                builder,
                source,
                scan,
                local_callables,
                caller_index,
                locals,
                tainted,
                default_val,
                uncovered,
                too_deep,
                1,
            );
        }
    }
}

fn walkCallsInSubtree(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    source: []const u8,
    scan: *const TopScan,
    local_callables: []const LocalTarget,
    caller_index: u32,
    locals: []const []const u8,
    tainted: bool,
    node: ts.Node,
    uncovered: *Uncovered,
    too_deep: *bool,
    depth: u32,
) Allocator.Error!void {
    if (depth >= max_traversal_depth) {
        too_deep.* = true;
        return;
    }
    const kind = node.kind();
    if (isTypeOnlySubtree(kind)) return;

    if (std.mem.eql(u8, kind, "class_declaration") or std.mem.eql(u8, kind, "abstract_class_declaration") or std.mem.eql(u8, kind, "class")) {
        try uncovered.note(gpa, kind, .callable_body);
        return;
    }

    if (std.mem.eql(u8, kind, "call_expression") or std.mem.eql(u8, kind, "new_expression")) {
        try recordCallExpression(builder, source, scan, local_callables, caller_index, locals, tainted, node);
    }

    var children = node.namedChildren();
    while (children.next()) |child| {
        try walkCallsInSubtree(
            gpa,
            builder,
            source,
            scan,
            local_callables,
            caller_index,
            locals,
            tainted,
            child,
            uncovered,
            too_deep,
            depth + 1,
        );
    }
}

fn recordCallExpression(
    builder: *contract.BatchBuilder,
    source: []const u8,
    scan: *const TopScan,
    local_callables: []const LocalTarget,
    caller_index: u32,
    locals: []const []const u8,
    tainted: bool,
    call_node: ts.Node,
) Allocator.Error!void {
    const is_constructor = std.mem.eql(u8, call_node.kind(), "new_expression");
    const target_field = if (is_constructor) "constructor" else "function";
    const fn_node = call_node.childByFieldName(target_field) orelse {
        try addUnresolvedCall(builder, caller_index, call_node, source, "", null, "computed or non-identifier callee expressions are not resolved");
        return;
    };
    const fkind = fn_node.kind();

    const is_tagged_template = if (call_node.childByFieldName("arguments")) |args|
        std.mem.eql(u8, args.kind(), "template_string")
    else
        false;
    if (is_constructor or is_tagged_template) {
        const name_node = if (std.mem.eql(u8, fkind, "identifier")) fn_node else fn_node.childByFieldName("property");
        const name = if (name_node) |n| try builder.dupe(n.text(source)) else "";
        const reason = if (is_constructor) "constructor calls are not resolved" else "tagged template calls are not resolved";
        try addUnresolvedCall(builder, caller_index, call_node, source, name, null, reason);
        return;
    }

    if (std.mem.eql(u8, fkind, "identifier")) {
        const raw = fn_node.text(source);
        const name = try builder.dupe(raw);
        if (tainted) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the unit or enclosing callable uses `with`, direct `eval`, or exceeds traversal depth");
            return;
        }
        if (countExact(locals, raw) > 0) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the callee name is bound by a parameter or local declaration in the enclosing callable");
            return;
        }
        const vcount = scan.valueCount(raw);
        if (vcount == 0) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "no module-level value binding in this source unit declares this name");
            return;
        }
        if (vcount > 1) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the callee name is bound more than once in module value scope");
            return;
        }
        if (findLocalTarget(local_callables, raw)) |target| {
            try builder.addRelationship(.{
                .kind = .calls,
                .source = .{ .entity = caller_index },
                .target = .{ .local = target.index },
                .evidence = evidenceOf(builder, call_node, name),
                .resolution = .{ .fact = .{
                    .method = "same-file bare call to the unit's unique covered top-level callable",
                } },
            });
            return;
        }
        try addUnresolvedCall(
            builder,
            caller_index,
            call_node,
            source,
            name,
            null,
            "the module-level value binding of this name is not an immutable covered callable function",
        );
        return;
    }

    if (std.mem.eql(u8, fkind, "member_expression")) {
        if (fn_node.childByFieldName("property")) |prop| {
            const pkind = prop.kind();
            if (std.mem.eql(u8, pkind, "property_identifier") or std.mem.eql(u8, pkind, "private_property_identifier")) {
                const name = try builder.dupe(prop.text(source));
                try addUnresolvedCall(
                    builder,
                    caller_index,
                    call_node,
                    source,
                    name,
                    null,
                    "member and receiver calls are not resolved unless qualified by an established relative namespace import",
                );
                return;
            }
        }
    }

    try addUnresolvedCall(builder, caller_index, call_node, source, "", null, "computed or non-identifier callee expressions are not resolved");
}

fn addUnresolvedCall(
    builder: *contract.BatchBuilder,
    caller_index: u32,
    call_node: ts.Node,
    source: []const u8,
    name: []const u8,
    qualifier: ?[]const u8,
    explanation: []const u8,
) Allocator.Error!void {
    const ev_text = if (name.len != 0) name else try builder.dupe(call_node.text(source));
    try builder.addRelationship(.{
        .kind = .calls,
        .source = .{ .entity = caller_index },
        .target = .{ .designator = .{ .name = name, .qualifier = qualifier } },
        .evidence = evidenceOf(builder, call_node, ev_text),
        .resolution = .{ .unresolved = .{
            .missing = .target_entity,
            .explanation = explanation,
        } },
    });
}

fn isTypeOnlySubtree(kind: []const u8) bool {
    return isComment(kind) or
        std.mem.eql(u8, kind, "type_annotation") or
        std.mem.eql(u8, kind, "type_arguments") or
        std.mem.eql(u8, kind, "type_parameters") or
        std.mem.eql(u8, kind, "interface_declaration") or
        std.mem.eql(u8, kind, "type_alias_declaration");
}

fn findLocalTarget(list: []const LocalTarget, name: []const u8) ?LocalTarget {
    for (list) |item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }
    return null;
}

fn findLocalClass(list: []const LocalTarget, name: []const u8) ?LocalTarget {
    for (list) |item| {
        if (item.is_class and std.mem.eql(u8, item.name, name)) return item;
    }
    return null;
}

const MethodKey = struct {
    name: []const u8,
    is_static: bool,
};

fn collectImplMethods(gpa: Allocator, class_body: ts.Node, source: []const u8, out: *std.ArrayList(MethodKey)) Allocator.Error!void {
    var members = class_body.namedChildren();
    while (members.next()) |member| {
        if (!std.mem.eql(u8, member.kind(), "method_definition")) continue;
        if (hasAnonymousToken(member, "get") or hasAnonymousToken(member, "set")) continue;
        if (member.childByFieldName("body") == null) continue;
        const name_node = member.childByFieldName("name") orelse continue;
        if (!std.mem.eql(u8, name_node.kind(), "property_identifier")) continue;
        const name = name_node.text(source);
        if (std.mem.eql(u8, name, "constructor")) continue;
        try out.append(gpa, .{ .name = name, .is_static = hasAnonymousToken(member, "static") });
    }
}

fn hasMethodImpl(list: []const MethodKey, name: []const u8, is_static: bool) bool {
    for (list) |item| {
        if (item.is_static == is_static and std.mem.eql(u8, item.name, name)) return true;
    }
    return false;
}

fn methodSignatureMatchesImpl(sig: ts.Node, source: []const u8, list: []const MethodKey) bool {
    const name_node = sig.childByFieldName("name") orelse return false;
    if (!std.mem.eql(u8, name_node.kind(), "property_identifier")) return false;
    return hasMethodImpl(list, name_node.text(source), hasAnonymousToken(sig, "static"));
}

const UnpackedExport = union(enum) {
    declaration: struct { node: ts.Node, export_kind: ExportKind },
    local_clause,
    export_star,
    reexport_or_aliased_clause,
    anonymous_default,
};

fn unpackExportStatement(stmt: ts.Node, source: []const u8) UnpackedExport {
    _ = source;
    const is_default = hasAnonymousToken(stmt, "default");
    if (stmt.childByFieldName("declaration")) |decl| {
        return .{ .declaration = .{
            .node = decl,
            .export_kind = if (is_default) .default else .named,
        } };
    }
    if (is_default) return .anonymous_default;
    if (hasAnonymousToken(stmt, "*")) return .export_star;
    if (stmt.childByFieldName("source") != null) return .reexport_or_aliased_clause;

    var children = stmt.namedChildren();
    while (children.next()) |child| {
        if (std.mem.eql(u8, child.kind(), "export_clause")) {
            var specs = child.namedChildren();
            while (specs.next()) |spec| {
                if (!std.mem.eql(u8, spec.kind(), "export_specifier")) continue;
                if (spec.childByFieldName("alias") != null) return .reexport_or_aliased_clause;
            }
            return .local_clause;
        }
    }
    return .reexport_or_aliased_clause;
}

fn preScanTopLevel(gpa: Allocator, root: ts.Node, source: []const u8, scan: *TopScan) Allocator.Error!void {
    var children = root.namedChildren();
    while (children.next()) |stmt| {
        try collectModuleBindingsInStmt(gpa, stmt, source, scan, true);
        try detectModuleWithOrEval(stmt, source, &scan.has_with_or_eval, 0);
    }
    for (scan.pending_signatures.items) |sig_name| {
        if (!scan.hasFunctionImpl(sig_name)) {
            try scan.value_names.append(gpa, sig_name);
        }
    }
}

fn detectModuleWithOrEval(node: ts.Node, source: []const u8, tainted: *bool, depth: u32) Allocator.Error!void {
    if (tainted.* or depth >= max_traversal_depth) return;
    const kind = node.kind();
    if (isTypeOnlySubtree(kind) or
        std.mem.eql(u8, kind, "function_declaration") or
        std.mem.eql(u8, kind, "generator_function_declaration") or
        std.mem.eql(u8, kind, "arrow_function") or
        std.mem.eql(u8, kind, "function_expression") or
        std.mem.eql(u8, kind, "generator_function") or
        std.mem.eql(u8, kind, "class_declaration") or
        std.mem.eql(u8, kind, "abstract_class_declaration") or
        std.mem.eql(u8, kind, "class"))
    {
        return;
    }
    if (std.mem.eql(u8, kind, "with_statement")) {
        tainted.* = true;
        return;
    }
    if (std.mem.eql(u8, kind, "call_expression")) {
        if (node.childByFieldName("function")) |fn_node| {
            if (std.mem.eql(u8, fn_node.kind(), "identifier") and std.mem.eql(u8, fn_node.text(source), "eval")) {
                tainted.* = true;
                return;
            }
        }
    }
    var children = node.namedChildren();
    while (children.next()) |child| {
        try detectModuleWithOrEval(child, source, tainted, depth + 1);
    }
}

fn collectModuleBindingsInStmt(
    gpa: Allocator,
    stmt: ts.Node,
    source: []const u8,
    scan: *TopScan,
    at_top: bool,
) Allocator.Error!void {
    const raw_kind = stmt.kind();
    if (isIgnorableTopLevel(raw_kind)) return;

    if (std.mem.eql(u8, raw_kind, "export_statement")) {
        const is_default = hasAnonymousToken(stmt, "default");
        if (hasAnonymousToken(stmt, "*")) {
            scan.has_export_star = true;
            return;
        }
        if (stmt.childByFieldName("declaration")) |decl| {
            try collectDeclarationBindings(gpa, decl, source, scan, at_top, !is_default);
            return;
        }
        const has_source = stmt.childByFieldName("source") != null;
        var inner = stmt.namedChildren();
        while (inner.next()) |child| {
            if (!std.mem.eql(u8, child.kind(), "export_clause")) continue;
            var specs = child.namedChildren();
            while (specs.next()) |spec| {
                if (!std.mem.eql(u8, spec.kind(), "export_specifier")) continue;
                const name_node = spec.childByFieldName("name") orelse continue;
                const alias_node = spec.childByFieldName("alias");
                const exported_name = (alias_node orelse name_node).text(source);
                try scan.exported_names_seen.append(gpa, exported_name);
                if (!has_source and alias_node == null) {
                    try scan.local_named_exports.append(gpa, name_node.text(source));
                }
            }
        }
        return;
    }

    if (std.mem.eql(u8, raw_kind, "import_statement")) {
        const stmt_type_only = hasAnonymousToken(stmt, "type");
        var inner = stmt.namedChildren();
        while (inner.next()) |clause| {
            if (!std.mem.eql(u8, clause.kind(), "import_clause")) continue;
            var clause_children = clause.namedChildren();
            while (clause_children.next()) |part| {
                const pkind = part.kind();
                if (std.mem.eql(u8, pkind, "identifier")) {
                    const text = part.text(source);
                    if (stmt_type_only) {
                        try scan.type_names.append(gpa, text);
                    } else {
                        try scan.value_names.append(gpa, text);
                        try scan.type_names.append(gpa, text);
                    }
                } else if (std.mem.eql(u8, pkind, "namespace_import")) {
                    var ns_children = part.namedChildren();
                    while (ns_children.next()) |ns_id| {
                        if (std.mem.eql(u8, ns_id.kind(), "identifier")) {
                            const text = ns_id.text(source);
                            if (stmt_type_only) {
                                try scan.type_names.append(gpa, text);
                            } else {
                                try scan.value_names.append(gpa, text);
                                try scan.type_names.append(gpa, text);
                            }
                        }
                    }
                } else if (std.mem.eql(u8, pkind, "named_imports")) {
                    var specs = part.namedChildren();
                    while (specs.next()) |spec| {
                        if (!std.mem.eql(u8, spec.kind(), "import_specifier")) continue;
                        const spec_type_only = stmt_type_only or hasAnonymousToken(spec, "type");
                        const local_node = spec.childByFieldName("alias") orelse spec.childByFieldName("name") orelse continue;
                        const text = local_node.text(source);
                        if (spec_type_only) {
                            try scan.type_names.append(gpa, text);
                        } else {
                            try scan.value_names.append(gpa, text);
                            try scan.type_names.append(gpa, text);
                        }
                    }
                }
            }
        }
        return;
    }

    try collectDeclarationBindings(gpa, stmt, source, scan, at_top, false);
}

fn collectDeclarationBindings(
    gpa: Allocator,
    node: ts.Node,
    source: []const u8,
    scan: *TopScan,
    at_top: bool,
    named_export: bool,
) Allocator.Error!void {
    const kind = node.kind();
    if (std.mem.eql(u8, kind, "ambient_declaration")) {
        var sub = node.namedChildren();
        while (sub.next()) |child| {
            try collectDeclarationBindings(gpa, child, source, scan, false, false);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "function_declaration") or std.mem.eql(u8, kind, "generator_function_declaration")) {
        if (node.childByFieldName("name")) |n| {
            const text = n.text(source);
            try scan.value_names.append(gpa, text);
            if (at_top and !hasAnonymousToken(node, "declare")) try scan.impl_functions.append(gpa, text);
            if (named_export) try scan.exported_names_seen.append(gpa, text);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "function_signature")) {
        if (node.childByFieldName("name")) |n| {
            try scan.pending_signatures.append(gpa, n.text(source));
        }
        return;
    }
    if (std.mem.eql(u8, kind, "class_declaration") or std.mem.eql(u8, kind, "abstract_class_declaration") or std.mem.eql(u8, kind, "enum_declaration")) {
        if (node.childByFieldName("name")) |n| {
            const text = n.text(source);
            try scan.value_names.append(gpa, text);
            try scan.type_names.append(gpa, text);
            if (named_export) try scan.exported_names_seen.append(gpa, text);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "interface_declaration") or std.mem.eql(u8, kind, "type_alias_declaration")) {
        if (node.childByFieldName("name")) |n| {
            const text = n.text(source);
            try scan.type_names.append(gpa, text);
            if (named_export) try scan.exported_names_seen.append(gpa, text);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "internal_module") or std.mem.eql(u8, kind, "module")) {
        if (node.childByFieldName("name")) |n| {
            const text = n.text(source);
            try scan.value_names.append(gpa, text);
            try scan.type_names.append(gpa, text);
            if (named_export) try scan.exported_names_seen.append(gpa, text);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "lexical_declaration") or std.mem.eql(u8, kind, "variable_declaration")) {
        var children = node.namedChildren();
        while (children.next()) |declarator| {
            if (!std.mem.eql(u8, declarator.kind(), "variable_declarator")) continue;
            if (declarator.childByFieldName("name")) |pattern| {
                try collectPatternIdentifiers(gpa, pattern, source, &scan.value_names);
                if (named_export) try collectPatternIdentifiers(gpa, pattern, source, &scan.exported_names_seen);
            }
        }
        return;
    }
    if (isBlockControlFlow(kind)) {
        // The grammar puts a for-in/of declaration's keyword and pattern in
        // separate fields instead of wrapping them in a variable declaration.
        if (std.mem.eql(u8, kind, "for_in_statement") and node.childByFieldName("kind") != null) {
            if (node.childByFieldName("left")) |pattern| {
                try collectPatternIdentifiers(gpa, pattern, source, &scan.value_names);
            }
        }
        var sub = node.namedChildren();
        while (sub.next()) |child| {
            try collectModuleBindingsInStmt(gpa, child, source, scan, false);
        }
    }
}

fn collectPatternIdentifiers(gpa: Allocator, pattern: ts.Node, source: []const u8, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    const kind = pattern.kind();
    if (isTypeOnlySubtree(kind)) return;
    if (std.mem.eql(u8, kind, "identifier") or std.mem.eql(u8, kind, "shorthand_property_identifier_pattern")) {
        try out.append(gpa, pattern.text(source));
        return;
    }
    if (std.mem.eql(u8, kind, "pair_pattern")) {
        if (pattern.childByFieldName("value")) |v| {
            try collectPatternIdentifiers(gpa, v, source, out);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "assignment_pattern") or std.mem.eql(u8, kind, "object_assignment_pattern")) {
        if (pattern.childByFieldName("left")) |l| {
            try collectPatternIdentifiers(gpa, l, source, out);
        }
        return;
    }
    var children = pattern.namedChildren();
    while (children.next()) |child| {
        try collectPatternIdentifiers(gpa, child, source, out);
    }
}

fn isBlockControlFlow(kind: []const u8) bool {
    return std.mem.eql(u8, kind, "statement_block") or
        std.mem.eql(u8, kind, "if_statement") or
        std.mem.eql(u8, kind, "else_clause") or
        std.mem.eql(u8, kind, "for_statement") or
        std.mem.eql(u8, kind, "for_in_statement") or
        std.mem.eql(u8, kind, "while_statement") or
        std.mem.eql(u8, kind, "do_statement") or
        std.mem.eql(u8, kind, "switch_statement") or
        std.mem.eql(u8, kind, "switch_body") or
        std.mem.eql(u8, kind, "switch_case") or
        std.mem.eql(u8, kind, "switch_default") or
        std.mem.eql(u8, kind, "try_statement") or
        std.mem.eql(u8, kind, "catch_clause") or
        std.mem.eql(u8, kind, "finally_clause") or
        std.mem.eql(u8, kind, "labeled_statement");
}

fn isIgnorableTopLevel(kind: []const u8) bool {
    return isComment(kind) or
        std.mem.eql(u8, kind, "hash_bang_line") or
        std.mem.eql(u8, kind, "empty_statement");
}

fn isComment(kind: []const u8) bool {
    return std.mem.eql(u8, kind, "comment");
}

fn hasAnonymousToken(node: ts.Node, token_kind: []const u8) bool {
    const count = node.childCount();
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const child = node.childAt(i) orelse continue;
        if (!child.isNamed() and std.mem.eql(u8, child.kind(), token_kind)) return true;
    }
    return false;
}

fn hasNamedChildKind(node: ts.Node, child_kind: []const u8) bool {
    var children = node.namedChildren();
    while (children.next()) |child| {
        if (std.mem.eql(u8, child.kind(), child_kind)) return true;
    }
    return false;
}

fn countExact(items: []const []const u8, target: []const u8) usize {
    var total: usize = 0;
    for (items) |item| {
        if (std.mem.eql(u8, item, target)) total += 1;
    }
    return total;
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
            .language = .typescript,
            .role = role,
            .name = name,
            .signature = null,
            .container_path = container_path,
        },
        .evidence = evidenceOf(builder, node, name),
        .extension = .{
            .namespace = "typescript",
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
