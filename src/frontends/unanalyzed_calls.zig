//! Calls the source makes and its frontend recorded nothing about (ADR 037).
//!
//! A frontend walks what it covers and reports what it skips by construct, per
//! unit. That tells nobody asking about one name that a call by that name sits
//! in a skipped place, and an answer without it reads as "nobody calls this".
//!
//! So the whole tree is walked once more after the frontend, by rules that know
//! only what a call looks like in the grammar. Every call no relationship of
//! the batch was read from is recorded by its name and its row. Nothing here
//! says who makes the call or what it reaches, and nothing depends on a
//! frontend remembering to report what it left out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;

const core = @import("semidx_core");
const contract = core.contract;
const model = core.model;
const ts = @import("semidx_tree_sitter");

/// Records into `builder` every call below `root` that its relationships do not
/// cover. Runs after the frontend, on the same tree.
pub fn collect(builder: *contract.BatchBuilder, language: model.Language, root: ts.Node, source: []const u8) Allocator.Error!void {
    const gpa = builder.gpa;
    var covered: Ranges = .empty;
    defer covered.deinit(gpa);
    for (builder.relationships.items) |relationship| {
        if (relationship.kind != .calls and relationship.kind != .references) continue;
        // A claim that could not name what it calls answers no query by name.
        if (relationship.target == .designator and relationship.target.designator.name.len == 0) continue;
        const range = relationship.evidence.range;
        try covered.put(gpa, .{ range.start_byte, range.end_byte }, {});
    }

    // Nodes shaped like a call that declare something instead.
    var declarations: Ranges = .empty;
    defer declarations.deinit(gpa);

    var walker = ts.Walker.init(root);
    defer walker.deinit();
    var descend = true;
    while (walker.next(descend)) |node| {
        descend = true;
        if (!node.isNamed()) continue;
        if (holdsNoCalls(language, node, source)) {
            descend = false;
            continue;
        }
        try noteDeclarations(gpa, language, node, source, &declarations);
        const name_node = calleeName(language, node) orelse continue;
        const name = writtenName(language, name_node.text(source));
        if (name.len == 0) continue;
        if (covered.contains(rangeOf(node)) or covered.contains(rangeOf(name_node))) continue;
        if (declarations.contains(rangeOf(node))) continue;
        try builder.addUnanalyzedCall(name, name_node.range().start_row);
    }
}

const Ranges = std.AutoHashMapUnmanaged([2]u32, void);

fn rangeOf(node: ts.Node) [2]u32 {
    return .{ node.startByte(), node.endByte() };
}

fn is(node: ts.Node, kind: []const u8) bool {
    return eql(u8, node.kind(), kind);
}

/// The node that names what `node` calls or constructs, when `node` is a call
/// whose callee ends in a name.
fn calleeName(language: model.Language, node: ts.Node) ?ts.Node {
    switch (language) {
        .java => {
            if (is(node, "method_invocation")) return node.childByFieldName("name");
            if (is(node, "object_creation_expression")) return typeName(node.childByFieldName("type") orelse return null);
            return null;
        },
        .zig => return if (is(node, "call_expression")) zigName(node.childByFieldName("function") orelse return null) else null,
        .python => {
            if (!is(node, "call")) return null;
            const callee = node.childByFieldName("function") orelse return null;
            return if (is(callee, "attribute")) callee.childByFieldName("attribute") else only(callee, "identifier");
        },
        .typescript => {
            const field = if (is(node, "call_expression")) "function" else if (is(node, "new_expression")) "constructor" else return null;
            const callee = node.childByFieldName(field) orelse return null;
            return if (is(callee, "member_expression")) callee.childByFieldName("property") else only(callee, "identifier");
        },
        .elixir => {
            if (!is(node, "call")) return null;
            const callee = node.childByFieldName("target") orelse return null;
            return only(if (is(callee, "dot")) callee.childByFieldName("right") orelse return null else callee, "identifier");
        },
        .kotlin => {
            if (!is(node, "call_expression")) return null;
            const callee = node.namedChild(0) orelse return null;
            return only(if (is(callee, "navigation_expression")) lastNamed(callee) orelse return null else callee, "identifier");
        },
        .swift => {
            if (!is(node, "call_expression")) return null;
            const callee = node.namedChild(0) orelse return null;
            if (!is(callee, "navigation_expression")) return only(callee, "simple_identifier");
            const suffix = callee.childByFieldName("suffix") orelse return null;
            return only(suffix.childByFieldName("suffix") orelse return null, "simple_identifier");
        },
        .clojure => return if (is(node, "list_lit") or is(node, "anon_fn_lit")) clojureHead(node) else null,
    }
}

fn only(node: ts.Node, kind: []const u8) ?ts.Node {
    return if (is(node, kind)) node else null;
}

fn lastNamed(node: ts.Node) ?ts.Node {
    const count = node.namedChildCount();
    return if (count == 0) null else node.namedChild(count - 1);
}

/// `f`, `a.b.f`, and `!f`, which the pinned grammar reads as the error union
/// type `!f` being called (follow-up 001).
fn zigName(callee: ts.Node) ?ts.Node {
    var node = callee;
    if (is(node, "error_union_type")) node = lastNamed(node) orelse return null;
    if (is(node, "field_expression")) node = node.childByFieldName("member") orelse return null;
    return only(node, "identifier");
}

/// The last name of a Java type as written: `B` for `a.B<C>`.
fn typeName(written: ts.Node) ?ts.Node {
    var node = written;
    if (is(node, "generic_type")) node = node.namedChild(0) orelse return null;
    if (is(node, "scoped_type_identifier")) node = lastNamed(node) orelse return null;
    return only(node, "type_identifier");
}

fn clojureHead(node: ts.Node) ?ts.Node {
    return only(node.childByFieldName("value") orelse return null, "sym_lit");
}

/// The name as a definition of it is named: without backticks where they only
/// quote, and without the namespace a Clojure symbol carries.
fn writtenName(language: model.Language, text: []const u8) []const u8 {
    switch (language) {
        .kotlin, .swift => return std.mem.trim(u8, text, "`"),
        .clojure => {
            const slash = std.mem.lastIndexOfScalar(u8, text, '/') orelse return text;
            return if (text.len == 1) text else text[slash + 1 ..];
        },
        .java, .zig, .python, .elixir, .typescript => return text,
    }
}

/// Subtrees where what looks like a call is data or a type.
fn holdsNoCalls(language: model.Language, node: ts.Node, source: []const u8) bool {
    switch (language) {
        .clojure => return is(node, "quoting_lit") or is(node, "dis_expr"),
        .elixir => {
            if (!is(node, "unary_operator")) return false;
            const operator = node.childByFieldName("operator") orelse return false;
            if (!eql(u8, operator.text(source), "@")) return false;
            const name = calleeName(.elixir, node.childByFieldName("operand") orelse return false) orelse return false;
            return oneOf(name.text(source), &.{ "spec", "type", "typep", "opaque", "callback", "macrocallback" });
        },
        .java, .zig, .python, .typescript, .kotlin, .swift => return false,
    }
}

/// Clojure and Elixir write a definition's head in the shape of a call.
fn noteDeclarations(gpa: Allocator, language: model.Language, node: ts.Node, source: []const u8, out: *Ranges) Allocator.Error!void {
    switch (language) {
        .elixir => {
            const name = calleeName(.elixir, node) orelse return;
            if (!oneOf(name.text(source), &.{ "def", "defp", "defmacro", "defmacrop", "defguard", "defguardp", "defdelegate" })) return;
            var children = node.namedChildren();
            const arguments = while (children.next()) |child| {
                if (is(child, "arguments")) break child;
            } else return;
            var head = arguments.namedChild(0) orelse return;
            if (is(head, "binary_operator")) head = head.childByFieldName("left") orelse return;
            try out.put(gpa, rangeOf(head), {});
        },
        .clojure => {
            if (!is(node, "list_lit")) return;
            const head = writtenName(.clojure, (clojureHead(node) orelse return).text(source));
            if (oneOf(head, &.{ "defrecord", "deftype", "reify", "extend-type", "extend-protocol", "defprotocol", "definterface", "proxy" })) {
                return noteLists(gpa, node, out);
            }
            if (!eql(u8, head, "letfn")) return;
            var forms = node.namedChildren();
            while (forms.next()) |form| if (is(form, "vec_lit")) return noteLists(gpa, form, out);
        },
        .java, .zig, .python, .typescript, .kotlin, .swift => {},
    }
}

fn noteLists(gpa: Allocator, parent: ts.Node, out: *Ranges) Allocator.Error!void {
    var children = parent.namedChildren();
    while (children.next()) |child| if (is(child, "list_lit")) try out.put(gpa, rangeOf(child), {});
}

fn oneOf(text: []const u8, names: []const []const u8) bool {
    return for (names) |name| {
        if (eql(u8, text, name)) break true;
    } else false;
}
