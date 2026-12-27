//! TypeScript frontend (`.ts` and `.tsx`) under
//! [ADR 032](../../docs/adr/032_add_minimal_typescript_frontend.md) and
//! [ADR 034](../../docs/adr/034_typescript_same_class_private_this_calls.md).
//!
//! Covered:
//! - definitions, `DEFINES` edges, `typescript.*` extension labels, overload
//!   signature merging, and diagnostics (`analysis_failed`,
//!   `unsupported_construct`, and `confirmed_absence`);
//! - same-file bare value `CALLS` inside covered callables and methods under
//!   ADR 032 Rule 1 (separating TypeScript's value and type spaces, attributing
//!   nested closures to the enclosing covered callable, and over-approximating
//!   local bindings including inner `function_expression` names);
//! - explicit relative ES-import `CALLS` (`./` and `../` named, aliased, and
//!   `import * as ns` namespace calls across `.ts`/`.tsx`, ESM `.js`/`.jsx`
//!   mappings, and unique extensionless candidates) under ADR 032 Rules 2 & 4;
//! - same-file and cross-file simple `type_identifier` (and `class extends`
//!   identifier) `REFERENCES` in parameter/return annotations, `class`
//!   `extends` / `implements`, `interface` `extends`, and `type` alias values
//!   under ADR 032 Rule 3; and
//! - same-class plain non-optional `this.name(...)` `CALLS` from ordinary
//!   undecorated instance methods (without explicit `this` parameters, inside
//!   local lexical `this` scope) to the unique ordinary `private` instance
//!   method on the same undecorated base-less top-level class with no computed
//!   members, no `static` blocks, and no observed property mutation of `.name`
//!   under ADR 034 Rule 5.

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

pub const version = std.fmt.comptimePrint("plan-043+ts-abi{d}", .{ts.runtime_abi_version});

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
        "`.ts` (excluding `.d.ts`) and `.tsx` units (parsed with separate " ++
        "`typescript` and `tsx` grammars; `dist` and `.next` excluded by scan " ++
        "policy); `CALLS` in covered callable and method bodies under three rules: " ++
        "(1) same-file bare calls to unique immutable covered top-level callables " ++
        "where unshadowed and untainted by `with`/direct `eval`, keeping value " ++
        "and type spaces separate; (2) explicit relative ES imports (`./` and " ++
        "`../` named, aliased, and `import * as ns` namespace calls) resolving " ++
        "without `tsconfig.json` or `package.json` to a unique live current `.ts` " ++
        "or `.tsx` provider (explicit `.ts`/`.tsx`, ESM `.js`/`.jsx` -> " ++
        "`.ts`/`.tsx`, or unique extensionless `S.ts`/`S.tsx`/`S/index.ts`/" ++
        "`S/index.tsx` when unshadowed by an unindexed `.js`/`.jsx`/`.d.ts` " ++
        "sibling, directory `package.json`, or scan gap and free of `export *`); " ++
        "and (3) same-class plain non-optional `this.name(...)` calls from " ++
        "ordinary undecorated instance methods (without explicit `this` " ++
        "parameters, inside local lexical `this` scope) to the unique ordinary " ++
        "`private` instance method on the same undecorated base-less top-level " ++
        "class (type-only `implements` allowed) with no computed members, no " ++
        "`static` blocks, and no observed property mutation of `.name` (ADR 034); " ++
        "simple `type_identifier` " ++
        "and `class extends` `REFERENCES` locally and across relative `import` / " ++
        "`import type`; present providers declare dependencies and absent or " ++
        "competing candidates use exact-path `Upkeep` hints; public/protected " ++
        "`this.m()`, `super.m()`, optional chains, arbitrary receiver/method " ++
        "dispatch, fields and constructor parameter properties, `new C()`, JSX " ++
        "`<Comp />`, default imports, re-exports, dynamic `import()`, CommonJS " ++
        "`require()`, package specifiers, and `.d.ts` or `.js` files stay " ++
        "unresolved or unsupported (ADR 032, ADR 034)",
};

pub const ExportedCallable = struct {
    name: []const u8,
    entity: model.EntityId,
};

pub const ExportedType = struct {
    name: []const u8,
    entity: model.EntityId,
    is_class: bool = false,
};

pub const Provider = struct {
    path: []const u8,
    unit: model.SourceUnitId,
    current: bool,
    exported_callables: []const ExportedCallable = &.{},
    exported_types: []const ExportedType = &.{},
};

pub const SpecifierOutcome = union(enum) {
    resolved: Provider,
    missing_relative_module,
    ambiguous_relative_module,
    shadowed_by_unindexed_sibling: []const u8,
    /// A `package.json` sits in the directory whose index module would match.
    directory_package_manifest: []const u8,
    scan_incomplete: []const u8,
    self_import,
    rejected: []const u8,
};

pub const SpecifierResolution = struct {
    specifier: []const u8,
    outcome: SpecifierOutcome,
};

pub const Context = struct {
    repository: bool = false,
    specifiers: []const SpecifierResolution = &.{},

    pub const empty: Context = .{};

    pub fn lookup(self: Context, specifier: []const u8) ?SpecifierOutcome {
        for (self.specifiers) |entry| {
            if (std.mem.eql(u8, entry.specifier, specifier)) return entry.outcome;
        }
        return null;
    }
};

pub const SpecifierPlan = union(enum) {
    /// Non-relative specifier (`"vscode"`, `"node:fs"`, `"#internal"`).
    non_relative,
    /// Relative specifier (`"./..."` or `"../..."`) rejected lexically.
    rejected: []const u8,
    /// Normalized root-relative candidate unit paths and sibling paths to test.
    candidates: struct {
        unit_paths: []const []const u8,
        sibling_paths: []const []const u8,
        multi_candidate: bool,
        /// `S/package.json` of the directory `S` the specifier may name. Its
        /// `main` or `types` can redirect the import past the index module, so
        /// its presence withholds every match at or after `first_index_unit`.
        manifest_path: ?[]const u8 = null,
        /// Position in `unit_paths` of the first directory index candidate.
        first_index_unit: usize = 0,
    },
};

pub fn planModuleSpecifier(
    allocator: Allocator,
    importer: []const u8,
    raw_spec: []const u8,
) Allocator.Error!SpecifierPlan {
    if (!std.mem.startsWith(u8, raw_spec, "./") and !std.mem.startsWith(u8, raw_spec, "../")) {
        return .non_relative;
    }
    if (std.mem.indexOfAny(u8, raw_spec, "\\?#") != null) {
        return .{ .rejected = "the relative module specifier contains a backslash, query, or fragment" };
    }

    var segments: std.ArrayList([]const u8) = .empty;
    defer segments.deinit(allocator);
    if (std.mem.lastIndexOfScalar(u8, importer, '/')) |end| {
        var dirs = std.mem.splitScalar(u8, importer[0..end], '/');
        while (dirs.next()) |dir| {
            if (dir.len != 0) try segments.append(allocator, dir);
        }
    }

    var parts = std.mem.splitScalar(u8, raw_spec, '/');
    while (parts.next()) |part| {
        if (part.len == 0) {
            return .{ .rejected = "the relative module specifier contains an empty path segment" };
        }
        if (std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (segments.items.len == 0) {
                return .{ .rejected = "the relative module specifier escapes the indexed root" };
            }
            _ = segments.pop();
            continue;
        }
        try segments.append(allocator, part);
    }

    if (segments.items.len == 0) {
        const units = try allocator.dupe([]const u8, &.{ "index.ts", "index.tsx" });
        const sibs = try allocator.dupe([]const u8, &.{ "index.js", "index.jsx", "index.d.ts" });
        return .{ .candidates = .{
            .unit_paths = units,
            .sibling_paths = sibs,
            .multi_candidate = true,
            .manifest_path = "package.json",
        } };
    }

    const normalized = try std.mem.join(allocator, "/", segments.items);
    const last = segments.items[segments.items.len - 1];

    if (std.mem.endsWith(u8, last, ".d.ts") or
        std.mem.endsWith(u8, last, ".d.mts") or
        std.mem.endsWith(u8, last, ".d.cts"))
    {
        return .{ .rejected = "ambient declaration module specifiers (`.d.ts`) are outside this frontend's coverage" };
    }
    if (std.mem.endsWith(u8, last, ".mts") or
        std.mem.endsWith(u8, last, ".cts") or
        std.mem.endsWith(u8, last, ".mjs") or
        std.mem.endsWith(u8, last, ".cjs") or
        std.mem.endsWith(u8, last, ".json"))
    {
        return .{ .rejected = "the relative module specifier uses an unindexed module extension" };
    }

    if (std.mem.endsWith(u8, last, ".ts") or std.mem.endsWith(u8, last, ".tsx")) {
        const units = try allocator.dupe([]const u8, &.{normalized});
        return .{ .candidates = .{
            .unit_paths = units,
            .sibling_paths = &.{},
            .multi_candidate = false,
        } };
    }

    if (std.mem.endsWith(u8, last, ".js")) {
        const stem = normalized[0 .. normalized.len - 3];
        const units = try allocator.dupe([]const u8, &.{
            try std.fmt.allocPrint(allocator, "{s}.ts", .{stem}),
            try std.fmt.allocPrint(allocator, "{s}.tsx", .{stem}),
        });
        const sibs = try allocator.dupe([]const u8, &.{
            normalized,
            try std.fmt.allocPrint(allocator, "{s}.d.ts", .{stem}),
        });
        return .{ .candidates = .{
            .unit_paths = units,
            .sibling_paths = sibs,
            .multi_candidate = true,
        } };
    }

    if (std.mem.endsWith(u8, last, ".jsx")) {
        const stem = normalized[0 .. normalized.len - 4];
        const units = try allocator.dupe([]const u8, &.{
            try std.fmt.allocPrint(allocator, "{s}.tsx", .{stem}),
        });
        const sibs = try allocator.dupe([]const u8, &.{
            normalized,
            try std.fmt.allocPrint(allocator, "{s}.d.ts", .{stem}),
        });
        return .{ .candidates = .{
            .unit_paths = units,
            .sibling_paths = sibs,
            .multi_candidate = false,
        } };
    }

    const units = try allocator.dupe([]const u8, &.{
        try std.fmt.allocPrint(allocator, "{s}.ts", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}.tsx", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}/index.ts", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}/index.tsx", .{normalized}),
    });
    const sibs = try allocator.dupe([]const u8, &.{
        try std.fmt.allocPrint(allocator, "{s}.js", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}.jsx", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}.d.ts", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}/index.js", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}/index.jsx", .{normalized}),
        try std.fmt.allocPrint(allocator, "{s}/index.d.ts", .{normalized}),
    });
    return .{ .candidates = .{
        .unit_paths = units,
        .sibling_paths = sibs,
        .multi_candidate = true,
        .manifest_path = try std.fmt.allocPrint(allocator, "{s}/package.json", .{normalized}),
        .first_index_unit = 2,
    } };
}

fn hasImportAttribute(stmt: ts.Node) bool {
    if (hasAnonymousToken(stmt, "with") or hasAnonymousToken(stmt, "assert")) return true;
    var children = stmt.namedChildren();
    while (children.next()) |child| {
        const k = child.kind();
        if (isComment(k) or std.mem.eql(u8, k, "import_clause") or std.mem.eql(u8, k, "string")) continue;
        return true;
    }
    return false;
}

fn plainStringLiteral(str_node: ts.Node, source: []const u8) ?[]const u8 {
    if (!std.mem.eql(u8, str_node.kind(), "string")) return null;
    var fragment: ?[]const u8 = null;
    var children = str_node.namedChildren();
    while (children.next()) |child| {
        const k = child.kind();
        if (std.mem.eql(u8, k, "string_fragment") and fragment == null) {
            fragment = child.text(source);
            continue;
        }
        return null;
    }
    return fragment orelse "";
}

fn importHasCoveredClause(stmt: ts.Node) bool {
    const stmt_type_only = hasAnonymousToken(stmt, "type");
    var children = stmt.namedChildren();
    while (children.next()) |clause| {
        if (!std.mem.eql(u8, clause.kind(), "import_clause")) continue;
        var parts = clause.namedChildren();
        while (parts.next()) |part| {
            const pk = part.kind();
            if (std.mem.eql(u8, pk, "named_imports")) return true;
            if (std.mem.eql(u8, pk, "namespace_import") and !stmt_type_only) return true;
        }
    }
    return false;
}

/// Unique relative module specifier literals (`./...` or `../...`) from covered
/// top-level `import_statement` nodes, for pre-analysis context construction.
pub fn relativeImportSpecifiers(
    allocator: Allocator,
    root: ts.Node,
    source: []const u8,
) Allocator.Error![]const []const u8 {
    var specs: std.ArrayList([]const u8) = .empty;
    var top = root.namedChildren();
    while (top.next()) |stmt| {
        if (!std.mem.eql(u8, stmt.kind(), "import_statement")) continue;
        if (hasImportAttribute(stmt) or !importHasCoveredClause(stmt)) continue;
        const src_node = stmt.childByFieldName("source") orelse continue;
        const lit = plainStringLiteral(src_node, source) orelse continue;
        if (!std.mem.startsWith(u8, lit, "./") and !std.mem.startsWith(u8, lit, "../")) continue;
        for (specs.items) |seen| {
            if (std.mem.eql(u8, seen, lit)) break;
        } else try specs.append(allocator, lit);
    }
    return specs.items;
}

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
    is_abstract: bool,
    decorated: bool,
};

const MemberRecord = struct {
    ordinary_method_count: u32 = 0,
    method_entity_index: ?u32 = null,
    method_is_private: bool = false,
    method_is_static: bool = false,
    method_decorated: bool = false,
    method_has_this_param: bool = false,
    has_field_or_param_prop: bool = false,
    has_accessor: bool = false,
    has_other_competing: bool = false,
};

const PrivateTargetLookup = union(enum) {
    eligible: u32,
    ineligible: []const u8,
};

const ClassThisInfo = struct {
    ineligible_reason: ?[]const u8 = null,
    members: std.StringHashMapUnmanaged(MemberRecord) = .empty,

    fn deinit(self: *ClassThisInfo, gpa: Allocator) void {
        self.members.deinit(gpa);
    }

    fn noteIneligible(self: *ClassThisInfo, reason: []const u8) void {
        if (self.ineligible_reason == null) self.ineligible_reason = reason;
    }

    fn entryPtr(self: *ClassThisInfo, gpa: Allocator, name: []const u8) Allocator.Error!*MemberRecord {
        const gop = try self.members.getOrPut(gpa, name);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        return gop.value_ptr;
    }

    fn lookupPrivateTarget(self: *const ClassThisInfo, name: []const u8) PrivateTargetLookup {
        const rec = self.members.get(name) orelse
            return .{ .ineligible = "the enclosing class declares no private instance method with this name" };
        if (rec.ordinary_method_count == 0) {
            if (rec.has_field_or_param_prop) {
                return .{ .ineligible = "the target member on the enclosing class is a field or constructor parameter property, not a private instance method" };
            }
            if (rec.has_accessor) {
                return .{ .ineligible = "the target member on the enclosing class is a getter/setter accessor, not a private instance method" };
            }
            return .{ .ineligible = "the target member name has competing or ineligible declarations on the enclosing class" };
        }
        if (rec.ordinary_method_count > 1 or rec.has_field_or_param_prop or rec.has_accessor or rec.has_other_competing) {
            return .{ .ineligible = "the target member name has competing or ineligible declarations on the enclosing class" };
        }
        if (rec.method_is_static) {
            return .{ .ineligible = "the target method on the enclosing class is `static`, not an instance method" };
        }
        if (!rec.method_is_private) {
            return .{ .ineligible = "the target method on the enclosing class is not declared `private`" };
        }
        if (rec.method_decorated) {
            return .{ .ineligible = "the target private method on the enclosing class is decorated" };
        }
        if (rec.method_has_this_param) {
            return .{ .ineligible = "the target private method declares an explicit `this` parameter" };
        }
        const idx = rec.method_entity_index orelse
            return .{ .ineligible = "the enclosing class declares no private instance method with this name" };
        return .{ .eligible = idx };
    }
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
    /// Class eligibility & member table for ADR 034 Rule 5 (`this.name(...)`).
    enclosing_class_info: ?*const ClassThisInfo = null,
    /// Caller-level refusal for `this.name(...)` (static, decorated, explicit `this` param).
    caller_this_ineligible_reason: ?[]const u8 = null,
};

const TypeOwnerWork = struct {
    index: u32,
    kind: enum { class_decl, interface_decl, type_alias_decl },
    node: ts.Node,
};

const ClauseExport = struct {
    local_name: []const u8,
    exported_name: []const u8,
    type_only: bool,
    has_source: bool,
};

const NamedImport = struct {
    local: []const u8,
    exported: []const u8,
    specifier: ?[]const u8,
    rejected_reason: ?[]const u8 = null,
};

const NamespaceImport = struct {
    local: []const u8,
    specifier: ?[]const u8,
    rejected_reason: ?[]const u8 = null,
};

const DefaultImport = struct {
    local: []const u8,
};

const ImportBindings = struct {
    value_named: std.ArrayList(NamedImport) = .empty,
    type_only_named: std.ArrayList(NamedImport) = .empty,
    type_named: std.ArrayList(NamedImport) = .empty,
    value_namespaces: std.ArrayList(NamespaceImport) = .empty,
    value_defaults: std.ArrayList(DefaultImport) = .empty,
    type_defaults: std.ArrayList(DefaultImport) = .empty,
    seen_specifiers: std.ArrayList([]const u8) = .empty,

    fn deinit(self: *ImportBindings, gpa: Allocator) void {
        self.value_named.deinit(gpa);
        self.type_only_named.deinit(gpa);
        self.type_named.deinit(gpa);
        self.value_namespaces.deinit(gpa);
        self.value_defaults.deinit(gpa);
        self.type_defaults.deinit(gpa);
        self.seen_specifiers.deinit(gpa);
    }

    fn noteSpecifier(self: *ImportBindings, gpa: Allocator, spec: ?[]const u8) Allocator.Error!void {
        const s = spec orelse return;
        for (self.seen_specifiers.items) |existing| {
            if (std.mem.eql(u8, existing, s)) return;
        }
        try self.seen_specifiers.append(gpa, s);
    }
};

const TopScan = struct {
    value_names: std.ArrayList([]const u8) = .empty,
    type_names: std.ArrayList([]const u8) = .empty,
    impl_functions: std.ArrayList([]const u8) = .empty,
    pending_signatures: std.ArrayList([]const u8) = .empty,
    local_value_exports: std.ArrayList([]const u8) = .empty,
    local_any_exports: std.ArrayList([]const u8) = .empty,
    direct_value_exports: std.ArrayList([]const u8) = .empty,
    direct_type_exports: std.ArrayList([]const u8) = .empty,
    clause_exports: std.ArrayList(ClauseExport) = .empty,
    exported_value_names: std.ArrayList([]const u8) = .empty,
    exported_type_names: std.ArrayList([]const u8) = .empty,
    has_export_star: bool = false,
    has_with_or_eval: bool = false,
    /// Every identifier written by an assignment, update, or `for (x of ...)`
    /// anywhere in the unit, whatever scope it belongs to. `function` and
    /// `class` declarations are mutable bindings, so a match means the
    /// declaration may not be what a later call or `extends` reaches.
    reassigned: std.StringHashMapUnmanaged(void) = .empty,
    /// Every property name mutated via member write, update, `delete`, or
    /// string-literal subscript write anywhere in the unit (ADR 034 Rule 5).
    mutated_properties: std.StringHashMapUnmanaged(void) = .empty,
    /// True when a dynamic subscript write/delete or `Object.assign`/
    /// `Object.defineProperty`/`Reflect.set`-family call targets `this` or a
    /// `.prototype` object anywhere in the unit (ADR 034 Rule 5).
    has_dynamic_this_mutation: bool = false,

    fn deinit(self: *TopScan, gpa: Allocator) void {
        self.value_names.deinit(gpa);
        self.type_names.deinit(gpa);
        self.impl_functions.deinit(gpa);
        self.pending_signatures.deinit(gpa);
        self.local_value_exports.deinit(gpa);
        self.local_any_exports.deinit(gpa);
        self.direct_value_exports.deinit(gpa);
        self.direct_type_exports.deinit(gpa);
        self.clause_exports.deinit(gpa);
        self.exported_value_names.deinit(gpa);
        self.exported_type_names.deinit(gpa);
        self.reassigned.deinit(gpa);
        self.mutated_properties.deinit(gpa);
    }

    fn isReassigned(self: *const TopScan, name: []const u8) bool {
        return self.reassigned.contains(name);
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
        if (self.has_export_star) return null;
        if (!self.isSpaceUnique(name, space)) return null;
        return switch (space) {
            .value => {
                const is_named = direct_export == .named or countExact(self.local_value_exports.items, name) == 1;
                if (!is_named) return null;
                if (countExact(self.exported_value_names.items, name) != 1) return null;
                return "named";
            },
            .type => {
                const is_named = direct_export == .named or countExact(self.local_any_exports.items, name) == 1;
                if (!is_named) return null;
                if (countExact(self.exported_type_names.items, name) != 1) return null;
                return "named";
            },
            .value_and_type => {
                const is_named = direct_export == .named or countExact(self.local_value_exports.items, name) == 1;
                if (!is_named) return null;
                if (countExact(self.exported_value_names.items, name) != 1) return null;
                if (countExact(self.exported_type_names.items, name) != 1) return null;
                return "named";
            },
        };
    }
};

pub fn analyze(
    builder: *contract.BatchBuilder,
    input: contract.FrontendInput,
    tree: ts.Tree,
    context: Context,
) !void {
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
    var decode_arena_state = std.heap.ArenaAllocator.init(gpa);
    defer decode_arena_state.deinit();
    const decode_alloc = decode_arena_state.allocator();
    try preScanTopLevel(gpa, root, source, &scan);
    try collectReassignedNames(gpa, root, source, &scan.reassigned);
    try collectPropertyMutations(gpa, decode_alloc, root, source, &scan);

    var uncovered: Uncovered = .{};
    defer uncovered.deinit(gpa);
    var imports: ImportBindings = .{};
    defer imports.deinit(gpa);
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

        if (std.mem.eql(u8, raw_kind, "import_statement")) {
            try parseImportStatement(gpa, stmt, source, &imports, &uncovered);
            continue;
        }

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
            const reassigned = scan.isReassigned(name);
            if (scan.exportStatus(name, .value, export_kind, reassigned and export_kind != .default)) |exp| {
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
            // A reassigned declaration stays a definition but is no call target.
            if (!reassigned) try local_callables.append(gpa, .{ .name = name, .index = index });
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
            if (scan.exportStatus(name, .value_and_type, export_kind, decorated or (export_kind != .default and scan.isReassigned(name)))) |exp| {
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
            try classes.append(gpa, .{
                .index = index,
                .name = name,
                .decl = decl,
                .body = body_node,
                .is_abstract = is_abstract,
                .decorated = decorated,
            });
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

    if (context.repository) {
        var declared_providers: std.ArrayList(model.SourceUnitId) = .empty;
        defer declared_providers.deinit(gpa);
        for (imports.seen_specifiers.items) |spec| {
            const outcome = context.lookup(spec) orelse continue;
            switch (outcome) {
                .resolved => |provider| {
                    if (std.mem.indexOfScalar(model.SourceUnitId, declared_providers.items, provider.unit) != null) continue;
                    try declared_providers.append(gpa, provider.unit);
                    try builder.addDependency(
                        provider.unit,
                        try builder.print("top-level relative ES import `{s}` resolves to `{s}`", .{ spec, provider.path }),
                    );
                },
                else => {},
            }
        }
    }

    // Allocate one ClassThisInfo per covered class after `classes` is complete
    // so pointers stored in CallableWork stay stable.
    const class_infos = try gpa.alloc(ClassThisInfo, classes.items.len);
    for (class_infos) |*info| info.* = .{};
    defer {
        for (class_infos) |*info| info.deinit(gpa);
        gpa.free(class_infos);
    }

    // Class direct methods come after top-level declarations for stable batch order.
    for (classes.items, class_infos) |cls, *cls_info| {
        if (cls.is_abstract) {
            cls_info.noteIneligible("same-class `this` calls in `abstract` classes are not resolved");
        } else if (cls.decorated) {
            cls_info.noteIneligible("same-class `this` calls in decorated classes are not resolved");
        } else if (scan.valueCount(cls.name) != 1) {
            cls_info.noteIneligible("the enclosing class name is bound more than once in module value scope");
        } else if (scan.isReassigned(cls.name)) {
            cls_info.noteIneligible("the enclosing class binding is reassigned in this source unit");
        } else if (classHasExtends(cls.decl)) {
            cls_info.noteIneligible("same-class `this` calls in classes with an `extends` superclass are not resolved");
        }

        const container_path = try builder.dupeSlice(&.{cls.name});
        var impl_methods: std.ArrayList(MethodKey) = .empty;
        defer impl_methods.deinit(gpa);
        try collectImplMethods(gpa, cls.body, source, &impl_methods);

        var pending_decorator = false;
        var members = cls.body.namedChildren();
        while (members.next()) |member| {
            const mkind = member.kind();
            if (isComment(mkind)) continue;

            // In tree-sitter-typescript, member decorators are direct siblings
            // inside `class_body` immediately preceding the decorated member.
            if (std.mem.eql(u8, mkind, "decorator")) {
                pending_decorator = true;
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }
            const member_decorated = pending_decorator or hasNamedChildKind(member, "decorator");
            pending_decorator = false;

            if (std.mem.eql(u8, mkind, "class_static_block")) {
                cls_info.noteIneligible("same-class `this` calls in classes with a `static` initialization block are not resolved");
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }

            if (std.mem.eql(u8, mkind, "public_field_definition")) {
                if (member.childByFieldName("name")) |name_node| {
                    if (std.mem.eql(u8, name_node.kind(), "computed_property_name")) {
                        cls_info.noteIneligible("same-class `this` calls in classes with computed member names are not resolved");
                    } else if (plainMemberName(name_node, source)) |mname| {
                        const rec = try cls_info.entryPtr(gpa, mname);
                        rec.has_field_or_param_prop = true;
                    }
                }
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }

            if (std.mem.eql(u8, mkind, "abstract_method_signature")) {
                if (member.childByFieldName("name")) |name_node| {
                    if (std.mem.eql(u8, name_node.kind(), "computed_property_name")) {
                        cls_info.noteIneligible("same-class `this` calls in classes with computed member names are not resolved");
                    } else if (plainMemberName(name_node, source)) |mname| {
                        const rec = try cls_info.entryPtr(gpa, mname);
                        rec.has_other_competing = true;
                    }
                }
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }

            if (std.mem.eql(u8, mkind, "method_signature")) {
                const is_static_sig = hasAnonymousToken(member, "static");
                const acc_sig = accessibilityModifier(member, source);
                const sig_is_private = acc_sig != null and std.mem.eql(u8, acc_sig.?, "private");
                const sig_has_this = hasExplicitThisParameter(member, source);
                const matches_impl = methodSignatureMatchesImpl(member, source, impl_methods.items);
                if (member.childByFieldName("name")) |name_node| {
                    if (std.mem.eql(u8, name_node.kind(), "computed_property_name")) {
                        cls_info.noteIneligible("same-class `this` calls in classes with computed member names are not resolved");
                    } else if (plainMemberName(name_node, source)) |mname| {
                        if (!matches_impl or !sig_is_private or is_static_sig or member_decorated or sig_has_this) {
                            const rec = try cls_info.entryPtr(gpa, mname);
                            rec.has_other_competing = true;
                        }
                    }
                }
                if (matches_impl) continue;
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }

            if (!std.mem.eql(u8, mkind, "method_definition")) {
                try uncovered.note(gpa, mkind, .class_member);
                continue;
            }

            if (hasAnonymousToken(member, "get") or hasAnonymousToken(member, "set")) {
                if (member.childByFieldName("name")) |name_node| {
                    if (std.mem.eql(u8, name_node.kind(), "computed_property_name")) {
                        cls_info.noteIneligible("same-class `this` calls in classes with computed member names are not resolved");
                    } else if (plainMemberName(name_node, source)) |mname| {
                        const rec = try cls_info.entryPtr(gpa, mname);
                        rec.has_accessor = true;
                    }
                }
                try uncovered.note(gpa, "method_accessor", .class_member);
                continue;
            }

            const name_node = member.childByFieldName("name") orelse {
                try uncovered.note(gpa, "method_definition", .class_member);
                continue;
            };
            if (std.mem.eql(u8, name_node.kind(), "computed_property_name")) {
                cls_info.noteIneligible("same-class `this` calls in classes with computed member names are not resolved");
                try uncovered.note(gpa, name_node.kind(), .class_member);
                continue;
            }
            if (!std.mem.eql(u8, name_node.kind(), "property_identifier")) {
                try uncovered.note(gpa, name_node.kind(), .class_member);
                continue;
            }
            const raw_name = name_node.text(source);
            if (std.mem.eql(u8, raw_name, "constructor")) {
                try collectConstructorParamProperties(gpa, member, source, cls_info);
                try uncovered.note(gpa, "constructor", .class_member);
                continue;
            }
            const is_static = hasAnonymousToken(member, "static");
            const acc = accessibilityModifier(member, source);
            const has_this_param = hasExplicitThisParameter(member, source);
            if (member.childByFieldName("body") == null) {
                const matches_impl = hasMethodImpl(impl_methods.items, raw_name, is_static);
                const sig_is_private = acc != null and std.mem.eql(u8, acc.?, "private");
                if (!matches_impl or !sig_is_private or is_static or member_decorated or has_this_param) {
                    const rec = try cls_info.entryPtr(gpa, raw_name);
                    rec.has_other_competing = true;
                }
                if (matches_impl) continue;
                try uncovered.note(gpa, "method_signature", .class_member);
                continue;
            }

            const name = try builder.dupe(raw_name);
            const is_async = hasAnonymousToken(member, "async");
            const is_gen = hasAnonymousToken(member, "*");
            var labels_buf: [6]model.ExtensionLabel = undefined;
            var n: usize = 0;
            labels_buf[n] = .{ .key = "typescript.construct", .value = "method" };
            n += 1;
            if (acc) |access| {
                labels_buf[n] = .{ .key = "typescript.accessibility", .value = try builder.dupe(access) };
                n += 1;
            }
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
            if (member_decorated) {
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
            const rec = try cls_info.entryPtr(gpa, raw_name);
            rec.ordinary_method_count += 1;
            rec.method_entity_index = index;
            rec.method_is_private = acc != null and std.mem.eql(u8, acc.?, "private");
            rec.method_is_static = is_static;
            rec.method_decorated = member_decorated;
            rec.method_has_this_param = has_this_param;

            const caller_ineligible: ?[]const u8 = if (is_static)
                "same-class `this` calls inside `static` methods are not resolved"
            else if (member_decorated)
                "same-class `this` calls inside decorated methods are not resolved"
            else if (has_this_param)
                "same-class `this` calls inside methods with an explicit `this` parameter are not resolved"
            else
                null;
            try callables.append(gpa, .{
                .index = index,
                .node = member,
                .enclosing_class = cls.decl,
                .enclosing_class_info = cls_info,
                .caller_this_ineligible_reason = caller_ineligible,
            });
        }
    }

    var too_deep = false;
    const type_ctx: TypeScope = .{
        .too_deep = &too_deep,
        .source = source,
        .scan = &scan,
        .local_types = local_types.items,
        .imports = &imports,
        .context = context,
    };

    for (type_owners.items) |owner| {
        try analyzeTypeOwnerReferences(gpa, builder, type_ctx, owner);
    }

    for (callables.items) |callable| {
        try analyzeCallableTypeReferences(gpa, builder, type_ctx, callable);
        try analyzeCallableBodyCalls(
            gpa,
            decode_alloc,
            builder,
            source,
            &scan,
            local_callables.items,
            &imports,
            context,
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
    /// Set when a type nested past the traversal limit was cut.
    too_deep: *bool,
    source: []const u8,
    scan: *const TopScan,
    local_types: []const LocalTarget,
    imports: *const ImportBindings,
    context: Context,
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
        if (scope.scan.isReassigned(name)) {
            try addUnresolvedRef(builder, owner_index, val, scope.source, name, "the `extends` target is reassigned in this source unit");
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
            if (findNamedImport(scope.imports.value_named.items, name)) |imp| {
                switch (try resolveImportedType(builder, scope.context, imp, true)) {
                    .external => |target| {
                        try builder.addRelationship(.{
                            .kind = .references,
                            .source = .{ .entity = owner_index },
                            .target = .{ .external = target },
                            .evidence = evidenceOf(builder, val, name),
                            .resolution = .{ .fact = .{
                                .method = "explicit relative ES import `class extends` reference to the provider unit's unique exported covered class",
                            } },
                        });
                        return;
                    },
                    .unresolved => |why| {
                        try addUnresolvedRef(builder, owner_index, val, scope.source, name, why);
                        return;
                    },
                }
            }
            if (hasDefaultImport(scope.imports.value_defaults.items, name)) {
                try addUnresolvedRef(builder, owner_index, val, scope.source, name, "default ES imports are not resolved");
                return;
            }
        }
        const reason: []const u8 = if (scope.scan.valueCount(name) == 0)
            if (findNamedImport(scope.imports.type_only_named.items, name) != null)
                "the `extends` target was imported with `import type` and cannot be extended as a runtime class"
            else
                "no class or value binding in this source unit declares the `extends` target"
        else if (scope.scan.valueCount(name) > 1 or scope.scan.typeCount(name) > 1)
            "the `extends` target name is bound more than once in module scope"
        else
            "the module-level binding of the `extends` target is not a covered class";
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

/// Names every `infer U` below `root` introduces. The walk keeps its own stack,
/// so a deep operand cannot hide a name and let a module type resolve in its
/// place.
fn collectInferTypeNames(
    gpa: Allocator,
    root: ts.Node,
    source: []const u8,
    out: *std.ArrayList([]const u8),
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);
    while (stack.pop()) |node| {
        var children = node.namedChildren();
        if (std.mem.eql(u8, node.kind(), "infer_type")) {
            // The first type identifier is the variable; what follows is its
            // `extends` constraint.
            while (children.next()) |child| {
                if (!std.mem.eql(u8, child.kind(), "type_identifier")) continue;
                try out.append(gpa, child.text(source));
                break;
            }
        }
        while (children.next()) |child| try stack.append(gpa, child);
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
    if (depth >= max_traversal_depth) {
        scope.too_deep.* = true;
        return;
    }
    const kind = node.kind();
    if (isComment(kind) or std.mem.eql(u8, kind, "predefined_type") or std.mem.eql(u8, kind, "literal_type") or std.mem.eql(u8, kind, "this_type")) return;
    // Value query (`typeof x`) reads a value expression rather than a type declaration.
    if (std.mem.eql(u8, kind, "type_query")) return;
    // `infer U` introduces a local type variable rather than referencing an existing type.
    // Only its optional constraint names existing types.
    if (std.mem.eql(u8, kind, "infer_type")) {
        var children = node.namedChildren();
        while (children.next()) |child| {
            if (std.mem.eql(u8, child.kind(), "type_identifier")) break;
        }
        while (children.next()) |child| {
            try walkTypeTree(gpa, builder, scope, owner_index, child, type_params, depth + 1);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "union_type") or std.mem.eql(u8, kind, "intersection_type")) {
        return walkTypeOperands(gpa, builder, scope, owner_index, node, type_params, depth);
    }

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
        if (findNamedImport(scope.imports.type_named.items, raw)) |imp| {
            switch (try resolveImportedType(builder, scope.context, imp, false)) {
                .external => |target| {
                    try builder.addRelationship(.{
                        .kind = .references,
                        .source = .{ .entity = owner_index },
                        .target = .{ .external = target },
                        .evidence = evidenceOf(builder, node, name),
                        .resolution = .{ .fact = .{
                            .method = "explicit relative ES import type reference to the provider unit's unique exported covered type declaration",
                        } },
                    });
                    return;
                },
                .unresolved => |why| {
                    try addUnresolvedRef(builder, owner_index, node, scope.source, name, why);
                    return;
                },
            }
        }
        if (hasDefaultImport(scope.imports.type_defaults.items, raw)) {
            try addUnresolvedRef(builder, owner_index, node, scope.source, name, "default ES imports are not resolved");
            return;
        }
        try addUnresolvedRef(builder, owner_index, node, scope.source, name, "the module-level type binding of this name is not a covered type declaration");
        return;
    }

    const saved_len = type_params.items.len;
    defer type_params.shrinkRetainingCapacity(saved_len);

    if (std.mem.eql(u8, kind, "conditional_type")) {
        if (node.childByFieldName("right")) |extends_rhs| {
            try collectInferTypeNames(gpa, extends_rhs, scope.source, type_params);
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
                if (child.childByFieldName("alias")) |as_type| {
                    try walkTypeTree(gpa, builder, scope, owner_index, as_type, type_params, depth + 1);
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

/// Walks `A | B | C` as one level. The grammar nests each operator inside the
/// left operand of the next, so a long flat union is a deep left spine.
fn walkTypeOperands(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    scope: TypeScope,
    owner_index: u32,
    node: ts.Node,
    type_params: *std.ArrayList([]const u8),
    depth: u32,
) Allocator.Error!void {
    const operator = node.kind();
    var operands: std.ArrayList(ts.Node) = .empty;
    defer operands.deinit(gpa);
    var spine: ?ts.Node = node;
    while (spine) |current| {
        spine = null;
        const first_operand = operands.items.len;
        var children = current.namedChildren();
        while (children.next()) |child| {
            if (isComment(child.kind())) continue;
            if (spine == null and operands.items.len == first_operand and std.mem.eql(u8, child.kind(), operator)) {
                spine = child;
                continue;
            }
            try operands.append(gpa, child);
        }
    }
    // The spine was read from the last operand to the first.
    var i = operands.items.len;
    while (i > 0) {
        i -= 1;
        try walkTypeTree(gpa, builder, scope, owner_index, operands.items[i], type_params, depth + 1);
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
    decode_alloc: Allocator,
    builder: *contract.BatchBuilder,
    source: []const u8,
    scan: *const TopScan,
    local_callables: []const LocalTarget,
    imports: *const ImportBindings,
    context: Context,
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

    const call_ctx: CallScope = .{
        .decode_alloc = decode_alloc,
        .source = source,
        .scan = scan,
        .local_callables = local_callables,
        .imports = imports,
        .context = context,
        .locals = locals.items,
        .tainted = scan.has_with_or_eval or local_tainted or local_too_deep,
        .this_class = callable.enclosing_class_info,
        .this_ineligible_reason = callable.caller_this_ineligible_reason,
    };

    if (callable.node.childByFieldName("parameters")) |params| {
        try walkParameterDefaultCalls(
            gpa,
            builder,
            call_ctx,
            callable.index,
            params,
            uncovered,
            too_deep,
        );
    }
    if (callable.node.childByFieldName("body")) |body| {
        try walkCallsInSubtree(
            gpa,
            builder,
            call_ctx,
            callable.index,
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

const CallScope = struct {
    decode_alloc: Allocator,
    source: []const u8,
    scan: *const TopScan,
    local_callables: []const LocalTarget,
    imports: *const ImportBindings,
    context: Context,
    locals: []const []const u8,
    tainted: bool,
    this_class: ?*const ClassThisInfo = null,
    this_ineligible_reason: ?[]const u8 = null,
};

fn walkParameterDefaultCalls(
    gpa: Allocator,
    builder: *contract.BatchBuilder,
    call_ctx: CallScope,
    caller_index: u32,
    params: ts.Node,
    uncovered: *Uncovered,
    too_deep: *bool,
) Allocator.Error!void {
    var list = params.namedChildren();
    while (list.next()) |param| {
        // A destructuring pattern holds its own defaults and computed keys.
        for ([_][]const u8{ "pattern", "value" }) |field| {
            const evaluated = param.childByFieldName(field) orelse continue;
            try walkCallsInSubtree(
                gpa,
                builder,
                call_ctx,
                caller_index,
                evaluated,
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
    call_ctx: CallScope,
    caller_index: u32,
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
        try recordCallExpression(builder, call_ctx, caller_index, node);
    } else if (std.mem.eql(u8, kind, "jsx_opening_element") or std.mem.eql(u8, kind, "jsx_self_closing_element")) {
        try recordJsxInvocation(builder, call_ctx.source, caller_index, node);
    }

    var child_ctx = call_ctx;
    // Nested functions, generators, and object-literal methods introduce an
    // independent `this` binding; ordinary arrow functions inherit lexical
    // `this` unless they carry an explicit `this` parameter (ADR 034 Rule 5).
    if (std.mem.eql(u8, kind, "function_expression") or
        std.mem.eql(u8, kind, "function_declaration") or
        std.mem.eql(u8, kind, "generator_function") or
        std.mem.eql(u8, kind, "generator_function_declaration") or
        std.mem.eql(u8, kind, "method_definition") or
        (std.mem.eql(u8, kind, "arrow_function") and hasExplicitThisParameter(node, call_ctx.source)))
    {
        child_ctx.this_class = null;
        child_ctx.this_ineligible_reason = "lexical `this` is rebound by an enclosing nested function or object-literal method";
    }

    var children = node.namedChildren();
    while (children.next()) |child| {
        try walkCallsInSubtree(
            gpa,
            builder,
            child_ctx,
            caller_index,
            child,
            uncovered,
            too_deep,
            depth + 1,
        );
    }
}

fn isOptionalChained(node: ts.Node) bool {
    return hasNamedChildKind(node, "optional_chain") or hasAnonymousToken(node, "?.");
}

fn recordCallExpression(
    builder: *contract.BatchBuilder,
    call_ctx: CallScope,
    caller_index: u32,
    call_node: ts.Node,
) Allocator.Error!void {
    const source = call_ctx.source;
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

    if (std.mem.eql(u8, fkind, "import")) {
        try addUnresolvedCall(builder, caller_index, call_node, source, "import", null, "dynamic `import(...)` calls are not resolved");
        return;
    }

    if (isOptionalChained(call_node)) {
        const name_node = if (std.mem.eql(u8, fkind, "identifier")) fn_node else fn_node.childByFieldName("property");
        const name = if (name_node) |n|
            if (std.mem.eql(u8, n.kind(), "identifier") or std.mem.eql(u8, n.kind(), "property_identifier") or std.mem.eql(u8, n.kind(), "private_property_identifier"))
                try builder.dupe(n.text(source))
            else
                ""
        else
            "";
        try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "optional-chained call expressions are not resolved");
        return;
    }

    if (std.mem.eql(u8, fkind, "identifier")) {
        const raw = fn_node.text(source);
        const name = try builder.dupe(raw);
        if (call_ctx.tainted) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the unit or enclosing callable uses `with`, direct `eval`, or exceeds traversal depth");
            return;
        }
        if (countExact(call_ctx.locals, raw) > 0) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the callee name is bound by a parameter or local declaration in the enclosing callable");
            return;
        }
        const vcount = call_ctx.scan.valueCount(raw);
        if (vcount == 0) {
            const reason = if (findNamedImport(call_ctx.imports.type_only_named.items, raw) != null)
                "the callee was imported with `import type` and has no runtime value binding"
            else
                "no module-level value binding in this source unit declares this name";
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, reason);
            return;
        }
        if (vcount > 1) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the callee name is bound more than once in module value scope");
            return;
        }
        if (findLocalTarget(call_ctx.local_callables, raw)) |target| {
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
        if (findNamedImport(call_ctx.imports.value_named.items, raw)) |imp| {
            switch (try resolveImportedCallable(builder, call_ctx.context, imp.specifier, imp.rejected_reason, imp.exported)) {
                .external => |target| {
                    try builder.addRelationship(.{
                        .kind = .calls,
                        .source = .{ .entity = caller_index },
                        .target = .{ .external = target },
                        .evidence = evidenceOf(builder, call_node, name),
                        .resolution = .{ .fact = .{
                            .method = "explicit relative ES named-import call to the provider unit's unique exported covered callable",
                        } },
                    });
                    return;
                },
                .unresolved => |u| {
                    try addUnresolvedCall(builder, caller_index, call_node, source, name, null, u.explanation);
                    return;
                },
            }
        }
        if (hasDefaultImport(call_ctx.imports.value_defaults.items, raw)) {
            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "default ES imports are not resolved");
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
                const raw_prop = prop.text(source);
                const name = try builder.dupe(raw_prop);
                if (std.mem.eql(u8, pkind, "property_identifier") and !isOptionalChained(fn_node)) {
                    if (fn_node.childByFieldName("object")) |obj| {
                        if (std.mem.eql(u8, obj.kind(), "identifier")) {
                            const raw_ns = obj.text(source);
                            if (findNamespaceImport(call_ctx.imports.value_namespaces.items, raw_ns)) |ns_imp| {
                                if (call_ctx.tainted) {
                                    try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the unit or enclosing callable uses `with`, direct `eval`, or exceeds traversal depth");
                                    return;
                                }
                                if (countExact(call_ctx.locals, raw_ns) > 0) {
                                    try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the namespace import alias is shadowed by a parameter or local declaration in the enclosing callable");
                                    return;
                                }
                                if (call_ctx.scan.valueCount(raw_ns) == 1) {
                                    switch (try resolveImportedCallable(builder, call_ctx.context, ns_imp.specifier, ns_imp.rejected_reason, raw_prop)) {
                                        .external => |target| {
                                            const written = try builder.dupe(fn_node.text(source));
                                            try builder.addRelationship(.{
                                                .kind = .calls,
                                                .source = .{ .entity = caller_index },
                                                .target = .{ .external = target },
                                                .evidence = evidenceOf(builder, call_node, written),
                                                .resolution = .{ .fact = .{
                                                    .method = "explicit relative ES namespace-import call to the provider unit's unique exported covered callable",
                                                } },
                                            });
                                            return;
                                        },
                                        .unresolved => |u| {
                                            const qual: ?[]const u8 = if (u.provider_established) try builder.dupe(raw_ns) else null;
                                            try addUnresolvedCall(builder, caller_index, call_node, source, name, qual, u.explanation);
                                            return;
                                        },
                                    }
                                }
                                try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the namespace import alias is bound more than once in module value scope");
                                return;
                            }
                        }
                        const unwrapped_obj = unwrapParens(obj);
                        if (std.mem.eql(u8, unwrapped_obj.kind(), "super")) {
                            try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "calls through `super` are not resolved");
                            return;
                        }
                        if (std.mem.eql(u8, unwrapped_obj.kind(), "this")) {
                            if (call_ctx.tainted) {
                                try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "the unit or enclosing callable uses `with`, direct `eval`, or exceeds traversal depth");
                                return;
                            }
                            if (call_ctx.this_ineligible_reason) |why| {
                                try addUnresolvedCall(builder, caller_index, call_node, source, name, null, why);
                                return;
                            }
                            const cls_info = call_ctx.this_class orelse {
                                try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "`this` call is outside a covered class instance method");
                                return;
                            };
                            if (cls_info.ineligible_reason) |why| {
                                try addUnresolvedCall(builder, caller_index, call_node, source, name, null, why);
                                return;
                            }
                            if (call_ctx.scan.has_dynamic_this_mutation) {
                                try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "dynamic mutation of `this` or a prototype was observed in this source unit");
                                return;
                            }
                            const decoded_prop = try decodeJsIdentifier(call_ctx.decode_alloc, raw_prop);
                            if (call_ctx.scan.mutated_properties.contains(decoded_prop)) {
                                try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "reassignment, update, or deletion of this member property was observed in this source unit");
                                return;
                            }
                            switch (cls_info.lookupPrivateTarget(decoded_prop)) {
                                .eligible => |target_index| {
                                    const written = try builder.dupe(fn_node.text(source));
                                    try builder.addRelationship(.{
                                        .kind = .calls,
                                        .source = .{ .entity = caller_index },
                                        .target = .{ .local = target_index },
                                        .evidence = evidenceOf(builder, call_node, written),
                                        .resolution = .{ .fact = .{
                                            .method = "same-class private instance method call through lexical this",
                                        } },
                                    });
                                    return;
                                },
                                .ineligible => |why| {
                                    try addUnresolvedCall(builder, caller_index, call_node, source, name, null, why);
                                    return;
                                },
                            }
                        }
                    }
                } else if (isOptionalChained(fn_node)) {
                    try addUnresolvedCall(builder, caller_index, call_node, source, name, null, "optional-chained member call expressions are not resolved");
                    return;
                }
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

/// `<View />` hands `View` to the JSX runtime, which this frontend does not
/// resolve. Intrinsic elements (`<div>`, `<my-tag>`, `<svg:rect>`) and
/// fragments name no component.
fn recordJsxInvocation(
    builder: *contract.BatchBuilder,
    source: []const u8,
    caller_index: u32,
    element: ts.Node,
) Allocator.Error!void {
    const name_node = element.childByFieldName("name") orelse return;
    const kind = name_node.kind();
    var name: []const u8 = "";
    if (std.mem.eql(u8, kind, "identifier")) {
        name = name_node.text(source);
        if (name.len == 0 or std.ascii.isLower(name[0]) or std.mem.indexOfScalar(u8, name, '-') != null) return;
    } else if (std.mem.eql(u8, kind, "jsx_namespace_name")) {
        return;
    } else if (name_node.childByFieldName("property")) |property| {
        name = property.text(source);
    }
    try addUnresolvedCall(
        builder,
        caller_index,
        element,
        source,
        try builder.dupe(name),
        null,
        "JSX component invocations are not resolved",
    );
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

const ImportedCallableResolution = union(enum) {
    external: contract.ExternalTarget,
    unresolved: struct {
        provider_established: bool,
        explanation: []const u8,
    },
};

const ImportedTypeResolution = union(enum) {
    external: contract.ExternalTarget,
    unresolved: []const u8,
};

fn resolveImportedCallable(
    builder: *contract.BatchBuilder,
    context: Context,
    spec_opt: ?[]const u8,
    rejected_reason: ?[]const u8,
    exported_name: []const u8,
) Allocator.Error!ImportedCallableResolution {
    if (rejected_reason) |why| {
        return .{ .unresolved = .{ .provider_established = false, .explanation = why } };
    }
    const spec = spec_opt orelse {
        return .{ .unresolved = .{ .provider_established = false, .explanation = "the import module specifier is not a plain string literal" } };
    };
    if (!std.mem.startsWith(u8, spec, "./") and !std.mem.startsWith(u8, spec, "../")) {
        return .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("non-relative module specifier `{s}` is not resolved without package or tsconfig lookup", .{spec}),
        } };
    }
    if (!context.repository) {
        return .{ .unresolved = .{
            .provider_established = false,
            .explanation = "the unit was analyzed without repository context to resolve relative ES imports",
        } };
    }
    const outcome = context.lookup(spec) orelse {
        return .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("missing_relative_module: no indexed TypeScript unit matches relative specifier `{s}`", .{spec}),
        } };
    };
    return switch (outcome) {
        .missing_relative_module => .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("missing_relative_module: no indexed TypeScript unit matches relative specifier `{s}`", .{spec}),
        } },
        .ambiguous_relative_module => .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("ambiguous_relative_module: multiple indexed TypeScript units match relative specifier `{s}`", .{spec}),
        } },
        .shadowed_by_unindexed_sibling => |sib| .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("shadowed_by_unindexed_sibling: relative specifier `{s}` is shadowed by unindexed file `{s}`", .{ spec, sib }),
        } },
        .directory_package_manifest => |manifest| .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("directory_package_manifest: relative specifier `{s}` names a directory whose unread `{s}` may redirect it past the index module", .{ spec, manifest }),
        } },
        .scan_incomplete => |why| .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("scan_incomplete: relative specifier `{s}` could not be verified ({s})", .{ spec, why }),
        } },
        .self_import => .{ .unresolved = .{
            .provider_established = false,
            .explanation = try builder.print("relative specifier `{s}` resolves to the importing source unit itself", .{spec}),
        } },
        .rejected => |why| .{ .unresolved = .{
            .provider_established = false,
            .explanation = why,
        } },
        .resolved => |provider| {
            if (!provider.current) {
                return .{ .unresolved = .{
                    .provider_established = true,
                    .explanation = try builder.print("imported TypeScript provider `{s}` is not current", .{provider.path}),
                } };
            }
            var found: ?model.EntityId = null;
            for (provider.exported_callables) |item| {
                if (!std.mem.eql(u8, item.name, exported_name)) continue;
                if (found != null) {
                    return .{ .unresolved = .{
                        .provider_established = true,
                        .explanation = try builder.print("imported TypeScript provider `{s}` exports more than one callable named `{s}`", .{ provider.path, exported_name }),
                    } };
                }
                found = item.entity;
            }
            if (found) |entity| {
                return .{ .external = .{ .entity = entity, .provider = provider.unit } };
            }
            return .{ .unresolved = .{
                .provider_established = true,
                .explanation = try builder.print("imported TypeScript provider `{s}` does not uniquely export an immutable covered callable `{s}`", .{ provider.path, exported_name }),
            } };
        },
    };
}

fn resolveImportedType(
    builder: *contract.BatchBuilder,
    context: Context,
    imp: NamedImport,
    require_class: bool,
) Allocator.Error!ImportedTypeResolution {
    if (imp.rejected_reason) |why| return .{ .unresolved = why };
    const spec = imp.specifier orelse return .{ .unresolved = "the import module specifier is not a plain string literal" };
    if (!std.mem.startsWith(u8, spec, "./") and !std.mem.startsWith(u8, spec, "../")) {
        return .{ .unresolved = try builder.print("non-relative module specifier `{s}` is not resolved without package or tsconfig lookup", .{spec}) };
    }
    if (!context.repository) {
        return .{ .unresolved = "the unit was analyzed without repository context to resolve relative ES imports" };
    }
    const outcome = context.lookup(spec) orelse {
        return .{ .unresolved = try builder.print("missing_relative_module: no indexed TypeScript unit matches relative specifier `{s}`", .{spec}) };
    };
    return switch (outcome) {
        .missing_relative_module => .{ .unresolved = try builder.print("missing_relative_module: no indexed TypeScript unit matches relative specifier `{s}`", .{spec}) },
        .ambiguous_relative_module => .{ .unresolved = try builder.print("ambiguous_relative_module: multiple indexed TypeScript units match relative specifier `{s}`", .{spec}) },
        .shadowed_by_unindexed_sibling => |sib| .{ .unresolved = try builder.print("shadowed_by_unindexed_sibling: relative specifier `{s}` is shadowed by unindexed file `{s}`", .{ spec, sib }) },
        .directory_package_manifest => |manifest| .{ .unresolved = try builder.print("directory_package_manifest: relative specifier `{s}` names a directory whose unread `{s}` may redirect it past the index module", .{ spec, manifest }) },
        .scan_incomplete => |why| .{ .unresolved = try builder.print("scan_incomplete: relative specifier `{s}` could not be verified ({s})", .{ spec, why }) },
        .self_import => .{ .unresolved = try builder.print("relative specifier `{s}` resolves to the importing source unit itself", .{spec}) },
        .rejected => |why| .{ .unresolved = why },
        .resolved => |provider| {
            if (!provider.current) {
                return .{ .unresolved = try builder.print("imported TypeScript provider `{s}` is not current", .{provider.path}) };
            }
            var found: ?ExportedType = null;
            for (provider.exported_types) |item| {
                if (!std.mem.eql(u8, item.name, imp.exported)) continue;
                if (require_class and !item.is_class) continue;
                if (found != null) {
                    return .{ .unresolved = try builder.print("imported TypeScript provider `{s}` exports more than one type declaration named `{s}`", .{ provider.path, imp.exported }) };
                }
                found = item;
            }
            if (found) |match| {
                return .{ .external = .{ .entity = match.entity, .provider = provider.unit } };
            }
            return .{ .unresolved = if (require_class)
                try builder.print("imported TypeScript provider `{s}` does not uniquely export an undecorated covered class `{s}`", .{ provider.path, imp.exported })
            else
                try builder.print("imported TypeScript provider `{s}` does not uniquely export a covered type declaration `{s}`", .{ provider.path, imp.exported }) };
        },
    };
}

fn parseImportStatement(
    gpa: Allocator,
    stmt: ts.Node,
    source: []const u8,
    imports: *ImportBindings,
    uncovered: *Uncovered,
) Allocator.Error!void {
    const has_attr = hasImportAttribute(stmt);
    if (has_attr) {
        try uncovered.note(gpa, "import_attribute", .top_level);
    }
    const spec_opt: ?[]const u8 = if (stmt.childByFieldName("source")) |src_node|
        plainStringLiteral(src_node, source)
    else
        null;
    const base_rejected: ?[]const u8 = if (has_attr)
        "import statements with attributes or assertions are not resolved"
    else if (spec_opt == null)
        "the import module specifier is not a plain unescaped string literal"
    else
        null;

    const stmt_type_only = hasAnonymousToken(stmt, "type");
    var saw_clause = false;
    var inner = stmt.namedChildren();
    while (inner.next()) |clause| {
        if (!std.mem.eql(u8, clause.kind(), "import_clause")) continue;
        saw_clause = true;
        var parts = clause.namedChildren();
        while (parts.next()) |part| {
            const pkind = part.kind();
            if (std.mem.eql(u8, pkind, "identifier")) {
                try uncovered.note(gpa, "import_default", .top_level);
                const local = part.text(source);
                if (!stmt_type_only) {
                    try imports.value_defaults.append(gpa, .{ .local = local });
                }
                try imports.type_defaults.append(gpa, .{ .local = local });
            } else if (std.mem.eql(u8, pkind, "namespace_import")) {
                if (stmt_type_only) {
                    try uncovered.note(gpa, "type_namespace_import", .top_level);
                    continue;
                }
                var ns_children = part.namedChildren();
                while (ns_children.next()) |ns_id| {
                    if (!std.mem.eql(u8, ns_id.kind(), "identifier")) continue;
                    try imports.value_namespaces.append(gpa, .{
                        .local = ns_id.text(source),
                        .specifier = spec_opt,
                        .rejected_reason = base_rejected,
                    });
                    if (base_rejected == null) try imports.noteSpecifier(gpa, spec_opt);
                }
            } else if (std.mem.eql(u8, pkind, "named_imports")) {
                var specs = part.namedChildren();
                while (specs.next()) |spec| {
                    if (!std.mem.eql(u8, spec.kind(), "import_specifier")) continue;
                    const spec_type_only = stmt_type_only or hasAnonymousToken(spec, "type");
                    const name_node = spec.childByFieldName("name") orelse continue;
                    const alias_node = spec.childByFieldName("alias");
                    const local_node = alias_node orelse name_node;
                    if (!std.mem.eql(u8, local_node.kind(), "identifier")) {
                        try uncovered.note(gpa, "string_import_specifier", .top_level);
                        continue;
                    }
                    const is_str_export = !std.mem.eql(u8, name_node.kind(), "identifier");
                    if (is_str_export) {
                        try uncovered.note(gpa, "string_import_specifier", .top_level);
                    }
                    const item_rejected: ?[]const u8 = if (base_rejected) |r|
                        r
                    else if (is_str_export)
                        "string-literal export names in import specifiers are not resolved"
                    else
                        null;
                    const binding: NamedImport = .{
                        .local = local_node.text(source),
                        .exported = name_node.text(source),
                        .specifier = spec_opt,
                        .rejected_reason = item_rejected,
                    };
                    if (spec_type_only) {
                        try imports.type_only_named.append(gpa, binding);
                        try imports.type_named.append(gpa, binding);
                    } else {
                        try imports.value_named.append(gpa, binding);
                        try imports.type_named.append(gpa, binding);
                    }
                    if (item_rejected == null) try imports.noteSpecifier(gpa, spec_opt);
                }
            }
        }
    }
    if (!saw_clause) {
        try uncovered.note(gpa, "side_effect_import", .top_level);
    }
}

fn findNamedImport(list: []const NamedImport, local_name: []const u8) ?NamedImport {
    for (list) |item| {
        if (std.mem.eql(u8, item.local, local_name)) return item;
    }
    return null;
}

fn findNamespaceImport(list: []const NamespaceImport, local_name: []const u8) ?NamespaceImport {
    for (list) |item| {
        if (std.mem.eql(u8, item.local, local_name)) return item;
    }
    return null;
}

fn hasDefaultImport(list: []const DefaultImport, local_name: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item.local, local_name)) return true;
    }
    return false;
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

fn classHasExtends(cls_decl: ts.Node) bool {
    var children = cls_decl.namedChildren();
    while (children.next()) |child| {
        if (!std.mem.eql(u8, child.kind(), "class_heritage")) continue;
        if (hasNamedChildKind(child, "extends_clause")) return true;
    }
    return false;
}

fn accessibilityModifier(node: ts.Node, source: []const u8) ?[]const u8 {
    var children = node.namedChildren();
    while (children.next()) |child| {
        if (std.mem.eql(u8, child.kind(), "accessibility_modifier")) {
            return child.text(source);
        }
    }
    return null;
}

fn hasExplicitThisParameter(fn_node: ts.Node, source: []const u8) bool {
    const params = fn_node.childByFieldName("parameters") orelse return false;
    var list = params.namedChildren();
    while (list.next()) |param| {
        const pkind = param.kind();
        if (!std.mem.eql(u8, pkind, "required_parameter") and !std.mem.eql(u8, pkind, "optional_parameter")) continue;
        if (param.childByFieldName("pattern")) |pat| {
            if (std.mem.eql(u8, pat.kind(), "this") or (std.mem.eql(u8, pat.kind(), "identifier") and std.mem.eql(u8, pat.text(source), "this"))) {
                return true;
            }
        }
        if (param.childByFieldName("name")) |name_node| {
            if (std.mem.eql(u8, name_node.kind(), "this") or (std.mem.eql(u8, name_node.kind(), "identifier") and std.mem.eql(u8, name_node.text(source), "this"))) {
                return true;
            }
        }
    }
    return false;
}

fn plainMemberName(name_node: ts.Node, source: []const u8) ?[]const u8 {
    const kind = name_node.kind();
    if (std.mem.eql(u8, kind, "property_identifier")) return name_node.text(source);
    if (std.mem.eql(u8, kind, "string")) return plainStringLiteral(name_node, source);
    return null;
}

fn collectConstructorParamProperties(
    gpa: Allocator,
    ctor_node: ts.Node,
    source: []const u8,
    cls_info: *ClassThisInfo,
) Allocator.Error!void {
    const params = ctor_node.childByFieldName("parameters") orelse return;
    var list = params.namedChildren();
    while (list.next()) |param| {
        const pkind = param.kind();
        if (!std.mem.eql(u8, pkind, "required_parameter") and !std.mem.eql(u8, pkind, "optional_parameter")) continue;
        const is_param_prop = accessibilityModifier(param, source) != null or hasAnonymousToken(param, "readonly");
        if (!is_param_prop) continue;
        var names: std.ArrayList([]const u8) = .empty;
        defer names.deinit(gpa);
        if (param.childByFieldName("pattern")) |pat| {
            try collectPatternIdentifiers(gpa, pat, source, &names);
        } else if (param.childByFieldName("name")) |name_node| {
            try collectPatternIdentifiers(gpa, name_node, source, &names);
        }
        for (names.items) |prop_name| {
            const rec = try cls_info.entryPtr(gpa, prop_name);
            rec.has_field_or_param_prop = true;
        }
    }
}

fn unwrapParens(node: ts.Node) ts.Node {
    var cur = node;
    while (std.mem.eql(u8, cur.kind(), "parenthesized_expression")) {
        if (cur.childByFieldName("type") != null) break;
        if (cur.namedChildCount() != 1) break;
        const inner = cur.namedChild(0) orelse break;
        cur = inner;
    }
    return cur;
}

fn unwrapMutationTarget(node: ts.Node) ts.Node {
    var cur = node;
    while (true) {
        const k = cur.kind();
        if (std.mem.eql(u8, k, "parenthesized_expression")) {
            if (cur.namedChildCount() != 1) break;
            cur = cur.namedChild(0) orelse break;
        } else if (std.mem.eql(u8, k, "non_null_expression") or
            std.mem.eql(u8, k, "as_expression") or
            std.mem.eql(u8, k, "satisfies_expression"))
        {
            cur = cur.namedChild(0) orelse break;
        } else {
            break;
        }
    }
    return cur;
}

/// Decodes ECMAScript `\uXXXX` and `\u{...}` escapes inside an identifier so
/// `self` and `s\u0065lf` compare equal. Returns `raw` directly without
/// allocating when it contains no backslash.
fn decodeJsIdentifier(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '\\') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '\\' and i + 1 < raw.len and raw[i + 1] == 'u') {
            if (i + 2 < raw.len and raw[i + 2] == '{') {
                if (std.mem.indexOfScalarPos(u8, raw, i + 3, '}')) |close_idx| {
                    const hex = raw[i + 3 .. close_idx];
                    if (hex.len > 0) {
                        if (std.fmt.parseInt(u21, hex, 16)) |cp| {
                            if (cp <= 0x10FFFF and !(cp >= 0xD800 and cp <= 0xDFFF)) {
                                var utf8_buf: [4]u8 = undefined;
                                if (std.unicode.utf8Encode(cp, &utf8_buf)) |len| {
                                    try out.appendSlice(arena, utf8_buf[0..len]);
                                    i = close_idx + 1;
                                    continue;
                                } else |_| {}
                            }
                        } else |_| {}
                    }
                }
            } else if (i + 6 <= raw.len) {
                const hex = raw[i + 2 .. i + 6];
                if (std.fmt.parseInt(u21, hex, 16)) |cp| {
                    if (!(cp >= 0xD800 and cp <= 0xDFFF)) {
                        var utf8_buf: [4]u8 = undefined;
                        if (std.unicode.utf8Encode(cp, &utf8_buf)) |len| {
                            try out.appendSlice(arena, utf8_buf[0..len]);
                            i += 6;
                            continue;
                        } else |_| {}
                    }
                } else |_| {}
            }
        }
        try out.append(arena, raw[i]);
        i += 1;
    }
    return out.items;
}

const BindingKey = struct {
    scope_start: u32,
    scope_end: u32,
    name: []const u8,
};

const BindingKeyContext = struct {
    pub fn hash(_: @This(), k: BindingKey) u64 {
        var hasher = std.hash.Wyhash.init(0);
        hasher.update(std.mem.asBytes(&k.scope_start));
        hasher.update(std.mem.asBytes(&k.scope_end));
        hasher.update(k.name);
        return hasher.final();
    }

    pub fn eql(_: @This(), a: BindingKey, b: BindingKey) bool {
        return a.scope_start == b.scope_start and
            a.scope_end == b.scope_end and
            std.mem.eql(u8, a.name, b.name);
    }
};

const AliasSet = std.HashMapUnmanaged(BindingKey, void, BindingKeyContext, std.hash_map.default_max_load_percentage);

fn lookupBindingKey(stack: []const BindingKey, name: []const u8) ?BindingKey {
    var i = stack.len;
    while (i > 0) {
        i -= 1;
        if (std.mem.eql(u8, stack[i].name, name)) return stack[i];
    }
    return null;
}

fn isPrototypeOrThis(
    decode_alloc: Allocator,
    node: ts.Node,
    source: []const u8,
    scope_stack: []const BindingKey,
    this_aliases: *const AliasSet,
) Allocator.Error!bool {
    const unwrapped = unwrapMutationTarget(node);
    const k = unwrapped.kind();
    if (std.mem.eql(u8, k, "this")) return true;
    if (std.mem.eql(u8, k, "identifier")) {
        const decoded = try decodeJsIdentifier(decode_alloc, unwrapped.text(source));
        const key = lookupBindingKey(scope_stack, decoded) orelse return false;
        return this_aliases.contains(key);
    }
    if (std.mem.eql(u8, k, "member_expression")) {
        if (unwrapped.childByFieldName("property")) |prop| {
            if (std.mem.eql(u8, prop.kind(), "property_identifier")) {
                const decoded_prop = try decodeJsIdentifier(decode_alloc, prop.text(source));
                if (std.mem.eql(u8, decoded_prop, "prototype")) return true;
            }
        }
    }
    return false;
}

fn isDynamicObjectMutationCall(
    decode_alloc: Allocator,
    call_node: ts.Node,
    source: []const u8,
    scope_stack: []const BindingKey,
    this_aliases: *const AliasSet,
) Allocator.Error!bool {
    const raw_fn = call_node.childByFieldName("function") orelse return false;
    const fn_node = unwrapMutationTarget(raw_fn);
    if (!std.mem.eql(u8, fn_node.kind(), "member_expression")) return false;
    const raw_obj = fn_node.childByFieldName("object") orelse return false;
    const obj = unwrapMutationTarget(raw_obj);
    const prop = fn_node.childByFieldName("property") orelse return false;
    if (!std.mem.eql(u8, obj.kind(), "identifier") or !std.mem.eql(u8, prop.kind(), "property_identifier")) return false;
    const obj_name = try decodeJsIdentifier(decode_alloc, obj.text(source));
    const prop_name = try decodeJsIdentifier(decode_alloc, prop.text(source));
    const matches = (std.mem.eql(u8, obj_name, "Object") and
        (std.mem.eql(u8, prop_name, "assign") or
            std.mem.eql(u8, prop_name, "defineProperty") or
            std.mem.eql(u8, prop_name, "defineProperties"))) or
        (std.mem.eql(u8, obj_name, "Reflect") and
            (std.mem.eql(u8, prop_name, "set") or
                std.mem.eql(u8, prop_name, "defineProperty") or
                std.mem.eql(u8, prop_name, "deleteProperty")));
    if (!matches) return false;
    const args = call_node.childByFieldName("arguments") orelse return false;
    var list = args.namedChildren();
    while (list.next()) |arg| {
        if (isComment(arg.kind())) continue;
        return try isPrototypeOrThis(decode_alloc, arg, source, scope_stack, this_aliases);
    }
    return false;
}

const MutWalkFrame = union(enum) {
    enter: ts.Node,
    exit_block: usize,
    exit_fn: struct { prev_len: usize, prev_rebound: bool },
};

const MutWalkMode = enum {
    collect_aliases,
    collect_mutations,
};

fn pushChildrenReversed(
    gpa: Allocator,
    frames: *std.ArrayList(MutWalkFrame),
    node: ts.Node,
) Allocator.Error!void {
    const count = node.namedChildCount();
    var i: u32 = count;
    while (i > 0) {
        i -= 1;
        if (node.namedChild(i)) |child| {
            try frames.append(gpa, .{ .enter = child });
        }
    }
}

fn pushDecodedPatternBindings(
    gpa: Allocator,
    decode_alloc: Allocator,
    pattern: ts.Node,
    source: []const u8,
    scope_stack: *std.ArrayList(BindingKey),
    scope_start: u32,
    scope_end: u32,
) Allocator.Error!void {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    try collectPatternIdentifiers(gpa, pattern, source, &names);
    for (names.items) |raw_name| {
        const decoded = try decodeJsIdentifier(decode_alloc, raw_name);
        try scope_stack.append(gpa, .{
            .scope_start = scope_start,
            .scope_end = scope_end,
            .name = decoded,
        });
    }
}

fn pushLexicalDeclarationBindings(
    gpa: Allocator,
    decode_alloc: Allocator,
    raw_stmt: ts.Node,
    source: []const u8,
    scope_stack: *std.ArrayList(BindingKey),
    scope_start: u32,
    scope_end: u32,
) Allocator.Error!void {
    const decl_stmt = if (std.mem.eql(u8, raw_stmt.kind(), "export_statement"))
        raw_stmt.childByFieldName("declaration") orelse return
    else
        raw_stmt;
    const dkind = decl_stmt.kind();
    if (std.mem.eql(u8, dkind, "lexical_declaration")) {
        var decls = decl_stmt.namedChildren();
        while (decls.next()) |declarator| {
            if (!std.mem.eql(u8, declarator.kind(), "variable_declarator")) continue;
            const name_node = declarator.childByFieldName("name") orelse continue;
            if (std.mem.eql(u8, name_node.kind(), "identifier")) {
                const decoded = try decodeJsIdentifier(decode_alloc, name_node.text(source));
                try scope_stack.append(gpa, .{
                    .scope_start = scope_start,
                    .scope_end = scope_end,
                    .name = decoded,
                });
            } else {
                try pushDecodedPatternBindings(gpa, decode_alloc, name_node, source, scope_stack, scope_start, scope_end);
            }
        }
    } else if (std.mem.eql(u8, dkind, "function_declaration") or
        std.mem.eql(u8, dkind, "generator_function_declaration") or
        std.mem.eql(u8, dkind, "class_declaration") or
        std.mem.eql(u8, dkind, "abstract_class_declaration"))
    {
        if (decl_stmt.childByFieldName("name")) |name_node| {
            const decoded = try decodeJsIdentifier(decode_alloc, name_node.text(source));
            try scope_stack.append(gpa, .{
                .scope_start = scope_start,
                .scope_end = scope_end,
                .name = decoded,
            });
        }
    }
}

fn isVarHoistBoundary(kind: []const u8) bool {
    return std.mem.eql(u8, kind, "method_definition") or
        std.mem.eql(u8, kind, "arrow_function") or
        std.mem.eql(u8, kind, "function_expression") or
        std.mem.eql(u8, kind, "function_declaration") or
        std.mem.eql(u8, kind, "generator_function") or
        std.mem.eql(u8, kind, "generator_function_declaration") or
        std.mem.eql(u8, kind, "class") or
        std.mem.eql(u8, kind, "class_declaration") or
        std.mem.eql(u8, kind, "abstract_class_declaration") or
        std.mem.eql(u8, kind, "class_static_block");
}

fn preScanHoistedVars(
    gpa: Allocator,
    decode_alloc: Allocator,
    container: ts.Node,
    source: []const u8,
    scope_stack: *std.ArrayList(BindingKey),
    fn_start: u32,
    fn_end: u32,
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    const top_count = container.namedChildCount();
    var i: u32 = top_count;
    while (i > 0) {
        i -= 1;
        if (container.namedChild(i)) |child| try stack.append(gpa, child);
    }

    while (stack.pop()) |node| {
        const kind = node.kind();
        if (isTypeOnlySubtree(kind) or isVarHoistBoundary(kind)) continue;
        if (std.mem.eql(u8, kind, "variable_declaration")) {
            var decls = node.namedChildren();
            while (decls.next()) |declarator| {
                if (!std.mem.eql(u8, declarator.kind(), "variable_declarator")) continue;
                const name_node = declarator.childByFieldName("name") orelse continue;
                try pushDecodedPatternBindings(gpa, decode_alloc, name_node, source, scope_stack, fn_start, fn_end);
            }
            continue;
        }
        if (std.mem.eql(u8, kind, "for_in_statement") and hasAnonymousToken(node, "var")) {
            if (node.childByFieldName("left")) |left| {
                try pushDecodedPatternBindings(gpa, decode_alloc, left, source, scope_stack, fn_start, fn_end);
            }
            if (node.childByFieldName("body")) |body| {
                try stack.append(gpa, body);
            }
            continue;
        }
        const count = node.namedChildCount();
        var j: u32 = count;
        while (j > 0) {
            j -= 1;
            if (node.namedChild(j)) |child| try stack.append(gpa, child);
        }
    }
}

fn pushCallableParamBindings(
    gpa: Allocator,
    decode_alloc: Allocator,
    callable_node: ts.Node,
    source: []const u8,
    scope_stack: *std.ArrayList(BindingKey),
    scope_start: u32,
    scope_end: u32,
    allow_this_default: bool,
    this_aliases_opt: ?*AliasSet,
) Allocator.Error!void {
    if (callable_node.childByFieldName("parameter")) |single| {
        try pushDecodedPatternBindings(gpa, decode_alloc, single, source, scope_stack, scope_start, scope_end);
    }
    if (callable_node.childByFieldName("parameters")) |params| {
        var list = params.namedChildren();
        while (list.next()) |param| {
            const pkind = param.kind();
            if (std.mem.eql(u8, pkind, "required_parameter") or std.mem.eql(u8, pkind, "optional_parameter")) {
                if (param.childByFieldName("pattern")) |pat| {
                    if (std.mem.eql(u8, pat.kind(), "identifier")) {
                        const decoded = try decodeJsIdentifier(decode_alloc, pat.text(source));
                        const key: BindingKey = .{
                            .scope_start = scope_start,
                            .scope_end = scope_end,
                            .name = decoded,
                        };
                        try scope_stack.append(gpa, key);
                        if (this_aliases_opt) |this_aliases| {
                            if (allow_this_default) {
                                if (param.childByFieldName("value")) |val| {
                                    if (std.mem.eql(u8, unwrapMutationTarget(val).kind(), "this")) {
                                        try this_aliases.put(gpa, key, {});
                                    }
                                }
                            }
                        }
                    } else {
                        try pushDecodedPatternBindings(gpa, decode_alloc, pat, source, scope_stack, scope_start, scope_end);
                    }
                }
            } else if (std.mem.eql(u8, pkind, "rest_pattern")) {
                try pushDecodedPatternBindings(gpa, decode_alloc, param, source, scope_stack, scope_start, scope_end);
            }
        }
    }
}

fn markDirectThisAlias(
    gpa: Allocator,
    decode_alloc: Allocator,
    source: []const u8,
    scope_stack: []const BindingKey,
    this_aliases: *AliasSet,
    target_node: ts.Node,
    value_node: ts.Node,
) Allocator.Error!void {
    const unwrapped_target = unwrapMutationTarget(target_node);
    if (!std.mem.eql(u8, unwrapped_target.kind(), "identifier")) return;
    if (!std.mem.eql(u8, unwrapMutationTarget(value_node).kind(), "this")) return;
    const decoded = try decodeJsIdentifier(decode_alloc, unwrapped_target.text(source));
    const key = lookupBindingKey(scope_stack, decoded) orelse return;
    try this_aliases.put(gpa, key, {});
}

fn walkPropertyMutations(
    gpa: Allocator,
    decode_alloc: Allocator,
    root: ts.Node,
    source: []const u8,
    scan: *TopScan,
    this_aliases: *AliasSet,
    mode: MutWalkMode,
) Allocator.Error!void {
    var scope_stack: std.ArrayList(BindingKey) = .empty;
    defer scope_stack.deinit(gpa);
    var this_rebound = true;

    const root_range = root.range();
    var top_stmts = root.namedChildren();
    while (top_stmts.next()) |stmt| {
        try pushLexicalDeclarationBindings(gpa, decode_alloc, stmt, source, &scope_stack, root_range.start_byte, root_range.end_byte);
    }
    try preScanHoistedVars(gpa, decode_alloc, root, source, &scope_stack, root_range.start_byte, root_range.end_byte);

    var frames: std.ArrayList(MutWalkFrame) = .empty;
    defer frames.deinit(gpa);
    try pushChildrenReversed(gpa, &frames, root);

    while (frames.pop()) |frame| {
        switch (frame) {
            .exit_block => |prev_len| {
                scope_stack.shrinkRetainingCapacity(prev_len);
            },
            .exit_fn => |saved| {
                scope_stack.shrinkRetainingCapacity(saved.prev_len);
                this_rebound = saved.prev_rebound;
            },
            .enter => |node| {
                const kind = node.kind();
                if (isTypeOnlySubtree(kind)) continue;
                const nr = node.range();

                if (std.mem.eql(u8, kind, "method_definition")) {
                    try frames.append(gpa, .{ .exit_fn = .{
                        .prev_len = scope_stack.items.len,
                        .prev_rebound = this_rebound,
                    } });
                    this_rebound = false;
                    try pushCallableParamBindings(
                        gpa,
                        decode_alloc,
                        node,
                        source,
                        &scope_stack,
                        nr.start_byte,
                        nr.end_byte,
                        !this_rebound,
                        if (mode == .collect_aliases) this_aliases else null,
                    );
                    if (node.childByFieldName("body")) |body| {
                        try preScanHoistedVars(gpa, decode_alloc, body, source, &scope_stack, nr.start_byte, nr.end_byte);
                        try frames.append(gpa, .{ .enter = body });
                    }
                    if (node.childByFieldName("parameters")) |params| try frames.append(gpa, .{ .enter = params });
                    continue;
                }

                if (std.mem.eql(u8, kind, "public_field_definition") and !hasAnonymousToken(node, "static")) {
                    try frames.append(gpa, .{ .exit_fn = .{
                        .prev_len = scope_stack.items.len,
                        .prev_rebound = this_rebound,
                    } });
                    this_rebound = false;
                    try pushChildrenReversed(gpa, &frames, node);
                    continue;
                }

                if (std.mem.eql(u8, kind, "arrow_function")) {
                    try frames.append(gpa, .{ .exit_fn = .{
                        .prev_len = scope_stack.items.len,
                        .prev_rebound = this_rebound,
                    } });
                    if (hasExplicitThisParameter(node, source)) this_rebound = true;
                    try pushCallableParamBindings(
                        gpa,
                        decode_alloc,
                        node,
                        source,
                        &scope_stack,
                        nr.start_byte,
                        nr.end_byte,
                        !this_rebound,
                        if (mode == .collect_aliases) this_aliases else null,
                    );
                    if (node.childByFieldName("body")) |body| {
                        try preScanHoistedVars(gpa, decode_alloc, body, source, &scope_stack, nr.start_byte, nr.end_byte);
                    }
                    try pushChildrenReversed(gpa, &frames, node);
                    continue;
                }

                if (std.mem.eql(u8, kind, "function_expression") or
                    std.mem.eql(u8, kind, "function_declaration") or
                    std.mem.eql(u8, kind, "generator_function") or
                    std.mem.eql(u8, kind, "generator_function_declaration"))
                {
                    try frames.append(gpa, .{ .exit_fn = .{
                        .prev_len = scope_stack.items.len,
                        .prev_rebound = this_rebound,
                    } });
                    this_rebound = true;
                    if (node.childByFieldName("name")) |name_node| {
                        const decoded = try decodeJsIdentifier(decode_alloc, name_node.text(source));
                        try scope_stack.append(gpa, .{
                            .scope_start = nr.start_byte,
                            .scope_end = nr.end_byte,
                            .name = decoded,
                        });
                    }
                    try pushCallableParamBindings(gpa, decode_alloc, node, source, &scope_stack, nr.start_byte, nr.end_byte, false, null);
                    if (node.childByFieldName("body")) |body| {
                        try preScanHoistedVars(gpa, decode_alloc, body, source, &scope_stack, nr.start_byte, nr.end_byte);
                    }
                    try pushChildrenReversed(gpa, &frames, node);
                    continue;
                }

                if (std.mem.eql(u8, kind, "class") or
                    std.mem.eql(u8, kind, "class_declaration") or
                    std.mem.eql(u8, kind, "abstract_class_declaration") or
                    std.mem.eql(u8, kind, "class_static_block"))
                {
                    try frames.append(gpa, .{ .exit_fn = .{
                        .prev_len = scope_stack.items.len,
                        .prev_rebound = this_rebound,
                    } });
                    this_rebound = true;
                    if (std.mem.eql(u8, kind, "class")) {
                        if (node.childByFieldName("name")) |name_node| {
                            const decoded = try decodeJsIdentifier(decode_alloc, name_node.text(source));
                            try scope_stack.append(gpa, .{
                                .scope_start = nr.start_byte,
                                .scope_end = nr.end_byte,
                                .name = decoded,
                            });
                        }
                    }
                    try pushChildrenReversed(gpa, &frames, node);
                    continue;
                }

                if (std.mem.eql(u8, kind, "statement_block") or
                    std.mem.eql(u8, kind, "for_statement") or
                    std.mem.eql(u8, kind, "for_in_statement") or
                    std.mem.eql(u8, kind, "catch_clause") or
                    std.mem.eql(u8, kind, "switch_body"))
                {
                    try frames.append(gpa, .{ .exit_block = scope_stack.items.len });
                    if (std.mem.eql(u8, kind, "statement_block")) {
                        var stmts = node.namedChildren();
                        while (stmts.next()) |stmt| {
                            try pushLexicalDeclarationBindings(gpa, decode_alloc, stmt, source, &scope_stack, nr.start_byte, nr.end_byte);
                        }
                    } else if (std.mem.eql(u8, kind, "switch_body")) {
                        var clauses = node.namedChildren();
                        while (clauses.next()) |clause| {
                            const ckind = clause.kind();
                            if (std.mem.eql(u8, ckind, "switch_case") or std.mem.eql(u8, ckind, "switch_default")) {
                                var stmts = clause.namedChildren();
                                while (stmts.next()) |stmt| {
                                    try pushLexicalDeclarationBindings(gpa, decode_alloc, stmt, source, &scope_stack, nr.start_byte, nr.end_byte);
                                }
                            }
                        }
                    } else if (std.mem.eql(u8, kind, "for_statement")) {
                        if (node.childByFieldName("initializer")) |init_node| {
                            try pushLexicalDeclarationBindings(gpa, decode_alloc, init_node, source, &scope_stack, nr.start_byte, nr.end_byte);
                        }
                    } else if (std.mem.eql(u8, kind, "for_in_statement")) {
                        if (node.childByFieldName("kind") != null) {
                            if (!hasAnonymousToken(node, "var")) {
                                if (node.childByFieldName("left")) |left| {
                                    try pushDecodedPatternBindings(gpa, decode_alloc, left, source, &scope_stack, nr.start_byte, nr.end_byte);
                                }
                            }
                        } else if (mode == .collect_mutations) {
                            if (node.childByFieldName("left")) |left| {
                                try recordMutatedTarget(gpa, decode_alloc, left, source, scan, scope_stack.items, this_aliases);
                            }
                        }
                    } else if (std.mem.eql(u8, kind, "catch_clause")) {
                        if (node.childByFieldName("parameter")) |param| {
                            try pushDecodedPatternBindings(gpa, decode_alloc, param, source, &scope_stack, nr.start_byte, nr.end_byte);
                        }
                    }
                    try pushChildrenReversed(gpa, &frames, node);
                    continue;
                }

                if (mode == .collect_aliases) {
                    if (std.mem.eql(u8, kind, "variable_declarator")) {
                        if (!this_rebound) {
                            if (node.childByFieldName("name")) |name_node| {
                                if (node.childByFieldName("value")) |val_node| {
                                    try markDirectThisAlias(gpa, decode_alloc, source, scope_stack.items, this_aliases, name_node, val_node);
                                }
                            }
                        }
                    } else if (std.mem.eql(u8, kind, "assignment_expression")) {
                        if (!this_rebound) {
                            if (node.childByFieldName("left")) |left| {
                                if (node.childByFieldName("right")) |right| {
                                    try markDirectThisAlias(gpa, decode_alloc, source, scope_stack.items, this_aliases, left, right);
                                }
                            }
                        }
                    } else if (std.mem.eql(u8, kind, "augmented_assignment_expression")) {
                        if (!this_rebound and
                            (hasAnonymousToken(node, "||=") or
                                hasAnonymousToken(node, "??=") or
                                hasAnonymousToken(node, "&&=")))
                        {
                            if (node.childByFieldName("left")) |left| {
                                if (node.childByFieldName("right")) |right| {
                                    try markDirectThisAlias(gpa, decode_alloc, source, scope_stack.items, this_aliases, left, right);
                                }
                            }
                        }
                    }
                } else {
                    if (std.mem.eql(u8, kind, "assignment_expression") or
                        std.mem.eql(u8, kind, "augmented_assignment_expression"))
                    {
                        if (node.childByFieldName("left")) |left| {
                            try recordMutatedTarget(gpa, decode_alloc, left, source, scan, scope_stack.items, this_aliases);
                        }
                    } else if (std.mem.eql(u8, kind, "update_expression")) {
                        if (node.childByFieldName("argument")) |arg| {
                            try recordMutatedTarget(gpa, decode_alloc, arg, source, scan, scope_stack.items, this_aliases);
                        }
                    } else if (std.mem.eql(u8, kind, "unary_expression") and hasAnonymousToken(node, "delete")) {
                        if (node.childByFieldName("argument")) |arg| {
                            try recordMutatedTarget(gpa, decode_alloc, arg, source, scan, scope_stack.items, this_aliases);
                        }
                    } else if (std.mem.eql(u8, kind, "call_expression")) {
                        if (try isDynamicObjectMutationCall(decode_alloc, node, source, scope_stack.items, this_aliases)) {
                            scan.has_dynamic_this_mutation = true;
                        }
                    }
                }
                try pushChildrenReversed(gpa, &frames, node);
            },
        }
    }
}

/// Records property names written, updated, or deleted anywhere in the unit,
/// plus dynamic writes against `this`, direct lexically-in-scope same-method
/// `this` aliases (with ECMAScript identifier escapes decoded), or a
/// `.prototype` object (ADR 034 Rule 5). Multi-hop alias chains and arbitrary
/// helper wrappers remain outside static Rule 5 scope.
fn collectPropertyMutations(
    gpa: Allocator,
    decode_alloc: Allocator,
    root: ts.Node,
    source: []const u8,
    scan: *TopScan,
) Allocator.Error!void {
    var this_aliases: AliasSet = .empty;
    defer this_aliases.deinit(gpa);
    try walkPropertyMutations(gpa, decode_alloc, root, source, scan, &this_aliases, .collect_aliases);
    try walkPropertyMutations(gpa, decode_alloc, root, source, scan, &this_aliases, .collect_mutations);
}

fn recordMutatedTarget(
    gpa: Allocator,
    decode_alloc: Allocator,
    target: ts.Node,
    source: []const u8,
    scan: *TopScan,
    scope_stack: []const BindingKey,
    this_aliases: *const AliasSet,
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, target);
    while (stack.pop()) |raw_node| {
        const node = unwrapMutationTarget(raw_node);
        const kind = node.kind();
        if (isTypeOnlySubtree(kind)) continue;
        if (std.mem.eql(u8, kind, "member_expression")) {
            if (node.childByFieldName("property")) |prop| {
                if (std.mem.eql(u8, prop.kind(), "property_identifier")) {
                    const decoded = try decodeJsIdentifier(decode_alloc, prop.text(source));
                    try scan.mutated_properties.put(gpa, decoded, {});
                }
            }
            continue;
        }
        if (std.mem.eql(u8, kind, "subscript_expression")) {
            if (node.childByFieldName("index")) |index_node| {
                const unwrapped_index = unwrapMutationTarget(index_node);
                if (plainStringLiteral(unwrapped_index, source)) |lit| {
                    try scan.mutated_properties.put(gpa, lit, {});
                    continue;
                }
            }
            if (node.childByFieldName("object")) |obj_node| {
                if (try isPrototypeOrThis(decode_alloc, obj_node, source, scope_stack, this_aliases)) {
                    scan.has_dynamic_this_mutation = true;
                }
            }
            continue;
        }
        if (std.mem.eql(u8, kind, "pair_pattern")) {
            if (node.childByFieldName("value")) |value| try stack.append(gpa, value);
            continue;
        }
        if (std.mem.eql(u8, kind, "assignment_pattern") or std.mem.eql(u8, kind, "object_assignment_pattern")) {
            if (node.childByFieldName("left")) |left| try stack.append(gpa, left);
            continue;
        }
        if (std.mem.eql(u8, kind, "array_pattern") or std.mem.eql(u8, kind, "object_pattern") or std.mem.eql(u8, kind, "rest_pattern")) {
            var children = node.namedChildren();
            while (children.next()) |child| try stack.append(gpa, child);
        }
    }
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
    try scan.exported_value_names.appendSlice(gpa, scan.direct_value_exports.items);
    try scan.exported_type_names.appendSlice(gpa, scan.direct_type_exports.items);
    for (scan.clause_exports.items) |ce| {
        if (ce.type_only) {
            try scan.exported_type_names.append(gpa, ce.exported_name);
        } else if (ce.has_source) {
            try scan.exported_value_names.append(gpa, ce.exported_name);
            try scan.exported_type_names.append(gpa, ce.exported_name);
        } else {
            const has_val = scan.valueCount(ce.local_name) > 0;
            const has_typ = scan.typeCount(ce.local_name) > 0;
            if (has_val or !has_typ) try scan.exported_value_names.append(gpa, ce.exported_name);
            if (has_typ or !has_val) try scan.exported_type_names.append(gpa, ce.exported_name);
        }
    }
}

/// Records the identifiers the unit writes to. The walk keeps its own stack, so
/// no nesting depth can hide a write.
fn collectReassignedNames(
    gpa: Allocator,
    root: ts.Node,
    source: []const u8,
    out: *std.StringHashMapUnmanaged(void),
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);
    while (stack.pop()) |node| {
        const kind = node.kind();
        if (isTypeOnlySubtree(kind)) continue;
        const written: ?ts.Node = if (std.mem.eql(u8, kind, "assignment_expression") or std.mem.eql(u8, kind, "augmented_assignment_expression"))
            node.childByFieldName("left")
        else if (std.mem.eql(u8, kind, "update_expression"))
            node.childByFieldName("argument")
        else if (std.mem.eql(u8, kind, "for_in_statement") and node.childByFieldName("kind") == null)
            node.childByFieldName("left")
        else
            null;
        if (written) |target| try collectWrittenIdentifiers(gpa, target, source, out);
        var children = node.namedChildren();
        while (children.next()) |child| try stack.append(gpa, child);
    }
}

/// The identifiers an assignment target binds. A member or subscript target
/// (`f.displayName = ...`) writes a property, not the binding.
fn collectWrittenIdentifiers(
    gpa: Allocator,
    target: ts.Node,
    source: []const u8,
    out: *std.StringHashMapUnmanaged(void),
) Allocator.Error!void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, target);
    while (stack.pop()) |node| {
        const kind = node.kind();
        if (isTypeOnlySubtree(kind) or
            std.mem.eql(u8, kind, "member_expression") or
            std.mem.eql(u8, kind, "subscript_expression")) continue;
        if (std.mem.eql(u8, kind, "identifier") or std.mem.eql(u8, kind, "shorthand_property_identifier_pattern")) {
            try out.put(gpa, node.text(source), {});
            continue;
        }
        if (std.mem.eql(u8, kind, "pair_pattern")) {
            if (node.childByFieldName("value")) |value| try stack.append(gpa, value);
            continue;
        }
        if (std.mem.eql(u8, kind, "assignment_pattern") or std.mem.eql(u8, kind, "object_assignment_pattern")) {
            if (node.childByFieldName("left")) |left| try stack.append(gpa, left);
            continue;
        }
        var children = node.namedChildren();
        while (children.next()) |child| try stack.append(gpa, child);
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
        const stmt_type_only = hasAnonymousToken(stmt, "type");
        const has_source = stmt.childByFieldName("source") != null;
        var inner = stmt.namedChildren();
        while (inner.next()) |child| {
            if (!std.mem.eql(u8, child.kind(), "export_clause")) continue;
            var specs = child.namedChildren();
            while (specs.next()) |spec| {
                if (!std.mem.eql(u8, spec.kind(), "export_specifier")) continue;
                const spec_type_only = stmt_type_only or hasAnonymousToken(spec, "type");
                const name_node = spec.childByFieldName("name") orelse continue;
                const alias_node = spec.childByFieldName("alias");
                const local_name = name_node.text(source);
                const exported_name = (alias_node orelse name_node).text(source);
                try scan.clause_exports.append(gpa, .{
                    .local_name = local_name,
                    .exported_name = exported_name,
                    .type_only = spec_type_only,
                    .has_source = has_source,
                });
                if (!has_source and alias_node == null) {
                    try scan.local_any_exports.append(gpa, local_name);
                    if (!spec_type_only) {
                        try scan.local_value_exports.append(gpa, local_name);
                    }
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
            if (named_export) try scan.direct_value_exports.append(gpa, text);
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
            if (named_export) {
                try scan.direct_value_exports.append(gpa, text);
                try scan.direct_type_exports.append(gpa, text);
            }
        }
        return;
    }
    if (std.mem.eql(u8, kind, "interface_declaration") or std.mem.eql(u8, kind, "type_alias_declaration")) {
        if (node.childByFieldName("name")) |n| {
            const text = n.text(source);
            try scan.type_names.append(gpa, text);
            if (named_export) try scan.direct_type_exports.append(gpa, text);
        }
        return;
    }
    if (std.mem.eql(u8, kind, "internal_module") or std.mem.eql(u8, kind, "module")) {
        if (node.childByFieldName("name")) |n| {
            const text = n.text(source);
            try scan.value_names.append(gpa, text);
            try scan.type_names.append(gpa, text);
            if (named_export) {
                try scan.direct_value_exports.append(gpa, text);
                try scan.direct_type_exports.append(gpa, text);
            }
        }
        return;
    }
    if (std.mem.eql(u8, kind, "lexical_declaration") or std.mem.eql(u8, kind, "variable_declaration")) {
        var children = node.namedChildren();
        while (children.next()) |declarator| {
            if (!std.mem.eql(u8, declarator.kind(), "variable_declarator")) continue;
            if (declarator.childByFieldName("name")) |pattern| {
                try collectPatternIdentifiers(gpa, pattern, source, &scan.value_names);
                if (named_export) try collectPatternIdentifiers(gpa, pattern, source, &scan.direct_value_exports);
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
