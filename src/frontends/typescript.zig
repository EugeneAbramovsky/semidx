//! TypeScript frontend (`.ts` and `.tsx`), Stage 1 under
//! [ADR 032](../../docs/adr/032_add_minimal_typescript_frontend.md).
//!
//! Stage 1 covers definitions, `DEFINES` edges, `typescript.*` extension
//! labels, overload-signature merging onto a same-scope implementation, and
//! diagnostics (`analysis_failed`, `unsupported_construct`, and
//! `confirmed_absence`). Call and type-reference analysis enters in Stages 2
//! and 3 of [Plan 039](../../docs/plans/039_minimal_typescript_frontend.md).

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

pub const capabilities: contract.Capabilities = .{
    .language = .typescript,
    .producer = .{ .name = "frontend.typescript", .version = version },
    .entity_roles = &.{ "function", "class", "method", "interface", "typealias", "enum" },
    .relationship_kinds = &.{.defines},
    .coverage_note = "top-level named `function` and generator declarations, " ++
        "top-level `const` bindings initialized directly to an arrow function or " ++
        "function expression, top-level `class` and `abstract class` declarations " ++
        "and their direct ordinary named methods (excluding constructors, " ++
        "getters/setters, fields, `#private` names, and computed property names), " ++
        "and top-level `interface`, `type` alias, and `enum` declarations across " ++
        "`.ts` (excluding `.d.ts`) and `.tsx` units; overload signatures sharing " ++
        "a name with a same-scope implementation merge into that definition; " ++
        "calls, type references, and imports are not analyzed yet (Plan 039 Stage 1)",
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
    body: ts.Node,
};

const TopScan = struct {
    value_names: std.ArrayList([]const u8) = .empty,
    type_names: std.ArrayList([]const u8) = .empty,
    impl_functions: std.ArrayList([]const u8) = .empty,
    local_named_exports: std.ArrayList([]const u8) = .empty,
    exported_names_seen: std.ArrayList([]const u8) = .empty,
    has_export_star: bool = false,

    fn deinit(self: *TopScan, gpa: Allocator) void {
        self.value_names.deinit(gpa);
        self.type_names.deinit(gpa);
        self.impl_functions.deinit(gpa);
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
        // If `export <decl>` and `export { name }` or another export both claim
        // the exported identifier beyond valid dual-space pairing, withhold.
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
                const construct: []const u8 = if (std.mem.eql(u8, val_kind, "arrow_function"))
                    "arrow_function"
                else if (std.mem.eql(u8, val_kind, "function_expression") or std.mem.eql(u8, val_kind, "generator_function"))
                    "function_expression"
                else {
                    saw_uncovered_declarator = true;
                    continue;
                };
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
            try classes.append(gpa, .{ .index = index, .name = name, .body = body_node });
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
        }
    }

    try uncovered.report(builder);
    if (definitions == 0 and !withheld_definitions) {
        try builder.addDiagnostic(
            .confirmed_absence,
            "the source unit parsed and declares no covered TypeScript definition",
        );
    }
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
    if (std.mem.eql(u8, kind, "function_declaration") or std.mem.eql(u8, kind, "generator_function_declaration")) {
        if (node.childByFieldName("name")) |n| {
            const text = n.text(source);
            try scan.value_names.append(gpa, text);
            if (at_top) try scan.impl_functions.append(gpa, text);
            if (named_export) try scan.exported_names_seen.append(gpa, text);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "function_signature")) {
        // Counted as a value binding only when no implementation exists in scope.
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
    // Walk module-level control-flow blocks without entering callable or class bodies.
    if (isBlockControlFlow(kind)) {
        var sub = node.namedChildren();
        while (sub.next()) |child| {
            try collectModuleBindingsInStmt(gpa, child, source, scan, false);
        }
    }
}

fn collectPatternIdentifiers(gpa: Allocator, pattern: ts.Node, source: []const u8, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    const kind = pattern.kind();
    if (std.mem.eql(u8, kind, "identifier") or std.mem.eql(u8, kind, "shorthand_property_identifier_pattern")) {
        try out.append(gpa, pattern.text(source));
        return;
    }
    if (std.mem.eql(u8, kind, "pair_pattern") or std.mem.eql(u8, kind, "object_assignment_pattern") or std.mem.eql(u8, kind, "assignment_pattern")) {
        if (pattern.childByFieldName("value")) |v| {
            try collectPatternIdentifiers(gpa, v, source, out);
            return;
        }
        if (pattern.childByFieldName("left")) |l| {
            try collectPatternIdentifiers(gpa, l, source, out);
            return;
        }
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
