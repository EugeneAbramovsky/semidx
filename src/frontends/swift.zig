//! Swift declarations, module surface, and call evidence (ADR 018, ADR 022).

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("semidx_core");
const ts = @import("semidx_tree_sitter");
const model = core.model;
const contract = core.contract;

pub const grammar: ts.Grammar = .swift;
pub const capabilities: contract.Capabilities = .{
    .language = .swift,
    .producer = .{
        .name = "frontend.swift",
        .version = std.fmt.comptimePrint("plan-025+ts-abi{d}", .{ts.runtime_abi_version}),
    },
    .entity_roles = &.{ "class", "struct", "enum", "actor", "protocol", "function", "method", "extension", "typealias", "package" },
    .relationship_kinds = &.{ .defines, .calls },
    .coverage_note = "top-level classes, structs, enums, actors, protocols and functions, " ++
        "file-scope extensions merged by header, file-scope and member typealiases, " ++
        "the direct methods of types and extensions, and a Package.swift package binding; " ++
        "calls in their bodies, where a bare, `self.`, or `Self.` callee is a fact " ++
        "inside a closed private or fileprivate class or struct under ADR 018, or across " ++
        "the files of one conventional SwiftPM target under ADR 022 when the class or " ++
        "struct and every extension that may extend it declare exactly one member of that " ++
        "name; a target stays open while the scan skipped a directory or reported a " ++
        "diagnostic in it, and every other call stays unresolved",
};

/// Labels that record a unit's module surface (ADR 022 section 2). A list
/// value is sorted and comma-separated; an empty list is the empty string.
pub const access_label = "swift.access";
pub const supertypes_label = "swift.supertypes";
pub const members_label = "swift.members";
pub const member_scope_label = "swift.member_scope";
pub const file_scope_label = "swift.file_scope";
pub const extended_label = "swift.extended";
pub const aliased_label = "swift.aliased";
pub const target_layout_label = "swift.target_layout";
/// `true` on a function or method that carries any attribute, so ADR 018
/// condition 5 can be read for a target in another unit.
pub const attributed_label = "swift.attributed";
pub const static_label = "swift.static";

/// A method another unit of the target scope declares, as its current facts
/// and labels record it (ADR 022 section 4).
pub const ExternalMethod = struct {
    name: []const u8,
    is_static: bool,
    access: []const u8,
    attributed: bool,
    target: contract.ExternalTarget,
};

/// A file-scope type or extension another unit of the target scope declares.
pub const ExternalOwner = struct {
    role: []const u8,
    /// The type's name, or the extension's extended type as written.
    name: []const u8,
    access: []const u8,
    supertypes: bool,
    member_scope_closed: bool,
    /// `swift.members`.
    members: []const []const u8,
    /// `swift.extended`; empty for a type.
    extended: []const []const u8,
    /// An extension whose header has a `where` clause.
    constrained: bool,
    methods: []const ExternalMethod,
    unit: model.SourceUnitId,
};

/// A `typealias` another unit of the target scope declares.
pub const ExternalAlias = struct {
    name: []const u8,
    aliased: []const []const u8,
    file_scope: bool,
    unit: model.SourceUnitId,
};

/// What the other units of a unit's target scope record (ADR 022 section 1).
pub const TargetScope = struct {
    /// `<X>` of `Sources/<X>` or `Tests/<X>`.
    target_name: []const u8,
    manifest: model.SourceUnitId,
    /// Why the other units do not close the scope; null when they do.
    open_reason: ?[]const u8 = null,
    /// The unit that keeps the scope open, read so a change there reaches the
    /// reader.
    blocking: ?model.SourceUnitId = null,
    owners: []const ExternalOwner = &.{},
    aliases: []const ExternalAlias = &.{},
};

pub const Context = struct {
    /// The unit is analyzed in an index, where target scopes can exist.
    repository: bool = false,
    scope: ?TargetScope = null,
    /// Why the unit has no target scope, when `repository` holds and `scope`
    /// is null.
    no_scope: []const u8 = "",

    pub const empty: Context = .{};
};

const eql = std.mem.eql;

fn kind(node: ts.Node, name: []const u8) bool {
    return eql(u8, node.kind(), name);
}

/// The first child, anonymous tokens included, of the given kind.
fn child(node: ts.Node, name: []const u8) ?ts.Node {
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (kind(item, name)) return item;
    }
    return null;
}

fn identifierText(node: ts.Node, source: []const u8) []const u8 {
    const written = node.text(source);
    if (written.len >= 2 and written[0] == '`' and written[written.len - 1] == '`') {
        return written[1 .. written.len - 1];
    }
    return written;
}

fn isComment(node: ts.Node) bool {
    return kind(node, "comment") or kind(node, "multiline_comment");
}

/// The declaration keyword of a `class_declaration` or `protocol_declaration`:
/// `class`, `struct`, `enum`, `actor`, `extension`, or `protocol`.
fn declarationKeyword(node: ts.Node) ?[]const u8 {
    const keyword = node.childByFieldName("declaration_kind") orelse return null;
    return keyword.kind();
}

fn typeRole(node: ts.Node) ?[]const u8 {
    if (kind(node, "protocol_declaration")) return "protocol";
    if (!kind(node, "class_declaration")) return null;
    const keyword = declarationKeyword(node) orelse return null;
    for ([_][]const u8{ "class", "struct", "enum", "actor" }) |role| {
        if (eql(u8, keyword, role)) return role;
    }
    return null;
}

fn isCallable(node: ts.Node) bool {
    return kind(node, "function_declaration") or kind(node, "protocol_function_declaration");
}

/// The function's own name. `function_declaration` gives the field `name` to
/// both this identifier and the return type, so the identifier is read as the
/// child right after `func`. An operator function has a token there instead and
/// has no name in this slice.
fn functionName(node: ts.Node) ?ts.Node {
    var i: u32 = 0;
    var after_func = false;
    while (node.childAt(i)) |item| : (i += 1) {
        if (after_func) return if (kind(item, "simple_identifier")) item else null;
        if (kind(item, "func")) after_func = true;
    }
    return null;
}

fn writtenAccess(node: ts.Node) ?[]const u8 {
    const modifiers = child(node, "modifiers") orelse return null;
    const visibility = child(modifiers, "visibility_modifier") orelse return null;
    return (visibility.childAt(0) orelse return null).kind();
}

fn access(node: ts.Node) []const u8 {
    return writtenAccess(node) orelse "internal";
}

fn accessRank(level: []const u8) u8 {
    const order = [_][]const u8{ "private", "fileprivate", "internal", "package", "public", "open" };
    for (order, 0..) |name, rank| {
        if (eql(u8, level, name)) return @intCast(rank);
    }
    return 2;
}

/// A member's access as Swift applies it: the narrower of its own modifier and
/// its extension block's. A member of a `private extension` is `fileprivate`.
fn effectiveAccess(member: ts.Node, block: ?[]const u8) []const u8 {
    const own = writtenAccess(member);
    const outer_written = block orelse return own orelse "internal";
    const outer = if (eql(u8, outer_written, "private")) "fileprivate" else outer_written;
    const written = own orelse return outer;
    return if (accessRank(written) <= accessRank(outer)) written else outer;
}

fn hasModifier(node: ts.Node, source: []const u8, modifier_kind: []const u8, value: []const u8) bool {
    const modifiers = child(node, "modifiers") orelse return false;
    var items = modifiers.namedChildren();
    while (items.next()) |item| {
        if (kind(item, modifier_kind) and eql(u8, item.text(source), value)) return true;
    }
    return false;
}

/// `static func` carries a `static` modifier; `class func` writes the `class`
/// keyword as a direct token of the declaration.
fn isStatic(node: ts.Node, source: []const u8) bool {
    return hasModifier(node, source, "property_modifier", "static") or
        hasModifier(node, source, "property_modifier", "class") or
        child(node, "class") != null;
}

fn hasAttribute(node: ts.Node) bool {
    const modifiers = child(node, "modifiers") orelse return false;
    return child(modifiers, "attribute") != null;
}

/// Attributes that compile as the compiler's own attribute even when a macro of
/// the same name is declared (ADR 018 Probe Q). Any other attribute may name an
/// attached macro, and one on a member may add members of any name (Probe R).
const builtin_attributes = [_][]const u8{ "available", "discardableResult", "inlinable", "usableFromInline" };

/// Whether `node` carries an attribute that may name an attached macro.
fn hasMacroCandidateAttribute(node: ts.Node, source: []const u8) bool {
    const holders = [_]?ts.Node{ child(node, "modifiers"), node };
    for (holders) |holder| {
        const attributes = holder orelse continue;
        var i: u32 = 0;
        next: while (attributes.childAt(i)) |item| : (i += 1) {
            if (!kind(item, "attribute")) continue;
            const name = child(item, "user_type") orelse return true;
            for (builtin_attributes) |builtin| {
                if (eql(u8, name.text(source), builtin)) continue :next;
            }
            return true;
        }
    }
    return false;
}

/// Whether any member of a type body, conditional members included, carries
/// an attribute that may name an attached macro.
fn membersCarryMacroCandidate(body: ts.Node, source: []const u8) bool {
    var members = body.namedChildren();
    while (members.next()) |member| {
        if (hasMacroCandidateAttribute(member, source)) return true;
    }
    return false;
}

fn appendChildren(stack: *std.ArrayList(ts.Node), gpa: Allocator, node: ts.Node) Allocator.Error!void {
    var i = node.childCount();
    while (i > 0) {
        i -= 1;
        try stack.append(gpa, node.childAt(i).?);
    }
}

fn wordByte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte >= 128 or byte == '_' or byte == '`';
}

/// Preserve token spelling while disregarding trivia between type tokens.
fn appendType(out: *std.ArrayList(u8), gpa: Allocator, node: ts.Node, source: []const u8, previous_word: *bool) !void {
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, node);
    while (stack.pop()) |item| {
        if (isComment(item)) continue;
        if (item.childCount() != 0) {
            try appendChildren(&stack, gpa, item);
            continue;
        }
        const spelling = item.text(source);
        if (spelling.len == 0) continue;
        if (previous_word.* and wordByte(spelling[0])) try out.append(gpa, ' ');
        try out.appendSlice(gpa, spelling);
        previous_word.* = wordByte(spelling[spelling.len - 1]);
    }
}

/// `[static ]name(label:Type,...)[ async][->Return]` (ADR 018). The label is
/// the external argument label, which is the parameter name when none is
/// written; the internal name is not part of the signature.
fn signature(builder: *contract.BatchBuilder, node: ts.Node, name: []const u8, source: []const u8) ![]const u8 {
    const gpa = builder.gpa;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    if (isStatic(node, source)) try out.appendSlice(gpa, "static ");
    try out.appendSlice(gpa, name);
    try out.append(gpa, '(');
    var first = true;
    var after_arrow = false;
    var return_type: ?ts.Node = null;
    var is_async = false;
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (isComment(item)) continue;
        if (after_arrow and return_type == null) {
            return_type = item;
            continue;
        }
        if (kind(item, "->")) after_arrow = true;
        if (kind(item, "async")) is_async = true;
        if (!kind(item, "parameter")) continue;
        if (!first) try out.append(gpa, ',');
        first = false;
        const label = item.childByFieldName("external_name") orelse child(item, "simple_identifier") orelse item;
        try out.appendSlice(gpa, identifierText(label, source));
        try out.append(gpa, ':');
        // A parameter without a written type keeps only its label.
        const colon_end = if (child(item, ":")) |colon| colon.endByte() else item.endByte();
        var parts: u32 = 0;
        var previous_word = false;
        while (item.childAt(parts)) |part| : (parts += 1) {
            if (part.startByte() < colon_end or isComment(part)) continue;
            try appendType(&out, gpa, part, source, &previous_word);
        }
    }
    try out.append(gpa, ')');
    if (is_async) try out.appendSlice(gpa, " async");
    if (return_type) |returned| {
        try out.appendSlice(gpa, "->");
        var previous_word = false;
        try appendType(&out, gpa, returned, source, &previous_word);
    }
    return builder.dupe(out.items);
}

const Container = struct {
    name: []const u8,
    index: u32,
    /// The type's position in `Analysis.types`.
    slot: usize,
};

const Unsupported = struct {
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn note(self: *Unsupported, builder: *contract.BatchBuilder, form: []const u8) !void {
        const entry = try self.seen.getOrPut(builder.gpa, form);
        if (entry.found_existing) return;
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "Swift construct outside the covered declaration slice: {s}",
            .{form},
        ));
    }
};

/// The name a diagnostic reports for a declaration or statement this slice
/// does not cover.
fn unsupportedForm(node: ts.Node, nested: bool) []const u8 {
    if (kind(node, "class_declaration") or kind(node, "protocol_declaration")) {
        if (declarationKeyword(node)) |keyword| {
            if (eql(u8, keyword, "extension")) return "extension";
        }
        return if (nested) "nested type" else node.kind();
    }
    if (isCallable(node)) return "operator function";
    const names = [_]struct { []const u8, []const u8 }{
        .{ "import_declaration", "import" },
        .{ "property_declaration", "property" },
        .{ "protocol_property_declaration", "property" },
        .{ "init_declaration", "init" },
        .{ "deinit_declaration", "deinit" },
        .{ "subscript_declaration", "subscript" },
        .{ "typealias_declaration", "typealias" },
        .{ "associatedtype_declaration", "associatedtype" },
        .{ "operator_declaration", "operator" },
        .{ "precedence_group_declaration", "precedencegroup" },
        .{ "enum_entry", "enum case" },
        .{ "macro_invocation", "freestanding macro expansion" },
    };
    for (names) |entry| {
        if (kind(node, entry[0])) return entry[1];
    }
    return node.kind();
}

const Directive = enum { open, branch, close, other };

fn directive(node: ts.Node) Directive {
    const keyword = (node.childAt(0) orelse return .other).kind();
    if (eql(u8, keyword, "#if")) return .open;
    if (eql(u8, keyword, "#elseif") or eql(u8, keyword, "#else")) return .branch;
    if (eql(u8, keyword, "#endif")) return .close;
    return .other;
}

/// A covered declaration found in one scope, recorded once the whole scope has
/// been read so that colliding keys can be withheld together.
const Declaration = struct {
    node: ts.Node,
    name: []const u8,
    /// What two declarations of one scope must not share: a callable's
    /// signature, otherwise the name it declares.
    key: []const u8,
    /// The callable signature, part of identity; null for every other role.
    signature: ?[]const u8 = null,
    role: []const u8,
    /// The access modifier written on the extension block holding this
    /// member, if any.
    block_access: ?[]const u8 = null,
};

/// One body read as part of a scope: the source file, a type's body, or one
/// block of a merged extension together with the access it writes.
const ScopeBody = struct {
    node: ts.Node,
    access: ?[]const u8 = null,
};

/// The blocks of one unit that extend the same normalized header, recorded as
/// one entity (ADR 022 section 2).
const ExtensionGroup = struct {
    /// The extended type as written, without whitespace.
    name: []const u8,
    /// The extended type, its inheritance clause, and its `where` clause.
    header: []const u8,
    blocks: std.ArrayList(ts.Node) = .empty,
};

/// A `Package.swift` unit's `let package = Package(name: "<literal>", ...)`.
const Manifest = struct {
    node: ts.Node,
    name: []const u8,
    conventional: bool,
};

/// What a covered type declares under one base name (ADR 018 condition 5).
const Member = struct {
    /// Covered methods of this name, each recorded as a definition.
    methods: u32 = 0,
    /// Every other member of this name: a property, a nested type or
    /// typealias, or a callable this slice withheld.
    other: u32 = 0,
    /// The covered method of this name; meaningful when `methods == 1`.
    index: u32 = 0,
    is_static: bool = false,
    attributed: bool = false,
    access: []const u8 = "internal",
};

/// A `typealias` this unit records, for the alias reach of ADR 022 rule 3.
const LocalAlias = struct {
    name: []const u8,
    aliased: []const []const u8,
    file_scope: bool,
};

/// What ADR 018 conditions 1, 2, and 5 read about a covered top-level type or
/// extension, and what its `swift.members` and `swift.member_scope` labels say.
const TypeFacts = struct {
    name: []const u8,
    role: []const u8,
    access: []const u8,
    supertypes: bool,
    attributed: bool,
    body_macro: bool,
    /// A member carries an attribute outside `builtin_attributes`.
    member_macro: bool,
    /// The type's or extension's batch-local entity.
    entity: u32,
    members: std.StringHashMapUnmanaged(Member) = .empty,
    /// For an extension: every type name its extended type writes.
    extended: []const []const u8 = &.{},
    /// For an extension: its header has a `where` clause.
    constrained: bool = false,
};

/// A covered callable whose body is walked for calls.
const Caller = struct {
    index: u32,
    node: ts.Node,
    /// The enclosing type's or extension's position in `Analysis.types`; null
    /// for a top-level function.
    owner: ?usize,
    is_static: bool,
    attributed: bool,
};

/// What ADR 018 condition 2 reads about the whole unit.
const UnitFacts = struct {
    conditional: bool = false,
    typealias: bool = false,
    extension: bool = false,
    top_level_macro: bool = false,
    /// Every type name written in the extended type of an `extension`.
    extended: std.StringHashMapUnmanaged(void) = .empty,
};

const Analysis = struct {
    builder: *contract.BatchBuilder,
    source: []const u8,
    path: []const u8,
    unsupported: Unsupported = .{},
    unit: UnitFacts = .{},
    types: std.ArrayList(TypeFacts) = .empty,
    callers: std.ArrayList(Caller) = .empty,
    manifest: ?Manifest = null,
    /// Whether the file scope may change a type's members in a way no recorded
    /// entity or label shows (ADR 022 section 2), and the first reason.
    file_scope_open: bool = false,
    file_scope_reason: []const u8 = "",
    /// Start bytes of the `typealias` declarations recorded as entities.
    recorded_aliases: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// The recorded typealiases, for the target-scope rule.
    aliases: std.ArrayList(LocalAlias) = .empty,
    context: Context = .empty,
    /// The other units the target-scope rule read.
    dependencies: std.AutoArrayHashMapUnmanaged(model.SourceUnitId, void) = .empty,

    fn deinit(self: *Analysis) void {
        const gpa = self.builder.gpa;
        self.unsupported.seen.deinit(gpa);
        self.unit.extended.deinit(gpa);
        for (self.types.items) |*facts| facts.members.deinit(gpa);
        self.types.deinit(gpa);
        self.callers.deinit(gpa);
        self.recorded_aliases.deinit(gpa);
        self.aliases.deinit(gpa);
        self.dependencies.deinit(gpa);
    }

    fn dependOn(self: *Analysis, unit: model.SourceUnitId) !void {
        if (unit == self.builder.unit) return;
        try self.dependencies.put(self.builder.gpa, unit, {});
    }

    fn note(self: *Analysis, form: []const u8) !void {
        try self.unsupported.note(self.builder, form);
    }

    fn member(self: *Analysis, slot: usize, name: []const u8) !*Member {
        const entry = try self.types.items[slot].members.getOrPut(self.builder.gpa, name);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        return entry.value_ptr;
    }

    fn openFileScope(self: *Analysis, reason: []const u8) void {
        if (self.file_scope_open) return;
        self.file_scope_open = true;
        self.file_scope_reason = reason;
    }
};

pub fn analyze(builder: *contract.BatchBuilder, input: contract.FrontendInput, tree: ts.Tree, context: Context) !void {
    const root = tree.root();
    if (root.hasError()) {
        try builder.addDiagnostic(.analysis_failed, "the Swift source unit does not parse cleanly");
        return;
    }
    var analysis: Analysis = .{ .builder = builder, .source = input.unit.bytes, .path = input.unit.path, .context = context };
    defer analysis.deinit();
    try scanUnit(&analysis, root);
    scanFileScope(&analysis, root);
    if (isManifestPath(input.unit.path)) analysis.manifest = try readManifest(&analysis, root);
    try analyzeScope(&analysis, &.{.{ .node = root }}, null);
    if (try hasUnrecordedTypealias(&analysis, root)) {
        analysis.openFileScope("a `typealias` is declared where this slice records no entity for it");
    }
    const file_scope = if (analysis.file_scope_open) "open" else "closed";
    for (0..builder.entities.items.len) |index| {
        try appendLabels(builder, @intCast(index), &.{.{ .key = file_scope_label, .value = file_scope }});
    }
    if (analysis.file_scope_open) {
        try builder.addDiagnostic(.unsupported_construct, try builder.print(
            "Swift file scope is open, so this unit's module surface is not fully recorded: {s}",
            .{analysis.file_scope_reason},
        ));
    } else if (builder.entities.items.len == 0) {
        // A unit whose file scope is open and records no entity has nothing to
        // carry that label, so it reports no confirmed absence: it is unknown.
        try builder.addDiagnostic(.confirmed_absence, "the parsed unit declares no covered Swift definition");
    }
    for (analysis.callers.items) |caller| try walkCalls(&analysis, caller);
    for (analysis.dependencies.keys()) |provider| {
        try builder.addDependency(provider, "Swift target-scope member lookup (ADR 022 section 4)");
    }
}

/// The names a Swift unit may ask its target scope about, read from syntax
/// before analysis so the reader can be hinted: its file-scope type names,
/// its extensions' bare extended names, and every typealias name it declares.
pub fn readerNames(allocator: Allocator, root: ts.Node, source: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    if (root.hasError()) return names.items;
    var top = root.namedChildren();
    while (top.next()) |node| {
        if (typeRole(node) != null) {
            if (node.childByFieldName("name")) |name| try names.append(allocator, identifierText(name, source));
        }
        if (isExtension(node)) {
            if (node.childByFieldName("name")) |extended| {
                if (child(extended, "type_identifier")) |first| try names.append(allocator, identifierText(first, source));
            }
        }
    }
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(allocator);
    try stack.append(allocator, root);
    while (stack.pop()) |node| {
        if (kind(node, "typealias_declaration")) {
            if (node.childByFieldName("name")) |name| try names.append(allocator, identifierText(name, source));
        }
        try appendChildren(&stack, allocator, node);
    }
    return names.items;
}

fn splitList(builder: *contract.BatchBuilder, value: []const u8) ![]const []const u8 {
    var items: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, value, ',');
    while (parts.next()) |part| {
        if (part.len != 0) try items.append(builder.allocator(), part);
    }
    return items.items;
}

/// Reads the unit-wide conditions under which no call is a fact: `#if`, a
/// `typealias` together with an `extension`, an `extension` naming a type, and
/// a top-level freestanding macro expansion.
fn scanUnit(analysis: *Analysis, root: ts.Node) !void {
    const gpa = analysis.builder.gpa;
    var top = root.namedChildren();
    while (top.next()) |node| {
        if (kind(node, "macro_invocation")) analysis.unit.top_level_macro = true;
    }
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);
    while (stack.pop()) |node| {
        if (kind(node, "directive")) analysis.unit.conditional = true;
        if (kind(node, "typealias_declaration")) analysis.unit.typealias = true;
        if (isExtension(node)) {
            analysis.unit.extension = true;
            if (node.childByFieldName("name")) |extended| try collectTypeNames(analysis, extended);
        }
        try appendChildren(&stack, gpa, node);
    }
}

/// Every `type_identifier` in an extended type, so `extension Outer.Box` and
/// `extension Array<Box>` both count as naming `Box`.
fn collectTypeNames(analysis: *Analysis, extended: ts.Node) !void {
    const gpa = analysis.builder.gpa;
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, extended);
    while (stack.pop()) |node| {
        if (kind(node, "type_identifier")) {
            try analysis.unit.extended.put(gpa, identifierText(node, analysis.source), {});
        }
        try appendChildren(&stack, gpa, node);
    }
}

/// Reads the file-scope hazards of ADR 022 section 2 that need no entity: a
/// `#if` region holding a declaration, a freestanding macro expansion, and a
/// declaration carrying an attribute that may name an attached macro.
fn scanFileScope(analysis: *Analysis, root: ts.Node) void {
    var depth: usize = 0;
    var top = root.namedChildren();
    while (top.next()) |node| {
        if (isComment(node)) continue;
        if (kind(node, "directive")) {
            switch (directive(node)) {
                .open => depth += 1,
                .close => depth -|= 1,
                .branch, .other => {},
            }
            continue;
        }
        if (depth > 0) analysis.openFileScope("a file-scope `#if` region holds a declaration");
        if (kind(node, "macro_invocation")) analysis.openFileScope("a file-scope freestanding macro expansion may add declarations");
        if (hasMacroCandidateAttribute(node, analysis.source)) {
            analysis.openFileScope("a file-scope declaration carries an attribute that may be an attached macro");
        }
    }
}

/// Whether some `typealias` of the unit is not recorded as an entity: one in a
/// nested type, in a function, between `#if` and `#endif`, or withheld for a
/// collision. Its aliased types are then unknown to every other unit.
fn hasUnrecordedTypealias(analysis: *Analysis, root: ts.Node) !bool {
    const gpa = analysis.builder.gpa;
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);
    while (stack.pop()) |node| {
        if (kind(node, "typealias_declaration") and !analysis.recorded_aliases.contains(node.startByte())) return true;
        try appendChildren(&stack, gpa, node);
    }
    return false;
}

fn isExtension(node: ts.Node) bool {
    if (!kind(node, "class_declaration")) return false;
    const keyword = declarationKeyword(node) orelse return false;
    return eql(u8, keyword, "extension");
}

fn isTypeRole(role: []const u8) bool {
    for ([_][]const u8{ "class", "struct", "enum", "actor", "protocol" }) |type_role| {
        if (eql(u8, role, type_role)) return true;
    }
    return false;
}

const ExtensionHeader = struct { name: []const u8, header: []const u8 };

/// The extended type with whitespace removed, and the normalized header: that
/// type, `:` and its inheritance clause, and its `where` clause.
fn extensionHeader(analysis: *Analysis, node: ts.Node) !?ExtensionHeader {
    const builder = analysis.builder;
    const gpa = builder.gpa;
    const source = analysis.source;
    const extended = node.childByFieldName("name") orelse return null;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var previous_word = false;
    try appendType(&out, gpa, extended, source, &previous_word);
    const name_len = out.items.len;
    var first = true;
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (!kind(item, "inheritance_specifier")) continue;
        try out.append(gpa, if (first) ':' else ',');
        first = false;
        previous_word = false;
        try appendType(&out, gpa, item, source, &previous_word);
    }
    if (child(node, "type_constraints")) |constraints| {
        try out.append(gpa, ' ');
        previous_word = false;
        try appendType(&out, gpa, constraints, source, &previous_word);
    }
    const header = try builder.dupe(out.items);
    return .{ .name = header[0..name_len], .header = header };
}

/// Every `type_identifier` under `node`, sorted, without duplicates, joined by
/// commas.
fn typeNamesOf(analysis: *Analysis, nodes: []const ts.Node) ![]const u8 {
    const gpa = analysis.builder.gpa;
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.appendSlice(gpa, nodes);
    while (stack.pop()) |node| {
        if (kind(node, "type_identifier")) try names.append(gpa, identifierText(node, analysis.source));
        try appendChildren(&stack, gpa, node);
    }
    return joinSorted(analysis.builder, names.items);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// `names` sorted, without duplicates, joined by commas.
fn joinSorted(builder: *contract.BatchBuilder, names: [][]const u8) ![]const u8 {
    std.mem.sort([]const u8, names, {}, lessThan);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(builder.gpa);
    for (names, 0..) |name, index| {
        if (index > 0 and eql(u8, names[index - 1], name)) continue;
        if (out.items.len > 0) try out.append(builder.gpa, ',');
        try out.appendSlice(builder.gpa, name);
    }
    return builder.dupe(out.items);
}

/// Adds labels to an entity already in the batch, for what is known only once
/// its body or its whole unit has been read.
fn appendLabels(builder: *contract.BatchBuilder, index: u32, extra: []const model.ExtensionLabel) !void {
    const entity = &builder.entities.items[index];
    const old = entity.extension.labels;
    const merged = try builder.allocator().alloc(model.ExtensionLabel, old.len + extra.len);
    @memcpy(merged[0..old.len], old);
    for (extra, merged[old.len..]) |label, *slot| {
        slot.* = .{ .key = try builder.dupe(label.key), .value = try builder.dupe(label.value) };
    }
    entity.extension.labels = merged;
}

fn isManifestPath(path: []const u8) bool {
    const base = if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| path[slash + 1 ..] else path;
    return eql(u8, base, "Package.swift");
}

fn isPackageConstruction(node: ts.Node, source: []const u8) bool {
    if (!kind(node, "call_expression")) return false;
    const callee = node.namedChild(0) orelse return false;
    return kind(callee, "simple_identifier") and eql(u8, identifierText(callee, source), "Package");
}

/// The `Package(...)` call when `node` is `let package = Package(...)`.
fn packageCall(node: ts.Node, source: []const u8) ?ts.Node {
    if (!kind(node, "property_declaration")) return null;
    const binding = child(node, "value_binding_pattern") orelse return null;
    if (!eql(u8, binding.text(source), "let")) return null;
    const pattern = node.childByFieldName("name") orelse return null;
    const bound = pattern.childByFieldName("bound_identifier") orelse return null;
    if (!eql(u8, identifierText(bound, source), "package")) return null;
    const value = node.childByFieldName("value") orelse return null;
    return if (isPackageConstruction(value, source)) value else null;
}

/// The text of a one-line string literal without interpolation.
fn plainStringLiteral(value: ts.Node, source: []const u8) ?[]const u8 {
    if (!kind(value, "line_string_literal") or value.namedChildCount() != 1) return null;
    const text = value.namedChild(0).?;
    if (!kind(text, "line_str_text")) return null;
    return text.text(source);
}

/// The `name:` argument of a `Package(...)` call when it is a plain string
/// literal without interpolation.
fn literalPackageName(call: ts.Node, source: []const u8) ?[]const u8 {
    const suffix = child(call, "call_suffix") orelse return null;
    const arguments = child(suffix, "value_arguments") orelse return null;
    var items = arguments.namedChildren();
    while (items.next()) |argument| {
        if (!kind(argument, "value_argument")) continue;
        const label = argument.childByFieldName("name") orelse continue;
        if (!eql(u8, label.text(source), "name")) continue;
        const value = argument.childByFieldName("value") orelse return null;
        return plainStringLiteral(value, source);
    }
    return null;
}

/// Notes the start of every `path: "<literal>"` argument of a `.package(...)`
/// dependency call: it names another package's directory, executes nothing,
/// and changes no target of this one.
fn noteLiteralDependencyPaths(
    gpa: Allocator,
    exempt: *std.ArrayList(u32),
    call: ts.Node,
    source: []const u8,
) Allocator.Error!void {
    const suffix = child(call, "call_suffix") orelse return;
    const arguments = child(suffix, "value_arguments") orelse return;
    var items = arguments.namedChildren();
    while (items.next()) |argument| {
        if (!kind(argument, "value_argument")) continue;
        const label = argument.childByFieldName("name") orelse continue;
        if (!eql(u8, label.text(source), "path")) continue;
        const value = argument.childByFieldName("value") orelse continue;
        if (plainStringLiteral(value, source) == null) continue;
        try exempt.append(gpa, argument.startByte());
    }
}

/// `.package(...)` in a manifest: a dependency, whose `path:` names another
/// package rather than a target's sources.
fn isDependencyCall(node: ts.Node, source: []const u8) bool {
    if (!kind(node, "call_expression")) return false;
    const callee = node.namedChild(0) orelse return false;
    if (!kind(callee, "prefix_expression")) return false;
    const operation = callee.childByFieldName("operation") orelse return false;
    const target = callee.childByFieldName("target") orelse return false;
    return kind(operation, ".") and kind(target, "simple_identifier") and eql(u8, target.text(source), "package");
}

/// The manifest's package binding (ADR 022 section 1). It records an entity
/// only for the first `let package = Package(name: "<literal>", ...)`.
fn readManifest(analysis: *Analysis, root: ts.Node) !?Manifest {
    const source = analysis.source;
    var first: ?ts.Node = null;
    var bindings: usize = 0;
    var top = root.namedChildren();
    while (top.next()) |node| {
        if (packageCall(node, source) == null) continue;
        bindings += 1;
        if (first == null) first = node;
    }
    const binding = first orelse return null;
    const name = literalPackageName(packageCall(binding, source).?, source) orelse return null;
    return .{
        .node = binding,
        .name = name,
        .conventional = bindings == 1 and try conventionalManifest(analysis, root),
    };
}

/// Names that let a manifest change which Swift sources a target compiles:
/// `path`, `sources`, `exclude`, and `resources` move or remove files;
/// `plugins` attaches a build tool plugin, which can add generated sources
/// (Probe B); `unsafeFlags` can hand the compiler more source files (Probe U).
const layout_names = [_][]const u8{ "path", "sources", "exclude", "resources", "plugins", "unsafeFlags" };

/// The rest of ADR 022's `conventional` layout: no `#if`, exactly one
/// `Package(...)` construction, and no `layout_names` name at all, whether
/// written as an argument label or as a member assigned later. Reading the
/// name anywhere over-approximates both forms. The one exemption is a
/// `.package(...)` dependency's `path:` argument whose value is a plain string
/// literal; every other part of a dependency call is read too, since its
/// arguments are expressions that can run code which changes a target.
fn conventionalManifest(analysis: *Analysis, root: ts.Node) !bool {
    const gpa = analysis.builder.gpa;
    const source = analysis.source;
    var constructions: usize = 0;
    var exempt: std.ArrayList(u32) = .empty;
    defer exempt.deinit(gpa);
    var stack: std.ArrayList(ts.Node) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, root);
    while (stack.pop()) |node| {
        if (kind(node, "directive")) return false;
        if (kind(node, "value_argument") and std.mem.indexOfScalar(u32, exempt.items, node.startByte()) != null) continue;
        if (isDependencyCall(node, source)) try noteLiteralDependencyPaths(gpa, &exempt, node, source);
        if (isPackageConstruction(node, source)) constructions += 1;
        if (kind(node, "simple_identifier")) {
            const name = identifierText(node, source);
            for (layout_names) |forbidden| {
                if (eql(u8, name, forbidden)) return false;
            }
        }
        try appendChildren(&stack, gpa, node);
    }
    return constructions == 1;
}

/// Whether `node` is a declaration this slice records in `container`, and as
/// what.
fn coveredDeclaration(
    analysis: *Analysis,
    node: ts.Node,
    container: ?Container,
    block_access: ?[]const u8,
) !?Declaration {
    const builder = analysis.builder;
    const source = analysis.source;
    if (container == null) {
        if (typeRole(node)) |role| {
            const name = identifierText(node.childByFieldName("name").?, source);
            return .{ .node = node, .name = name, .key = name, .role = role };
        }
        if (analysis.manifest) |manifest| {
            if (kind(node, "property_declaration") and node.startByte() == manifest.node.startByte()) {
                return .{
                    .node = node,
                    .name = manifest.name,
                    .key = try builder.print("package {s}", .{manifest.name}),
                    .role = "package",
                };
            }
        }
    }
    if (kind(node, "typealias_declaration")) {
        const name_node = node.childByFieldName("name") orelse return null;
        const name = identifierText(name_node, source);
        return .{ .node = node, .name = name, .key = name, .role = "typealias", .block_access = block_access };
    }
    if (isCallable(node)) {
        const name_node = functionName(node) orelse return null;
        const name = identifierText(name_node, source);
        const key = try signature(builder, node, name, source);
        return .{
            .node = node,
            .name = name,
            .key = key,
            .signature = key,
            .role = if (container == null) "function" else "method",
            .block_access = block_access,
        };
    }
    return null;
}

/// Records the covered declarations directly in `bodies`: the source file when
/// `container` is null, otherwise a covered type's body or the blocks of one
/// merged extension. Types and extensions are covered only at file scope; a
/// covered type's body is read right after the type.
fn analyzeScope(analysis: *Analysis, bodies: []const ScopeBody, container: ?Container) Allocator.Error!void {
    const builder = analysis.builder;
    const gpa = builder.gpa;
    var keys: std.StringHashMapUnmanaged(usize) = .empty;
    defer keys.deinit(gpa);
    var found: std.ArrayList(Declaration) = .empty;
    defer found.deinit(gpa);
    var groups: std.ArrayList(ExtensionGroup) = .empty;
    defer {
        for (groups.items) |*group| group.blocks.deinit(gpa);
        groups.deinit(gpa);
    }
    var group_slots: std.StringHashMapUnmanaged(usize) = .empty;
    defer group_slots.deinit(gpa);

    for (bodies) |body| {
        // Declarations between `#if` and `#endif` depend on compilation
        // conditions this slice does not evaluate, so none of them is recorded.
        var conditional_depth: usize = 0;
        var declarations = body.node.namedChildren();
        while (declarations.next()) |node| {
            if (isComment(node)) continue;
            if (kind(node, "directive")) {
                try analysis.note("#if conditional compilation");
                switch (directive(node)) {
                    .open => conditional_depth += 1,
                    .close => conditional_depth -|= 1,
                    .branch, .other => {},
                }
                continue;
            }
            if (conditional_depth > 0) {
                try analysis.note("declaration inside #if");
                if (container) |owner| try noteOtherMember(analysis, owner.slot, node);
                continue;
            }
            if (container == null and isExtension(node)) {
                if (try extensionHeader(analysis, node)) |header| {
                    const entry = try group_slots.getOrPut(gpa, header.header);
                    if (!entry.found_existing) {
                        entry.value_ptr.* = groups.items.len;
                        try groups.append(gpa, .{ .name = header.name, .header = header.header });
                    }
                    try groups.items[entry.value_ptr.*].blocks.append(gpa, node);
                    continue;
                }
            }
            const covered = (try coveredDeclaration(analysis, node, container, body.access)) orelse {
                try analysis.note(unsupportedForm(node, container != null));
                if (container) |owner| try noteOtherMember(analysis, owner.slot, node);
                continue;
            };
            // A type's methods are contained by its name, so two types of one
            // name collide whatever their kinds; a typealias shares that name.
            const entry = try keys.getOrPut(gpa, covered.key);
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
            if (entry.value_ptr.* == 2) {
                try builder.addDiagnostic(.unsupported_construct, try builder.print(
                    "Swift {s} collision in {s}: {s}",
                    .{
                        if (covered.signature == null) "type name" else "callable signature",
                        if (container) |owner| owner.name else "file scope",
                        covered.key,
                    },
                ));
                if (container == null and covered.signature == null) {
                    analysis.openFileScope("two file-scope declarations share a type name, so neither is recorded");
                }
            }
            try found.append(gpa, covered);
        }
    }

    for (found.items) |item| {
        if (keys.get(item.key).? != 1) {
            if (container) |owner| (try analysis.member(owner.slot, item.name)).other += 1;
            continue;
        }
        if (isTypeRole(item.role)) {
            try addType(analysis, item);
            continue;
        }
        if (eql(u8, item.role, "typealias")) {
            const aliased = try aliasedNames(analysis, item.node);
            const labels = [_]model.ExtensionLabel{
                .{ .key = "swift.construct", .value = "typealias" },
                .{ .key = access_label, .value = effectiveAccess(item.node, item.block_access) },
                .{ .key = aliased_label, .value = aliased },
            };
            _ = try addDefinition(builder, item, container, &labels);
            try analysis.recorded_aliases.put(gpa, item.node.startByte(), {});
            try analysis.aliases.append(gpa, .{
                .name = item.name,
                .aliased = try splitList(builder, aliased),
                .file_scope = container == null,
            });
            if (container) |owner| (try analysis.member(owner.slot, item.name)).other += 1;
            continue;
        }
        if (eql(u8, item.role, "package")) {
            const labels = [_]model.ExtensionLabel{
                .{ .key = "swift.construct", .value = "package" },
                .{ .key = target_layout_label, .value = if (analysis.manifest.?.conventional) "conventional" else "custom" },
            };
            _ = try addDefinition(builder, item, null, &labels);
            continue;
        }
        const index = try addCallable(analysis, item, container);
        const is_static = isStatic(item.node, analysis.source);
        const attributed = hasAttribute(item.node);
        if (container) |owner| {
            const slot = try analysis.member(owner.slot, item.name);
            slot.methods += 1;
            slot.index = index;
            slot.is_static = is_static;
            slot.attributed = attributed;
            slot.access = effectiveAccess(item.node, item.block_access);
        }
        if (item.node.childByFieldName("body") != null) {
            try analysis.callers.append(gpa, .{
                .index = index,
                .node = item.node,
                .owner = if (container) |owner| owner.slot else null,
                .is_static = is_static,
                .attributed = attributed,
            });
        }
    }

    for (groups.items) |group| try addExtension(analysis, group);
}

/// Every type name written on the right-hand side of a `typealias`.
fn aliasedNames(analysis: *Analysis, node: ts.Node) ![]const u8 {
    const gpa = analysis.builder.gpa;
    var right: std.ArrayList(ts.Node) = .empty;
    defer right.deinit(gpa);
    var after_equals = false;
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (after_equals) try right.append(gpa, item);
        if (kind(item, "=")) after_equals = true;
    }
    return typeNamesOf(analysis, right.items);
}

/// Records a covered top-level type, then its body.
fn addType(analysis: *Analysis, item: Declaration) !void {
    const builder = analysis.builder;
    const source = analysis.source;
    const labels = [_]model.ExtensionLabel{
        .{ .key = "swift.construct", .value = item.role },
        .{ .key = access_label, .value = access(item.node) },
        .{ .key = supertypes_label, .value = if (child(item.node, "inheritance_specifier") == null) "none" else "declared" },
    };
    const index = try addDefinition(builder, item, null, &labels);
    const body = item.node.childByFieldName("body");
    try analysis.types.append(builder.gpa, .{
        .name = item.name,
        .role = item.role,
        .access = access(item.node),
        .supertypes = child(item.node, "inheritance_specifier") != null,
        .attributed = hasAttribute(item.node),
        .body_macro = if (body) |members| child(members, "macro_invocation") != null else false,
        .member_macro = if (body) |members| membersCarryMacroCandidate(members, source) else false,
        .entity = index,
    });
    const slot = analysis.types.items.len - 1;
    // A generic parameter of the type is visible in its methods.
    if (child(item.node, "type_parameters")) |parameters| {
        var each = parameters.namedChildren();
        while (each.next()) |parameter| {
            if (child(parameter, "type_identifier")) |name| (try analysis.member(slot, identifierText(name, source))).other += 1;
        }
    }
    if (body) |members| {
        try analyzeScope(analysis, &.{.{ .node = members }}, .{ .name = item.name, .index = index, .slot = slot });
    }
    try finalizeType(analysis, slot);
}

/// Records one merged extension: its entity, identified by its unit and
/// normalized header, then the members of all its blocks as one scope.
fn addExtension(analysis: *Analysis, group: ExtensionGroup) !void {
    const builder = analysis.builder;
    const gpa = builder.gpa;
    const source = analysis.source;
    const first = group.blocks.items[0];
    var attributed = false;
    var body_macro = false;
    var member_macro = false;
    var bodies: std.ArrayList(ScopeBody) = .empty;
    defer bodies.deinit(gpa);
    for (group.blocks.items) |block| {
        if (hasAttribute(block)) attributed = true;
        const members = block.childByFieldName("body") orelse continue;
        if (child(members, "macro_invocation") != null) body_macro = true;
        if (membersCarryMacroCandidate(members, source)) member_macro = true;
        try bodies.append(gpa, .{ .node = members, .access = writtenAccess(block) });
    }
    const supertypes = child(first, "inheritance_specifier") != null;
    const extended = try typeNamesOf(analysis, &.{first.childByFieldName("name").?});
    const labels = [_]model.ExtensionLabel{
        .{ .key = "swift.construct", .value = "extension" },
        .{ .key = supertypes_label, .value = if (supertypes) "declared" else "none" },
        .{ .key = extended_label, .value = extended },
    };
    const index = try addDefinition(builder, .{
        .node = first,
        .name = group.name,
        .key = group.header,
        .signature = group.header,
        .role = "extension",
    }, null, &labels);
    try analysis.types.append(gpa, .{
        .name = group.name,
        .role = "extension",
        .access = "internal",
        .supertypes = supertypes,
        .attributed = attributed,
        .body_macro = body_macro,
        .member_macro = member_macro,
        .entity = index,
        .extended = try splitList(builder, extended),
        .constrained = child(first, "type_constraints") != null,
    });
    const slot = analysis.types.items.len - 1;
    // Extension members are contained by the extension, under a container name
    // no type can have, so they never share identity with the type's own.
    const container: Container = .{ .name = try builder.print("extension {s}", .{group.header}), .index = index, .slot = slot };
    try analyzeScope(analysis, bodies.items, container);
    try finalizeType(analysis, slot);
}

/// Adds `swift.members` and `swift.member_scope` once the body has been read.
fn finalizeType(analysis: *Analysis, slot: usize) !void {
    const builder = analysis.builder;
    const facts = analysis.types.items[slot];
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(builder.gpa);
    var each = facts.members.iterator();
    while (each.next()) |entry| {
        if (entry.value_ptr.other > 0) try names.append(builder.gpa, entry.key_ptr.*);
    }
    const open = facts.attributed or facts.body_macro or facts.member_macro;
    try appendLabels(builder, facts.entity, &.{
        .{ .key = members_label, .value = try joinSorted(builder, names.items) },
        .{ .key = member_scope_label, .value = if (open) "open" else "closed" },
    });
}

/// Counts the names an uncovered member declares against the covered type,
/// so a bare `m()` never resolves past a property, nested type, or withheld
/// callable of that name. A property wrapper also declares `_name` and `$name`.
fn noteOtherMember(analysis: *Analysis, slot: usize, node: ts.Node) !void {
    const source = analysis.source;
    if (isCallable(node)) {
        if (functionName(node)) |name| (try analysis.member(slot, identifierText(name, source))).other += 1;
        return;
    }
    if (kind(node, "class_declaration") or kind(node, "protocol_declaration") or
        kind(node, "typealias_declaration") or kind(node, "associatedtype_declaration"))
    {
        if (node.childByFieldName("name")) |name| (try analysis.member(slot, identifierText(name, source))).other += 1;
        return;
    }
    if (!kind(node, "property_declaration") and !kind(node, "enum_entry")) return;
    const wrapped = hasAttribute(node);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(analysis.builder.gpa);
    try boundNames(analysis.builder.gpa, node, source, &names);
    for (names.items) |name| {
        (try analysis.member(slot, name)).other += 1;
        if (wrapped) {
            (try analysis.member(slot, try analysis.builder.print("_{s}", .{name}))).other += 1;
            (try analysis.member(slot, try analysis.builder.print("${s}", .{name}))).other += 1;
        }
    }
}

/// The names a property or enum case declaration introduces: every identifier
/// in its patterns, or the case names directly under an `enum_entry`. A
/// property's initializer is not a pattern, so its identifiers are not read.
fn boundNames(gpa: Allocator, node: ts.Node, source: []const u8, names: *std.ArrayList([]const u8)) !void {
    const case_names = kind(node, "enum_entry");
    var i: u32 = 0;
    while (node.childAt(i)) |item| : (i += 1) {
        if (case_names and kind(item, "simple_identifier")) try names.append(gpa, identifierText(item, source));
        if (!kind(item, "pattern")) continue;
        var stack: std.ArrayList(ts.Node) = .empty;
        defer stack.deinit(gpa);
        try stack.append(gpa, item);
        while (stack.pop()) |part| {
            if (kind(part, "simple_identifier")) try names.append(gpa, identifierText(part, source));
            try appendChildren(&stack, gpa, part);
        }
    }
}

/// Records a covered function or method with ADR 018's labels. A member of an
/// extension carries its effective access, which the block's modifier caps.
fn addCallable(analysis: *Analysis, item: Declaration, container: ?Container) !u32 {
    const source = analysis.source;
    var labels: [6]model.ExtensionLabel = undefined;
    labels[0] = .{ .key = "swift.construct", .value = "func" };
    labels[1] = .{ .key = access_label, .value = effectiveAccess(item.node, item.block_access) };
    var count: usize = 2;
    if (isStatic(item.node, source)) {
        labels[count] = .{ .key = static_label, .value = "true" };
        count += 1;
    }
    if (hasAttribute(item.node)) {
        labels[count] = .{ .key = attributed_label, .value = "true" };
        count += 1;
    }
    if (child(item.node, "async") != null) {
        labels[count] = .{ .key = "swift.async", .value = "true" };
        count += 1;
    }
    if (child(item.node, "throws") != null) {
        labels[count] = .{ .key = "swift.throws", .value = "true" };
        count += 1;
    }
    return addDefinition(analysis.builder, item, container, labels[0..count]);
}

fn addDefinition(
    builder: *contract.BatchBuilder,
    item: Declaration,
    container: ?Container,
    labels: []const model.ExtensionLabel,
) !u32 {
    const owned = try builder.dupe(item.name);
    const evidence = evidenceOf(builder.unit, item.node, owned);
    const resolution: model.Resolution = .{ .fact = .{ .method = "covered Swift declaration in this source unit" } };
    const index = try builder.addEntity(.{
        .kind = .definition,
        .identity = .{
            .scope = .{ .unit = builder.unit },
            .language = .swift,
            .role = item.role,
            .name = owned,
            .signature = if (item.signature) |key| try builder.dupe(key) else null,
            .container_path = if (container) |owner| try builder.dupeSlice(&.{owner.name}) else &.{},
        },
        .evidence = evidence,
        .extension = .{ .namespace = "swift", .labels = try builder.labels(labels) },
        .resolution = resolution,
    });
    try builder.addRelationship(.{
        .kind = .defines,
        .source = if (container) |owner| .{ .entity = owner.index } else .unit_container,
        .target = .{ .local = index },
        .evidence = evidence,
        .resolution = resolution,
    });
    return index;
}

/// One step of a call walk, carrying what the enclosing expressions decide for
/// every call below them.
const Frame = struct {
    node: ts.Node,
    /// Inside a `lambda_literal`, whose parameters, captures, or result
    /// builder may rebind the callee (ADR 018 condition 6).
    closure: bool = false,
    /// Inside a freestanding macro expansion, which may rewrite its arguments.
    macro: bool = false,
    /// Between `#if` and `#endif` in the body, whose condition this slice
    /// does not evaluate.
    conditional: bool = false,
};

/// Records every call in a covered callable's body. Calls in nested `func`
/// declarations and closures belong to the covered callable; a nested type
/// opens a scope this slice does not model, so it is reported and not walked.
fn walkCalls(analysis: *Analysis, caller: Caller) !void {
    const gpa = analysis.builder.gpa;
    const body = caller.node.childByFieldName("body") orelse return;
    var locals: std.StringHashMapUnmanaged(void) = .empty;
    defer locals.deinit(gpa);
    try collectLocalBindings(analysis, caller.node, &locals);

    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(gpa);
    var inside: std.ArrayList(bool) = .empty;
    defer inside.deinit(gpa);
    try stack.append(gpa, .{ .node = body });
    while (stack.pop()) |frame| {
        const node = frame.node;
        if (kind(node, "class_declaration") or kind(node, "protocol_declaration")) {
            try analysis.note("nested type in a function body");
            continue;
        }
        var inner = frame;
        if (kind(node, "lambda_literal")) inner.closure = true;
        if (kind(node, "macro_invocation")) {
            try recordMacro(analysis, caller, node);
            inner.macro = true;
        }
        if (kind(node, "call_expression")) try recordCall(analysis, caller, &locals, frame, node);
        // `#if`, `#else`, and `#endif` are siblings of the statements they
        // enclose, so which children sit inside a region is read in order.
        const count = node.childCount();
        inside.clearRetainingCapacity();
        var depth: usize = 0;
        var j: u32 = 0;
        while (j < count) : (j += 1) {
            const item = node.childAt(j).?;
            if (kind(item, "directive")) {
                switch (directive(item)) {
                    .open => depth += 1,
                    .close => depth -|= 1,
                    .branch, .other => {},
                }
            }
            try inside.append(gpa, depth > 0);
        }
        var i = count;
        while (i > 0) {
            i -= 1;
            inner.node = node.childAt(i).?;
            inner.conditional = frame.conditional or inside.items[i];
            try stack.append(gpa, inner);
        }
    }
}

/// Every name the calling callable binds anywhere in its parameters and body,
/// nested scopes included. Over-approximating can only leave a bare call
/// unresolved, never resolve one wrongly. The callable's own name is not a
/// binding: a bare call of it is a call of the member.
fn collectLocalBindings(analysis: *Analysis, caller: ts.Node, locals: *std.StringHashMapUnmanaged(void)) !void {
    const gpa = analysis.builder.gpa;
    const source = analysis.source;
    const Step = struct { node: ts.Node, pattern: bool = false, wrapped: bool = false };
    var stack: std.ArrayList(Step) = .empty;
    defer stack.deinit(gpa);
    var i: u32 = 0;
    while (caller.childAt(i)) |item| : (i += 1) try stack.append(gpa, .{ .node = item });

    while (stack.pop()) |step| {
        const node = step.node;
        var next = step;
        if (kind(node, "simple_identifier")) {
            if (step.pattern) {
                const name = identifierText(node, source);
                try locals.put(gpa, name, {});
                if (step.wrapped) {
                    try locals.put(gpa, try analysis.builder.print("_{s}", .{name}), {});
                    try locals.put(gpa, try analysis.builder.print("${s}", .{name}), {});
                }
            }
            continue;
        }
        if (kind(node, "pattern")) next.pattern = true;
        if (kind(node, "property_declaration")) next.wrapped = hasAttribute(node);
        // Parameters, closure parameters, and capture list entries write the
        // bound identifier as a direct child. So does every condition that
        // binds with `let` or `var` (`if`, `guard`, `while`, `case`), beside its
        // `value_binding_pattern`, whatever statement holds it.
        if (kind(node, "parameter") or kind(node, "lambda_parameter") or
            kind(node, "capture_list_item") or child(node, "value_binding_pattern") != null)
        {
            var j: u32 = 0;
            while (node.childAt(j)) |item| : (j += 1) {
                if (kind(item, "simple_identifier")) try locals.put(gpa, identifierText(item, source), {});
            }
        }
        // A generic parameter names a type, so `m()` may construct it.
        if (kind(node, "type_parameter")) {
            if (child(node, "type_identifier")) |name| try locals.put(gpa, identifierText(name, source), {});
        }
        // `catch` without a pattern binds `error`.
        if (kind(node, "catch_block")) try locals.put(gpa, "error", {});
        if (isCallable(node)) {
            if (functionName(node)) |name| try locals.put(gpa, identifierText(name, source), {});
        }
        if (kind(node, "class_declaration") or kind(node, "protocol_declaration") or
            kind(node, "typealias_declaration"))
        {
            if (node.childByFieldName("name")) |name| try locals.put(gpa, identifierText(name, source), {});
            continue;
        }
        var j = node.childCount();
        while (j > 0) {
            j -= 1;
            next.node = node.childAt(j).?;
            try stack.append(gpa, next);
        }
    }
}

const CalleeForm = enum { bare, self_member, type_member, receiver, implicit_member, computed };

const Rule = enum { single_unit, target_scope };

const LocalFact = struct { index: u32, rule: Rule };

const CallDecision = union(enum) {
    local: LocalFact,
    external: contract.ExternalTarget,
    unresolved: []const u8,
};

const single_unit_method = "bare, `self.`, or `Self.` callee naming the one covered method of that name in the enclosing private or fileprivate class or struct, closed within this source unit (ADR 018 conditions 1-6)";
const target_scope_method = "bare, `self.`, or `Self.` callee naming the one method of that name across the class or struct and every extension that may extend it, in a closed SwiftPM target scope (ADR 022 section 4)";

fn recordCall(
    analysis: *Analysis,
    caller: Caller,
    locals: *const std.StringHashMapUnmanaged(void),
    frame: Frame,
    call: ts.Node,
) !void {
    const builder = analysis.builder;
    const source = analysis.source;
    const callee = call.namedChild(0) orelse return;
    // The callee as the source wrote it: the evidence for this claim, and the
    // thing the designator is read out of rather than the designator itself.
    const written = try builder.dupe(callee.text(source));
    if (written.len == 0) return;

    var name: []const u8 = "";
    var form: CalleeForm = .computed;
    if (kind(callee, "simple_identifier")) {
        name = identifierText(callee, source);
        form = .bare;
    } else if (kind(callee, "navigation_expression")) {
        if (callee.childByFieldName("suffix")) |suffix| {
            if (suffix.childByFieldName("suffix")) |member| {
                if (kind(member, "simple_identifier")) name = identifierText(member, source);
            }
        }
        form = .receiver;
        if (callee.childByFieldName("target")) |target| {
            if (kind(target, "self_expression")) form = .self_member;
            if (kind(target, "simple_identifier") and eql(u8, target.text(source), "Self")) form = .type_member;
        }
    } else if (kind(callee, "prefix_expression")) {
        const operation = callee.childByFieldName("operation");
        const target = callee.childByFieldName("target");
        if (operation != null and target != null and kind(operation.?, ".") and kind(target.?, "simple_identifier")) {
            name = identifierText(target.?, source);
            form = .implicit_member;
        }
    }
    if (name.len == 0 and form != .computed) form = .computed;

    const decision = try decideCall(analysis, caller, locals, frame, form, name);
    // `receiver.m(...)` keeps the name it calls and no qualifier: nothing in one
    // unit establishes whether the receiver is a value, a type, or a module.
    try builder.addRelationship(.{
        .kind = .calls,
        .source = .{ .entity = caller.index },
        .target = switch (decision) {
            .local => |fact| .{ .local = fact.index },
            .external => |target| .{ .external = target },
            .unresolved => .{ .designator = .{ .name = try builder.dupe(name) } },
        },
        .evidence = evidenceOf(builder.unit, call, written),
        .resolution = switch (decision) {
            .local => |fact| .{ .fact = .{ .method = switch (fact.rule) {
                .single_unit => single_unit_method,
                .target_scope => target_scope_method,
            } } },
            .external => .{ .fact = .{ .method = target_scope_method } },
            .unresolved => |explanation| .{ .unresolved = .{
                .missing = .target_entity,
                .explanation = explanation,
            } },
        },
    });
}

/// A freestanding macro expansion is recorded as a call with no name: what it
/// expands to is decided by its implementation, which this slice does not run.
fn recordMacro(analysis: *Analysis, caller: Caller, macro: ts.Node) !void {
    const builder = analysis.builder;
    const end = if (child(macro, "simple_identifier")) |name| name.endByte() else macro.endByte();
    const written = try builder.dupe(analysis.source[macro.startByte()..end]);
    try builder.addRelationship(.{
        .kind = .calls,
        .source = .{ .entity = caller.index },
        .target = .{ .designator = .{ .name = "" } },
        .evidence = evidenceOf(builder.unit, macro, written),
        .resolution = .{ .unresolved = .{
            .missing = .target_entity,
            .explanation = "a freestanding macro expansion is decided by its macro implementation, which this slice does not evaluate",
        } },
    });
}

/// Decides a call: a fact when ADR 018's single-unit rule or ADR 022's
/// target-scope rule establishes it. Every check that fails names its own
/// reason, so an unresolved call says why it is not a fact.
fn decideCall(
    analysis: *Analysis,
    caller: Caller,
    locals: *const std.StringHashMapUnmanaged(void),
    frame: Frame,
    form: CalleeForm,
    name: []const u8,
) !CallDecision {
    switch (form) {
        .bare, .self_member, .type_member => {},
        .receiver => return .{ .unresolved = "the callee is a member of a receiver expression; one source unit does not establish whether the receiver is a value, a type, or a module" },
        .implicit_member => return .{ .unresolved = "the callee is an implicit member expression, whose type comes from the call's context" },
        .computed => return .{ .unresolved = "the callee is not a name or a member access" },
    }
    if (frame.closure) return .{ .unresolved = "the call is inside a closure, whose parameters, captures, or result builder may rebind the callee" };
    if (frame.macro) return .{ .unresolved = "the call is an argument of a freestanding macro expansion, which may rewrite it" };
    if (frame.conditional) return .{ .unresolved = "the call is between `#if` and `#endif`, whose compilation condition this slice does not evaluate" };
    const slot = caller.owner orelse return .{ .unresolved = switch (form) {
        .bare => "a bare callee in a top-level function may name a function declared or overloaded in another file of the module",
        else => "`self` and `Self` in a top-level function name no enclosing type",
    } };
    const owner = analysis.types.items[slot];
    const single = singleUnitDecision(analysis, caller, locals, form, name, owner);
    if (single != .unresolved) return single;
    return (try targetScopeDecision(analysis, caller, slot, locals, form, name, single.unresolved)) orelse single;
}

/// ADR 018 conditions 1-6, decided from this unit alone.
fn singleUnitDecision(
    analysis: *const Analysis,
    caller: Caller,
    locals: *const std.StringHashMapUnmanaged(void),
    form: CalleeForm,
    name: []const u8,
    owner: TypeFacts,
) CallDecision {
    if (eql(u8, owner.role, "enum")) return .{ .unresolved = "an enum may conform implicitly to Equatable and Hashable, whose extensions in another file can supply members" };
    if (eql(u8, owner.role, "actor")) return .{ .unresolved = "an actor conforms implicitly to Actor, whose extensions in another file can supply members" };
    if (eql(u8, owner.role, "extension")) return .{ .unresolved = "the calling method is declared in an extension, whose extended type's members one source unit does not establish" };
    if (!eql(u8, owner.access, "private") and !eql(u8, owner.access, "fileprivate")) {
        return .{ .unresolved = "the enclosing type is not private or fileprivate, so another file or module may extend it" };
    }
    if (owner.supertypes) return .{ .unresolved = "the enclosing type declares inheritance or protocol conformances, which can supply members" };
    if (owner.attributed) return .{ .unresolved = "the enclosing type carries an attribute, which may be a macro that adds members" };
    if (owner.body_macro) return .{ .unresolved = "the enclosing type's body contains a freestanding macro expansion, which may add members" };
    if (owner.member_macro) return .{ .unresolved = "a member of the enclosing type carries an attribute that may be an attached macro, which may add members of any name" };
    const unit = analysis.unit;
    if (unit.conditional) return .{ .unresolved = "the unit contains `#if` conditional compilation, which this slice does not evaluate" };
    if (unit.extended.contains(owner.name)) return .{ .unresolved = "the unit contains an `extension` naming the enclosing type" };
    if (unit.typealias and unit.extension) return .{ .unresolved = "the unit declares a `typealias` and an `extension`, and an extension of an alias extends the aliased type" };
    if (unit.top_level_macro) return .{ .unresolved = "the unit contains a top-level freestanding macro expansion, which may add declarations" };
    if (caller.attributed) return .{ .unresolved = "the calling method carries an attribute, which may be a body macro that replaces its body" };

    const target = owner.members.get(name) orelse
        return .{ .unresolved = "the enclosing type declares no member of this name; it may name a global or another module's declaration" };
    if (target.methods == 0) return .{ .unresolved = "the enclosing type's member of this name is not a covered method" };
    if (target.methods + target.other > 1) return .{ .unresolved = "the enclosing type declares more than one member of this name, or one this slice does not cover" };
    if (target.attributed) return .{ .unresolved = "the target method carries an attribute" };
    if (contextReason(caller, locals, form, name, target.is_static)) |reason| return .{ .unresolved = reason };
    return .{ .local = .{ .index = target.index, .rule = .single_unit } };
}

/// ADR 018 condition 6's checks of the call against its target.
fn contextReason(
    caller: Caller,
    locals: *const std.StringHashMapUnmanaged(void),
    form: CalleeForm,
    name: []const u8,
    target_static: bool,
) ?[]const u8 {
    if (form == .self_member and caller.is_static) return "`self.` inside a static method names the type, not an instance";
    if (form == .type_member and !caller.is_static) return "`Self.` inside an instance method is not covered";
    if (caller.is_static != target_static) return "the calling and the target method differ in static and instance context";
    if (form == .bare and locals.contains(name)) return "a parameter or local binding in the calling method has this name";
    return null;
}

/// The type whose members a call in `owner` looks up under ADR 022 section 4:
/// a top-level class or struct, or the extended type of an extension written
/// as exactly that bare name.
fn lookupType(owner: TypeFacts) ?[]const u8 {
    if (eql(u8, owner.role, "class") or eql(u8, owner.role, "struct")) return owner.name;
    if (!eql(u8, owner.role, "extension") or owner.name.len == 0) return null;
    for (owner.name) |byte| {
        if (!(std.ascii.isAlphanumeric(byte) or byte >= 128 or byte == '_')) return null;
    }
    return owner.name;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |item| {
        if (eql(u8, item, name)) return true;
    }
    return false;
}

fn intersects(a: []const []const u8, b: []const []const u8) bool {
    for (a) |item| {
        if (contains(b, item)) return true;
    }
    return false;
}

fn isPrivate(level: []const u8) bool {
    return eql(u8, level, "private") or eql(u8, level, "fileprivate");
}

/// The one method a call may name, where it is, and whether it can be the
/// target at all.
const Candidate = struct {
    is_static: bool,
    attributed: bool,
    access: []const u8,
    target: union(enum) { local: u32, external: contract.ExternalTarget },
    /// Why this method cannot be the target even when it is the only one.
    ineligible: ?[]const u8 = null,
};

/// The one file-scope declaration of the looked-up type.
const Declared = struct {
    role: []const u8,
    access: []const u8,
    supertypes: bool,
    member_scope_closed: bool,
    local_slot: ?usize = null,
    external: ?usize = null,
};

/// Whether the target scope declares a file-scope type or typealias named
/// `name`, in this unit or another.
fn scopeDeclares(analysis: *const Analysis, scope: TargetScope, name: []const u8) bool {
    for (analysis.types.items) |facts| {
        if (isTypeRole(facts.role) and eql(u8, facts.name, name)) return true;
    }
    for (analysis.aliases.items) |alias| {
        if (eql(u8, alias.name, name)) return true;
    }
    for (scope.owners) |owner| {
        if (!eql(u8, owner.role, "extension") and eql(u8, owner.name, name)) return true;
    }
    for (scope.aliases) |alias| {
        if (eql(u8, alias.name, name)) return true;
    }
    return false;
}

/// Why a method of an extension named `extension_name` cannot be the target
/// of a lookup in `type_name`, if it cannot. The extension may still extend
/// the type, so its members always compete.
fn extensionIneligible(
    analysis: *Analysis,
    scope: TargetScope,
    extension_name: []const u8,
    constrained: bool,
    type_name: []const u8,
    name: []const u8,
) !?[]const u8 {
    const builder = analysis.builder;
    if (constrained) return try builder.print(
        "the only method named `{s}` is in an extension with a `where` clause, whose members depend on a constraint this rule does not evaluate",
        .{name},
    );
    if (eql(u8, extension_name, type_name)) return null;
    // `extension <X>.T` names `T` through the module of target `<X>`, unless
    // the module declares a type of that name, which `<X>` would then name.
    const qualified = try builder.print("{s}.{s}", .{ scope.target_name, type_name });
    if (eql(u8, extension_name, qualified) and !scopeDeclares(analysis, scope, scope.target_name)) return null;
    return try builder.print(
        "the only method named `{s}` is in `extension {s}`, which may extend another type than `{s}`",
        .{ name, extension_name, type_name },
    );
}

/// ADR 022 section 4, over this unit's own surface and what the other units
/// of its target scope record. Null when the rule does not apply to `owner`
/// or the unit was not analyzed in an index.
fn targetScopeDecision(
    analysis: *Analysis,
    caller: Caller,
    caller_slot: usize,
    locals: *const std.StringHashMapUnmanaged(void),
    form: CalleeForm,
    name: []const u8,
    single_reason: []const u8,
) !?CallDecision {
    const context = analysis.context;
    if (!context.repository) return null;
    const type_name = lookupType(analysis.types.items[caller_slot]) orelse return null;
    const builder = analysis.builder;
    const gpa = builder.gpa;
    const scope = context.scope orelse return .{ .unresolved = try builder.print(
        "{s}; and the unit has no SwiftPM target scope: {s}",
        .{ single_reason, context.no_scope },
    ) };

    // 1. The scope is closed.
    try analysis.dependOn(scope.manifest);
    if (scope.open_reason) |why| {
        if (scope.blocking) |unit| try analysis.dependOn(unit);
        return .{ .unresolved = try builder.print("the SwiftPM target scope is not closed: {s}", .{why}) };
    }
    if (analysis.file_scope_open) return .{ .unresolved = try builder.print(
        "the SwiftPM target scope is not closed: this unit's file scope is open ({s})",
        .{analysis.file_scope_reason},
    ) };

    // 2. The type is declared exactly once.
    var declarations: usize = 0;
    var declared: ?Declared = null;
    for (analysis.types.items, 0..) |facts, slot| {
        if (!isTypeRole(facts.role) or !eql(u8, facts.name, type_name)) continue;
        declarations += 1;
        declared = .{
            .role = facts.role,
            .access = facts.access,
            .supertypes = facts.supertypes,
            .member_scope_closed = !(facts.attributed or facts.body_macro or facts.member_macro),
            .local_slot = slot,
        };
    }
    for (analysis.aliases.items) |alias| {
        if (alias.file_scope and eql(u8, alias.name, type_name)) declarations += 1;
    }
    for (scope.owners, 0..) |owner, index| {
        if (eql(u8, owner.role, "extension") or !eql(u8, owner.name, type_name)) continue;
        declarations += 1;
        try analysis.dependOn(owner.unit);
        declared = .{
            .role = owner.role,
            .access = owner.access,
            .supertypes = owner.supertypes,
            .member_scope_closed = owner.member_scope_closed,
            .external = index,
        };
    }
    for (scope.aliases) |alias| {
        if (!alias.file_scope or !eql(u8, alias.name, type_name)) continue;
        declarations += 1;
        try analysis.dependOn(alias.unit);
    }
    if (declarations == 0) return .{ .unresolved = try builder.print(
        "the SwiftPM target scope declares no file-scope type named `{s}`; the extension may extend a type of another module",
        .{type_name},
    ) };
    if (declarations > 1) return .{ .unresolved = try builder.print(
        "`{s}` is declared more than once in the SwiftPM target scope",
        .{type_name},
    ) };
    const decl = declared orelse return .{ .unresolved = try builder.print(
        "`{s}` is declared in the SwiftPM target scope as a typealias, whose aliased type this rule does not follow",
        .{type_name},
    ) };
    if (!eql(u8, decl.role, "class") and !eql(u8, decl.role, "struct")) return .{ .unresolved = try builder.print(
        "`{s}` is declared as {s} {s}; this rule covers only a class or struct",
        .{ type_name, if (eql(u8, decl.role, "enum") or eql(u8, decl.role, "actor")) "an" else "a", decl.role },
    ) };
    if (decl.supertypes) return .{ .unresolved = try builder.print(
        "`{s}` declares inheritance or protocol conformances, which can supply members",
        .{type_name},
    ) };
    if (!decl.member_scope_closed) return .{ .unresolved = try builder.print(
        "`{s}` or one of its members carries an attribute, or its body a freestanding macro expansion, which may add members",
        .{type_name},
    ) };

    // 3. Every extension that may extend the type is closed. An alias name
    // reaches the type when some typealias of the scope aliases it, directly
    // or through another alias.
    var reach: std.ArrayList([]const u8) = .empty;
    defer reach.deinit(gpa);
    try reach.append(gpa, type_name);
    var grew = true;
    while (grew) {
        grew = false;
        for (analysis.aliases.items) |alias| {
            if (contains(reach.items, alias.name) or !intersects(alias.aliased, reach.items)) continue;
            try reach.append(gpa, alias.name);
            grew = true;
        }
        for (scope.aliases) |alias| {
            if (contains(reach.items, alias.name) or !intersects(alias.aliased, reach.items)) continue;
            try analysis.dependOn(alias.unit);
            try reach.append(gpa, alias.name);
            grew = true;
        }
    }

    // 4. Exactly one member of the name, across the type and those extensions.
    var methods: usize = 0;
    var others: usize = 0;
    var found: ?Candidate = null;
    if (decl.local_slot) |slot| {
        if (analysis.types.items[slot].members.get(name)) |member| {
            methods += member.methods;
            others += member.other;
            if (member.methods == 1) found = .{
                .is_static = member.is_static,
                .attributed = member.attributed,
                .access = member.access,
                .target = .{ .local = member.index },
            };
        }
    }
    if (decl.external) |index| {
        const owner = scope.owners[index];
        if (contains(owner.members, name)) others += 1;
        for (owner.methods) |method| {
            if (!eql(u8, method.name, name)) continue;
            methods += 1;
            found = .{ .is_static = method.is_static, .attributed = method.attributed, .access = method.access, .target = .{ .external = method.target } };
        }
    }
    for (analysis.types.items) |facts| {
        if (!eql(u8, facts.role, "extension") or !intersects(facts.extended, reach.items)) continue;
        if (facts.supertypes) return .{ .unresolved = try builder.print(
            "an extension that may extend `{s}` declares a conformance, which brings protocol extension members into lookup",
            .{type_name},
        ) };
        if (facts.attributed or facts.body_macro or facts.member_macro) return .{ .unresolved = try builder.print(
            "an extension that may extend `{s}` carries an attribute or a freestanding macro expansion, which may add members",
            .{type_name},
        ) };
        const member = facts.members.get(name) orelse continue;
        methods += member.methods;
        others += member.other;
        if (member.methods == 1) found = .{
            .is_static = member.is_static,
            .attributed = member.attributed,
            .access = member.access,
            .target = .{ .local = member.index },
            .ineligible = try extensionIneligible(analysis, scope, facts.name, facts.constrained, type_name, name),
        };
    }
    for (scope.owners) |owner| {
        if (!eql(u8, owner.role, "extension") or !intersects(owner.extended, reach.items)) continue;
        try analysis.dependOn(owner.unit);
        if (owner.supertypes) return .{ .unresolved = try builder.print(
            "an extension that may extend `{s}` declares a conformance, which brings protocol extension members into lookup",
            .{type_name},
        ) };
        if (!owner.member_scope_closed) return .{ .unresolved = try builder.print(
            "an extension that may extend `{s}` carries an attribute or a freestanding macro expansion, which may add members",
            .{type_name},
        ) };
        if (contains(owner.members, name)) others += 1;
        for (owner.methods) |method| {
            if (!eql(u8, method.name, name)) continue;
            methods += 1;
            found = .{
                .is_static = method.is_static,
                .attributed = method.attributed,
                .access = method.access,
                .target = .{ .external = method.target },
                .ineligible = try extensionIneligible(analysis, scope, owner.name, owner.constrained, type_name, name),
            };
        }
    }
    if (methods == 0 and others == 0) return .{ .unresolved = try builder.print(
        "neither `{s}` nor an extension that may extend it declares a member named `{s}`; it may name a global or another module's declaration",
        .{ type_name, name },
    ) };
    if (methods != 1 or others != 0) return .{ .unresolved = try builder.print(
        "`{s}` and the extensions that may extend it declare more than one member named `{s}`, or one that is not a covered method",
        .{ type_name, name },
    ) };
    const target = found.?;
    if (target.ineligible) |why| return .{ .unresolved = why };

    // 5. The target is visible from this file.
    if (target.target == .external and isPrivate(target.access)) return .{ .unresolved = try builder.print(
        "the only method named `{s}` is private to another file, so lookup from this file passes it by",
        .{name},
    ) };
    if (decl.external != null and isPrivate(decl.access)) return .{ .unresolved = try builder.print(
        "`{s}` is private to another file",
        .{type_name},
    ) };

    // 6. ADR 018's call conditions.
    if (caller.attributed) return .{ .unresolved = "the calling method carries an attribute, which may be a body macro that replaces its body" };
    if (target.attributed) return .{ .unresolved = "the target method carries an attribute" };
    if (contextReason(caller, locals, form, name, target.is_static)) |reason| return .{ .unresolved = reason };
    return switch (target.target) {
        .local => |index| .{ .local = .{ .index = index, .rule = .target_scope } },
        .external => |external| .{ .external = external },
    };
}

fn evidenceOf(unit: model.SourceUnitId, node: ts.Node, text: []const u8) model.SourceEvidence {
    const range = node.range();
    return .{
        .unit = unit,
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

const testing = std.testing;

fn testBatch(source: []const u8) !contract.BatchBuilder {
    return testBatchAt("Sample.swift", source);
}

fn testBatchAt(path: []const u8, source: []const u8) !contract.BatchBuilder {
    var parser = try ts.Parser.init(.swift);
    defer parser.deinit();
    var tree = try parser.parse(source, null);
    defer tree.deinit();
    const unit: contract.SourceUnit = .{ .id = @fromBackingInt(@intCast(1)), .path = path, .language = .swift, .bytes = source };
    var builder = contract.BatchBuilder.init(testing.allocator, unit.id, capabilities);
    errdefer builder.deinit();
    try analyze(&builder, .{ .unit = unit }, tree, .empty);
    return builder;
}

fn diagnosticCount(builder: contract.BatchBuilder, diagnostic: model.DiagnosticKind, message: []const u8) usize {
    var count: usize = 0;
    for (builder.diagnostics.items) |item| {
        if (item.kind == diagnostic and std.mem.indexOf(u8, item.message, message) != null) count += 1;
    }
    return count;
}

fn findEntity(builder: contract.BatchBuilder, name: []const u8, signature_key: ?[]const u8) ?contract.DraftEntity {
    for (builder.entities.items) |entity| {
        if (!eql(u8, entity.identity.name.?, name)) continue;
        if (signature_key) |key| {
            if (!eql(u8, entity.identity.signature orelse continue, key)) continue;
        }
        return entity;
    }
    return null;
}

test "Swift records covered types, functions, and direct methods with signatures and labels" {
    var batch = try testBatch(
        \\import Foundation
        \\private struct Box: Equatable {
        \\    var count = 0
        \\    static func make(_ x: Int, label y: String) -> Self { Box() }
        \\    class func shared() {}
        \\    func run() async throws -> [String: Int]? { nil }
        \\    mutating func pick(_ n: Int /* note */) -> String { "m" }
        \\    func decode() -> Int { 1 }
        \\    func decode() -> String { "" }
        \\    static func n() {}
        \\    func n() {}
        \\    func f(g: @escaping (Int) -> Void, x: inout Int, d: Int = 3, xs: Int...) {}
        \\    init() {}
        \\    subscript(i: Int) -> Int { i }
        \\    struct Inner {}
        \\}
        \\fileprivate class K {}
        \\enum E { case a; func f() {} }
        \\public actor A { func g() {} }
        \\public protocol P { func req(x: Int) -> Int; var v: Int { get }; static func s() }
        \\extension Box { func extra() {} }
        \\func top<T: Hashable>(_ t: T, xs: Int...) -> (Int, String) { (1, "") }
        \\func `default`(x y: Int) {}
        \\
    );
    defer batch.deinit();

    const expected = [_]struct { name: []const u8, role: []const u8, key: ?[]const u8 }{
        .{ .name = "Box", .role = "struct", .key = null },
        .{ .name = "make", .role = "method", .key = "static make(_:Int,label:String)->Self" },
        .{ .name = "shared", .role = "method", .key = "static shared()" },
        .{ .name = "run", .role = "method", .key = "run() async->[String:Int]?" },
        .{ .name = "pick", .role = "method", .key = "pick(_:Int)->String" },
        .{ .name = "decode", .role = "method", .key = "decode()->Int" },
        .{ .name = "decode", .role = "method", .key = "decode()->String" },
        .{ .name = "n", .role = "method", .key = "static n()" },
        .{ .name = "n", .role = "method", .key = "n()" },
        .{ .name = "f", .role = "method", .key = "f(g:@escaping(Int)->Void,x:inout Int,d:Int,xs:Int...)" },
        .{ .name = "K", .role = "class", .key = null },
        .{ .name = "E", .role = "enum", .key = null },
        .{ .name = "f", .role = "method", .key = "f()" },
        .{ .name = "A", .role = "actor", .key = null },
        .{ .name = "g", .role = "method", .key = "g()" },
        .{ .name = "P", .role = "protocol", .key = null },
        .{ .name = "req", .role = "method", .key = "req(x:Int)->Int" },
        .{ .name = "s", .role = "method", .key = "static s()" },
        .{ .name = "top", .role = "function", .key = "top(_:T,xs:Int...)->(Int,String)" },
        .{ .name = "default", .role = "function", .key = "default(x:Int)" },
        // ADR 022: a file-scope extension, signed by its normalized header,
        // and its direct method.
        .{ .name = "Box", .role = "extension", .key = "Box" },
        .{ .name = "extra", .role = "method", .key = "extra()" },
    };
    try testing.expectEqual(expected.len, batch.entities.items.len);
    // Definitions come first; the calls of their bodies follow.
    try testing.expectEqual(expected.len + 1, batch.relationships.items.len);
    for (expected, batch.entities.items) |want, entity| {
        try testing.expectEqualStrings(want.name, entity.identity.name.?);
        try testing.expectEqualStrings(want.role, entity.identity.role);
        if (want.key) |key| {
            try testing.expectEqualStrings(key, entity.identity.signature.?);
        } else {
            try testing.expect(entity.identity.signature == null);
        }
    }
    for (batch.relationships.items[0..expected.len]) |link| try testing.expectEqual(model.RelationshipKind.defines, link.kind);
    try testing.expectEqual(model.RelationshipKind.calls, batch.relationships.items[expected.len].kind);

    // Methods are contained by their type; types and functions by the file.
    const box = batch.entities.items[0];
    try testing.expectEqualStrings("private", box.extension.get("swift.access").?);
    try testing.expectEqualStrings("declared", box.extension.get("swift.supertypes").?);
    try testing.expectEqualStrings("struct", box.extension.get("swift.construct").?);
    try testing.expectEqual(@as(u32, 0), batch.relationships.items[1].source.entity);
    try testing.expectEqualStrings("Box", batch.entities.items[1].identity.container_path[0]);
    try testing.expect(batch.relationships.items[10].source == .unit_container);
    try testing.expectEqual(@as(u32, 11), batch.relationships.items[12].source.entity);

    const make = batch.entities.items[1];
    try testing.expectEqualStrings("func", make.extension.get("swift.construct").?);
    try testing.expectEqualStrings("internal", make.extension.get("swift.access").?);
    try testing.expectEqualStrings("true", make.extension.get("swift.static").?);
    try testing.expect(make.extension.get("swift.async") == null);
    const run = batch.entities.items[3];
    try testing.expectEqualStrings("true", run.extension.get("swift.async").?);
    try testing.expectEqualStrings("true", run.extension.get("swift.throws").?);
    try testing.expectEqualStrings("true", batch.entities.items[2].extension.get("swift.static").?);
    try testing.expectEqualStrings("fileprivate", batch.entities.items[10].extension.get("swift.access").?);
    try testing.expectEqualStrings("none", batch.entities.items[10].extension.get("swift.supertypes").?);
    try testing.expectEqualStrings("public", batch.entities.items[13].extension.get("swift.access").?);

    for ([_][]const u8{
        "import", "property", "init", "subscript", "nested type", "enum case",
    }) |form| {
        try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, form));
    }
    try testing.expectEqual(@as(usize, 0), diagnosticCount(batch, .unsupported_construct, "outside the covered declaration slice: extension"));
    const extra = findEntity(batch, "extra", null).?;
    try testing.expectEqualStrings("extension Box", extra.identity.container_path[0]);
    try testing.expect(findEntity(batch, "Inner", null) == null);
    // `Inner` is a nested type and `count` a property: both are listed as
    // members that are not recorded methods.
    try testing.expectEqualStrings("Inner,count", box.extension.get("swift.members").?);
    try testing.expectEqualStrings("closed", box.extension.get("swift.member_scope").?);
    for (batch.entities.items) |entity| try testing.expectEqualStrings("closed", entity.extension.get("swift.file_scope").?);
}

test "Swift withholds colliding declarations and conditional ones" {
    var duplicate = try testBatch(
        \\private struct S {
        \\    func f<T: P>(_ t: T) {}
        \\    func f<T: Q>(_ t: T) {}
        \\    func g() {}
        \\    static func == (l: S, r: S) -> Bool { true }
        \\}
        \\struct D {}
        \\class D {}
        \\
    );
    defer duplicate.deinit();
    try testing.expectEqual(@as(usize, 2), duplicate.entities.items.len);
    try testing.expect(findEntity(duplicate, "g", "g()") != null);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(duplicate, .unsupported_construct, "callable signature collision in S: f(_:T)"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(duplicate, .unsupported_construct, "type name collision in file scope: D"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(duplicate, .unsupported_construct, "operator function"));

    var conditional = try testBatch(
        \\#if DEBUG
        \\func debugOnly() {}
        \\#else
        \\func releaseOnly() {}
        \\#endif
        \\private class C {
        \\    #if os(macOS)
        \\    func mac() {}
        \\    #endif
        \\    func always() {}
        \\}
        \\
    );
    defer conditional.deinit();
    try testing.expectEqual(@as(usize, 2), conditional.entities.items.len);
    try testing.expect(findEntity(conditional, "C", null) != null);
    try testing.expect(findEntity(conditional, "always", "always()") != null);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(conditional, .unsupported_construct, "#if conditional compilation"));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(conditional, .unsupported_construct, "declaration inside #if"));
}

test "Swift distinguishes parse failure from confirmed absence" {
    var manifest = try testBatch(
        \\// swift-tools-version:5.9
        \\import PackageDescription
        \\let package = Package(name: "Demo", targets: [.target(name: "Demo")])
        \\
    );
    defer manifest.deinit();
    try testing.expectEqual(@as(usize, 0), manifest.entities.items.len);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(manifest, .confirmed_absence, ""));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(manifest, .unsupported_construct, "property"));

    var broken = try testBatch("private class Broken { func m(\n");
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(broken, .analysis_failed, ""));
    try testing.expectEqual(@as(usize, 0), diagnosticCount(broken, .confirmed_absence, ""));

    // The pinned grammar cannot parse a freestanding macro expansion in a type
    // body, so such a type yields no definitions at all.
    var macro = try testBatch("private struct S {\n    #member(1)\n    func m() {}\n}\n");
    defer macro.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(macro, .analysis_failed, ""));
}

fn entityIndex(builder: contract.BatchBuilder, name: []const u8) ?u32 {
    for (builder.entities.items, 0..) |entity, index| {
        if (eql(u8, entity.identity.name.?, name)) return @intCast(index);
    }
    return null;
}

/// The call recorded from `caller` whose callee was written `written`.
fn callFrom(builder: contract.BatchBuilder, caller: []const u8, written: []const u8) ?contract.DraftRelationship {
    const index = entityIndex(builder, caller) orelse return null;
    for (builder.relationships.items) |relationship| {
        if (relationship.kind != .calls) continue;
        if (relationship.source != .entity or relationship.source.entity != index) continue;
        if (eql(u8, relationship.evidence.text, written)) return relationship;
    }
    return null;
}

fn expectFact(builder: contract.BatchBuilder, caller: []const u8, written: []const u8, target: []const u8) !void {
    const call = callFrom(builder, caller, written) orelse return error.CallNotRecorded;
    try testing.expect(call.resolution.isFact());
    try testing.expectEqual(entityIndex(builder, target).?, call.target.local);
}

fn expectUnresolved(builder: contract.BatchBuilder, caller: []const u8, written: []const u8, name: []const u8, reason: []const u8) !void {
    const call = callFrom(builder, caller, written) orelse return error.CallNotRecorded;
    try testing.expectEqual(model.ResolutionCategory.unresolved, call.resolution.category());
    try testing.expectEqualStrings(name, call.target.designator.name);
    try testing.expect(call.target.designator.qualifier == null);
    if (std.mem.indexOf(u8, call.resolution.unresolved.explanation, reason) == null) {
        std.debug.print("explanation: {s}\n", .{call.resolution.unresolved.explanation});
        return error.WrongReason;
    }
}

test "Swift calls inside a closed private class or struct are facts" {
    var batch = try testBatch(
        \\private struct Box {
        \\    func pick(_ n: Int) -> String { "m" }
        \\    func run() -> String { _ = self.pick(1); return pick(2) }
        \\    static func make() -> Int { 1 }
        \\    static func build() -> Int { _ = Self.make(); return make() }
        \\    func again() -> String { again() }
        \\}
        \\fileprivate class Shelf {
        \\    func put(x: Int) {}
        \\    class func shared() {}
        \\    func fill() { put(x: 1); self.put(x: 2) }
        \\    class func both() { shared(); Self.shared() }
        \\}
        \\
    );
    defer batch.deinit();
    try expectFact(batch, "run", "self.pick", "pick");
    try expectFact(batch, "run", "pick", "pick");
    try expectFact(batch, "build", "Self.make", "make");
    try expectFact(batch, "build", "make", "make");
    try expectFact(batch, "again", "again", "again");
    try expectFact(batch, "fill", "put", "put");
    try expectFact(batch, "fill", "self.put", "put");
    try expectFact(batch, "both", "shared", "shared");
    try expectFact(batch, "both", "Self.shared", "shared");
}

test "Swift calls stay unresolved outside a closed private class or struct" {
    const cases = [_]struct { source: []const u8, reason: []const u8 }{
        .{ .source = "private enum T { case a\n func m() -> Int { 1 }\n func run() -> Int { m() } }\n", .reason = "an enum may conform" },
        .{ .source = "private actor T { func m() -> Int { 1 }\n func run() -> Int { m() } }\n", .reason = "an actor conforms" },
        .{ .source = "struct T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "public struct T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "open class T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "package class T { func m() {}\n func run() { m() } }\n", .reason = "not private or fileprivate" },
        .{ .source = "private struct T: P { func m() {}\n func run() { m() } }\n", .reason = "inheritance or protocol conformances" },
        .{ .source = "@Observable private class T { func m() {}\n func run() { m() } }\n", .reason = "carries an attribute, which may be a macro" },
        .{ .source = "#if DEBUG\n#endif\nprivate struct T { func m() {}\n func run() { m() } }\n", .reason = "`#if` conditional compilation" },
        .{ .source = "private struct T { func m() {}\n func run() { m() } }\nextension T {}\n", .reason = "an `extension` naming the enclosing type" },
        .{ .source = "private struct T { func m() {}\n func run() { m() } }\nprivate typealias B = T\nextension B { func m(_ s: String) {} }\n", .reason = "a `typealias` and an `extension`" },
        .{ .source = "typealias N = Int\nextension Int {}\nprivate struct T { func m() {}\n func run() { m() } }\n", .reason = "a `typealias` and an `extension`" },
        .{ .source = "#decl(1)\nprivate struct T { func m() {}\n func run() { m() } }\n", .reason = "top-level freestanding macro expansion" },
        .{ .source = "private struct T { func m(_ x: Int) {}\n func m(_ s: String) {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { func m() -> Int { 1 }\n func m() -> String { \"\" }\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { static func m() {}\n func m() {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { func m<A: P>(_ a: A) {}\n func m<A: Q>(_ a: A) {}\n func run() { m() } }\n", .reason = "not a covered method" },
        .{ .source = "private struct T { var m: () -> Int = { 1 }\n func run() { m() } }\n", .reason = "not a covered method" },
        .{ .source = "private struct T { var m = 0\n func m() {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { @W var x = 0\n func _x() {}\n func run() { _x() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @Custom func other() {}\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @MainActor var y = 0\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private class T { func m() {}\n @Lib.Peer init() {}\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @Custom struct N {}\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { func m() {}\n @objc @discardableResult func other() -> Int { 1 }\n func run() { m() } }\n", .reason = "may be an attached macro" },
        .{ .source = "private struct T { struct m {}\n func run() { m() } }\n", .reason = "not a covered method" },
        .{ .source = "private struct T { func run() { m() } }\n", .reason = "declares no member of this name" },
        .{ .source = "private struct T<m> { func m() {}\n func run() { m() } }\n", .reason = "more than one member of this name" },
        .{ .source = "private struct T { @available(*, deprecated) func m() {}\n func run() { m() } }\n", .reason = "target method carries an attribute" },
        .{ .source = "private struct T { func m() {}\n @inlinable func run() { m() } }\n", .reason = "calling method carries an attribute" },
        .{ .source = "private struct T { static func m() {}\n func run() { m() } }\n", .reason = "differ in static and instance context" },
        .{ .source = "private struct T { func m() {}\n static func run() { m() } }\n", .reason = "differ in static and instance context" },
        .{ .source = "private struct T { static func m() {}\n static func run() { self.m() } }\n", .reason = "`self.` inside a static method" },
        .{ .source = "private struct T { func m() {}\n func run() { Self.m() } }\n", .reason = "`Self.` inside an instance method" },
        .{ .source = "private struct T { func m() {}\n func run() { [1].forEach { _ in m() } } }\n", .reason = "inside a closure" },
        .{ .source = "private struct T { func m() {}\n func run() { _ = { self.m() } } }\n", .reason = "inside a closure" },
        .{ .source = "private struct T { func m() -> Int { 1 }\n func run() { _ = #stringify(m()) } }\n", .reason = "argument of a freestanding macro expansion" },
    };
    for (cases) |case| {
        var batch = try testBatch(case.source);
        defer batch.deinit();
        const written = if (std.mem.indexOf(u8, case.source, "self.m()") != null)
            "self.m"
        else if (std.mem.indexOf(u8, case.source, "Self.m()") != null)
            "Self.m"
        else if (std.mem.indexOf(u8, case.source, "_x()") != null)
            "_x"
        else
            "m";
        expectUnresolved(batch, "run", written, if (eql(u8, written, "_x")) "_x" else "m", case.reason) catch |err| {
            std.debug.print("case: {s}\n", .{case.source});
            return err;
        };
    }

    var top = try testBatch("private func helper() {}\nfunc top() { helper() }\n");
    defer top.deinit();
    try expectUnresolved(top, "top", "helper", "helper", "top-level function");
}

test "Swift built-in attributes on other members keep a closed type's facts" {
    var batch = try testBatch(
        \\private struct T {
        \\    func m() {}
        \\    @discardableResult func other() -> Int { 1 }
        \\    @available(*, deprecated) var y = 0
        \\    @inlinable @usableFromInline func third() {}
        \\    func run() { m() }
        \\}
        \\
    );
    defer batch.deinit();
    try expectFact(batch, "run", "m", "m");
}

test "Swift bare calls a local binding shadows stay unresolved" {
    const bindings = [_][]const u8{
        "func run(m: Int) { m() }",
        "func run(label m: Int) { m() }",
        "func run() { let m = 1; m() }",
        "func run() { var (a, m) = (1, 2); m() }",
        "func run() { for m in xs {}; m() }",
        "func run() { if let m = opt {}; m() }",
        "func run() { guard let m = opt else { return }; m() }",
        "func run() { while let m = it.next() {}; m() }",
        "func run() { if case let m = v {}; m() }",
        "func run() { for case let m? in xs {}; m() }",
        "func run() { guard case .some(let m) = v else { return }; m() }",
        "func run() { if let a = x, let m = y {}; m() }",
        "func run() { if let m {}; m() }",
        "func run() { async let m = g(); m() }",
        "func run() { do { try f() } catch let m {}; m() }",
        "func run() { switch v { case .a(let m): break; default: break }; m() }",
        "func run() { func m() {}; m() }",
        "func run() { struct m {}; m() }",
        "func run() { typealias m = Int; m() }",
        "func run<m: P>() { m() }",
        "func run() { @W var x = 0; _m() }",
    };
    for (bindings) |binding| {
        const source = try std.fmt.allocPrint(testing.allocator, "private struct T {{\n func m() {{}}\n func _m() {{}}\n {s}\n}}\n", .{binding});
        defer testing.allocator.free(source);
        var batch = try testBatch(source);
        defer batch.deinit();
        const written = if (std.mem.indexOf(u8, binding, "_m()") != null) "_m" else "m";
        _ = std.mem.indexOf(u8, binding, "@W") orelse {
            expectUnresolved(batch, "run", written, written, "local binding") catch |err| {
                std.debug.print("binding: {s}\n", .{binding});
                return err;
            };
            continue;
        };
        // A property wrapper `x` binds `_x` and `$x`, not `_m`: the call stays a fact.
        try expectFact(batch, "run", "_m", "_m");
    }
    var catch_all = try testBatch("private struct T {\n func error() {}\n func run() { do { try f() } catch { error() } }\n}\n");
    defer catch_all.deinit();
    try expectUnresolved(catch_all, "run", "error", "error", "local binding");
}

test "Swift calls through receivers, implicit members, computed callees, and macros keep their designators" {
    var batch = try testBatch(
        \\private struct T {
        \\    func m() -> () -> Void { {} }
        \\    func run() {
        \\        obj.m()
        \\        a.b.c(1)
        \\        let _: T = .make()
        \\        m()()
        \\        _ = 1 + m()
        \\        #log("x")
        \\        struct Local { func q() { m() } }
        \\    }
        \\}
        \\
    );
    defer batch.deinit();
    try expectUnresolved(batch, "run", "obj.m", "m", "receiver expression");
    try expectUnresolved(batch, "run", "a.b.c", "c", "receiver expression");
    try expectUnresolved(batch, "run", ".make", "make", "implicit member expression");
    try expectUnresolved(batch, "run", "m()", "", "not a name or a member access");
    try expectFact(batch, "run", "m", "m");
    // The pinned grammar parses `1 + m()` as a call of `1 + m`, so the call is
    // unresolved as a computed callee and never becomes a fact.
    try expectUnresolved(batch, "run", "1 + m", "", "not a name or a member access");
    try expectUnresolved(batch, "run", "#log", "", "freestanding macro expansion is decided");
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "nested type in a function body"));
    // `m()`, `m()()`, `1 + m()`, `obj.m()`, `a.b.c(1)`, `.make()`, and `#log`:
    // nothing from `Local`.
    var calls: usize = 0;
    for (batch.relationships.items) |relationship| {
        if (relationship.kind == .calls) calls += 1;
    }
    try testing.expectEqual(@as(usize, 7), calls);
}

fn roleEntity(builder: contract.BatchBuilder, role: []const u8, signature_key: ?[]const u8) ?contract.DraftEntity {
    for (builder.entities.items) |entity| {
        if (!eql(u8, entity.identity.role, role)) continue;
        if (signature_key) |key| {
            if (!eql(u8, entity.identity.signature orelse continue, key)) continue;
        }
        return entity;
    }
    return null;
}

fn roleCount(builder: contract.BatchBuilder, role: []const u8) usize {
    var count: usize = 0;
    for (builder.entities.items) |entity| {
        if (eql(u8, entity.identity.role, role)) count += 1;
    }
    return count;
}

test "Swift reads a Package.swift package binding and its target layout (ADR 022 section 1)" {
    const conventional = [_][]const u8{
        "// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: \"Demo\")\n",
        "import PackageDescription\nlet package = Package(\n    name: \"Demo\",\n    dependencies: [.package(path: \"../Lib\")],\n    targets: [.target(name: \"Demo\"), .testTarget(name: \"DemoTests\", dependencies: [\"Demo\"])]\n)\n",
    };
    for (conventional) |source| {
        var batch = try testBatchAt("Package.swift", source);
        defer batch.deinit();
        const package = roleEntity(batch, "package", null).?;
        try testing.expectEqualStrings("Demo", package.identity.name.?);
        try testing.expectEqualStrings("conventional", package.extension.get(target_layout_label).?);
        try testing.expectEqualStrings("closed", package.extension.get(file_scope_label).?);
        try testing.expectEqual(@as(usize, 0), diagnosticCount(batch, .confirmed_absence, ""));
    }

    const custom = [_][]const u8{
        "let package = Package(name: \"Demo\", targets: [.target(name: \"Demo\", path: \"Src\")])\n",
        "let package = Package(name: \"Demo\", targets: [.target(name: \"Demo\", sources: [\"a.swift\"])])\n",
        "let package = Package(name: \"Demo\", targets: [.target(name: \"Demo\", exclude: [\"old\"])])\n",
        "let package = Package(name: \"Demo\", targets: [.target(name: \"Demo\", resources: [.copy(\"Res\")])])\n",
        "#if os(Linux)\nlet extra = 1\n#endif\nlet package = Package(name: \"Demo\")\n",
        "let package = Package(name: \"Demo\")\nlet package = Package(name: \"Other\")\n",
        "let package = Package(name: \"Demo\")\npackage.targets[0].path = \"Elsewhere\"\n",
        "let package = Package(name: \"Demo\")\nlet shadow = Package(name: \"Shadow\")\n",
    };
    for (custom) |source| {
        var batch = try testBatchAt("Package.swift", source);
        defer batch.deinit();
        const package = roleEntity(batch, "package", null) orelse {
            std.debug.print("manifest: {s}\n", .{source});
            return error.PackageNotRecorded;
        };
        try testing.expectEqualStrings("Demo", package.identity.name.?);
        try testing.expectEqualStrings("custom", package.extension.get(target_layout_label).?);
    }

    const without_entity = [_][]const u8{
        "let name = \"Demo\"\nlet package = Package(name: name)\n",
        "let package = Package(name: \"D\\(1)\")\n",
        "var package = Package(name: \"Demo\")\n",
        "import PackageDescription\n",
    };
    for (without_entity) |source| {
        var batch = try testBatchAt("Package.swift", source);
        defer batch.deinit();
        try testing.expectEqual(@as(usize, 0), roleCount(batch, "package"));
    }

    // Only a unit named `Package.swift` is a manifest.
    var elsewhere = try testBatchAt("Sources/Demo/Manifest.swift", "let package = Package(name: \"Demo\")\n");
    defer elsewhere.deinit();
    try testing.expectEqual(@as(usize, 0), roleCount(elsewhere, "package"));
    var nested = try testBatchAt("Libs/Inner/Package.swift", "let package = Package(name: \"Inner\")\n");
    defer nested.deinit();
    try testing.expectEqualStrings("Inner", roleEntity(nested, "package", null).?.identity.name.?);

    var broken = try testBatchAt("Package.swift", "let package = Package(name: \"Demo\"\n");
    defer broken.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(broken, .analysis_failed, ""));
    try testing.expectEqual(@as(usize, 0), broken.entities.items.len);
}

test "Swift records merged extensions, their methods, and typealiases with module-surface labels (ADR 022 section 2)" {
    var batch = try testBatch(
        \\struct Box<T> {
        \\    typealias Element = [T]
        \\    var size = 0
        \\    func run() {}
        \\}
        \\extension Box {
        \\    func pick() { run() }
        \\    func twice() {}
        \\}
        \\private extension Box {
        \\    func hidden() {}
        \\    public func widened() {}
        \\}
        \\extension Probe.Box: Equatable where T: Hashable {
        \\    static func make() {}
        \\}
        \\extension Box {
        \\    func pick(_ n: Int) {}
        \\    func twice() {}
        \\    var computed: Int { 1 }
        \\}
        \\typealias Alias = Dictionary<String, Box<Int>>
        \\
    );
    defer batch.deinit();

    // Three blocks with the header `Box` are one entity; the qualified,
    // conforming, constrained block is another.
    try testing.expectEqual(@as(usize, 2), roleCount(batch, "extension"));
    const plain = roleEntity(batch, "extension", "Box").?;
    try testing.expectEqualStrings("Box", plain.identity.name.?);
    try testing.expectEqualStrings("Box", plain.extension.get(extended_label).?);
    try testing.expectEqualStrings("none", plain.extension.get(supertypes_label).?);
    try testing.expectEqualStrings("computed,twice", plain.extension.get(members_label).?);
    try testing.expectEqualStrings("closed", plain.extension.get(member_scope_label).?);
    try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, "callable signature collision in extension Box: twice()"));
    try testing.expect(findEntity(batch, "twice", null) == null);

    const qualified = roleEntity(batch, "extension", "Probe.Box:Equatable where T:Hashable").?;
    try testing.expectEqualStrings("Probe.Box", qualified.identity.name.?);
    try testing.expectEqualStrings("Box,Probe", qualified.extension.get(extended_label).?);
    try testing.expectEqualStrings("declared", qualified.extension.get(supertypes_label).?);
    try testing.expectEqualStrings("extension Probe.Box:Equatable where T:Hashable", findEntity(batch, "make", null).?.identity.container_path[0]);

    // Merged blocks contribute their methods to one container. The block's
    // access modifier caps its members' access.
    for ([_][]const u8{ "pick()", "pick(_:Int)", "hidden()", "widened()" }) |key| {
        const method = roleEntity(batch, "method", key).?;
        try testing.expectEqualStrings("extension Box", method.identity.container_path[0]);
    }
    try testing.expectEqualStrings("internal", roleEntity(batch, "method", "pick()").?.extension.get(access_label).?);
    try testing.expectEqualStrings("fileprivate", roleEntity(batch, "method", "hidden()").?.extension.get(access_label).?);
    try testing.expectEqualStrings("fileprivate", roleEntity(batch, "method", "widened()").?.extension.get(access_label).?);
    // An extension method's own calls stay unresolved under ADR 018.
    try expectUnresolved(batch, "pick", "run", "run", "declared in an extension");

    // Typealiases: a member of the type and one at file scope.
    const element = findEntity(batch, "Element", null).?;
    try testing.expectEqualStrings("typealias", element.identity.role);
    try testing.expectEqualStrings("Box", element.identity.container_path[0]);
    try testing.expectEqualStrings("T", element.extension.get(aliased_label).?);
    const alias = findEntity(batch, "Alias", null).?;
    try testing.expectEqual(@as(usize, 0), alias.identity.container_path.len);
    try testing.expectEqualStrings("Box,Dictionary,Int,String", alias.extension.get(aliased_label).?);
    const box = roleEntity(batch, "struct", null).?;
    try testing.expectEqualStrings("Element,T,size", box.extension.get(members_label).?);

    for (batch.entities.items) |entity| try testing.expectEqualStrings("closed", entity.extension.get(file_scope_label).?);
    try testing.expectEqual(@as(usize, 0), diagnosticCount(batch, .unsupported_construct, "outside the covered declaration slice: extension"));
    try testing.expectEqual(@as(usize, 0), diagnosticCount(batch, .unsupported_construct, "outside the covered declaration slice: typealias"));
}

test "Swift member scope opens on attributes and freestanding macros (ADR 022 sections 2 and 3)" {
    const cases = [_]struct { source: []const u8, role: []const u8, scope: []const u8 }{
        .{ .source = "struct T {\n    func m() {}\n}\n", .role = "struct", .scope = "closed" },
        .{ .source = "struct T {\n    @discardableResult func m() -> Int { 1 }\n    @available(*, deprecated) var y = 0\n}\n", .role = "struct", .scope = "closed" },
        .{ .source = "struct T {\n    @Custom func m() {}\n}\n", .role = "struct", .scope = "open" },
        .{ .source = "struct T {\n    @MainActor var y = 0\n}\n", .role = "struct", .scope = "open" },
        .{ .source = "@Observable class T {}\n", .role = "class", .scope = "open" },
        .{ .source = "extension T {\n    @Custom func m() {}\n}\n", .role = "extension", .scope = "open" },
        .{ .source = "extension T {\n    func m() {}\n}\nextension T {\n    @Peer func n() {}\n}\n", .role = "extension", .scope = "open" },
        .{ .source = "extension T {\n    @inlinable func m() {}\n}\n", .role = "extension", .scope = "closed" },
    };
    for (cases) |case| {
        var batch = try testBatch(case.source);
        defer batch.deinit();
        const entity = roleEntity(batch, case.role, null).?;
        testing.expectEqualStrings(case.scope, entity.extension.get(member_scope_label).?) catch |err| {
            std.debug.print("case: {s}\n", .{case.source});
            return err;
        };
    }
}

test "Swift file scope is closed only without hazards, and confirmed absence needs a closed scope (ADR 022 section 2)" {
    const open = [_]struct { source: []const u8, reason: []const u8 }{
        .{ .source = "#if DEBUG\nfunc debugOnly() {}\n#endif\nstruct S {}\n", .reason = "`#if` region holds a declaration" },
        .{ .source = "#decl(1)\nstruct S {}\n", .reason = "freestanding macro expansion may add declarations" },
        .{ .source = "@MainActor func f() {}\nstruct S {}\n", .reason = "attribute that may be an attached macro" },
        .{ .source = "struct S {}\nstruct Outer {\n    struct Inner {\n        typealias A = Int\n    }\n}\n", .reason = "`typealias` is declared where" },
        .{ .source = "struct S {\n    #if X\n    typealias A = Int\n    #endif\n}\n", .reason = "`typealias` is declared where" },
        .{ .source = "struct S {}\nfunc f() {\n    typealias L = Int\n}\n", .reason = "`typealias` is declared where" },
        .{ .source = "struct S {}\nstruct D {}\nclass D {}\n", .reason = "share a type name" },
        .{ .source = "struct S {}\ntypealias D = Int\nstruct D {}\n", .reason = "share a type name" },
    };
    for (open) |case| {
        var batch = try testBatch(case.source);
        defer batch.deinit();
        errdefer std.debug.print("case: {s}\n", .{case.source});
        try testing.expectEqualStrings("open", roleEntity(batch, "struct", null).?.extension.get(file_scope_label).?);
        try testing.expectEqual(@as(usize, 1), diagnosticCount(batch, .unsupported_construct, case.reason));
        try testing.expectEqual(@as(usize, 0), diagnosticCount(batch, .confirmed_absence, ""));
    }

    const closed = [_][]const u8{
        "@available(*, deprecated) func f() {}\nstruct S {}\n",
        "#if os(macOS)\n#endif\nstruct S {}\n",
        "struct S {\n    typealias A = Int\n}\nextension S {\n    typealias B = A\n}\n",
    };
    for (closed) |source| {
        var batch = try testBatch(source);
        defer batch.deinit();
        errdefer std.debug.print("case: {s}\n", .{source});
        for (batch.entities.items) |entity| try testing.expectEqualStrings("closed", entity.extension.get(file_scope_label).?);
    }

    // A unit with no entity: confirmed absence only when nothing is hidden.
    var hazard = try testBatch("#if X\nlet a = 1\n#endif\n");
    defer hazard.deinit();
    try testing.expectEqual(@as(usize, 0), hazard.entities.items.len);
    try testing.expectEqual(@as(usize, 0), diagnosticCount(hazard, .confirmed_absence, ""));
    try testing.expectEqual(@as(usize, 1), diagnosticCount(hazard, .unsupported_construct, "Swift file scope is open"));
    var macro_only = try testBatch("#decl(1)\n");
    defer macro_only.deinit();
    try testing.expectEqual(@as(usize, 0), diagnosticCount(macro_only, .confirmed_absence, ""));
    var plain = try testBatch("import Foundation\nprint(1)\n");
    defer plain.deinit();
    try testing.expectEqual(@as(usize, 1), diagnosticCount(plain, .confirmed_absence, ""));
}
