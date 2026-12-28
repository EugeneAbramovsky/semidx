//! MCP tools as projections over one published snapshot.
//!
//! Every tool here reads a `Snapshot` and renders what the graph recorded:
//! entity ids, source-unit ids, paths, ranges, kinds, relationships, and for
//! every claim its resolution, freshness, and producer. Nothing here resolves a
//! name, promotes an unresolved or approximate assertion, or infers a
//! relationship the graph did not record. Name and path arguments only select
//! which recorded entities to show.
//!
//! Source text is never rendered unless the server was started with the
//! evidence-text opt-in. `SourceEvidence.text` is the only source-text field a
//! snapshot carries, and `writeEvidence` is the only place that reads it; the
//! server never reads a unit's contents at all. Since
//! [ADR 010](../../docs/adr/010_designator_is_a_structured_name.md) that claim
//! holds as written: a designator, which renders unconditionally, is a name and
//! an optional qualifier, so the expression a source wrote around a name leaves
//! only through the opt-in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Stringify = std.json.Stringify;
const Writer = std.Io.Writer;
const ObjectMap = std.json.ObjectMap;

const semidx = @import("semidx");
const protocol = @import("protocol.zig");
const updates = @import("updates.zig");
const test_code = @import("test_code.zig");
pub const ranking = @import("ranking.zig");
pub const call_path = @import("call_path.zig");

const model = semidx.model;
const Snapshot = semidx.Snapshot;

pub const Tool = enum {
    semidx_health,
    semidx_outline,
    semidx_repo_map,
    semidx_find_definitions,
    semidx_references,
    semidx_context,
    semidx_refresh,
    /// The recommended first call (ADR 014 D3): idempotent scan/compare/apply/
    /// publish, sharing its handler and result shape with `semidx_refresh`.
    semidx_sync,
    /// Advertised and callable only when the server was started with complete
    /// Jev ranking consent (ADR 013 D2); see `byName` and `writeToolList`.
    semidx_rank_context,
    /// Advertised and callable only when the server was started with a
    /// call-path configuration (Plan 032); see `byName` and `writeToolList`.
    semidx_call_path,
    /// Experimental single-request bounded impact query (Plan 043): path-qualified
    /// target/from lookup, incoming facts (CALLS preferred), unresolved candidate
    /// mentions, and internal call-path search over one preflight-checked snapshot.
    semidx_impact,
};

pub const Definition = struct {
    tool: Tool,
    title: []const u8,
    description: []const u8,
    /// Every argument the tool accepts. The advertised schema and the argument
    /// validator are both derived from this list.
    params: []const Param,
    /// A complete JSON Schema object on one line, generated from `params`: it
    /// is copied into a stdio message verbatim.
    input_schema: []const u8,
};

/// One tool argument, declared once. `inputSchema` renders it into the
/// advertised schema and `Args` validates against it, so the two cannot name
/// different types, enum values, defaults, or maxima.
pub const Param = struct {
    name: []const u8,
    type: ParamType,
    description: ?[]const u8 = null,
    /// Listed in the schema's `required`. A handler reads a required argument
    /// as optional and refuses its absence after every given argument's type
    /// has been checked.
    required: bool = false,
};

pub const ParamType = union(enum) {
    string,
    /// A non-negative integer naming a graph entity.
    entity_id,
    /// A positive integer bounded by `maximum`.
    count: struct { default: u32, maximum: u32 },
    /// A positive integer bounded by `maximum` that has no default: absent
    /// means the caller set no bound.
    bound: struct { maximum: u32 },
    /// One of an enum's tag names.
    choice: struct { values: []const []const u8, default: ?[]const u8 },
    /// A definition locator `{path, name, line?}` with an exact normalized
    /// root-relative unit path, exact definition name, and optional 1-based line.
    locator,
};

pub const LocatorArg = struct {
    path: []const u8,
    name: []const u8,
    line: ?u32 = null,
};

fn countParam(comptime name: []const u8, comptime default: u32, comptime maximum: u32, comptime description: ?[]const u8) Param {
    return .{ .name = name, .type = .{ .count = .{ .default = default, .maximum = maximum } }, .description = description };
}

fn choiceParam(comptime E: type, comptime name: []const u8, comptime default: ?E, comptime description: ?[]const u8) Param {
    const values = comptime values: {
        const names = @typeInfo(E).@"enum".field_names;
        var list: [names.len][]const u8 = undefined;
        for (names, &list) |field_name, *value| value.* = field_name;
        break :values list;
    };
    return .{
        .name = name,
        .type = .{ .choice = .{ .values = &values, .default = if (default) |value| @tagName(value) else null } },
        .description = description,
    };
}

const FreshnessArg = enum { current, stale, any };
const ResolutionArg = enum { any, fact, unresolved, approximate };
const DirectionArg = enum { incoming, outgoing, both };
/// How much of each value a result renders. `full` is every recorded field.
/// `compact` renders a subset of the same fields with the same names and
/// types.
const DetailArg = enum { compact, full };
/// `lines` renders each place as one line of text that says only what differs
/// from a current call recorded as a fact.
const ReferencesDetailArg = enum { lines, compact, full };
/// What becomes of claims that come from test code (test_code.zig).
const TestsArg = enum { count, include, only };

/// Arguments shared by several tools.
const shared_params = struct {
    const freshness = choiceParam(FreshnessArg, "freshness", .current, "Which claims to include: those about current unit contents (default), stale ones, or both.");
    const resolution = choiceParam(ResolutionArg, "resolution", .any, null);
    const language = choiceParam(model.Language, "language", null, null);
    const entity_id: Param = .{ .name = "entity_id", .type = .entity_id };
    const name: Param = .{ .name = "name", .type = .string };
    const path: Param = .{ .name = "path", .type = .string };
    const detail = choiceParam(DetailArg, "detail", .compact, "compact (default) renders a subset of the full fields for orientation; " ++
        "full renders every recorded field.");
    const max_response_bytes = countParam("max_response_bytes", 32_000, 2_000_000, "Stop appending whole items once the structured " ++
        "result would exceed this many bytes; the first item is always returned, and the result reports budget_exhausted.");
    const cursor: Param = .{ .name = "cursor", .type = .string, .description = "Opaque next_cursor from an earlier result of this tool; " ++
        "repeat that call's other arguments. Only limit and max_response_bytes may change between pages." };
};

/// Renders a JSON string literal at compile time.
fn jsonString(comptime text: []const u8) []const u8 {
    comptime var out: []const u8 = "\"";
    inline for (text) |c| {
        out = out ++ switch (c) {
            '"' => "\\\"",
            '\\' => "\\\\",
            0...0x1f => @compileError("control character in a tool schema string"),
            else => &[_]u8{c},
        };
    }
    return out ++ "\"";
}

fn inputSchema(comptime params: []const Param) []const u8 {
    comptime var out: []const u8 = "{\"type\":\"object\",\"additionalProperties\":false";
    if (params.len != 0) {
        out = out ++ ",\"properties\":{";
        inline for (params, 0..) |param, i| {
            if (i != 0) out = out ++ ",";
            const body: []const u8 = switch (param.type) {
                .string => "\"type\":\"string\"",
                .entity_id => "\"type\":\"integer\",\"minimum\":0",
                .count => |count| std.fmt.comptimePrint("\"type\":\"integer\",\"minimum\":1,\"maximum\":{d},\"default\":{d}", .{ count.maximum, count.default }),
                .bound => |bound| std.fmt.comptimePrint("\"type\":\"integer\",\"minimum\":1,\"maximum\":{d}", .{bound.maximum}),
                .choice => |choice| choice: {
                    comptime var values: []const u8 = "";
                    inline for (choice.values, 0..) |value, j| values = values ++ (if (j == 0) "" else ",") ++ jsonString(value);
                    break :choice "\"type\":\"string\",\"enum\":[" ++ values ++ "]" ++
                        (if (choice.default) |default| ",\"default\":" ++ jsonString(default) else "");
                },
                .locator => std.fmt.comptimePrint(
                    "\"type\":\"object\",\"additionalProperties\":false,\"properties\":{{" ++
                        "\"path\":{{\"type\":\"string\",\"description\":\"Exact, normalized root-relative path of the source unit.\"}}," ++
                        "\"name\":{{\"type\":\"string\",\"description\":\"Exact definition name.\"}}," ++
                        "\"line\":{{\"type\":\"integer\",\"minimum\":1,\"maximum\":{d},\"description\":\"Optional 1-based line inside the declaration to disambiguate same-name definitions in one unit.\"}}" ++
                        "}},\"required\":[\"path\",\"name\"]",
                    .{std.math.maxInt(u32)},
                ),
            };
            out = out ++ jsonString(param.name) ++ ":{" ++ body ++
                (if (param.description) |description| ",\"description\":" ++ jsonString(description) else "") ++ "}";
        }
        out = out ++ "}";
        comptime var required: []const u8 = "";
        inline for (params) |param| {
            if (param.required) required = required ++ (if (required.len == 0) "" else ",") ++ jsonString(param.name);
        }
        if (required.len != 0) out = out ++ ",\"required\":[" ++ required ++ "]";
    }
    return out ++ "}";
}

fn define(comptime tool: Tool, comptime title: []const u8, comptime description: []const u8, comptime params: []const Param) Definition {
    return .{ .tool = tool, .title = title, .description = description, .params = params, .input_schema = inputSchema(params) };
}

pub const definitions = [_]Definition{
    define(.semidx_health, "Index health", "Report the configured root, the published snapshot's revision and source-state identity, " ++
        "working-copy status against a fresh scan (in_sync, out_of_date, or scan_failed — reported, never repaired; call " ++
        "semidx_sync to repair), source-unit and diagnostic counts, per-language parser availability, and recovery state. " ++
        "compact (default) keeps exactly that; full adds graph entity/assertion counts, per-language producer and " ++
        "coverage details, the last scan outcome, and each opt-in Kotlin and Clojure closed root the published snapshot " ++
        "was analyzed under: closed, or open with a reason and, when known, the path behind it. updates says, without any " ++
        "network access, whether the installed semidx-mcp file still is the running one (restart the agent when it is not) and " ++
        "how old a release build is, with a reminder to look for a newer release after reminder_days. The revision orders this server's own snapshots and identifies no " ++
        "content by itself: source_state_id is what makes two observations of the same source state comparable.", &.{
        shared_params.detail,
    }),
    define(.semidx_outline, "Repository outline", "What is in this repository or directory? List the directories and files directly under one directory, each with counts of " ++
        "source units by language and analysis state, diagnostics by kind, and top-level and nested definitions, without " ++
        "listing any definition. Start orientation here, then call semidx_repo_map with a path_prefix. Bounded; results report truncation.", &.{
        .{ .name = "path_prefix", .type = .string, .description = "Root-relative, '/'-separated directory; omit for the root." },
        shared_params.language,
        countParam("limit", 100, 1000, "Maximum entries."),
        shared_params.max_response_bytes,
        shared_params.cursor,
    }),
    define(.semidx_repo_map, "Repository map", "What do the files here define? List indexed source units with their analysis state and the " ++
        "top-level definitions the graph records in each. Bounded; results report truncation.", &.{
        .{ .name = "path_prefix", .type = .string, .description = "Root-relative, '/'-separated path prefix." },
        shared_params.language,
        countParam("limit", 100, 1000, "Maximum files."),
        countParam("definitions_per_file", 50, 500, null),
        shared_params.detail,
        shared_params.max_response_bytes,
        shared_params.cursor,
    }),
    define(.semidx_find_definitions, "Find definitions", "Where is this function, method or type defined? Find definitions by exact name, root-relative " ++
        "path, language, and role, with path and lines and the " ++
        "producer, resolution, and freshness of each definition's existence claim.", &.{
        .{ .name = "name", .type = .string, .description = "Exact definition name." },
        .{ .name = "path", .type = .string, .description = "Exact root-relative path of the source unit." },
        shared_params.language,
        .{ .name = "role", .type = .string, .description = "Frontend role, such as function, container, class, method, or defn." },
        shared_params.freshness,
        shared_params.resolution,
        countParam("limit", 50, 500, null),
        shared_params.max_response_bytes,
        shared_params.cursor,
    }),
    define(.semidx_references, "References and calls", "Who calls or uses this function, method or type, and on which line? Use it instead of " ++
        "searching for the name: it leaves out other definitions of the same name and counts tests apart. Give name and path, or " ++
        "entity_id. Returns the recorded CALLS and REFERENCES relationships. A call is one occurrence and is listed once. Incoming relationships target the " ++
        "definition; outgoing ones start from it and may be unresolved designators. The separate unresolved_mentions " ++
        "list holds recorded claims whose own producer could not resolve them and which name this definition's exact " ++
        "name in its language: each keeps its unresolved category and reason and names no target, so a mention is a " ++
        "name match over unresolved claims and never a relationship to this definition. unanalyzed_calls lists the places " ++
        "where a call by this name stands in code semidx did not analyze, such as a field initializer or a test block: read " ++
        "those lines, because who calls what there is not known. For outgoing it lists such calls inside this definition.", &.{
        shared_params.entity_id,
        shared_params.name,
        shared_params.path,
        shared_params.language,
        choiceParam(DirectionArg, "direction", .incoming, null),
        shared_params.freshness,
        shared_params.resolution,
        countParam("limit", 100, 1000, null),
        countParam("mention_limit", 50, 500, "Maximum unresolved mentions: recorded claims that name this definition's name and " ++
            "resolved to nothing. They are not relationships to it and are not paged by cursor."),
        choiceParam(ReferencesDetailArg, "detail", .lines, "lines (default) renders one line per place, 'path:line caller', marking in brackets only what " ++
            "is not a current call recorded as a fact, and lists the candidates when the name is defined in several files; compact and full " ++
            "render objects and answer for every definition of the name."),
        choiceParam(TestsArg, "tests", .count, "Claims from test code, told by role, directory, file name, and --test-path: count (default) leaves them " ++
            "out and says how many, include lists them with the rest, only lists nothing else. For a definition that is itself test code they are " ++
            "always listed."),
        shared_params.max_response_bytes,
        shared_params.cursor,
    }),
    define(.semidx_context, "Graph context", "What surrounds this definition: what it calls, what calls it, what contains it? Return a bounded graph neighborhood around an entity (entity_id), a definition name, or a " ++
        "source unit (path): the entity, its unit's analysis state, incoming and outgoing relationships of every " ++
        "kind, the unit's diagnostics, and the entity's last identity event; with depth 2 or 3, also the relationships " ++
        "of the entities those reach.", &.{
        shared_params.entity_id,
        shared_params.name,
        shared_params.path,
        shared_params.language,
        shared_params.freshness,
        choiceParam(DirectionArg, "direction", .both, "Which relationships to list and follow: into each entity, out of it, or both (default)."),
        countParam("depth", 1, 3, "Steps to follow relationships from each focus entity. 1 (default) is the focus's own relationships; " ++
            "2 and 3 add a traversal of the entities they reach, each rendered once and named by id afterwards."),
        countParam("relationship_limit", 50, 500, "Maximum incoming and, separately, outgoing relationships per focus entity, " ++
            "and per entity a traversal expands."),
        countParam("diagnostic_limit", 50, 500, "Maximum diagnostics per focus entity's unit."),
        shared_params.detail,
        shared_params.max_response_bytes,
    }),
    define(.semidx_refresh, "Refresh index", "A compatibility alias for semidx_sync over the same idempotent operation: scan the " ++
        "configured root and compare it with the published snapshot's source-state identity. An unchanged identity keeps the " ++
        "current snapshot, revision, and entity ids untouched; a changed one reconciles and publishes the next snapshot exactly " ++
        "once. A failed refresh keeps the previous snapshot published.", &.{}),
    define(.semidx_sync, "Synchronize with the working copy", "Call it first, every session and after every edit. Scan the configured root and compare it with the published snapshot's " ++
        "source-state identity. An unchanged identity keeps the current snapshot, revision, and entity ids untouched " ++
        "(idempotent); a changed one reconciles through the same incremental path as semidx_refresh and publishes the next " ++
        "snapshot exactly once.", &.{}),
    define(.semidx_rank_context, "Rank context candidates (experimental, opt-in)", "Select a bounded semidx_context-shaped candidate " ++
        "set for `query` and, when Jev ranking is enabled, ask an external TypeSafe Jev model which candidates are most useful for " ++
        "it. The graph alone selects candidates and never resolves anything for Jev; Jev only proposes an order. Every candidate " ++
        "is always returned; only its position and an added `ranking` block ever depend on the provider. On any provider failure " ++
        "this returns the same candidates in their original graph order with `ranking.status = \"unavailable\"`. Only " ++
        "`query`, bounded graph metadata named in ADR 013 D3, and never source text or evidence, ever leave this process.", &.{
        .{ .name = "query", .type = .string, .description = "The question this ranking is for. Sent to the provider verbatim." },
        shared_params.entity_id,
        shared_params.name,
        shared_params.path,
        shared_params.language,
        shared_params.freshness,
        choiceParam(DirectionArg, "direction", .both, "Which relationships to traverse for candidates: into the focus, out of it, or both (default)."),
        countParam("depth", 1, 3, "Steps to follow relationships from each focus entity, as in semidx_context."),
        countParam("relationship_limit", 50, 500, "Maximum relationships considered per entity per pass."),
        countParam("candidate_limit", ranking.default_candidates, ranking.max_candidates, "Maximum candidates selected and ranked."),
        shared_params.max_response_bytes,
    }),
    define(.semidx_call_path, "Shortest call path", "Can this function reach that one, and through which calls? Find one shortest chain of statically established calls from " ++
        "from_entity_id to to_entity_id in the published snapshot, with the call site and producer of every hop. Order the " ++
        "endpoints as the calls go: to ask whether a change in parseCurrency may affect handleInvoice, search from " ++
        "handleInvoice to parseCurrency. Call semidx_sync, resolve both endpoints with semidx_find_definitions, and pass the " ++
        "snapshot.token those lookups returned. Only current fact CALLS between current definitions are steps: unresolved, " ++
        "approximate, stale, and non-call claims never are, and a path is static reachability, not runtime behavior. outcome " ++
        "is found; no_path, complete within the searched facts and any max_hops, which may cite one unresolved call reached on " ++
        "the way that names no target; search_limit_reached, which leaves reachability undetermined; or " ++
        "response_limit_reached. Follow next_step when present. For open-ended exploration of callers use semidx_context " ++
        "with direction incoming.", &.{
        .{ .name = "from_entity_id", .type = .entity_id, .required = true, .description = "The calling definition the path starts at." },
        .{ .name = "to_entity_id", .type = .entity_id, .required = true, .description = "The called definition the path ends at." },
        .{ .name = "snapshot_token", .type = .string, .required = true, .description = "The snapshot.token returned by the " ++
            "semidx_find_definitions calls that produced both ids. A token from another publication or server process is refused." },
        .{ .name = "max_hops", .type = .{ .bound = .{ .maximum = std.math.maxInt(u32) } }, .description = "Most calls the " ++
            "path may have, the bound included. Omit it to search for a path of any length, which is the recommended first call " ++
            "when the question names no bound; 1 asks for a direct call and 2 allows one intermediate definition." },
        countParam("max_response_bytes", 32_000, 2_000_000, "Most bytes of the encoded path or unresolved_example. A proof " ++
            "that does not fit is never cut: it is omitted, and response_limit_reached reports its exact size."),
    }),
    define(.semidx_impact, "Focused impact query (experimental)", "What may break if this definition changes? One request with name and " ++
        "path answers it, without looking the definition up first. Resolve target " ++
        "({path, name, line?}) and optional from ({path, name, line?}) to current definitions in current units (returning " ++
        "resolved, not_found, ambiguous with bounded candidate locations, or unavailable with unit analysis state and " ++
        "diagnostics). For a resolved target, return bounded incoming current facts (direct CALLS before REFERENCES, with " ++
        "repeated entity metadata deduplicated to {id} while preserving distinct call sites) and bounded " ++
        "candidate_unresolved_mentions (same-language unresolved claims matching target.name, labelled as candidates that " ++
        "establish no edge), and unanalyzed_calls, the places where a call by target.name stands in code semidx did not analyze. When from is also resolved, run the shortest current fact CALLS search from from to target in the " ++
        "same snapshot, returning the whole proof or, on no_path, an unresolved_example preferring a reached unresolved call " ++
        "that wrote target.name within the same candidate budget.", &.{
        .{ .name = "target", .type = .locator, .required = true, .description = "The changed or queried definition ({path, name, line?})." },
        .{ .name = "from", .type = .locator, .description = "Optional calling entry definition ({path, name, line?}) to test reachability toward target." },
        .{ .name = "max_hops", .type = .{ .bound = .{ .maximum = std.math.maxInt(u32) } }, .description = "Optional maximum call hops when from is given." },
        countParam("limit", 50, 500, "Maximum incoming current CALLS and REFERENCES facts returned for target (CALLS preferred)."),
        countParam("mention_limit", 50, 500, "Maximum candidate_unresolved_mentions, and maximum unanalyzed_calls, returned for target."),
        shared_params.max_response_bytes,
    }),
};

/// The secret a server generates per process to authenticate its cursors.
pub const CursorKey = Cursor.Key;

/// Which gated tools this server offers.
pub const Availability = struct {
    /// Complete Jev ranking consent (ADR 013 D2).
    jev_ranking: bool = false,
    /// A call-path configuration (Plan 032).
    call_path: bool = false,

    fn offers(self: Availability, tool: Tool) bool {
        return switch (tool) {
            .semidx_rank_context => self.jev_ranking,
            .semidx_call_path, .semidx_impact => self.call_path,
            else => true,
        };
    }
};

/// `availability` gates a tool the same way for both this and
/// `writeToolList`, so a tool omitted from discovery can never be invoked by
/// name (ADR 013 A1): a disabled call gets exactly the same "unknown tool"
/// answer as any name the process never recognized.
pub fn byName(name: []const u8, availability: Availability) ?Tool {
    const tool = std.meta.stringToEnum(Tool, name) orelse return null;
    if (!availability.offers(tool)) return null;
    return tool;
}

pub fn writeToolList(s: *Stringify, availability: Availability) Writer.Error!void {
    try s.beginArray();
    for (definitions) |definition| {
        if (!availability.offers(definition.tool)) continue;
        try s.beginObject();
        try s.objectField("name");
        try s.write(@tagName(definition.tool));
        try s.objectField("title");
        try s.write(definition.title);
        try s.objectField("description");
        try s.write(definition.description);
        try s.objectField("inputSchema");
        try s.beginWriteRaw();
        try s.writer.writeAll(definition.input_schema);
        s.endWriteRaw();
        try s.objectField("annotations");
        try s.beginObject();
        const publishes = definition.tool == .semidx_refresh or definition.tool == .semidx_sync;
        try s.objectField("readOnlyHint");
        try s.write(!publishes);
        if (publishes) {
            // It rebuilds the server's own index and touches no file;
            // repeating it over unchanged files changes nothing.
            try s.objectField("destructiveHint");
            try s.write(false);
            try s.objectField("idempotentHint");
            try s.write(true);
        }
        try s.objectField("openWorldHint");
        try s.write(false);
        try s.endObject();
        try s.endObject();
    }
    try s.endArray();
}

// -- call context -----------------------------------------------------------

pub const Error = error{ToolFailed} || Writer.Error || Allocator.Error;

pub const max_evidence_text_bytes: usize = 400;

pub const LanguageStatus = struct {
    language: model.Language,
    extensions: []const []const u8,
    /// Null when a parser for the language could be created.
    parser_error: ?[]const u8,
    capabilities: semidx.contract.Capabilities,
};

/// What `semidx_health` reports beyond the snapshot.
pub const Status = struct {
    root: []const u8,
    languages: []const LanguageStatus,
    last_scan: semidx.Index.ScanOutcome,
    preflight_scans: u64 = 0,
    recovery: Recovery,
    /// The opt-in closed roots the published snapshot was analyzed under.
    closed_roots: semidx.frontends.closed_roots.Report = .{},
    /// Present only when the server was started with complete Jev ranking
    /// consent (ADR 013 D2). Never carries the API key.
    outbound_projection: ?OutboundProjection = null,
    updates: UpdateStatus,
};

/// What the server knows about updates without a network connection.
pub const UpdateStatus = struct {
    launch: updates.Launch,
    binary: updates.BinaryState,
    release_time: ?i64,
    now_s: i64,
    reminder_days: u32,
};

/// A redacted summary of accepted outbound ranking consent: destination,
/// versioned model, and consented data categories, in their documented order.
/// Never the secret, the query, or any candidate data.
pub const OutboundProjection = struct {
    destination_origin: []const u8,
    model: []const u8,
    categories: [2][]const u8 = .{ "query-text", "graph-metadata" },
};

pub const Recovery = struct {
    /// Times the index was rebuilt after a failed refresh.
    rebuilds: u32,
    /// A rebuilt index exists that the next refresh publishes.
    rebuilt_index_unpublished: bool,
    /// A failed refresh left the index untrusted and the rebuild failed too.
    needs_rebuild: bool,
};

/// Working-copy synchronization state
/// ([ADR 014](../../docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
/// D1): whether a source discovery scan run immediately before this result
/// matched the source-state identity paired with the published snapshot. It
/// is a separate axis from snapshot-relative freshness (`current`/`stale`).
pub const WorkingCopyStatus = enum { in_sync, out_of_date, scan_failed };

pub const Context = struct {
    arena: Allocator,
    snapshot: *const Snapshot,
    /// Whether evidence text may be rendered.
    evidence_text: bool,
    /// The source-state identity paired with `snapshot`, rendered as 64
    /// lowercase hex characters, and the outcome of comparing it with a scan
    /// run immediately before this call. The caller sets these from a real
    /// preflight before invoking a tool; every graph-reading tool other than
    /// `semidx_health` is only ever invoked after a preflight that found
    /// `in_sync`, so `working_copy_status` is `out_of_date` or `scan_failed`
    /// only in a health result.
    source_state_id: []const u8 = &@as([64]u8, @splat('0')),
    working_copy_status: WorkingCopyStatus = .in_sync,
    observed_source_state_id: ?[]const u8 = &@as([64]u8, @splat('0')),
    /// Authenticates the cursors this process issues. Revision numbers start
    /// again in a new process, and a client may hand back anything, so a
    /// cursor is honored only when it verifies under this key.
    cursor_key: Cursor.Key = @splat(0),
    /// Why a call failed, reported as a tool execution error.
    failure: ?[]const u8 = null,
    existence: ?std.AutoHashMapUnmanaged(model.EntityId, usize) = null,
    /// The response budget of a list tool: whole items stop being appended
    /// once the next one would take the structured result past this many
    /// bytes. Null for a tool without one.
    max_response_bytes: ?usize = null,
    /// Items appended under the budget so far.
    admitted: usize = 0,
    /// Set when the budget refused an item. No later item is appended, so what
    /// a list returns is always a prefix of what it selected.
    budget_exhausted: bool = false,
    /// Set for a traversal: every entity rendered in full so far, so each is
    /// rendered once and named by `{id}` afterwards.
    rendered: ?std.AutoHashMapUnmanaged(model.EntityId, void) = null,
    /// Entities added to `rendered` since the current item began, undone when
    /// the budget refuses the item.
    rendered_journal: std.ArrayList(model.EntityId) = .empty,
    /// Set when the server offers `semidx_call_path`. Its results and those
    /// of `semidx_find_definitions` then carry `snapshot.token`.
    call_path: ?CallPathLimits = null,
    /// `--test-path`: root-relative places that are test code besides those
    /// told by convention.
    test_paths: []const []const u8 = &.{},
    /// `--exclude`, as the scan of this call met it; filled for semidx_health.
    excluded: []const ExcludedDirectory = &.{},

    pub fn fail(self: *Context, comptime fmt: []const u8, args: anytype) Error {
        self.failure = try std.fmt.allocPrint(self.arena, fmt, args);
        return error.ToolFailed;
    }

    /// Renders one whole list item on its own with `render(ctx, s, args...)`
    /// and returns its JSON when appending it at `s` keeps the structured
    /// result within the budget, or null when it does not. The first item of
    /// a response is always returned, so a continuation always advances.
    fn item(self: *Context, s: *Stringify, comptime render: anytype, args: anytype) Error!?[]const u8 {
        if (self.budget_exhausted) return null;
        var scratch: Writer.Allocating = .init(self.arena);
        var inner: Stringify = .{ .writer = &scratch.writer };
        self.rendered_journal.clearRetainingCapacity();
        try @call(.auto, render, .{ self, &inner } ++ args);
        const rendered = scratch.written();
        if (self.max_response_bytes) |max| {
            // Every tool result is rendered into one allocating writer, whose
            // buffer holds everything written so far; +1 for a separator.
            if (self.admitted != 0 and s.writer.end + rendered.len + 1 > max) {
                self.budget_exhausted = true;
                if (self.rendered) |*set| {
                    for (self.rendered_journal.items) |id| _ = set.remove(id);
                }
                return null;
            }
        }
        self.admitted += 1;
        return rendered;
    }

    /// Whether `id` is rendered in full elsewhere in this traversal response,
    /// and so is named by `{id}`. Marks it rendered when it is not.
    fn renderOnce(self: *Context, id: model.EntityId) Allocator.Error!bool {
        if (self.rendered) |*set| {
            if ((try set.getOrPut(self.arena, id)).found_existing) return true;
            try self.rendered_journal.append(self.arena, id);
        }
        return false;
    }

    /// `item`, appended to the array open at `s`. Returns whether it was.
    fn append(self: *Context, s: *Stringify, comptime render: anytype, args: anytype) Error!bool {
        const rendered = try self.item(s, render, args) orelse return false;
        try writeRaw(s, rendered);
        return true;
    }

    /// The latest existence assertion recorded for each entity.
    fn existenceOf(self: *Context, id: model.EntityId) Allocator.Error!?model.Assertion {
        if (self.existence == null) {
            var map: std.AutoHashMapUnmanaged(model.EntityId, usize) = .empty;
            for (self.snapshot.assertions, 0..) |assertion, i| {
                switch (assertion.claim) {
                    .entity_exists => |entity| {
                        const slot = try map.getOrPut(self.arena, entity);
                        if (!slot.found_existing or self.snapshot.assertions[slot.value_ptr.*].revision <= assertion.revision) {
                            slot.value_ptr.* = i;
                        }
                    },
                    else => {},
                }
            }
            self.existence = map;
        }
        const index = self.existence.?.get(id) orelse return null;
        return self.snapshot.assertions[index];
    }
};

fn freshnessFilter(arg: FreshnessArg) ?model.Freshness {
    return switch (arg) {
        .current => .current,
        .stale => .stale,
        .any => null,
    };
}

fn resolutionMatches(arg: ResolutionArg, resolution: model.Resolution) bool {
    return switch (arg) {
        .any => true,
        .fact => resolution.category() == .fact,
        .unresolved => resolution.category() == .unresolved,
        .approximate => resolution.category() == .approximate,
    };
}

/// The validated arguments of one tool. Every accessor names a parameter the
/// tool's definition declares and takes its type, default, and maximum from
/// that declaration; naming an undeclared parameter, or reading one as the
/// wrong type, is a compile error.
fn Args(comptime tool: Tool) type {
    return struct {
        const Self = @This();
        const params = definitions[@backingInt(tool)].params;

        ctx: *Context,
        map: ?ObjectMap,

        /// Refuses any argument the definition does not declare.
        fn init(ctx: *Context, map: ?ObjectMap) Error!Self {
            if (map) |object| {
                var keys = object.iterator();
                outer: while (keys.next()) |entry| {
                    for (params) |param| {
                        if (std.mem.eql(u8, entry.key_ptr.*, param.name)) continue :outer;
                    }
                    return ctx.fail("unknown argument \"{s}\"", .{entry.key_ptr.*});
                }
            }
            return .{ .ctx = ctx, .map = map };
        }

        fn declared(comptime name: []const u8, comptime tag: std.meta.Tag(ParamType)) Param {
            for (params) |param| {
                if (!std.mem.eql(u8, param.name, name)) continue;
                if (param.type != tag) @compileError(@tagName(tool) ++ " declares \"" ++ name ++ "\" as " ++ @tagName(param.type));
                return param;
            }
            @compileError(@tagName(tool) ++ " does not declare an argument \"" ++ name ++ "\"");
        }

        fn value(self: Self, name: []const u8) ?std.json.Value {
            return (self.map orelse return null).get(name);
        }

        /// Whether the call gave the argument at all.
        fn given(self: Self, comptime name: []const u8) bool {
            _ = comptime for (params) |param| {
                if (std.mem.eql(u8, param.name, name)) break param;
            } else @compileError(@tagName(tool) ++ " does not declare an argument \"" ++ name ++ "\"");
            return self.value(name) != null;
        }

        /// The named arguments the call did not give, for a hint.
        fn unset(self: Self, comptime names: []const []const u8) Allocator.Error![]const []const u8 {
            var out: std.ArrayList([]const u8) = .empty;
            inline for (names) |name| {
                if (!self.given(name)) try out.append(self.ctx.arena, name);
            }
            return out.items;
        }

        /// The maximum a count argument declares.
        fn maximum(comptime name: []const u8) u32 {
            return comptime declared(name, .count).type.count.maximum;
        }

        fn string(self: Self, comptime name: []const u8) Error!?[]const u8 {
            _ = comptime declared(name, .string);
            return switch (self.value(name) orelse return null) {
                .string => |s| s,
                else => self.ctx.fail("argument \"{s}\" must be a string", .{name}),
            };
        }

        fn count(self: Self, comptime name: []const u8) Error!u32 {
            const bounds = comptime declared(name, .count).type.count;
            const n = switch (self.value(name) orelse return bounds.default) {
                .integer => |n| n,
                else => return self.ctx.fail("argument \"{s}\" must be an integer", .{name}),
            };
            if (n < 1 or n > bounds.maximum) return self.ctx.fail("argument \"{s}\" must be between 1 and {d}", .{ name, bounds.maximum });
            return @intCast(n);
        }

        /// Null when the call did not give it: the caller set no bound.
        fn bound(self: Self, comptime name: []const u8) Error!?u32 {
            const most = comptime declared(name, .bound).type.bound.maximum;
            const n = switch (self.value(name) orelse return null) {
                .integer => |n| n,
                else => return self.ctx.fail("argument \"{s}\" must be an integer", .{name}),
            };
            if (n < 1 or n > most) return self.ctx.fail("argument \"{s}\" must be between 1 and {d}", .{ name, most });
            return @intCast(n);
        }

        /// A required argument read as optional, once every given argument
        /// has been checked.
        fn require(self: Self, comptime name: []const u8, given_value: anytype) Error!@typeInfo(@TypeOf(given_value)).optional.child {
            comptime if (!for (params) |param| {
                if (std.mem.eql(u8, param.name, name)) break param.required;
            } else false) @compileError(@tagName(tool) ++ " does not declare a required argument \"" ++ name ++ "\"");
            return given_value orelse self.ctx.fail("missing required argument \"{s}\"", .{name});
        }

        fn entityId(self: Self, comptime name: []const u8) Error!?model.EntityId {
            _ = comptime declared(name, .entity_id);
            const n = switch (self.value(name) orelse return null) {
                .integer => |n| n,
                else => return self.ctx.fail("argument \"{s}\" must be an integer", .{name}),
            };
            if (n < 0 or n > std.math.maxInt(u32)) return self.ctx.fail("argument \"{s}\" is not an entity id", .{name});
            return @fromBackingInt(@intCast(@as(u32, @intCast(n))));
        }

        /// A choice read as `E`, whose tag names must be the declared values.
        /// Null only when the parameter declares no default and is absent.
        fn choice(self: Self, comptime E: type, comptime name: []const u8) Error!(if (declared(name, .choice).type.choice.default == null) ?E else E) {
            const declaration = comptime declared(name, .choice).type.choice;
            comptime {
                const tags = @typeInfo(E).@"enum".field_names;
                if (tags.len != declaration.values.len) @compileError("\"" ++ name ++ "\" is not declared with the values of " ++ @typeName(E));
                for (tags, declaration.values) |tag, declared_value| {
                    if (!std.mem.eql(u8, tag, declared_value)) @compileError("\"" ++ name ++ "\" is not declared with the values of " ++ @typeName(E));
                }
            }
            const default: ?E = comptime if (declaration.default) |text| std.meta.stringToEnum(E, text).? else null;
            const text = switch (self.value(name) orelse return if (default) |d| d else null) {
                .string => |s| s,
                else => return self.ctx.fail("argument \"{s}\" must be a string", .{name}),
            };
            return std.meta.stringToEnum(E, text) orelse self.ctx.fail("argument \"{s}\" has unsupported value \"{s}\"", .{ name, text });
        }

        fn locator(self: Self, comptime name: []const u8) Error!?LocatorArg {
            _ = comptime declared(name, .locator);
            const obj = switch (self.value(name) orelse return null) {
                .object => |o| o,
                else => return self.ctx.fail("argument \"{s}\" must be an object", .{name}),
            };
            var keys = obj.iterator();
            while (keys.next()) |entry| {
                const k = entry.key_ptr.*;
                if (!std.mem.eql(u8, k, "path") and !std.mem.eql(u8, k, "name") and !std.mem.eql(u8, k, "line")) {
                    return self.ctx.fail("argument \"{s}\" has unknown field \"{s}\"", .{ name, k });
                }
            }
            const path_val = obj.get("path") orelse return self.ctx.fail("argument \"{s}\" is missing required field \"path\"", .{name});
            const path_str = switch (path_val) {
                .string => |s| s,
                else => return self.ctx.fail("argument \"{s}.path\" must be a string", .{name}),
            };
            if (!isValidNormalizedRelativePath(path_str)) {
                return self.ctx.fail("argument \"{s}.path\" must be an exact, normalized root-relative path within the repository root", .{name});
            }
            const name_val = obj.get("name") orelse return self.ctx.fail("argument \"{s}\" is missing required field \"name\"", .{name});
            const name_str = switch (name_val) {
                .string => |s| s,
                else => return self.ctx.fail("argument \"{s}.name\" must be a string", .{name}),
            };
            if (name_str.len == 0) {
                return self.ctx.fail("argument \"{s}.name\" must not be empty", .{name});
            }
            var line_num: ?u32 = null;
            if (obj.get("line")) |line_val| {
                const n = switch (line_val) {
                    .integer => |n| n,
                    else => return self.ctx.fail("argument \"{s}.line\" must be an integer", .{name}),
                };
                if (n < 1 or n > std.math.maxInt(u32)) {
                    return self.ctx.fail("argument \"{s}.line\" must be between 1 and {d}", .{ name, std.math.maxInt(u32) });
                }
                line_num = @intCast(n);
            }
            return .{ .path = path_str, .name = name_str, .line = line_num };
        }
    };
}

pub fn isValidNormalizedRelativePath(path: []const u8) bool {
    if (path.len == 0) return false;
    if (path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') return false;
    for (path) |ch| {
        if (ch == '\\' or ch == 0) return false;
    }
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |seg| {
        if (seg.len == 0) return false;
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

/// Refuses any argument, for tools that take none.
pub fn expectNoArguments(ctx: *Context, arguments: ?ObjectMap) Error!void {
    _ = try Args(.semidx_refresh).init(ctx, arguments);
}

// -- narrowing hints --------------------------------------------------------

const HintAction = enum {
    /// Give one of these arguments to select fewer items.
    narrow,
    /// Give a larger value for one of these arguments.
    raise,
    /// Give a smaller value for one of these arguments.
    lower,
    /// Repeat the call with the returned cursor.
    @"continue",
};

/// Usage guidance for a bounded result: which declared arguments of the same
/// tool narrow, enlarge, or continue a list that was cut. A hint is derived
/// only from which list was cut and which arguments the call gave. It is not
/// a graph claim: it says nothing about the omitted items, and it never
/// changes what a query selects.
const Hints = struct {
    items: std.ArrayList(Hint) = .empty,

    const Hint = struct { list: []const u8, action: HintAction, arguments: []const []const u8 };

    /// Adds a hint once per list and action; a hint naming no argument is
    /// dropped.
    fn add(self: *Hints, arena: Allocator, list: []const u8, action: HintAction, arguments: []const []const u8) Allocator.Error!void {
        if (arguments.len == 0) return;
        for (self.items.items) |hint| {
            if (hint.action == action and std.mem.eql(u8, hint.list, list)) return;
        }
        try self.items.append(arena, .{ .list = list, .action = action, .arguments = arguments });
    }

    /// Writes `narrowing_hints` only when a list was cut, so a complete result
    /// carries none.
    fn write(self: Hints, s: *Stringify) Error!void {
        if (self.items.items.len == 0) return;
        try s.objectField("narrowing_hints");
        try s.beginArray();
        for (self.items.items) |hint| {
            try s.beginObject();
            try s.objectField("list");
            try s.write(hint.list);
            try s.objectField("action");
            try s.write(@tagName(hint.action));
            try s.objectField("arguments");
            try s.write(hint.arguments);
            try s.endObject();
        }
        try s.endArray();
    }
};

// -- cursors ----------------------------------------------------------------

/// A continuation of one tool call over one snapshot. It carries the tool, the
/// snapshot revision, the call's canonical arguments, and the position of the
/// next item in the call's deterministic order.
///
/// The encoding is opaque to clients and authenticated: every cursor carries a
/// tag over all of those fields, keyed by a secret this process generates at
/// startup. A cursor whose tag does not verify — altered, truncated, or issued
/// by another process, whose revision numbers start again — is refused rather
/// than honored, so a page is never a continuation of something the server did
/// not issue. The verified fields must still match the call the cursor arrives
/// with, and the arguments are compared byte for byte, so no two argument sets
/// can be taken for each other.
///
/// The body is `tool` (1 byte), `revision` and `position` (8 bytes each,
/// little-endian), the canonical arguments' length (4 bytes), and those
/// arguments; the tag follows it, and the whole is URL-safe base64 after the
/// prefix.
const Cursor = struct {
    tool: Tool,
    revision: u64,
    position: usize,
    /// `canonicalArguments` of the call that issued it.
    arguments: []const u8,

    const prefix = "sdx2.";
    const Base64 = std.base64.url_safe_no_pad;
    const Mac = std.crypto.auth.siphash.SipHash128(1, 3);
    pub const Key = [Mac.key_length]u8;
    const header_bytes = 1 + 8 + 8 + 4;
    /// Refuses an oversized string before decoding it. A cursor holds the
    /// arguments of the call that issued it, so it grows with their length.
    const max_text_bytes = 8192;

    fn encode(self: Cursor, arena: Allocator, key: *const Key) Allocator.Error![]const u8 {
        const signed = try arena.alloc(u8, header_bytes + self.arguments.len + Mac.mac_length);
        signed[0] = @backingInt(self.tool);
        std.mem.writeInt(u64, signed[1..9], self.revision, .little);
        std.mem.writeInt(u64, signed[9..17], self.position, .little);
        std.mem.writeInt(u32, signed[17..21], @intCast(self.arguments.len), .little);
        @memcpy(signed[header_bytes..][0..self.arguments.len], self.arguments);
        const body = signed[0 .. header_bytes + self.arguments.len];
        Mac.create(signed[body.len..][0..Mac.mac_length], body, key);
        const out = try arena.alloc(u8, prefix.len + Base64.Encoder.calcSize(signed.len));
        @memcpy(out[0..prefix.len], prefix);
        _ = Base64.Encoder.encode(out[prefix.len..], signed);
        return out;
    }

    /// Null for anything this process did not issue, including a cursor whose
    /// fields were changed after it was issued.
    fn decode(arena: Allocator, text: []const u8, key: *const Key) Allocator.Error!?Cursor {
        if (!std.mem.startsWith(u8, text, prefix) or text.len > max_text_bytes) return null;
        const encoded = text[prefix.len..];
        const size = Base64.Decoder.calcSizeForSlice(encoded) catch return null;
        if (size < header_bytes + Mac.mac_length) return null;
        const signed = try arena.alloc(u8, size);
        Base64.Decoder.decode(signed, encoded) catch return null;
        const body = signed[0 .. size - Mac.mac_length];
        var expected: [Mac.mac_length]u8 = undefined;
        Mac.create(&expected, body, key);
        if (!std.crypto.timing_safe.eql([Mac.mac_length]u8, expected, signed[body.len..][0..Mac.mac_length].*)) return null;
        if (body[0] >= std.enums.values(Tool).len) return null;
        const arguments_len = std.mem.readInt(u32, body[17..21], .little);
        if (body.len - header_bytes != arguments_len) return null;
        return .{
            .tool = @fromBackingInt(@intCast(body[0])),
            .revision = std.mem.readInt(u64, body[1..9], .little),
            .position = std.math.cast(usize, std.mem.readInt(u64, body[9..17], .little)) orelse return null,
            .arguments = body[header_bytes..],
        };
    }
};

/// Every argument a tool declares, in declaration order, with its default
/// applied when the call omits it, except those a caller may change between
/// pages (`cursor`, `limit`, `max_response_bytes`).
///
/// Each value is written with its type and, for a string, its length, so no
/// two argument sets encode the same bytes: an absent argument, an empty
/// string, and a string whose text continues into the next argument's are all
/// distinct. A cursor carries these bytes and they are compared byte for byte,
/// so page continuation never depends on a hash.
fn canonicalArguments(comptime tool: Tool, map: ?ObjectMap, arena: Allocator) Allocator.Error![]const u8 {
    const kind = struct {
        const absent: u8 = 0;
        const string: u8 = 1;
        const integer: u8 = 2;
        /// A JSON type argument validation refuses. Unreachable through a tool
        /// call, which validates every argument before reading a cursor.
        const invalid: u8 = 0xff;

        fn writeString(out: *std.ArrayList(u8), a: Allocator, text: []const u8) Allocator.Error!void {
            try out.append(a, string);
            var length: [4]u8 = undefined;
            std.mem.writeInt(u32, &length, @intCast(text.len), .little);
            try out.appendSlice(a, &length);
            try out.appendSlice(a, text);
        }

        fn writeInteger(out: *std.ArrayList(u8), a: Allocator, value: i64) Allocator.Error!void {
            try out.append(a, integer);
            var bytes: [8]u8 = undefined;
            std.mem.writeInt(i64, &bytes, value, .little);
            try out.appendSlice(a, &bytes);
        }
    };

    var out: std.ArrayList(u8) = .empty;
    inline for (definitions[@backingInt(tool)].params) |param| {
        const paged = comptime std.mem.eql(u8, param.name, "cursor") or std.mem.eql(u8, param.name, "limit") or
            std.mem.eql(u8, param.name, "max_response_bytes");
        if (!paged) {
            const given: ?std.json.Value = if (map) |object| object.get(param.name) else null;
            if (given) |value| switch (value) {
                .string => |text| try kind.writeString(&out, arena, text),
                .integer => |n| try kind.writeInteger(&out, arena, n),
                else => try out.append(arena, kind.invalid),
            } else switch (param.type) {
                .count => |count| try kind.writeInteger(&out, arena, count.default),
                .choice => |choice| if (choice.default) |default|
                    try kind.writeString(&out, arena, default)
                else
                    try out.append(arena, kind.absent),
                .string, .entity_id, .bound, .locator => try out.append(arena, kind.absent),
            }
        }
    }
    return out.items;
}

/// The position a paged call starts at: 0 without a cursor, otherwise the
/// position of a cursor this tool issued over the published snapshot for the
/// same canonical arguments. Every mismatch is a tool error naming it.
fn cursorPosition(ctx: *Context, comptime tool: Tool, args: Args(tool)) Error!usize {
    const text = try args.string("cursor") orelse return 0;
    const cursor = try Cursor.decode(ctx.arena, text, &ctx.cursor_key) orelse
        return ctx.fail("cursor is not one this server process issued, or it was changed after it was issued; " ++
            "repeat the call without cursor", .{});
    if (cursor.tool != tool) {
        return ctx.fail("cursor was issued by {t}, not {t}; pass it to {t}", .{ cursor.tool, tool, cursor.tool });
    }
    if (cursor.revision != ctx.snapshot.revision) {
        return ctx.fail("cursor was issued at snapshot revision {d}, but revision {d} is published; repeat the call without cursor " ++
            "to start over on the new snapshot", .{ cursor.revision, ctx.snapshot.revision });
    }
    if (!std.mem.eql(u8, cursor.arguments, try canonicalArguments(tool, args.map, ctx.arena))) {
        return ctx.fail("cursor was issued for different arguments; repeat the call that returned it, changing only cursor, limit, " ++
            "or max_response_bytes", .{});
    }
    return cursor.position;
}

/// Refuses a position past the end, which only an altered cursor can name.
fn checkPosition(ctx: *Context, position: usize, total: usize) Error!void {
    if (position > total) return ctx.fail("cursor position {d} is past the {d} items this call selects", .{ position, total });
}

/// `offset`, and `next_cursor` when items remain after this page, with a
/// `continue` hint for `list`.
fn writePage(ctx: *Context, s: *Stringify, comptime tool: Tool, args: Args(tool), hints: *Hints, list: []const u8, position: usize, returned: usize, total: usize) Error!void {
    try s.objectField("offset");
    try s.write(position);
    const next = position + returned;
    if (next >= total) return;
    const cursor: Cursor = .{
        .tool = tool,
        .revision = ctx.snapshot.revision,
        .position = next,
        .arguments = try canonicalArguments(tool, args.map, ctx.arena),
    };
    try s.objectField("next_cursor");
    try s.write(try cursor.encode(ctx.arena, &ctx.cursor_key));
    try hints.add(ctx.arena, list, .@"continue", &.{"cursor"});
}

/// Writes JSON already rendered by `Context.item` as the next value at `s`.
fn writeRaw(s: *Stringify, rendered: []const u8) Error!void {
    try s.beginWriteRaw();
    try s.writer.writeAll(rendered);
    s.endWriteRaw();
}

/// `budget_exhausted`, and when it is true, `omitted_by_budget`: how many
/// items each list selected within its own limit but did not return.
fn writeBudgetOutcome(ctx: *Context, s: *Stringify, omitted: anytype) Error!void {
    try s.objectField("budget_exhausted");
    try s.write(ctx.budget_exhausted);
    if (ctx.budget_exhausted) {
        try s.objectField("omitted_by_budget");
        try s.write(omitted);
    }
}

/// `name` alone when the call's value for it is below its declared maximum.
fn raisable(comptime tool: Tool, comptime name: []const u8, current: u32) []const []const u8 {
    return if (current < Args(tool).maximum(name)) &.{name} else &.{};
}

// -- rendering --------------------------------------------------------------

/// Opens a structured result with the fields every tool result carries.
pub fn beginStructured(ctx: *Context, s: *Stringify) Error!void {
    return beginSnapshotResult(ctx, s, false);
}

/// `beginStructured`, with `snapshot.token` when `with_token` is set.
fn beginSnapshotResult(ctx: *Context, s: *Stringify, with_token: bool) Error!void {
    try s.beginObject();
    try s.objectField("snapshot");
    try s.beginObject();
    try s.objectField("revision");
    try s.write(ctx.snapshot.revision);
    try s.objectField("source_state_id");
    try protocol.writeString(s, ctx.source_state_id);
    if (with_token) {
        try s.objectField("token");
        try s.write(&snapshotToken(&ctx.cursor_key, ctx.snapshot.revision));
    }
    try s.endObject();
    // The preview publishes no semantic contract; saying so explicitly keeps a
    // client from assuming one.
    try s.objectField("semantic_contract_version");
    try s.write(null);
    try s.objectField("working_copy");
    try s.beginObject();
    try s.objectField("status");
    try s.write(@tagName(ctx.working_copy_status));
    try s.objectField("observed_source_state_id");
    if (ctx.observed_source_state_id) |observed| {
        try protocol.writeString(s, observed);
    } else {
        try s.write(null);
    }
    try s.endObject();
}

/// Lines are 1-based; columns and bytes, rendered only in full, are 0-based.
fn writeRange(s: *Stringify, range: model.SourceRange, detail: DetailArg) Error!void {
    try s.beginObject();
    try s.objectField("start_line");
    try s.write(range.start_row + 1);
    if (detail == .full) {
        try s.objectField("start_column");
        try s.write(range.start_column);
    }
    try s.objectField("end_line");
    try s.write(range.end_row + 1);
    if (detail == .full) {
        try s.objectField("end_column");
        try s.write(range.end_column);
        try s.objectField("start_byte");
        try s.write(range.start_byte);
        try s.objectField("end_byte");
        try s.write(range.end_byte);
    }
    try s.endObject();
}

fn writeProducer(s: *Stringify, producer: model.Producer, detail: DetailArg) Error!void {
    try s.beginObject();
    try s.objectField("name");
    try protocol.writeString(s, producer.name);
    if (detail == .full) {
        try s.objectField("version");
        try protocol.writeString(s, producer.version);
    }
    try s.endObject();
}

/// The category always; compact keeps what is missing from an unresolved
/// claim and an approximate claim's confidence, and drops the prose.
fn writeResolution(s: *Stringify, resolution: model.Resolution, detail: DetailArg) Error!void {
    return writeResolutionExplained(s, resolution, detail == .full);
}

/// `explain` adds the producer's own words for how it resolved the claim or why
/// it could not. Compact leaves them out everywhere but one place: an
/// unresolved mention carries them at every detail level, because a mention is
/// rendered beside a definition of the same name and its reason is what keeps
/// it from reading as a relationship to that definition.
fn writeResolutionExplained(s: *Stringify, resolution: model.Resolution, explain: bool) Error!void {
    try s.beginObject();
    try s.objectField("category");
    try s.write(@tagName(resolution.category()));
    switch (resolution) {
        .fact => |fact| {
            if (explain) {
                try s.objectField("method");
                try protocol.writeString(s, fact.method);
            }
        },
        .unresolved => |unresolved| {
            try s.objectField("missing");
            try s.write(@tagName(unresolved.missing));
            if (explain) {
                try s.objectField("explanation");
                try protocol.writeString(s, unresolved.explanation);
            }
        },
        .approximate => |approximate| {
            if (explain) {
                try s.objectField("basis");
                try protocol.writeString(s, approximate.basis);
            }
            try s.objectField("confidence");
            try s.write(approximate.confidence);
        },
    }
    try s.endObject();
}

fn writeUnitRef(ctx: *Context, s: *Stringify, id: model.SourceUnitId, detail: DetailArg) Error!void {
    try s.beginObject();
    if (detail == .full) {
        try s.objectField("id");
        try s.write(@backingInt(id));
    }
    try s.objectField("path");
    if (ctx.snapshot.unit(id)) |view| try protocol.writeString(s, view.path) else try s.write(null);
    try s.endObject();
}

pub fn writeUnit(ctx: *Context, s: *Stringify, view: semidx.core.graph.SourceUnitView, detail: DetailArg) Error!void {
    _ = ctx;
    try s.beginObject();
    try s.objectField("id");
    try s.write(@backingInt(view.id));
    try s.objectField("path");
    try protocol.writeString(s, view.path);
    try s.objectField("language");
    try s.write(@tagName(view.language));
    try s.objectField("analysis");
    try s.write(@tagName(view.analysis()));
    if (detail == .compact) return s.endObject();
    try s.objectField("file_entity_id");
    try s.write(@backingInt(view.entity));
    try s.objectField("content_revision");
    try s.write(view.content_revision);
    try s.objectField("analysis_revision");
    try s.write(view.analysis_revision);
    try s.endObject();
}

/// Where a claim was observed. The source text a producer recorded for the
/// claim is included only under the opt-in, bounded, and cut at a UTF-8
/// boundary.
fn writeEvidence(ctx: *Context, s: *Stringify, evidence: ?model.SourceEvidence, detail: DetailArg) Error!void {
    const observed = evidence orelse return s.write(null);
    try s.beginObject();
    try s.objectField("unit");
    try writeUnitRef(ctx, s, observed.unit, detail);
    try s.objectField("range");
    try writeRange(s, observed.range, detail);
    try writeSourceText(ctx, s, observed);
    try s.endObject();
}

fn utf8Prefix(bytes: []const u8, max_len: usize) []const u8 {
    var end = @min(bytes.len, max_len);
    while (end > 0 and end < bytes.len and (bytes[end] & 0xC0) == 0x80) end -= 1;
    return bytes[0..end];
}

fn writeSourceText(ctx: *Context, s: *Stringify, observed: model.SourceEvidence) Error!void {
    if (ctx.evidence_text) {
        const prefix = utf8Prefix(observed.text, max_evidence_text_bytes);
        try s.objectField("source_text");
        try s.beginObject();
        try s.objectField("text");
        try protocol.writeString(s, prefix);
        try s.objectField("truncated");
        try s.write(prefix.len < observed.text.len);
        try s.endObject();
    }
}

const EntityShape = enum {
    /// Id, role, name, freshness, and `range` lines in place of `evidence`:
    /// a definition listed under its unit, which gives its kind, language,
    /// and evidence unit. Recorded evidence text stays under the opt-in.
    listed,
    /// The id alone: the entity is already in view, as the focus end of a
    /// compact context relationship.
    id,
    /// Id, kind, role, name, freshness, and evidence path and lines.
    compact,
    /// `compact` plus container path and the existence claim's category,
    /// producer name, and freshness: a compact context focus.
    focus,
    brief,
    full,
};

fn writeEntity(ctx: *Context, s: *Stringify, entity: model.Entity, shape: EntityShape) Error!void {
    try s.beginObject();
    try s.objectField("id");
    try s.write(@backingInt(entity.id));
    if (shape == .id) return s.endObject();
    if (shape != .listed) {
        try s.objectField("kind");
        try s.write(@tagName(entity.kind));
    }
    if (shape == .focus or shape == .brief or shape == .full) {
        try s.objectField("language");
        if (entity.identity.language) |language| try s.write(@tagName(language)) else try s.write(null);
    }
    try s.objectField("role");
    try protocol.writeString(s, entity.identity.role);
    try s.objectField("name");
    if (entity.identity.name) |name| try protocol.writeString(s, name) else try s.write(null);
    try s.objectField("freshness");
    try s.write(@tagName(ctx.snapshot.entityFreshness(entity)));
    if (shape == .listed) {
        if (entity.evidence) |observed| {
            try s.objectField("range");
            try writeRange(s, observed.range, .compact);
            try writeSourceText(ctx, s, observed);
        }
        return s.endObject();
    }
    const detail: DetailArg = if (shape == .compact or shape == .focus) .compact else .full;
    try s.objectField("evidence");
    try writeEvidence(ctx, s, entity.evidence, detail);
    if (shape == .focus or shape == .full) {
        try s.objectField("container_path");
        try s.beginArray();
        for (entity.identity.container_path) |segment| try protocol.writeString(s, segment);
        try s.endArray();
        try s.objectField("existence");
        if (try ctx.existenceOf(entity.id)) |assertion| {
            try s.beginObject();
            if (detail == .full) {
                try s.objectField("assertion_id");
                try s.write(@backingInt(assertion.id));
            }
            try s.objectField("resolution");
            try writeResolution(s, assertion.resolution, detail);
            try s.objectField("producer");
            try writeProducer(s, assertion.producer, detail);
            try s.objectField("freshness");
            try s.write(@tagName(ctx.snapshot.assertionFreshness(assertion)));
            if (detail == .full) {
                try s.objectField("revision");
                try s.write(assertion.revision);
            }
            try s.endObject();
        } else try s.write(null);
    }
    if (shape == .full) {
        try s.objectField("extension");
        try s.beginObject();
        try s.objectField("namespace");
        try protocol.writeString(s, entity.extension.namespace);
        try s.objectField("labels");
        try s.beginArray();
        for (entity.extension.labels) |label| {
            try s.beginObject();
            try s.objectField("key");
            try protocol.writeString(s, label.key);
            try s.objectField("value");
            try protocol.writeString(s, label.value);
            try s.endObject();
        }
        try s.endArray();
        try s.endObject();
        try s.objectField("created_revision");
        try s.write(entity.created_revision);
        try s.objectField("observed_revision");
        try s.write(entity.observed_revision);
    }
    try s.endObject();
}

fn writeEntityRef(ctx: *Context, s: *Stringify, id: model.EntityId, shape: EntityShape) Error!void {
    if (ctx.snapshot.entityById(id)) |entity| return writeEntity(ctx, s, entity, shape);
    // A stale relationship may name an entity that has since been withdrawn.
    try s.beginObject();
    try s.objectField("id");
    try s.write(@backingInt(id));
    try s.objectField("present_in_snapshot");
    try s.write(false);
    try s.endObject();
}

/// Where a traversal found a relationship: the step it was found at and the
/// entity whose relationships were being expanded.
const Step = struct { distance: u32, from: model.EntityId };

/// A compact relationship renders an end already in view (a context focus or
/// a references target) as its id alone and the other end as a compact
/// entity. In a traversal every end is rendered in full once in the response
/// and named by id afterwards. Every detail level keeps the claim's resolution
/// category, producer name, and freshness.
/// The name a producer could not resolve, in the parts it recorded.
///
/// Absent is the normal case for a qualifier and is rendered by leaving the
/// field out: a qualifier the producer did not record is not a null it did.
fn writeDesignator(s: *Stringify, designator: model.Designator) Error!void {
    try s.objectField("designator");
    try s.beginObject();
    try s.objectField("name");
    try protocol.writeString(s, designator.name);
    if (designator.qualifier) |qualifier| {
        try s.objectField("qualifier");
        try protocol.writeString(s, qualifier);
    }
    try s.endObject();
}

/// One recorded claim that names an anchor's name and resolved to nothing.
///
/// It is rendered, never asserted. The item is an assertion already in the
/// snapshot: it keeps its own resolution category, missing part, explanation,
/// producer, freshness and evidence, and it names no target entity, because it
/// has none. Nothing here says the claim calls or references the anchor.
fn writeMention(ctx: *Context, s: *Stringify, assertion: model.Assertion, detail: DetailArg) Error!void {
    const relationship = assertion.relationship().?;
    try s.beginObject();
    try s.objectField("assertion_id");
    try s.write(@backingInt(assertion.id));
    try s.objectField("kind");
    try s.write(@tagName(relationship.kind));
    try s.objectField("source");
    try writeEntityRef(ctx, s, relationship.source, if (detail == .full) .brief else .compact);
    try writeDesignator(s, relationship.target.designator);
    try s.objectField("resolution");
    try writeResolutionExplained(s, assertion.resolution, true);
    try s.objectField("producer");
    try writeProducer(s, assertion.producer, detail);
    try s.objectField("freshness");
    try s.write(@tagName(ctx.snapshot.assertionFreshness(assertion)));
    if (detail == .full) {
        try s.objectField("revision");
        try s.write(assertion.revision);
    }
    try s.objectField("evidence");
    try writeEvidence(ctx, s, assertion.evidence, detail);
    try s.endObject();
}

fn writeRelationship(ctx: *Context, s: *Stringify, assertion: model.Assertion, direction: ?[]const u8, detail: DetailArg, in_view: []const model.EntityId, step: ?Step) Error!void {
    const relationship = assertion.relationship().?;
    const end = struct {
        fn write(c: *Context, w: *Stringify, d: DetailArg, view: []const model.EntityId, id: model.EntityId) Error!void {
            const shape: EntityShape = if (c.rendered != null)
                (if (try c.renderOnce(id)) .id else if (d == .full) .brief else .compact)
            else if (d == .full)
                .brief
            else if (std.mem.indexOfScalar(model.EntityId, view, id) != null) .id else .compact;
            try writeEntityRef(c, w, id, shape);
        }
    };
    try s.beginObject();
    try s.objectField("assertion_id");
    try s.write(@backingInt(assertion.id));
    if (direction) |value| {
        try s.objectField("direction");
        try s.write(value);
    }
    if (step) |found| {
        try s.objectField("distance");
        try s.write(found.distance);
        try s.objectField("from");
        try s.write(@backingInt(found.from));
    }
    try s.objectField("kind");
    try s.write(@tagName(relationship.kind));
    try s.objectField("source");
    try end.write(ctx, s, detail, in_view, relationship.source);
    try s.objectField("target");
    try s.beginObject();
    switch (relationship.target) {
        .entity => |id| {
            try s.objectField("entity");
            try end.write(ctx, s, detail, in_view, id);
        },
        .designator => |designator| try writeDesignator(s, designator),
    }
    try s.endObject();
    try s.objectField("resolution");
    try writeResolution(s, assertion.resolution, detail);
    try s.objectField("producer");
    try writeProducer(s, assertion.producer, detail);
    try s.objectField("freshness");
    try s.write(@tagName(ctx.snapshot.assertionFreshness(assertion)));
    if (detail == .full) {
        try s.objectField("revision");
        try s.write(assertion.revision);
    }
    try s.objectField("evidence");
    try writeEvidence(ctx, s, assertion.evidence, detail);
    try s.endObject();
}

/// The brackets that end a line and say what is not a current fact.
const Marks = struct {
    writer: *Writer,
    open: bool = false,

    fn add(self: *Marks, comptime fmt: []const u8, args: anytype) Error!void {
        try self.writer.writeAll(if (self.open) ", " else " [");
        self.open = true;
        try self.writer.print(fmt, args);
    }

    /// Resolution, freshness, and producer of a claim, each only where it is
    /// not what the answer's `line_format` states for an unmarked line.
    fn addClaim(self: *Marks, ctx: *Context, assertion: model.Assertion, producer: ?[]const u8) Error!void {
        switch (assertion.resolution) {
            .fact => {},
            .unresolved => |unresolved| try self.add("unresolved {t}", .{unresolved.missing}),
            .approximate => |approximate| try self.add("approximate {d}", .{approximate.confidence}),
        }
        try self.addOrigin(ctx, assertion, producer);
    }

    fn addOrigin(self: *Marks, ctx: *Context, assertion: model.Assertion, producer: ?[]const u8) Error!void {
        const freshness = ctx.snapshot.assertionFreshness(assertion);
        if (freshness != .current) try self.add("{t}", .{freshness});
        if (producer == null or !std.mem.eql(u8, producer.?, assertion.producer.name)) try self.add("by {s}", .{assertion.producer.name});
    }

    fn close(self: *Marks) Error!void {
        if (self.open) try self.writer.writeByte(']');
    }
};

fn writePlace(ctx: *Context, w: *Writer, evidence: ?model.SourceEvidence, whole: bool) Error!void {
    const observed = evidence orelse return w.writeAll("(no place)");
    try w.print("{s}:{d}", .{ if (ctx.snapshot.unit(observed.unit)) |view| view.path else "(no path)", observed.range.start_row + 1 });
    if (whole and observed.range.end_row != observed.range.start_row) try w.print("-{d}", .{observed.range.end_row + 1});
}

fn writeLabel(ctx: *Context, w: *Writer, id: model.EntityId) Error!void {
    // A stale relationship may name an entity that has since been withdrawn.
    const entity = ctx.snapshot.entityById(id) orelse return w.print("(withdrawn, id {d})", .{@backingInt(id)});
    if (entity.kind == .file) return w.writeAll("(top level)");
    try w.writeAll(entity.identity.name orelse "(unnamed)");
}

/// `path:first-last name (role, id n)`: a definition the answer is about.
fn writeDefinitionLine(ctx: *Context, s: *Stringify, entity: model.Entity, producer: ?[]const u8) Error!void {
    var text: Writer.Allocating = .init(ctx.arena);
    const w = &text.writer;
    try writePlace(ctx, w, entity.evidence, true);
    try w.writeByte(' ');
    try writeLabel(ctx, w, entity.id);
    try w.print(" ({s}, id {d})", .{ entity.identity.role, @backingInt(entity.id) });
    var marks: Marks = .{ .writer = w };
    if (inTests(ctx, entity.id, entity.evidence)) try marks.add("test", .{});
    if (try ctx.existenceOf(entity.id)) |existence| try marks.addClaim(ctx, existence, producer) else try marks.add("no existence claim", .{});
    try marks.close();
    try protocol.writeString(s, text.written());
}

/// `path:line caller` for a claim that targets the definition, and
/// `path:line -> callee callee-path:line` for one that starts from it.
/// `several` names the definition where the answer is about more than one.
fn writeRelationshipLine(ctx: *Context, s: *Stringify, assertion: model.Assertion, incoming: bool, target: model.EntityId, several: bool, producer: ?[]const u8) Error!void {
    const relationship = assertion.relationship().?;
    var text: Writer.Allocating = .init(ctx.arena);
    const w = &text.writer;
    try writePlace(ctx, w, assertion.evidence, false);
    if (incoming) {
        try w.writeByte(' ');
        try writeLabel(ctx, w, relationship.source);
    } else {
        try w.writeAll(" -> ");
        switch (relationship.target) {
            .entity => |id| {
                try writeLabel(ctx, w, id);
                if (ctx.snapshot.entityById(id)) |entity| {
                    try w.writeByte(' ');
                    try writePlace(ctx, w, entity.evidence, false);
                }
            },
            .designator => |designator| try writeDesignatorText(w, designator),
        }
    }
    var marks: Marks = .{ .writer = w };
    if (several) try marks.add("{s} id {d}", .{ if (incoming) "to" else "from", @backingInt(target) });
    if (relationship.kind != .calls) try marks.add("{t}", .{relationship.kind});
    try marks.addClaim(ctx, assertion, producer);
    try marks.close();
    try protocol.writeString(s, text.written());
}

fn writeDesignatorText(w: *Writer, designator: model.Designator) Error!void {
    if (designator.qualifier) |qualifier| try w.print("{s}.", .{qualifier});
    try w.writeAll(designator.name);
}

/// `path:line writer -> name [n: reason]`. As in the other forms, a mention
/// carries why it did not resolve; a reason is spelled out where it first
/// occurs in the answer and named by its number afterwards.
fn writeMentionLine(ctx: *Context, s: *Stringify, assertion: model.Assertion, reasons: *std.ArrayList([]const u8), producer: ?[]const u8) Error!void {
    const relationship = assertion.relationship().?;
    var text: Writer.Allocating = .init(ctx.arena);
    const w = &text.writer;
    try writePlace(ctx, w, assertion.evidence, false);
    try w.writeByte(' ');
    try writeLabel(ctx, w, relationship.source);
    try w.writeAll(" -> ");
    try writeDesignatorText(w, relationship.target.designator);
    var marks: Marks = .{ .writer = w };
    if (relationship.kind != .calls) try marks.add("{t}", .{relationship.kind});
    switch (assertion.resolution) {
        .unresolved => |unresolved| {
            const reason = try std.fmt.allocPrint(ctx.arena, "{t} unresolved: {s}", .{ unresolved.missing, unresolved.explanation });
            const known = for (reasons.items, 1..) |earlier, number| {
                if (std.mem.eql(u8, earlier, reason)) break number;
            } else null;
            if (known) |number| {
                try marks.add("{d}", .{number});
            } else {
                try reasons.append(ctx.arena, reason);
                try marks.add("{d}: {s}", .{ reasons.items.len, reason });
            }
            try marks.addOrigin(ctx, assertion, producer);
        },
        else => try marks.addClaim(ctx, assertion, producer),
    }
    try marks.close();
    try protocol.writeString(s, text.written());
}

/// Whether a claim is made from test code: by the role of the entity it starts
/// from, or by the path of the unit it was observed in.
fn inTests(ctx: *Context, source: model.EntityId, evidence: ?model.SourceEvidence) bool {
    if (ctx.snapshot.entityById(source)) |entity| {
        if (std.mem.eql(u8, entity.identity.role, test_code.role)) return true;
    }
    const observed = evidence orelse return false;
    const view = ctx.snapshot.unit(observed.unit) orelse return false;
    return test_code.isTestPath(view.path, ctx.test_paths);
}

/// Which claims a `tests` argument leaves out, and how many it did.
const TestFilter = struct {
    arg: TestsArg,
    omitted: usize = 0,

    /// Whether to list a claim about `target`. Only `count` counts what it
    /// leaves out: with `only` the call asked for less.
    fn admits(self: *TestFilter, ctx: *Context, assertion: model.Assertion, target: model.Entity) bool {
        if (self.arg == .include) return true;
        const from_tests = inTests(ctx, assertion.relationship().?.source, assertion.evidence);
        if (self.arg == .only) return from_tests;
        if (!from_tests or inTests(ctx, target.id, target.evidence)) return true;
        self.omitted += 1;
        return false;
    }
};

/// Which calls no relationship covers an answer about `targets` lists: the
/// calls by a target's name, the calls inside a target, or both.
const UnanalyzedCalls = struct {
    by_name: bool,
    inside: bool = false,
    limit: usize,
    tests: TestsArg = .include,
    lines: bool,

    fn targetOf(self: UnanalyzedCalls, targets: []const model.Entity, call: model.UnanalyzedCall, view: semidx.core.graph.SourceUnitView) ?struct { model.Entity, bool } {
        for (targets) |target| {
            if (self.by_name and target.identity.language == view.language) {
                if (target.identity.name) |name| if (std.mem.eql(u8, name, call.name)) return .{ target, false };
            }
            if (!self.inside) continue;
            const evidence = target.evidence orelse continue;
            if (evidence.unit == call.unit and evidence.range.start_row <= call.row and call.row <= evidence.range.end_row) return .{ target, true };
        }
        return null;
    }
};

const UnanalyzedOutcome = struct { total: usize = 0, returned: usize = 0, over_budget: usize = 0 };

/// Writes `unanalyzed_calls` and its totals (ADR 037). They are listed whatever
/// resolution was asked for, because they are not claims: each is a place where
/// this answer may be missing one.
fn writeUnanalyzedCalls(ctx: *Context, s: *Stringify, targets: []const model.Entity, wanted: UnanalyzedCalls) Error!UnanalyzedOutcome {
    var outcome: UnanalyzedOutcome = .{};
    var omitted_in_tests: usize = 0;
    try s.objectField("unanalyzed_calls");
    try s.beginArray();
    for (ctx.snapshot.unanalyzed_calls) |call| {
        const view = ctx.snapshot.unit(call.unit) orelse continue;
        const target, const inside = wanted.targetOf(targets, call, view) orelse continue;
        if (wanted.tests != .include) {
            const from_tests = test_code.isTestPath(view.path, ctx.test_paths);
            if (wanted.tests == .only and !from_tests) continue;
            if (wanted.tests == .count and from_tests and !inTests(ctx, target.id, target.evidence)) {
                omitted_in_tests += 1;
                continue;
            }
        }
        outcome.total += 1;
        if (outcome.total > wanted.limit) continue;
        if (try ctx.append(s, writeUnanalyzedCall, .{ call, view.path, inside, wanted.lines })) outcome.returned += 1 else outcome.over_budget += 1;
    }
    try s.endArray();
    try s.objectField("unanalyzed_calls_total");
    try s.write(outcome.total);
    try s.objectField("unanalyzed_calls_omitted_in_tests");
    try s.write(omitted_in_tests);
    try s.objectField("unanalyzed_calls_truncated");
    try s.write(outcome.returned < outcome.total);
    return outcome;
}

fn countUnanalyzedCalls(ctx: *Context, target: model.Entity) usize {
    const wanted: UnanalyzedCalls = .{ .by_name = true, .limit = 0, .lines = true };
    var count: usize = 0;
    for (ctx.snapshot.unanalyzed_calls) |call| {
        const view = ctx.snapshot.unit(call.unit) orelse continue;
        if (wanted.targetOf(&.{target}, call, view) != null) count += 1;
    }
    return count;
}

/// `path:line`, and `path:line -> name` for a call listed for where it is
/// rather than for what it names.
fn writeUnanalyzedCall(ctx: *Context, s: *Stringify, call: model.UnanalyzedCall, path: []const u8, named: bool, line: bool) Error!void {
    if (line) {
        const place = try std.fmt.allocPrint(ctx.arena, "{s}:{d}", .{ path, call.row + 1 });
        return protocol.writeString(s, if (named) try std.fmt.allocPrint(ctx.arena, "{s} -> {s}", .{ place, call.name }) else place);
    }
    try s.beginObject();
    try s.objectField("path");
    try protocol.writeString(s, path);
    try s.objectField("line");
    try s.write(call.row + 1);
    try s.objectField("name");
    try protocol.writeString(s, call.name);
    try s.endObject();
}

/// Compact drops the unit, which the context focus already names, and the
/// revision.
fn writeDiagnostic(ctx: *Context, s: *Stringify, diagnostic: model.Diagnostic, detail: DetailArg) Error!void {
    try s.beginObject();
    try s.objectField("kind");
    try s.write(@tagName(diagnostic.kind));
    if (detail == .full) {
        try s.objectField("unit");
        if (diagnostic.unit) |unit| try writeUnitRef(ctx, s, unit, .full) else try s.write(null);
    }
    try s.objectField("producer");
    try writeProducer(s, diagnostic.producer, detail);
    try s.objectField("message");
    try protocol.writeString(s, diagnostic.message);
    if (detail == .full) {
        try s.objectField("revision");
        try s.write(diagnostic.revision);
    }
    try s.endObject();
}

pub fn writeDiagnosticCounts(ctx: *Context, s: *Stringify, unit: ?model.SourceUnitId) Error!void {
    var counts = std.enums.EnumArray(model.DiagnosticKind, usize).initFill(0);
    for (ctx.snapshot.diagnostics) |diagnostic| {
        if (unit) |id| {
            if (diagnostic.unit != id) continue;
        }
        counts.getPtr(diagnostic.kind).* += 1;
    }
    try s.beginObject();
    for (std.enums.values(model.DiagnosticKind)) |kind| {
        try s.objectField(@tagName(kind));
        try s.write(counts.get(kind));
    }
    try s.endObject();
}

pub fn writeUnitCounts(ctx: *Context, s: *Stringify) Error!void {
    const snapshot = ctx.snapshot;
    try s.beginObject();
    try s.objectField("total");
    try s.write(snapshot.units.len);
    for (std.enums.values(semidx.core.graph.UnitAnalysis)) |analysis| {
        try s.objectField(@tagName(analysis));
        try s.write(snapshot.countUnits(analysis));
    }
    try s.objectField("by_language");
    try s.beginObject();
    for (std.enums.values(model.Language)) |language| {
        var n: usize = 0;
        for (snapshot.units) |view| {
            if (view.language == language) n += 1;
        }
        try s.objectField(@tagName(language));
        try s.write(n);
    }
    try s.endObject();
    try s.endObject();
}

// -- tools ------------------------------------------------------------------

pub fn health(ctx: *Context, s: *Stringify, arguments: ?ObjectMap, status: Status) Error!void {
    const args = try Args(.semidx_health).init(ctx, arguments);
    const detail = try args.choice(DetailArg, "detail");
    const snapshot = ctx.snapshot;

    try beginStructured(ctx, s);
    try s.objectField("product_version");
    try s.write(protocol.product_version);
    try s.objectField("server");
    try protocol.writeImplementation(s);
    try s.objectField("root");
    try protocol.writeString(s, status.root);
    try s.objectField("evidence_text");
    try s.beginObject();
    try s.objectField("enabled");
    try s.write(ctx.evidence_text);
    try s.objectField("max_bytes");
    try s.write(max_evidence_text_bytes);
    try s.endObject();
    try s.objectField("units");
    try writeUnitCounts(ctx, s);

    if (detail == .full) {
        try s.objectField("graph");
        try s.beginObject();
        try s.objectField("entities");
        try s.beginObject();
        for (std.enums.values(model.EntityKind)) |kind| {
            try s.objectField(@tagName(kind));
            try s.write(snapshot.countEntities(.{ .kind = kind }));
        }
        try s.objectField("stale");
        try s.write(snapshot.countEntities(.{ .freshness = .stale }));
        try s.endObject();
        try s.objectField("assertions");
        try s.beginObject();
        try s.objectField("recorded");
        try s.write(snapshot.assertions.len);
        try s.objectField("current");
        try s.beginObject();
        for (std.enums.values(model.ResolutionCategory)) |category| {
            try s.objectField(@tagName(category));
            try s.write(snapshot.countAssertions(.{ .resolution = category }));
        }
        try s.endObject();
        try s.objectField("stale");
        try s.write(snapshot.countAssertions(.{ .freshness = .stale }));
        try s.endObject();
        try s.endObject();
    }

    try s.objectField("languages");
    try s.beginArray();
    for (status.languages) |language| {
        const capabilities = language.capabilities;
        try s.beginObject();
        try s.objectField("language");
        try s.write(@tagName(language.language));
        try s.objectField("parser");
        try s.beginObject();
        try s.objectField("available");
        try s.write(language.parser_error == null);
        if (language.parser_error) |message| {
            try s.objectField("error");
            try protocol.writeString(s, message);
        }
        try s.endObject();
        if (detail == .full) {
            try s.objectField("extensions");
            try s.write(language.extensions);
            try s.objectField("producer");
            try writeProducer(s, capabilities.producer, .full);
            try s.objectField("entity_roles");
            try s.write(capabilities.entity_roles);
            try s.objectField("relationship_kinds");
            try s.beginArray();
            for (capabilities.relationship_kinds) |kind| try s.write(@tagName(kind));
            try s.endArray();
            try s.objectField("coverage_note");
            try s.write(capabilities.coverage_note);
        }
        try s.endObject();
    }
    try s.endArray();

    try s.objectField("diagnostics");
    try writeDiagnosticCounts(ctx, s, null);
    if (detail == .full) {
        try s.objectField("last_scan");
        try s.write(status.last_scan);
        try s.objectField("preflight_scans");
        try s.write(status.preflight_scans);
        try s.objectField("call_path");
        try s.beginObject();
        try s.objectField("enabled");
        try s.write(ctx.call_path != null);
        try s.objectField("candidate_budget");
        if (ctx.call_path) |cp| try s.write(cp.max_candidates) else try s.write(null);
        try s.endObject();
        try s.objectField("test_code");
        try writeTestCode(ctx, s);
        try s.objectField("excluded");
        try s.beginArray();
        for (ctx.excluded) |entry| {
            try s.beginObject();
            try s.objectField("path");
            try protocol.writeString(s, entry.path);
            try s.objectField("skipped");
            try s.write(entry.skipped);
            try s.endObject();
        }
        try s.endArray();
        try s.objectField("closed_roots");
        try s.beginObject();
        try s.objectField("kotlin");
        try writeClosedRoots(s, status.closed_roots.kotlin);
        try s.objectField("clojure");
        const clojure: []const semidx.frontends.closed_roots.RootState = if (status.closed_roots.clojure) |*root| root[0..1] else &.{};
        try writeClosedRoots(s, clojure);
        try s.endObject();
    }
    try s.objectField("recovery");
    try s.write(status.recovery);
    try s.objectField("updates");
    try writeUpdates(s, status.updates);
    if (status.outbound_projection) |projection| {
        try s.objectField("outbound_projection");
        try s.beginObject();
        try s.objectField("destination_origin");
        try protocol.writeString(s, projection.destination_origin);
        try s.objectField("model");
        try protocol.writeString(s, projection.model);
        try s.objectField("categories");
        try s.write(projection.categories);
        try s.endObject();
    }
    try s.objectField("budget");
    try s.beginObject();
    try s.objectField("detail");
    try s.write(@tagName(detail));
    try s.endObject();
    try s.endObject();
}

/// A directory named by `--exclude`, and whether the scan of this call met it.
/// One that was not met is absent or, most likely, misspelled.
pub const ExcludedDirectory = struct {
    path: []const u8,
    skipped: bool,
};

/// The rule behind the `tests` argument of semidx_references. A configured
/// place without units is most likely a typo, so its count is shown.
fn writeTestCode(ctx: *Context, s: *Stringify) Error!void {
    try s.beginObject();
    try s.objectField("role");
    try s.write(test_code.role);
    try s.objectField("directories");
    try s.write(test_code.directories);
    try s.objectField("source_sets");
    try s.write("src/*" ++ test_code.source_set_suffix);
    try s.objectField("file_names");
    try s.write(test_code.file_names);
    try s.objectField("configured");
    try s.beginArray();
    for (ctx.test_paths) |place| {
        var units: usize = 0;
        for (ctx.snapshot.units) |view| {
            if (test_code.isUnder(view.path, place)) units += 1;
        }
        try s.beginObject();
        try s.objectField("path");
        try protocol.writeString(s, place);
        try s.objectField("units");
        try s.write(units);
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
}

fn writeUpdates(s: *Stringify, status: UpdateStatus) Error!void {
    try s.beginObject();
    try s.objectField("running_binary");
    try writeRunningBinary(s, status);

    const build_age = updates.age(status.release_time, status.now_s);
    const reminder = updates.remind(build_age, status.reminder_days);
    try s.objectField("release");
    try s.beginObject();
    try s.objectField("released_at");
    if (status.release_time) |time| {
        var buffer: [10]u8 = undefined;
        try s.write(updates.formatDate(&buffer, time));
    } else try s.write(null);
    try s.objectField("age_days");
    switch (build_age) {
        .days => |days| try s.write(days),
        else => try s.write(null),
    }
    switch (build_age) {
        .source_build => {
            try s.objectField("reason");
            try s.write("a source build carries no release time");
        },
        .clock_before_release => {
            try s.objectField("reason");
            try s.write("the system clock is earlier than the release time");
        },
        .days => {},
    }
    try s.objectField("reminder_days");
    try s.write(status.reminder_days);
    try s.objectField("reminder");
    try s.write(reminder);
    if (reminder) {
        try s.objectField("action");
        try s.write(updates.update_action);
    }
    try s.endObject();
    try s.endObject();
}

/// Whether the file the server was started from is still the one running.
pub fn writeRunningBinary(s: *Stringify, status: UpdateStatus) Error!void {
    try s.beginObject();
    try s.objectField("state");
    try s.write(@tagName(status.binary));
    switch (status.launch) {
        .known => |known| {
            try s.objectField("path");
            try protocol.writeString(s, known.path);
        },
        .unknown => |reason| {
            try s.objectField("reason");
            try s.write(reason);
        },
    }
    switch (status.binary) {
        .replaced => {
            try s.objectField("message");
            try s.write("A different semidx-mcp is installed than the one running.");
            try s.objectField("action");
            try s.write(updates.restart_action);
        },
        .missing => {
            try s.objectField("message");
            try s.write("The file this server was started from has been removed.");
            try s.objectField("action");
            try s.write(updates.restart_action);
        },
        .current, .unknown => {},
    }
    try s.endObject();
}

/// One language's opt-in closed roots: `enabled` is false and `roots` empty
/// when the option is off. An open root carries the reason and, when it is
/// known, the root-relative path behind it.
fn writeClosedRoots(s: *Stringify, roots: []const semidx.frontends.closed_roots.RootState) Error!void {
    try s.beginObject();
    try s.objectField("enabled");
    try s.write(roots.len > 0);
    try s.objectField("roots");
    try s.beginArray();
    for (roots) |root| {
        try s.beginObject();
        try s.objectField("path");
        try protocol.writeString(s, root.path);
        try s.objectField("state");
        try s.write(if (root.open == null) "closed" else "open");
        if (root.open) |open| {
            try s.objectField("reason");
            try s.write(@tagName(open.reason));
            if (open.path) |path| {
                try s.objectField("reason_path");
                try protocol.writeString(s, path);
            }
        }
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
}

fn lessPath(snapshot: *const Snapshot, a: usize, b: usize) bool {
    return std.mem.lessThan(u8, snapshot.units[a].path, snapshot.units[b].path);
}

/// Counts of source units and what the graph records in them, summed over the
/// units under one outline entry. Definitions are current definitions, split
/// as the repository map splits them.
const OutlineCounts = struct {
    units: usize = 0,
    languages: std.enums.EnumArray(model.Language, usize) = .initFill(0),
    analysis: std.enums.EnumArray(semidx.core.graph.UnitAnalysis, usize) = .initFill(0),
    diagnostics: std.enums.EnumArray(model.DiagnosticKind, usize) = .initFill(0),
    top_level_definitions: usize = 0,
    nested_definitions: usize = 0,

    fn add(self: *OutlineCounts, view: semidx.core.graph.SourceUnitView, unit: OutlineCounts) void {
        self.units += 1;
        self.languages.getPtr(view.language).* += 1;
        self.analysis.getPtr(view.analysis()).* += 1;
        for (std.enums.values(model.DiagnosticKind)) |kind| self.diagnostics.getPtr(kind).* += unit.diagnostics.get(kind);
        self.top_level_definitions += unit.top_level_definitions;
        self.nested_definitions += unit.nested_definitions;
    }

    /// A file entry leaves out what its unit already says.
    fn write(self: OutlineCounts, s: *Stringify, per_unit: bool) Error!void {
        try s.beginObject();
        if (per_unit) {
            try s.objectField("units");
            try s.write(self.units);
            inline for (.{ .{ "languages", &self.languages }, .{ "analysis", &self.analysis } }) |field| {
                try s.objectField(field[0]);
                try s.beginObject();
                for (std.enums.values(@TypeOf(field[1].*).Key)) |key| {
                    try s.objectField(@tagName(key));
                    try s.write(field[1].get(key));
                }
                try s.endObject();
            }
        }
        try s.objectField("diagnostics");
        try s.beginObject();
        for (std.enums.values(model.DiagnosticKind)) |kind| {
            try s.objectField(@tagName(kind));
            try s.write(self.diagnostics.get(kind));
        }
        try s.endObject();
        try s.objectField("top_level_definitions");
        try s.write(self.top_level_definitions);
        try s.objectField("nested_definitions");
        try s.write(self.nested_definitions);
        try s.endObject();
    }
};

/// Diagnostic and current definition counts of every unit, in one pass over
/// the snapshot each.
fn unitCounts(ctx: *Context) Allocator.Error!std.AutoHashMapUnmanaged(model.SourceUnitId, OutlineCounts) {
    var counts: std.AutoHashMapUnmanaged(model.SourceUnitId, OutlineCounts) = .empty;
    for (ctx.snapshot.units) |view| try counts.put(ctx.arena, view.id, .{});
    for (ctx.snapshot.diagnostics) |diagnostic| {
        const unit = counts.getPtr(diagnostic.unit orelse continue) orelse continue;
        unit.diagnostics.getPtr(diagnostic.kind).* += 1;
    }
    var found = ctx.snapshot.entitiesMatching(.{ .kind = .definition });
    while (found.next()) |entity| {
        const id = switch (entity.identity.scope) {
            .unit => |id| id,
            .repository => continue,
        };
        const unit = counts.getPtr(id) orelse continue;
        if (entity.identity.container_path.len == 0) unit.top_level_definitions += 1 else unit.nested_definitions += 1;
    }
    return counts;
}

const OutlineEntry = struct {
    name: []const u8,
    /// The file's unit; null for a directory.
    unit: ?semidx.core.graph.SourceUnitView,
    counts: OutlineCounts = .{},

    fn less(_: void, a: OutlineEntry, b: OutlineEntry) bool {
        return std.mem.lessThan(u8, a.name, b.name);
    }
};

pub fn outline(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    const args = try Args(.semidx_outline).init(ctx, arguments);
    const prefix = std.mem.trimEnd(u8, try args.string("path_prefix") orelse "", "/");
    const language = try args.choice(model.Language, "language");
    const limit = try args.count("limit");
    const max_bytes = try args.count("max_response_bytes");
    ctx.max_response_bytes = max_bytes;
    const directory = if (prefix.len == 0) "" else try std.mem.concat(ctx.arena, u8, &.{ prefix, "/" });

    const counts = try unitCounts(ctx);
    var totals: OutlineCounts = .{};
    var entries: std.ArrayList(OutlineEntry) = .empty;
    var by_name: std.StringHashMapUnmanaged(usize) = .empty;
    for (ctx.snapshot.units) |view| {
        if (!std.mem.startsWith(u8, view.path, directory)) continue;
        if (language) |l| {
            if (view.language != l) continue;
        }
        const unit = counts.get(view.id).?;
        totals.add(view, unit);
        const rest = view.path[directory.len..];
        if (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
            const slot = try by_name.getOrPut(ctx.arena, rest[0..slash]);
            if (!slot.found_existing) {
                slot.value_ptr.* = entries.items.len;
                try entries.append(ctx.arena, .{ .name = rest[0..slash], .unit = null });
            }
            entries.items[slot.value_ptr.*].counts.add(view, unit);
        } else {
            var entry: OutlineEntry = .{ .name = rest, .unit = view };
            entry.counts.add(view, unit);
            try entries.append(ctx.arena, entry);
        }
    }
    std.mem.sort(OutlineEntry, entries.items, {}, OutlineEntry.less);
    const position = try cursorPosition(ctx, .semidx_outline, args);
    try checkPosition(ctx, position, entries.items.len);

    try beginStructured(ctx, s);
    try s.objectField("path_prefix");
    try protocol.writeString(s, directory);
    try s.objectField("entries");
    try s.beginArray();
    const page = entries.items[position..@min(entries.items.len, position + limit)];
    var returned: usize = 0;
    for (page) |entry| {
        if (!try ctx.append(s, writeOutlineEntry, .{ directory, entry })) break;
        returned += 1;
    }
    try s.endArray();
    try s.objectField("entries_total");
    try s.write(entries.items.len);
    try s.objectField("truncated");
    try s.write(returned < entries.items.len);
    try s.objectField("totals");
    try totals.write(s, true);
    try writeBudgetOutcome(ctx, s, .{ .entries = page.len - returned });
    var hints: Hints = .{};
    try writePage(ctx, s, .semidx_outline, args, &hints, if (ctx.budget_exhausted) "response" else "entries", position, returned, entries.items.len);
    const narrow = try std.mem.concat(ctx.arena, []const u8, &.{ &.{"path_prefix"}, try args.unset(&.{"language"}) });
    if (position + limit < entries.items.len) {
        try hints.add(ctx.arena, "entries", .narrow, narrow);
        try hints.add(ctx.arena, "entries", .raise, raisable(.semidx_outline, "limit", limit));
    }
    if (ctx.budget_exhausted) {
        try hints.add(ctx.arena, "response", .narrow, narrow);
        try hints.add(ctx.arena, "response", .raise, raisable(.semidx_outline, "max_response_bytes", max_bytes));
    }
    try hints.write(s);
    try s.objectField("budget");
    try s.write(.{ .limit = limit, .max_response_bytes = max_bytes });
    try s.endObject();
}

fn writeOutlineEntry(ctx: *Context, s: *Stringify, directory: []const u8, entry: OutlineEntry) Error!void {
    try s.beginObject();
    try s.objectField("name");
    try protocol.writeString(s, entry.name);
    try s.objectField("path");
    try protocol.writeString(s, try std.mem.concat(ctx.arena, u8, &.{ directory, entry.name, if (entry.unit == null) "/" else "" }));
    try s.objectField("type");
    try s.write(if (entry.unit == null) "directory" else "file");
    if (entry.unit) |view| {
        try s.objectField("unit");
        try writeUnit(ctx, s, view, .compact);
    }
    try s.objectField("counts");
    try entry.counts.write(s, entry.unit == null);
    try s.endObject();
}

pub fn repoMap(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    const args = try Args(.semidx_repo_map).init(ctx, arguments);
    const prefix = try args.string("path_prefix");
    const language = try args.choice(model.Language, "language");
    const limit = try args.count("limit");
    const per_file = try args.count("definitions_per_file");
    const detail = try args.choice(DetailArg, "detail");
    const max_bytes = try args.count("max_response_bytes");
    ctx.max_response_bytes = max_bytes;
    const snapshot = ctx.snapshot;

    var order: std.ArrayList(usize) = .empty;
    for (snapshot.units, 0..) |view, i| {
        if (prefix) |p| {
            if (!std.mem.startsWith(u8, view.path, p)) continue;
        }
        if (language) |l| {
            if (view.language != l) continue;
        }
        try order.append(ctx.arena, i);
    }
    std.mem.sort(usize, order.items, snapshot, lessPath);
    const position = try cursorPosition(ctx, .semidx_repo_map, args);
    try checkPosition(ctx, position, order.items.len);

    var hints: Hints = .{};
    try beginStructured(ctx, s);
    try s.objectField("files");
    try s.beginArray();
    const page = order.items[position..@min(order.items.len, position + limit)];
    var returned: usize = 0;
    for (page) |i| {
        var definitions_truncated = false;
        if (!try ctx.append(s, writeMapFile, .{ snapshot.units[i], detail, per_file, &definitions_truncated })) break;
        returned += 1;
        if (definitions_truncated) {
            try hints.add(ctx.arena, "definitions", .raise, raisable(.semidx_repo_map, "definitions_per_file", per_file));
        }
    }
    try s.endArray();
    try s.objectField("files_total");
    try s.write(order.items.len);
    try s.objectField("truncated");
    try s.write(returned < order.items.len);
    try writeBudgetOutcome(ctx, s, .{ .files = page.len - returned });
    try writePage(ctx, s, .semidx_repo_map, args, &hints, if (ctx.budget_exhausted) "response" else "files", position, returned, order.items.len);
    const narrow = try args.unset(&.{ "path_prefix", "language" });
    if (position + limit < order.items.len) {
        try hints.add(ctx.arena, "files", .narrow, narrow);
        try hints.add(ctx.arena, "files", .raise, raisable(.semidx_repo_map, "limit", limit));
    }
    if (ctx.budget_exhausted) {
        try hints.add(ctx.arena, "response", .narrow, narrow);
        try hints.add(ctx.arena, "response", .raise, raisable(.semidx_repo_map, "max_response_bytes", max_bytes));
        try hints.add(ctx.arena, "response", .lower, if (per_file > 1) &.{"definitions_per_file"} else &.{});
    }
    try hints.write(s);
    try s.objectField("budget");
    try s.write(.{ .detail = detail, .limit = limit, .definitions_per_file = per_file, .max_response_bytes = max_bytes });
    try s.endObject();
}

/// One repository map file: its unit, diagnostic counts, and top-level
/// definitions. Sets `definitions_truncated` when `per_file` cut them.
fn writeMapFile(ctx: *Context, s: *Stringify, view: semidx.core.graph.SourceUnitView, detail: DetailArg, per_file: u32, definitions_truncated: *bool) Error!void {
    try s.beginObject();
    try s.objectField("unit");
    try writeUnit(ctx, s, view, detail);
    try s.objectField("diagnostics");
    try writeDiagnosticCounts(ctx, s, view.id);

    var top_level: usize = 0;
    var nested: usize = 0;
    try s.objectField("definitions");
    try s.beginArray();
    var found = ctx.snapshot.entitiesMatching(.{ .kind = .definition, .scope = .{ .unit = view.id } });
    while (found.next()) |entity| {
        if (entity.identity.container_path.len != 0) {
            nested += 1;
            continue;
        }
        top_level += 1;
        if (top_level <= per_file) try writeEntity(ctx, s, entity, if (detail == .full) .brief else .listed);
    }
    try s.endArray();
    try s.objectField("top_level_definitions_total");
    try s.write(top_level);
    try s.objectField("definitions_truncated");
    try s.write(top_level > per_file);
    try s.objectField("nested_definitions_total");
    try s.write(nested);
    try s.endObject();
    definitions_truncated.* = top_level > per_file;
}

pub fn findDefinitions(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    const args = try Args(.semidx_find_definitions).init(ctx, arguments);
    const filter: Snapshot.EntityFilter = .{
        .kind = .definition,
        .name = try args.string("name"),
        .path = try args.string("path"),
        .role = try args.string("role"),
        .language = try args.choice(model.Language, "language"),
        .freshness = freshnessFilter(try args.choice(FreshnessArg, "freshness")),
    };
    const resolution = try args.choice(ResolutionArg, "resolution");
    const limit = try args.count("limit");
    const max_bytes = try args.count("max_response_bytes");
    ctx.max_response_bytes = max_bytes;
    const position = try cursorPosition(ctx, .semidx_find_definitions, args);

    // The token binds ids from this lookup to this snapshot and process for
    // semidx_call_path, and is rendered only where that tool is offered.
    try beginSnapshotResult(ctx, s, ctx.call_path != null);
    try s.objectField("definitions");
    try s.beginArray();
    var total: usize = 0;
    var returned: usize = 0;
    var omitted: usize = 0;
    var found = ctx.snapshot.entitiesMatching(filter);
    while (found.next()) |entity| {
        if (resolution != .any) {
            const existence = try ctx.existenceOf(entity.id) orelse continue;
            if (!resolutionMatches(resolution, existence.resolution)) continue;
        }
        total += 1;
        if (total <= position or total > position + limit) continue;
        if (try ctx.append(s, writeEntity, .{ entity, EntityShape.full })) returned += 1 else omitted += 1;
    }
    try s.endArray();
    try checkPosition(ctx, position, total);
    try s.objectField("total");
    try s.write(total);
    try s.objectField("truncated");
    try s.write(returned < total);
    try writeBudgetOutcome(ctx, s, .{ .definitions = omitted });
    var hints: Hints = .{};
    try writePage(ctx, s, .semidx_find_definitions, args, &hints, if (ctx.budget_exhausted) "response" else "definitions", position, returned, total);
    const unset = try args.unset(&.{ "name", "path", "language", "role" });
    const narrow = if (resolution == .any) try std.mem.concat(ctx.arena, []const u8, &.{ unset, &.{"resolution"} }) else unset;
    if (position + limit < total) {
        try hints.add(ctx.arena, "definitions", .narrow, narrow);
        try hints.add(ctx.arena, "definitions", .raise, raisable(.semidx_find_definitions, "limit", limit));
    }
    if (ctx.budget_exhausted) {
        try hints.add(ctx.arena, "response", .narrow, narrow);
        try hints.add(ctx.arena, "response", .raise, raisable(.semidx_find_definitions, "max_response_bytes", max_bytes));
    }
    try hints.write(s);
    try s.objectField("budget");
    try s.write(.{ .limit = limit, .max_response_bytes = max_bytes });
    try s.endObject();
}

const max_targets: usize = 50;

/// The entities a references or context call is about.
fn selectTargets(ctx: *Context, args: anytype, freshness: ?model.Freshness, allow_path_only: bool) Error![]model.Entity {
    const id = try args.entityId("entity_id");
    const name = try args.string("name");
    const path = try args.string("path");
    const language = try args.choice(model.Language, "language");

    var targets: std.ArrayList(model.Entity) = .empty;
    if (id) |entity_id| {
        if (name != null or path != null or language != null) {
            return ctx.fail("give either entity_id or name/path/language, not both", .{});
        }
        const entity = ctx.snapshot.entityById(entity_id) orelse
            return ctx.fail("no entity with id {d} in snapshot revision {d}", .{ @backingInt(entity_id), ctx.snapshot.revision });
        try targets.append(ctx.arena, entity);
        return targets.items;
    }
    if (name == null) {
        if (allow_path_only) {
            if (path) |p| {
                const view = ctx.snapshot.unitByPath(p) orelse
                    return ctx.fail("no source unit at path \"{s}\" in snapshot revision {d}", .{ p, ctx.snapshot.revision });
                try targets.append(ctx.arena, ctx.snapshot.entityById(view.entity).?);
                return targets.items;
            }
            return ctx.fail("give entity_id, name, or path", .{});
        }
        return ctx.fail("give entity_id or name", .{});
    }
    var found = ctx.snapshot.entitiesMatching(.{
        .kind = .definition,
        .name = name,
        .path = path,
        .language = language,
        .freshness = freshness,
    });
    while (found.next()) |entity| try targets.append(ctx.arena, entity);
    return targets.items;
}

fn inSeveralUnits(entities: []const model.Entity) bool {
    var first: ?model.SourceUnitId = null;
    for (entities) |entity| {
        const observed = entity.evidence orelse continue;
        if (first) |unit| {
            if (observed.unit != unit) return true;
        } else first = observed.unit;
    }
    return false;
}

/// The answer to a name that several files define: which definitions there are,
/// code before tests, and no relationships. Their list is left out rather than
/// empty, so nothing reads as a definition without callers.
fn writeCandidates(ctx: *Context, s: *Stringify, args: anytype, found: []const model.Entity, producer: ?[]const u8, max_bytes: u32) Error!void {
    try beginStructured(ctx, s);
    try s.objectField("ambiguous_name");
    try s.write(true);
    try s.objectField("message");
    try s.write("Several files define this name. Repeat the call with the path or the entity_id of the one you mean.");
    try s.objectField("candidates");
    try s.beginArray();
    var returned: usize = 0;
    for ([_]bool{ false, true }) |tests| {
        for (found) |entity| {
            if (inTests(ctx, entity.id, entity.evidence) != tests or returned == max_targets) continue;
            if (try ctx.append(s, writeDefinitionLine, .{ entity, producer })) returned += 1;
        }
    }
    try s.endArray();
    try s.objectField("candidates_total");
    try s.write(found.len);
    try s.objectField("candidates_truncated");
    try s.write(returned < found.len);
    try writeBudgetOutcome(ctx, s, .{ .candidates = @min(found.len, max_targets) - returned });
    var hints: Hints = .{};
    try hints.add(ctx.arena, "candidates", .narrow, try std.mem.concat(ctx.arena, []const u8, &.{ &.{"entity_id"}, try args.unset(&.{ "path", "language" }) }));
    try hints.write(s);
    try s.objectField("budget");
    try s.write(.{ .detail = ReferencesDetailArg.lines, .target_limit = max_targets, .max_response_bytes = max_bytes });
    try s.endObject();
}

pub fn references(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    const args = try Args(.semidx_references).init(ctx, arguments);
    const direction = try args.choice(DirectionArg, "direction");
    const freshness = freshnessFilter(try args.choice(FreshnessArg, "freshness"));
    const resolution = try args.choice(ResolutionArg, "resolution");
    const limit = try args.count("limit");
    const mention_limit = try args.count("mention_limit");
    const form = try args.choice(ReferencesDetailArg, "detail");
    const detail: DetailArg = if (form == .full) .full else .compact;
    const tests = try args.choice(TestsArg, "tests");
    const max_bytes = try args.count("max_response_bytes");
    ctx.max_response_bytes = max_bytes;
    const targets = try selectTargets(ctx, args, freshness, false);
    const shown_targets = targets[0..@min(targets.len, max_targets)];
    const position = try cursorPosition(ctx, .semidx_references, args);

    // An unmarked line speaks for the producer that recorded the definition.
    const producer: ?[]const u8 = if (form != .lines or targets.len == 0) null else if (try ctx.existenceOf(targets[0].id)) |existence| existence.producer.name else null;
    if (form == .lines and inSeveralUnits(targets)) return writeCandidates(ctx, s, args, targets, producer, max_bytes);

    try beginStructured(ctx, s);
    if (form == .lines) {
        try s.objectField("line_format");
        try protocol.writeString(s, try std.fmt.allocPrint(ctx.arena, "path:line caller, or path:line -> callee; a line without brackets is a current call recorded as a fact by {s}", .{producer orelse "the producer it names"}));
    }
    try s.objectField("targets");
    try s.beginArray();
    // Targets are bounded by `max_targets` alone and repeated on every page,
    // so the budget and its first always-admitted item are the
    // relationships'. Compact names a relationship end that is a target by id.
    var in_view: std.ArrayList(model.EntityId) = .empty;
    for (shown_targets) |target| {
        if (form == .lines) {
            try writeDefinitionLine(ctx, s, target, producer);
            continue;
        }
        try writeEntity(ctx, s, target, if (detail == .full) .full else .focus);
        if (detail == .compact) try in_view.append(ctx.arena, target.id);
    }
    try s.endArray();
    try s.objectField("targets_total");
    try s.write(targets.len);
    try s.objectField("targets_truncated");
    try s.write(targets.len > max_targets);

    var seen: std.AutoHashMapUnmanaged(model.AssertionId, void) = .empty;
    var total: usize = 0;
    var returned: usize = 0;
    var omitted: usize = 0;
    var test_filter: TestFilter = .{ .arg = tests };
    try s.objectField("relationships");
    try s.beginArray();
    for (shown_targets) |target| {
        const passes = [_]struct { name: []const u8, enabled: bool, filter: Snapshot.RelationshipFilter }{
            .{ .name = "incoming", .enabled = direction != .outgoing, .filter = .{ .target = target.id, .reference_query = true, .freshness = freshness } },
            .{ .name = "outgoing", .enabled = direction != .incoming, .filter = .{ .source = target.id, .reference_query = true, .freshness = freshness } },
        };
        for (passes) |pass| {
            if (!pass.enabled) continue;
            var found = ctx.snapshot.relationships(pass.filter);
            while (found.next()) |assertion| {
                if (!resolutionMatches(resolution, assertion.resolution)) continue;
                // A recursive call is incoming and outgoing at once; it is
                // still one occurrence.
                if ((try seen.getOrPut(ctx.arena, assertion.id)).found_existing) continue;
                if (!test_filter.admits(ctx, assertion, target)) continue;
                total += 1;
                if (total <= position or total > position + limit) continue;
                const appended = if (form == .lines)
                    try ctx.append(s, writeRelationshipLine, .{ assertion, pass.filter.target != null, target.id, shown_targets.len > 1, producer })
                else
                    try ctx.append(s, writeRelationship, .{ assertion, @as(?[]const u8, pass.name), detail, @as([]const model.EntityId, in_view.items), @as(?Step, null) });
                if (appended) returned += 1 else omitted += 1;
            }
        }
    }
    try s.endArray();
    try checkPosition(ctx, position, total);
    try s.objectField("relationships_total");
    try s.write(total);
    try s.objectField("relationships_omitted_in_tests");
    try s.write(test_filter.omitted);
    try s.objectField("truncated");
    try s.write(returned < total);

    // The third pass, anchored on the name rather than on the entity: claims
    // whose own producer could not resolve them and which wrote this exact
    // name. Its own list, its own totals, its own limit, and its own `seen`
    // set — an assertion has one target, so no claim can be in both lists, and
    // sharing the set would make one silently swallow the other's items.
    var mention_seen: std.AutoHashMapUnmanaged(model.AssertionId, void) = .empty;
    var mention_total: usize = 0;
    var mention_returned: usize = 0;
    var mention_omitted: usize = 0;
    var mention_filter: TestFilter = .{ .arg = tests };
    var reasons: std.ArrayList([]const u8) = .empty;
    try s.objectField("unresolved_mentions");
    try s.beginArray();
    for (shown_targets) |target| {
        const anchor = target.identity.name orelse continue;
        const language = target.identity.language orelse continue;
        var found = ctx.snapshot.relationships(.{
            .designator = anchor,
            .reference_query = true,
            .freshness = freshness,
        });
        while (found.next()) |assertion| {
            if (!resolutionMatches(resolution, assertion.resolution)) continue;
            const relationship = assertion.relationship().?;
            const designator = switch (relationship.target) {
                .designator => |value| value,
                .entity => continue,
            };
            // Byte equality, asked here as well as by the index, because it is
            // the whole rule and not an implementation detail of the anchor.
            if (!std.mem.eql(u8, designator.name, anchor)) continue;
            // And the claim's own language, so one language's name never
            // answers for another's.
            const writer_entity = ctx.snapshot.entityById(relationship.source) orelse continue;
            const writer_language = writer_entity.identity.language orelse continue;
            if (writer_language != language) continue;
            if ((try mention_seen.getOrPut(ctx.arena, assertion.id)).found_existing) continue;
            if (!mention_filter.admits(ctx, assertion, target)) continue;
            mention_total += 1;
            if (mention_total > mention_limit) continue;
            const appended = if (form == .lines)
                try ctx.append(s, writeMentionLine, .{ assertion, &reasons, producer })
            else
                try ctx.append(s, writeMention, .{ assertion, detail });
            if (appended) mention_returned += 1 else mention_omitted += 1;
        }
    }
    try s.endArray();
    try s.objectField("unresolved_mentions_total");
    try s.write(mention_total);
    try s.objectField("unresolved_mentions_omitted_in_tests");
    try s.write(mention_filter.omitted);
    try s.objectField("unresolved_mentions_truncated");
    try s.write(mention_returned < mention_total);

    const unanalyzed = try writeUnanalyzedCalls(ctx, s, shown_targets, .{
        .by_name = direction != .outgoing and freshness != .stale,
        .inside = direction != .incoming and freshness != .stale,
        .limit = mention_limit,
        .tests = tests,
        .lines = form == .lines,
    });

    try writeBudgetOutcome(ctx, s, .{ .relationships = omitted, .unresolved_mentions = mention_omitted, .unanalyzed_calls = unanalyzed.over_budget });
    var hints: Hints = .{};
    try writePage(ctx, s, .semidx_references, args, &hints, if (ctx.budget_exhausted) "response" else "relationships", position, returned, total);
    // `path` and `language` qualify a name; with `entity_id` they are refused.
    const by_name = !args.given("entity_id");
    const narrow_targets = try std.mem.concat(ctx.arena, []const u8, &.{ &.{"entity_id"}, try args.unset(&.{ "path", "language" }) });
    if (targets.len > max_targets and by_name) {
        try hints.add(ctx.arena, "targets", .narrow, narrow_targets);
    }
    var narrow: std.ArrayList([]const u8) = .empty;
    if (by_name) try narrow.appendSlice(ctx.arena, try args.unset(&.{ "path", "language" }));
    if (direction == .both) try narrow.append(ctx.arena, "direction");
    if (resolution == .any) try narrow.append(ctx.arena, "resolution");
    if (position + limit < total) {
        try hints.add(ctx.arena, "relationships", .narrow, narrow.items);
        try hints.add(ctx.arena, "relationships", .raise, raisable(.semidx_references, "limit", limit));
    }
    // Mentions are not paged: they are bounded by their own limit and repeated
    // on every page, like the targets. A cut says so and says what raises it.
    if (mention_returned < mention_total) {
        try hints.add(ctx.arena, "unresolved_mentions", .narrow, narrow.items);
        try hints.add(ctx.arena, "unresolved_mentions", .raise, raisable(.semidx_references, "mention_limit", mention_limit));
    }
    if (unanalyzed.returned < unanalyzed.total) {
        try hints.add(ctx.arena, "unanalyzed_calls", .narrow, narrow.items);
        try hints.add(ctx.arena, "unanalyzed_calls", .raise, raisable(.semidx_references, "mention_limit", mention_limit));
    }
    if (ctx.budget_exhausted) {
        try hints.add(ctx.arena, "response", .narrow, narrow.items);
        try hints.add(ctx.arena, "response", .raise, raisable(.semidx_references, "max_response_bytes", max_bytes));
    }
    try hints.write(s);
    try s.objectField("budget");
    try s.write(.{ .detail = form, .tests = tests, .limit = limit, .mention_limit = mention_limit, .target_limit = max_targets, .max_response_bytes = max_bytes });
    try s.endObject();
}

const max_focus: usize = 10;

pub fn context(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    const args = try Args(.semidx_context).init(ctx, arguments);
    const freshness = freshnessFilter(try args.choice(FreshnessArg, "freshness"));
    const direction = try args.choice(DirectionArg, "direction");
    const depth = try args.count("depth");
    const limit = try args.count("relationship_limit");
    const diagnostic_limit = try args.count("diagnostic_limit");
    const detail = try args.choice(DetailArg, "detail");
    const max_bytes = try args.count("max_response_bytes");
    ctx.max_response_bytes = max_bytes;
    const targets = try selectTargets(ctx, args, freshness, true);
    const snapshot = ctx.snapshot;
    const shown = targets[0..@min(targets.len, max_focus)];
    // Depth 1 renders what it rendered before traversal existed.
    if (depth > 1) ctx.rendered = .empty;

    var hints: Hints = .{};
    var returned_focus: usize = 0;
    var omitted_relationships: usize = 0;
    var omitted_diagnostics: usize = 0;
    // Traversal state: entities reached so far (focus included), relationships
    // already listed, and the entities the next step expands.
    var visited: std.AutoHashMapUnmanaged(model.EntityId, void) = .empty;
    var listed: std.AutoHashMapUnmanaged(model.AssertionId, void) = .empty;
    var frontier: std.ArrayList(model.EntityId) = .empty;
    // Every focus entity has its own focus block, so a traversal never
    // expands one again.
    for (shown) |entity| try visited.put(ctx.arena, entity.id, {});

    try beginStructured(ctx, s);
    try s.objectField("focus");
    try s.beginArray();
    for (shown) |entity| {
        // The focus entity is the item that admits a focus; its lists follow
        // under the same budget.
        const rendered = try ctx.item(s, writeEntity, .{ entity, if (detail == .full) EntityShape.full else EntityShape.focus }) orelse break;
        returned_focus += 1;
        _ = try ctx.renderOnce(entity.id);
        try s.beginObject();
        try s.objectField("entity");
        try writeRaw(s, rendered);

        const unit_id: ?model.SourceUnitId = switch (entity.identity.scope) {
            .unit => |id| id,
            .repository => null,
        };
        try s.objectField("unit");
        if (unit_id) |id| {
            if (snapshot.unit(id)) |view| try writeUnit(ctx, s, view, detail) else try s.write(null);
        } else try s.write(null);

        for (relationshipPasses(entity.id, direction, freshness)) |pass| {
            if (!pass.enabled) continue;
            var n: usize = 0;
            var returned: usize = 0;
            try s.objectField(pass.name);
            try s.beginArray();
            var found = snapshot.relationships(pass.filter);
            while (found.next()) |assertion| {
                n += 1;
                if (n > limit) continue;
                if (!try ctx.append(s, writeRelationship, .{ assertion, @as(?[]const u8, null), detail, @as([]const model.EntityId, &.{entity.id}), @as(?Step, null) })) {
                    omitted_relationships += 1;
                    continue;
                }
                returned += 1;
                if (depth > 1) try reach(ctx, &visited, &listed, &frontier, assertion, pass.incoming);
            }
            try s.endArray();
            try s.objectField(if (pass.incoming) "incoming_total" else "outgoing_total");
            try s.write(n);
            try s.objectField(if (pass.incoming) "incoming_truncated" else "outgoing_truncated");
            try s.write(returned < n);
            if (n > limit) {
                try hints.add(ctx.arena, pass.name, .raise, raisable(.semidx_context, "relationship_limit", limit));
                if (direction == .both) try hints.add(ctx.arena, pass.name, .narrow, &.{"direction"});
            }
        }

        var diagnostics: usize = 0;
        var returned_diagnostics: usize = 0;
        try s.objectField("diagnostics");
        try s.beginArray();
        if (unit_id) |id| {
            for (snapshot.diagnostics) |diagnostic| {
                if (diagnostic.unit != id) continue;
                diagnostics += 1;
                if (diagnostics > diagnostic_limit) continue;
                if (try ctx.append(s, writeDiagnostic, .{ diagnostic, detail })) returned_diagnostics += 1 else omitted_diagnostics += 1;
            }
        }
        try s.endArray();
        try s.objectField("diagnostics_total");
        try s.write(diagnostics);
        try s.objectField("diagnostics_truncated");
        try s.write(returned_diagnostics < diagnostics);
        if (diagnostics > diagnostic_limit) try hints.add(ctx.arena, "diagnostics", .raise, raisable(.semidx_context, "diagnostic_limit", diagnostic_limit));

        try s.objectField("last_identity_event");
        if (snapshot.lastIdentityEvent(entity.id)) |event| {
            try s.beginObject();
            try s.objectField("kind");
            try s.write(@tagName(event.kind));
            try s.objectField("replacement_entity_id");
            if (event.replacement) |replacement| try s.write(@backingInt(replacement)) else try s.write(null);
            try s.objectField("reason");
            try protocol.writeString(s, event.reason);
            try s.objectField("revision");
            try s.write(event.revision);
            try s.endObject();
        } else try s.write(null);
        try s.endObject();
    }
    try s.endArray();
    try s.objectField("focus_total");
    try s.write(targets.len);
    try s.objectField("focus_truncated");
    try s.write(returned_focus < targets.len);

    var omitted_edges: usize = 0;
    if (depth > 1) {
        try s.objectField("traversal");
        try s.beginObject();
        try s.objectField("depth");
        try s.write(depth);
        try s.objectField("direction");
        try s.write(@tagName(direction));
        var edges_total: usize = 0;
        var edges_returned: usize = 0;
        var cut_by_limit = false;
        try s.objectField("edges");
        try s.beginArray();
        var distance: u32 = 2;
        while (distance <= depth and frontier.items.len != 0) : (distance += 1) {
            const expanding = try frontier.toOwnedSlice(ctx.arena);
            for (expanding) |node| {
                for (relationshipPasses(node, direction, freshness)) |pass| {
                    if (!pass.enabled) continue;
                    var n: usize = 0;
                    var found = snapshot.relationships(pass.filter);
                    while (found.next()) |assertion| {
                        // A relationship listed from its other end, or at an
                        // earlier step, is not listed again.
                        if (listed.contains(assertion.id)) continue;
                        n += 1;
                        edges_total += 1;
                        if (n > limit) {
                            cut_by_limit = true;
                            continue;
                        }
                        const step: Step = .{ .distance = distance, .from = node };
                        if (!try ctx.append(s, writeRelationship, .{ assertion, @as(?[]const u8, pass.name), detail, @as([]const model.EntityId, &.{}), @as(?Step, step) })) {
                            omitted_edges += 1;
                            continue;
                        }
                        edges_returned += 1;
                        try reach(ctx, &visited, &listed, &frontier, assertion, pass.incoming);
                    }
                }
            }
        }
        try s.endArray();
        try s.objectField("edges_total");
        try s.write(edges_total);
        try s.objectField("edges_truncated");
        try s.write(edges_returned < edges_total);
        try s.objectField("reached_total");
        try s.write(visited.count() - shown.len);
        try s.endObject();
        if (cut_by_limit) {
            try hints.add(ctx.arena, "edges", .raise, raisable(.semidx_context, "relationship_limit", limit));
            if (direction == .both) try hints.add(ctx.arena, "edges", .narrow, &.{"direction"});
            try hints.add(ctx.arena, "edges", .lower, &.{"depth"});
        }
    }

    try writeBudgetOutcome(ctx, s, .{
        .focus = shown.len - returned_focus,
        .relationships = omitted_relationships,
        .diagnostics = omitted_diagnostics,
        .edges = omitted_edges,
    });
    const narrow_focus = try std.mem.concat(ctx.arena, []const u8, &.{ &.{"entity_id"}, try args.unset(&.{ "path", "language" }) });
    if (targets.len > max_focus) {
        try hints.add(ctx.arena, "focus", .narrow, narrow_focus);
    }
    if (ctx.budget_exhausted) {
        var narrow: std.ArrayList([]const u8) = .empty;
        if (targets.len > 1) try narrow.appendSlice(ctx.arena, narrow_focus);
        if (direction == .both) try narrow.append(ctx.arena, "direction");
        try hints.add(ctx.arena, "response", .narrow, narrow.items);
        var lower: std.ArrayList([]const u8) = .empty;
        if (depth > 1) try lower.append(ctx.arena, "depth");
        if (limit > 1) try lower.append(ctx.arena, "relationship_limit");
        if (diagnostic_limit > 1) try lower.append(ctx.arena, "diagnostic_limit");
        try hints.add(ctx.arena, "response", .lower, lower.items);
        try hints.add(ctx.arena, "response", .raise, raisable(.semidx_context, "max_response_bytes", max_bytes));
    }
    try hints.write(s);
    try s.objectField("budget");
    try s.write(.{
        .detail = detail,
        .direction = direction,
        .depth = depth,
        .relationship_limit = limit,
        .diagnostic_limit = diagnostic_limit,
        .focus_limit = max_focus,
        .max_response_bytes = max_bytes,
    });
    try s.endObject();
}

const RelationshipPass = struct {
    name: []const u8,
    incoming: bool,
    enabled: bool,
    filter: Snapshot.RelationshipFilter,
};

/// The relationships into and out of `id`, each enabled when `direction`
/// includes it.
fn relationshipPasses(id: model.EntityId, direction: DirectionArg, freshness: ?model.Freshness) [2]RelationshipPass {
    return .{
        .{ .name = "incoming", .incoming = true, .enabled = direction != .outgoing, .filter = .{ .target = id, .freshness = freshness } },
        .{ .name = "outgoing", .incoming = false, .enabled = direction != .incoming, .filter = .{ .source = id, .freshness = freshness } },
    };
}

/// Records a listed relationship and queues the entity at its far end for the
/// next traversal step, once. A designator is not an entity and is never
/// followed.
fn reach(
    ctx: *Context,
    visited: *std.AutoHashMapUnmanaged(model.EntityId, void),
    listed: *std.AutoHashMapUnmanaged(model.AssertionId, void),
    frontier: *std.ArrayList(model.EntityId),
    assertion: model.Assertion,
    incoming: bool,
) Allocator.Error!void {
    try listed.put(ctx.arena, assertion.id, {});
    const relationship = assertion.relationship().?;
    const far: model.EntityId = if (incoming) relationship.source else switch (relationship.target) {
        .entity => |id| id,
        .designator => return,
    };
    if ((try visited.getOrPut(ctx.arena, far)).found_existing) return;
    try frontier.append(ctx.arena, far);
}

// -- semidx_rank_context (Plan 015 Stage 2) ----------------------------------

/// What `rankContext` needs from the server beyond arguments: the provider to
/// rank with (null falls back exactly like a provider that failed) and the
/// consent's destination and categories, always present because `byName`
/// never dispatches this tool without complete consent.
pub const RankConfig = struct {
    provider: ?ranking.Provider,
    destination_origin: []const u8,
    categories: [2][]const u8,
};

const ReachedBy = struct { kind: model.RelationshipKind, incoming: bool };
const CandidateEntry = struct { entity: model.Entity, reached_by: ?ReachedBy };

/// Records `entity` as a candidate the first time it is reached, in arrival
/// order, and counts every distinct entity reached even past `limit` so the
/// result can report how many were cut. This is the only place a "candidate"
/// is decided, and it decides nothing about relevance: order here is
/// arrival order, not usefulness.
fn addCandidate(
    ctx: *Context,
    candidates: *std.ArrayList(CandidateEntry),
    seen: *std.AutoHashMapUnmanaged(model.EntityId, void),
    total: *usize,
    limit: usize,
    entity: model.Entity,
    reached_by: ?ReachedBy,
) Allocator.Error!void {
    if ((try seen.getOrPut(ctx.arena, entity.id)).found_existing) return;
    total.* += 1;
    if (candidates.items.len >= limit) return;
    try candidates.append(ctx.arena, .{ .entity = entity, .reached_by = reached_by });
}

/// The far entity of `assertion`'s relationship as seen from `incoming`, or
/// null when it is an unresolved designator: a name is never a candidate.
fn farEntity(snapshot: *const Snapshot, assertion: model.Assertion, incoming: bool) ?model.Entity {
    const relationship = assertion.relationship().?;
    const id: model.EntityId = if (incoming) relationship.source else switch (relationship.target) {
        .entity => |target_id| target_id,
        .designator => return null,
    };
    return snapshot.entityById(id);
}

fn buildCard(ctx: *Context, ordinal: []const u8, entry: CandidateEntry) Allocator.Error!ranking.Card {
    const entity = entry.entity;
    const language: ?[]const u8 = if (entity.identity.language) |l| @tagName(l) else null;
    const unit_id: ?model.SourceUnitId = switch (entity.identity.scope) {
        .unit => |id| id,
        .repository => null,
    };
    const source_unit_path: ?[]const u8 = if (unit_id) |id| (if (ctx.snapshot.unit(id)) |view| view.path else null) else null;

    var resolution: ?[]const u8 = null;
    var freshness: ?[]const u8 = null;
    var producer: ?[]const u8 = null;
    if (try ctx.existenceOf(entity.id)) |assertion| {
        resolution = @tagName(assertion.resolution.category());
        freshness = @tagName(ctx.snapshot.assertionFreshness(assertion));
        producer = assertion.producer.name;
    }

    var diagnostics: std.ArrayList([]const u8) = .empty;
    if (unit_id) |id| {
        var diagnostic_seen: std.AutoHashMapUnmanaged(model.DiagnosticKind, void) = .empty;
        for (ctx.snapshot.diagnostics) |diagnostic| {
            if (diagnostic.unit != id) continue;
            if ((try diagnostic_seen.getOrPut(ctx.arena, diagnostic.kind)).found_existing) continue;
            try diagnostics.append(ctx.arena, @tagName(diagnostic.kind));
        }
    }

    return .{
        .ordinal = ordinal,
        .language = language,
        .role = entity.identity.role,
        .name = entity.identity.name,
        .container_path = entity.identity.container_path,
        .source_unit_path = source_unit_path,
        .relationship_kind = if (entry.reached_by) |r| @tagName(r.kind) else null,
        .relationship_direction = if (entry.reached_by) |r| (if (r.incoming) "incoming" else "outgoing") else null,
        .resolution = resolution,
        .freshness = freshness,
        .producer = producer,
        .diagnostics = diagnostics.items,
    };
}

/// Selects a bounded candidate set for `query` and, when `config.provider` is
/// present, asks it to order them. The graph alone determines focus and
/// candidates through `selectTargets`, `relationshipPasses`, and `reach` —
/// exactly the primitives `semidx_context` uses, so the same traversal
/// semantics apply and no second resolver exists. The provider only ever
/// changes `candidates`' order and the `ranking` block; every selected
/// candidate is always present, and every failure mode collapses to the same
/// visible `unavailable` status with the graph's own order restored.
pub fn rankContext(ctx: *Context, s: *Stringify, arguments: ?ObjectMap, config: RankConfig) Error!void {
    const args = try Args(.semidx_rank_context).init(ctx, arguments);
    const query = try args.string("query") orelse return ctx.fail("give a query", .{});
    if (query.len == 0) return ctx.fail("query must not be empty", .{});
    const freshness = freshnessFilter(try args.choice(FreshnessArg, "freshness"));
    const direction = try args.choice(DirectionArg, "direction");
    const depth = try args.count("depth");
    const relationship_limit = try args.count("relationship_limit");
    const candidate_limit = try args.count("candidate_limit");
    const max_bytes = try args.count("max_response_bytes");
    ctx.max_response_bytes = max_bytes;

    const targets = try selectTargets(ctx, args, freshness, true);
    const snapshot = ctx.snapshot;
    const shown_focus = targets[0..@min(targets.len, max_focus)];

    var seen: std.AutoHashMapUnmanaged(model.EntityId, void) = .empty;
    var visited: std.AutoHashMapUnmanaged(model.EntityId, void) = .empty;
    var listed: std.AutoHashMapUnmanaged(model.AssertionId, void) = .empty;
    var frontier: std.ArrayList(model.EntityId) = .empty;
    var candidates: std.ArrayList(CandidateEntry) = .empty;
    var candidates_total: usize = 0;

    for (targets) |entity| {
        try visited.put(ctx.arena, entity.id, {});
        try addCandidate(ctx, &candidates, &seen, &candidates_total, candidate_limit, entity, null);
    }
    for (targets) |entity| {
        for (relationshipPasses(entity.id, direction, freshness)) |pass| {
            if (!pass.enabled) continue;
            var n: usize = 0;
            var found = snapshot.relationships(pass.filter);
            while (found.next()) |assertion| {
                n += 1;
                if (n <= relationship_limit) {
                    if (farEntity(snapshot, assertion, pass.incoming)) |far| {
                        try addCandidate(ctx, &candidates, &seen, &candidates_total, candidate_limit, far, .{ .kind = assertion.relationship().?.kind, .incoming = pass.incoming });
                    }
                }
                if (depth > 1) try reach(ctx, &visited, &listed, &frontier, assertion, pass.incoming);
            }
        }
    }
    var distance: u32 = 2;
    while (distance <= depth and frontier.items.len != 0) : (distance += 1) {
        const expanding = try frontier.toOwnedSlice(ctx.arena);
        for (expanding) |node| {
            for (relationshipPasses(node, direction, freshness)) |pass| {
                if (!pass.enabled) continue;
                var found = snapshot.relationships(pass.filter);
                while (found.next()) |assertion| {
                    if (listed.contains(assertion.id)) continue;
                    if (farEntity(snapshot, assertion, pass.incoming)) |far| {
                        try addCandidate(ctx, &candidates, &seen, &candidates_total, candidate_limit, far, .{ .kind = assertion.relationship().?.kind, .incoming = pass.incoming });
                    }
                    try reach(ctx, &visited, &listed, &frontier, assertion, pass.incoming);
                }
            }
        }
    }

    const cards = try ctx.arena.alloc(ranking.Card, candidates.items.len);
    for (candidates.items, 0..) |entry, i| {
        const ordinal = try std.fmt.allocPrint(ctx.arena, "candidate_{d}", .{i});
        cards[i] = try buildCard(ctx, ordinal, entry);
    }

    const state = ranking.serializeState(ctx.arena, query, cards, ranking.default_state_ceiling_bytes) catch |err| switch (err) {
        error.QueryTooLarge => return ctx.fail("query and its graph metadata do not fit the outbound size limit; shorten the query or lower candidate_limit", .{}),
        else => |e| return e,
    };
    const decision = try ranking.decide(ctx.arena, config.provider, query, cards[0..state.sent]);

    const order = try ctx.arena.alloc(usize, cards.len);
    if (decision.status == .ranked) {
        for (decision.order, 0..) |original_index, position| order[position] = original_index;
        var i: usize = state.sent;
        while (i < cards.len) : (i += 1) order[i] = i;
    } else {
        for (order, 0..) |*o, i| o.* = i;
    }

    try beginStructured(ctx, s);
    try s.objectField("focus");
    try s.beginArray();
    for (shown_focus) |entity| try writeEntity(ctx, s, entity, .focus);
    try s.endArray();
    try s.objectField("focus_total");
    try s.write(targets.len);
    try s.objectField("focus_truncated");
    try s.write(targets.len > max_focus);

    try s.objectField("candidates_total");
    try s.write(candidates_total);
    try s.objectField("candidates_sent");
    try s.write(state.sent);
    try s.objectField("candidates_truncated");
    try s.write(candidates.items.len < candidates_total or state.truncated);
    try s.objectField("request_state_bytes");
    try s.write(state.json.len);

    try s.objectField("candidates");
    try s.beginArray();
    for (order) |original_index| {
        const entry = candidates.items[original_index];
        const card = cards[original_index];
        try s.beginObject();
        try s.objectField("entity");
        try writeEntity(ctx, s, entry.entity, .focus);
        try s.objectField("source_unit_path");
        if (card.source_unit_path) |path| try protocol.writeString(s, path) else try s.write(null);
        try s.objectField("relationship");
        if (card.relationship_kind) |kind| {
            try s.beginObject();
            try s.objectField("kind");
            try s.write(kind);
            try s.objectField("direction");
            try s.write(card.relationship_direction.?);
            try s.endObject();
        } else try s.write(null);
        try s.objectField("diagnostics");
        try s.write(card.diagnostics);
        try s.objectField("ranking");
        try s.beginObject();
        try s.objectField("original_position");
        try s.write(original_index);
        try s.objectField("probability");
        if (decision.status == .ranked and original_index < state.sent) {
            try s.write(decision.probabilities[original_index]);
        } else try s.write(null);
        try s.endObject();
        try s.endObject();
    }
    try s.endArray();

    try s.objectField("ranking");
    try s.beginObject();
    try s.objectField("kind");
    try s.write("approximate_projection");
    try s.objectField("status");
    try s.write(@tagName(decision.status));
    try s.objectField("provider");
    if (decision.provider) |value| try s.write(value) else try s.write(null);
    try s.objectField("requested_model");
    if (decision.requested_model) |value| try s.write(value) else try s.write(null);
    try s.objectField("response_model");
    if (decision.response_model) |value| try s.write(value) else try s.write(null);
    try s.objectField("destination_origin");
    try s.write(config.destination_origin);
    try s.objectField("categories");
    try s.write(config.categories);
    try s.objectField("input_tokens");
    if (decision.input_tokens) |value| try s.write(value) else try s.write(null);
    try s.objectField("output_tokens");
    if (decision.output_tokens) |value| try s.write(value) else try s.write(null);
    try s.objectField("reason");
    if (decision.reason) |value| try protocol.writeString(s, value) else try s.write(null);
    try s.endObject();

    try s.objectField("budget");
    try s.write(.{
        .direction = direction,
        .depth = depth,
        .relationship_limit = relationship_limit,
        .candidate_limit = candidate_limit,
        .focus_limit = max_focus,
        .max_response_bytes = max_bytes,
    });
    try s.endObject();
}

// -- semidx_call_path (Plan 032) ---------------------------------------------

/// What a server that offers `semidx_call_path` allows one request.
pub const CallPathLimits = struct {
    /// Raw outgoing relationship candidates one search may inspect.
    max_candidates: u64,
};

pub const snapshot_token_len = 2 * Cursor.Mac.mac_length;

/// Separates token messages from cursor messages under the same key: a cursor
/// body starts with a tool index, and this starts with a letter.
const snapshot_token_domain = "semidx/call-path/snapshot-token/v1";

/// The token binding endpoint ids to one published snapshot of this process:
/// a tag over the domain and the revision, keyed by the per-process secret
/// that authenticates cursors. A revision repeats across processes; the key
/// does not, so a token from another process never verifies.
pub fn snapshotToken(key: *const Cursor.Key, revision: u64) [snapshot_token_len]u8 {
    var message: [snapshot_token_domain.len + 8]u8 = undefined;
    @memcpy(message[0..snapshot_token_domain.len], snapshot_token_domain);
    std.mem.writeInt(u64, message[snapshot_token_domain.len..], revision, .little);
    var tag: [Cursor.Mac.mac_length]u8 = undefined;
    Cursor.Mac.create(&tag, &message, key);
    return std.fmt.bytesToHex(tag, .lower);
}

fn tokenMatches(ctx: *Context, text: []const u8) bool {
    if (text.len != snapshot_token_len) return false;
    const expected = snapshotToken(&ctx.cursor_key, ctx.snapshot.revision);
    return std.crypto.timing_safe.eql([snapshot_token_len]u8, expected, text[0..snapshot_token_len].*);
}

/// A writer that sends JSON directly into the proof storage. Past its capacity
/// the writer counts or refuses bytes as they arrive.
const BoundedSink = struct {
    storage: []u8,
    stored: usize = 0,
    overflow: u64 = 0,
    /// Keep counting past `storage` when an exact size is needed, or fail the
    /// write at the first byte that does not fit.
    count_overflow: bool,
    writer: Writer,

    fn init(storage: []u8, count_overflow: bool) BoundedSink {
        return .{
            .storage = storage,
            .count_overflow = count_overflow,
            .writer = .{ .vtable = &.{ .drain = drain }, .buffer = &.{} },
        };
    }

    fn put(self: *BoundedSink, bytes: []const u8) Writer.Error!void {
        if (self.overflow == 0 and bytes.len <= self.storage.len - self.stored) {
            @memcpy(self.storage[self.stored..][0..bytes.len], bytes);
            self.stored += bytes.len;
            return;
        }
        if (!self.count_overflow) return error.WriteFailed;
        self.overflow += bytes.len;
    }

    fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
        const self: *BoundedSink = @alignCast(@fieldParentPtr("writer", w));
        var consumed: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            try self.put(bytes);
            consumed += bytes.len;
        }
        const pattern = data[data.len - 1];
        for (0..splat) |_| try self.put(pattern);
        return consumed + pattern.len * splat;
    }
};

/// One proof object rendered against the byte budget: its JSON when it fits
/// whole, and its exact encoded size when that was counted.
const BoundedValue = struct { json: ?[]const u8, size: ?u64 };

fn renderBounded(ctx: *Context, max_bytes: usize, count_overflow: bool, comptime render: anytype, args: anytype) Error!BoundedValue {
    const storage = try ctx.arena.alloc(u8, max_bytes);
    var sink: BoundedSink = .init(storage, count_overflow);
    var inner: Stringify = .{ .writer = &sink.writer };
    @call(.auto, render, .{ ctx, &inner } ++ args) catch |err| switch (err) {
        error.WriteFailed => return .{ .json = null, .size = null },
        else => |e| return e,
    };
    if (sink.overflow != 0) return .{ .json = null, .size = sink.stored + sink.overflow };
    return .{ .json = sink.storage[0..sink.stored], .size = sink.stored };
}

/// Where a claim or a declaration was observed: unit path and lines.
fn writeLocation(ctx: *Context, s: *Stringify, observed: model.SourceEvidence) Error!void {
    try s.objectField("path");
    if (ctx.snapshot.unit(observed.unit)) |view| try protocol.writeString(s, view.path) else try s.write(null);
    try s.objectField("range");
    try writeRange(s, observed.range, .compact);
}

fn writePath(ctx: *Context, s: *Stringify, path: call_path.Path) Error!void {
    try s.beginObject();
    try s.objectField("hops");
    try s.write(path.hops());
    try s.objectField("definitions");
    try s.beginArray();
    for (path.definitions) |definition| {
        try s.beginObject();
        try s.objectField("id");
        try s.write(@backingInt(definition.id));
        try s.objectField("name");
        if (definition.identity.name) |name| try protocol.writeString(s, name) else try s.write(null);
        // Every path definition passed `eligibleDefinition`, which requires
        // source evidence.
        try writeLocation(ctx, s, definition.evidence.?);
        try s.endObject();
    }
    try s.endArray();
    try s.objectField("steps");
    try s.beginArray();
    for (path.steps) |step| {
        const relationship = step.relationship().?;
        try s.beginObject();
        try s.objectField("assertion_id");
        try s.write(@backingInt(step.id));
        try s.objectField("source_id");
        try s.write(@backingInt(relationship.source));
        try s.objectField("target_id");
        try s.write(@backingInt(relationship.target.entity));
        try writeClaimProvenance(ctx, s, step, false);
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
}

/// Kind, resolution, freshness, producer, and call site of one call claim.
fn writeClaimProvenance(ctx: *Context, s: *Stringify, assertion: model.Assertion, explain: bool) Error!void {
    try s.objectField("kind");
    try s.write(@tagName(assertion.relationship().?.kind));
    try s.objectField("resolution");
    try writeResolutionExplained(s, assertion.resolution, explain);
    try s.objectField("freshness");
    try s.write(@tagName(ctx.snapshot.assertionFreshness(assertion)));
    try s.objectField("producer");
    try writeProducer(s, assertion.producer, .compact);
    try s.objectField("call_site");
    try s.beginObject();
    // Both kinds of claim rendered here passed a check that requires evidence.
    try writeLocation(ctx, s, assertion.evidence.?);
    try s.endObject();
}

fn writeUnresolvedExample(ctx: *Context, s: *Stringify, example: call_path.UnresolvedExample) Error!void {
    const relationship = example.call.relationship().?;
    try s.beginObject();
    try s.objectField("prefix");
    try writePath(ctx, s, example.prefix);
    try s.objectField("call");
    try s.beginObject();
    try s.objectField("assertion_id");
    try s.write(@backingInt(example.call.id));
    try s.objectField("source_id");
    try s.write(@backingInt(relationship.source));
    try writeDesignator(s, relationship.target.designator);
    try writeClaimProvenance(ctx, s, example.call, true);
    try s.endObject();
    try s.endObject();
}

fn endpointUnavailable(ctx: *Context, comptime field: []const u8, id: model.EntityId, err: call_path.Ineligible) Error {
    const reason: []const u8 = switch (err) {
        error.Absent => "is not a live entity in this snapshot",
        error.NotADefinition => "is not a definition",
        error.NoSourceEvidence => "has no source evidence",
        error.Stale => "is stale: its unit's contents changed after it was established",
        error.UnitNotCurrent => "is in a source unit whose analysis is not current",
    };
    return ctx.fail("semidx_call_path_endpoint_unavailable: " ++ field ++ " {d} {s}; look it up again with " ++
        "semidx_find_definitions, and check semidx_health for analysis that is unavailable", .{ @backingInt(id), reason });
}

/// What can address a proof that did not fit: a budget the argument can
/// still express, or smaller segments when the proof is larger than any.
fn responseLimitAction(required_bytes: u64) enum { increase_max_response_bytes, inspect_callers } {
    return if (required_bytes <= Args(.semidx_call_path).maximum("max_response_bytes")) .increase_max_response_bytes else .inspect_callers;
}

const allocation_failure = "semidx_call_path_allocation_failed: the server could not allocate memory for this request; " ++
    "retry with a smaller max_response_bytes or max_hops, or ask about a shorter segment";

/// `semidx_call_path`. A failed allocation is a tool error like every other
/// failure of this query, not a protocol error.
pub fn callPath(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    return callPathChecked(ctx, s, arguments) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => {
            ctx.failure = allocation_failure;
            return error.ToolFailed;
        },
        error.ToolFailed => return error.ToolFailed,
    };
}

fn callPathChecked(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    const limits = ctx.call_path orelse return ctx.fail("semidx_call_path is not offered by this server", .{});
    const args = try Args(.semidx_call_path).init(ctx, arguments);
    const from_arg = try args.entityId("from_entity_id");
    const to_arg = try args.entityId("to_entity_id");
    const token_arg = try args.string("snapshot_token");
    const max_hops = try args.bound("max_hops");
    const max_bytes = try args.count("max_response_bytes");
    const from = try args.require("from_entity_id", from_arg);
    const to = try args.require("to_entity_id", to_arg);
    const token = try args.require("snapshot_token", token_arg);

    // The token is checked before either id means anything: an id is only an
    // id in the snapshot and process that issued it.
    if (!tokenMatches(ctx, token)) {
        return ctx.fail("semidx_snapshot_token_mismatch: snapshot_token was not issued for the snapshot this server process " ++
            "has published (revision {d}); call semidx_sync, look both endpoints up again with semidx_find_definitions, and " ++
            "pass the snapshot.token they return", .{ctx.snapshot.revision});
    }
    if (from == to) {
        return ctx.fail("from_entity_id and to_entity_id are both {d}; a path needs two distinct definitions", .{@backingInt(from)});
    }
    _ = call_path.eligibleDefinition(ctx.snapshot, from) catch |err| return endpointUnavailable(ctx, "from_entity_id", from, err);
    _ = call_path.eligibleDefinition(ctx.snapshot, to) catch |err| return endpointUnavailable(ctx, "to_entity_id", to, err);

    const result = try call_path.search(ctx.arena, ctx.snapshot, from, to, .{
        .max_hops = max_hops,
        .max_candidates = limits.max_candidates,
    });

    // Proofs are rendered against the byte budget before the envelope, so
    // what is emitted is either whole or absent.
    const Outcome = enum { found, no_path, search_limit_reached, response_limit_reached };
    var outcome: Outcome = undefined;
    var path_json: ?[]const u8 = null;
    var required_bytes: ?u64 = null;
    var example_json: ?[]const u8 = null;
    var example_omitted = false;
    var unexamined_at_boundary = false;
    switch (result.outcome) {
        .found => |path| {
            const rendered = try renderBounded(ctx, max_bytes, true, writePath, .{path});
            if (rendered.json) |json| {
                outcome = .found;
                path_json = json;
            } else {
                outcome = .response_limit_reached;
                required_bytes = rendered.size.?;
            }
        },
        .no_path => |none| {
            outcome = .no_path;
            unexamined_at_boundary = none.unexamined_at_boundary;
            if (none.example) |example| {
                const rendered = try renderBounded(ctx, max_bytes, false, writeUnresolvedExample, .{example});
                if (rendered.json) |json| example_json = json else example_omitted = true;
            }
        },
        .search_limit_reached => outcome = .search_limit_reached,
    }

    try beginSnapshotResult(ctx, s, true);
    try s.objectField("from_entity_id");
    try s.write(@backingInt(from));
    try s.objectField("to_entity_id");
    try s.write(@backingInt(to));
    try s.objectField("max_hops");
    try s.write(max_hops);
    try s.objectField("candidate_budget");
    try s.write(limits.max_candidates);
    try s.objectField("inspected_candidates");
    try s.write(result.inspected);
    try s.objectField("outcome");
    try s.write(@tagName(outcome));
    if (path_json) |json| {
        try s.objectField("path");
        try writeRaw(s, json);
    }
    if (example_json) |json| {
        try s.objectField("unresolved_example");
        try writeRaw(s, json);
    }
    if (example_omitted) {
        try s.objectField("unresolved_example_omitted");
        try s.write(true);
    }
    if (required_bytes) |bytes| {
        try s.objectField("required_path_bytes");
        try s.write(bytes);
    }

    // Guidance for a later request; it claims nothing about reachability.
    const inspect_callers = .{ .action = "inspect_callers", .entity_id = @backingInt(to) };
    switch (outcome) {
        .found => {},
        .no_path => {
            // A path may run through a call nothing was recorded about.
            const unanalyzed = if (ctx.snapshot.entityById(to)) |target| countUnanalyzedCalls(ctx, target) else 0;
            if (unanalyzed != 0) {
                try s.objectField("unanalyzed_calls_to_target_name");
                try s.write(unanalyzed);
            }
            if (max_hops != null and unexamined_at_boundary) {
                try s.objectField("next_step");
                try s.write(.{ .action = "retry_without_max_hops" });
            } else if (unanalyzed != 0) {
                try s.objectField("next_step");
                try s.write(inspect_callers);
            }
        },
        .search_limit_reached => {
            try s.objectField("next_step");
            try s.write(inspect_callers);
        },
        .response_limit_reached => {
            try s.objectField("next_step");
            switch (responseLimitAction(required_bytes.?)) {
                .increase_max_response_bytes => try s.write(.{ .action = "increase_max_response_bytes", .max_response_bytes = required_bytes.? }),
                .inspect_callers => try s.write(inspect_callers),
            }
        },
    }
    try s.objectField("budget");
    try s.write(.{ .max_response_bytes = max_bytes });
    try s.endObject();
}

// -- semidx_impact (Plan 043) ------------------------------------------------

const impact_allocation_failure = "semidx_impact_allocation_failed: the server could not allocate memory for this request; " ++
    "retry with a smaller max_response_bytes, limit, mention_limit, or max_hops";

const max_ambiguous_candidates: usize = 20;
const max_unavailable_diagnostics: usize = 5;
const max_locator_echo_bytes: usize = 256;

const LocatorLookup = union(enum) {
    resolved: model.Entity,
    not_found: enum { unit_not_indexed, no_matching_definition },
    ambiguous: []const model.Entity,
    unavailable: semidx.core.graph.SourceUnitView,
};

fn lessEntityByLocation(_: void, a: model.Entity, b: model.Entity) bool {
    const ar = a.evidence.?.range;
    const br = b.evidence.?.range;
    if (ar.start_row != br.start_row) return ar.start_row < br.start_row;
    if (ar.start_byte != br.start_byte) return ar.start_byte < br.start_byte;
    return @backingInt(a.id) < @backingInt(b.id);
}

fn resolveImpactLocator(ctx: *Context, loc: LocatorArg) Allocator.Error!LocatorLookup {
    const view = ctx.snapshot.unitByPath(loc.path) orelse return .{ .not_found = .unit_not_indexed };
    if (view.analysis() != .current) return .{ .unavailable = view };

    var matches: std.ArrayList(model.Entity) = .empty;
    var found = ctx.snapshot.entitiesMatching(.{
        .kind = .definition,
        .name = loc.name,
        .path = loc.path,
        .freshness = .current,
    });
    while (found.next()) |entity| {
        const eligible = call_path.eligibleDefinition(ctx.snapshot, entity.id) catch continue;
        if (loc.line) |wanted_line| {
            const range = eligible.evidence.?.range;
            if (wanted_line < range.start_row + 1 or wanted_line > range.end_row + 1) continue;
        }
        try matches.append(ctx.arena, eligible);
    }
    if (matches.items.len == 0) return .{ .not_found = .no_matching_definition };
    std.mem.sort(model.Entity, matches.items, {}, lessEntityByLocation);
    if (matches.items.len == 1) return .{ .resolved = matches.items[0] };
    return .{ .ambiguous = matches.items };
}

const LocatorEchoResult = struct {
    truncated: bool,
    /// Additional bytes this locator echo would take when rendered at the
    /// stable `max_locator_echo_bytes` cap instead of a tighter response budget.
    growth_to_full_echo: usize,
};

fn writeLocatorEchoFields(s: *Stringify, loc: LocatorArg, per_field_budget: usize) Error!bool {
    const echoed_path = utf8Prefix(loc.path, per_field_budget);
    const echoed_name = utf8Prefix(loc.name, per_field_budget);
    const truncated = echoed_path.len < loc.path.len or echoed_name.len < loc.name.len;

    try s.objectField("locator");
    try s.beginObject();
    try s.objectField("path");
    try protocol.writeString(s, echoed_path);
    try s.objectField("name");
    try protocol.writeString(s, echoed_name);
    if (loc.line) |line| {
        try s.objectField("line");
        try s.write(line);
    }
    if (truncated) {
        try s.objectField("truncated");
        try s.write(true);
    }
    try s.endObject();
    return truncated;
}

fn writeLocatorEcho(ctx: *Context, s: *Stringify, loc: LocatorArg) Error!LocatorEchoResult {
    // Bound echoed path/name fields so an oversized locator cannot bypass
    // max_response_bytes unreported. Do not set ctx.budget_exhausted here:
    // truncating the echoed locator must not suppress later list items that
    // still fit in the remaining response budget.
    const remaining: usize = if (ctx.max_response_bytes) |max|
        (if (max > s.writer.end) max - s.writer.end else 0)
    else
        max_locator_echo_bytes;
    const per_field_budget: usize = @min(max_locator_echo_bytes, remaining / 2);

    const start_end = s.writer.end;
    const truncated = try writeLocatorEchoFields(s, loc, per_field_budget);
    const actual_len = s.writer.end - start_end;

    var growth: usize = 0;
    if (per_field_budget < max_locator_echo_bytes) {
        var full_buf: Writer.Allocating = .init(ctx.arena);
        var full_s: Stringify = .{ .writer = &full_buf.writer };
        try full_s.beginObject();
        try full_s.objectField("_");
        try full_s.write(0);
        const full_start = full_buf.written().len;
        _ = try writeLocatorEchoFields(&full_s, loc, max_locator_echo_bytes);
        const full_len = full_buf.written().len - full_start;
        try full_s.endObject();
        if (full_len > actual_len) growth = full_len - actual_len;
    }

    return .{ .truncated = truncated, .growth_to_full_echo = growth };
}

fn writeLocatorOutcome(ctx: *Context, s: *Stringify, loc: LocatorArg, lookup: LocatorLookup) Error!LocatorEchoResult {
    try s.beginObject();
    try s.objectField("status");
    try s.write(@tagName(lookup));
    const echo = try writeLocatorEcho(ctx, s, loc);
    switch (lookup) {
        .resolved => |entity| {
            try s.objectField("definition");
            try writeEntity(ctx, s, entity, .focus);
            _ = try ctx.renderOnce(entity.id);
        },
        .not_found => |reason| {
            try s.objectField("reason");
            try s.write(@tagName(reason));
        },
        .ambiguous => |candidates| {
            const shown = candidates[0..@min(candidates.len, max_ambiguous_candidates)];
            try s.objectField("candidates");
            try s.beginArray();
            for (shown) |candidate| {
                try s.beginObject();
                try s.objectField("id");
                try s.write(@backingInt(candidate.id));
                try s.objectField("role");
                try protocol.writeString(s, candidate.identity.role);
                try s.objectField("name");
                if (candidate.identity.name) |name| try protocol.writeString(s, name) else try s.write(null);
                try s.objectField("container_path");
                try s.beginArray();
                for (candidate.identity.container_path) |segment| try protocol.writeString(s, segment);
                try s.endArray();
                try writeLocation(ctx, s, candidate.evidence.?);
                try s.endObject();
            }
            try s.endArray();
            try s.objectField("candidates_total");
            try s.write(candidates.len);
            try s.objectField("candidates_truncated");
            try s.write(shown.len < candidates.len);
        },
        .unavailable => |view| {
            try s.objectField("unit_analysis");
            try s.write(@tagName(view.analysis()));
            var diag_total: usize = 0;
            try s.objectField("diagnostics");
            try s.beginArray();
            for (ctx.snapshot.diagnostics) |diagnostic| {
                const uid = diagnostic.unit orelse continue;
                if (uid != view.id) continue;
                diag_total += 1;
                if (diag_total > max_unavailable_diagnostics) continue;
                try writeDiagnostic(ctx, s, diagnostic, .compact);
            }
            try s.endArray();
            try s.objectField("diagnostics_total");
            try s.write(diag_total);
            try s.objectField("diagnostics_truncated");
            try s.write(diag_total > max_unavailable_diagnostics);
        },
    }
    try s.endObject();
    return echo;
}

fn writeImpactIncomingFact(ctx: *Context, s: *Stringify, assertion: model.Assertion) Error!void {
    const relationship = assertion.relationship().?;
    const already_rendered = try ctx.renderOnce(relationship.source);
    try s.beginObject();
    try s.objectField("assertion_id");
    try s.write(@backingInt(assertion.id));
    try s.objectField("kind");
    try s.write(@tagName(relationship.kind));
    try s.objectField("source");
    try writeEntityRef(ctx, s, relationship.source, if (already_rendered) .id else .focus);
    try s.objectField("resolution");
    try writeResolution(s, assertion.resolution, .compact);
    try s.objectField("producer");
    try writeProducer(s, assertion.producer, .compact);
    try s.objectField("freshness");
    try s.write(@tagName(ctx.snapshot.assertionFreshness(assertion)));
    try s.objectField("evidence");
    try writeEvidence(ctx, s, assertion.evidence, .compact);
    try s.endObject();
}

fn writeImpactCandidateMention(ctx: *Context, s: *Stringify, assertion: model.Assertion) Error!void {
    const relationship = assertion.relationship().?;
    const already_rendered = try ctx.renderOnce(relationship.source);
    try s.beginObject();
    try s.objectField("candidate");
    try s.write(true);
    try s.objectField("assertion_id");
    try s.write(@backingInt(assertion.id));
    try s.objectField("kind");
    try s.write(@tagName(relationship.kind));
    try s.objectField("source");
    try writeEntityRef(ctx, s, relationship.source, if (already_rendered) .id else .focus);
    try writeDesignator(s, relationship.target.designator);
    try s.objectField("resolution");
    try writeResolutionExplained(s, assertion.resolution, true);
    try s.objectField("producer");
    try writeProducer(s, assertion.producer, .compact);
    try s.objectField("freshness");
    try s.write(@tagName(ctx.snapshot.assertionFreshness(assertion)));
    try s.objectField("evidence");
    try writeEvidence(ctx, s, assertion.evidence, .compact);
    try s.endObject();
}

pub fn impact(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    return impactChecked(ctx, s, arguments) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => {
            ctx.failure = impact_allocation_failure;
            return error.ToolFailed;
        },
        error.ToolFailed => return error.ToolFailed,
    };
}

fn impactChecked(ctx: *Context, s: *Stringify, arguments: ?ObjectMap) Error!void {
    const limits = ctx.call_path orelse return ctx.fail("semidx_impact is not offered by this server", .{});
    const args = try Args(.semidx_impact).init(ctx, arguments);
    const target_opt = try args.locator("target");
    const from_opt = try args.locator("from");
    const max_hops = try args.bound("max_hops");
    const limit = try args.count("limit");
    const mention_limit = try args.count("mention_limit");
    const max_bytes = try args.count("max_response_bytes");
    const target_loc = try args.require("target", target_opt);

    if (max_hops != null and from_opt == null) {
        return ctx.fail("argument \"max_hops\" requires \"from\"", .{});
    }

    const target_lookup = try resolveImpactLocator(ctx, target_loc);
    const from_lookup: ?LocatorLookup = if (from_opt) |from_loc| try resolveImpactLocator(ctx, from_loc) else null;

    if (target_lookup == .resolved and from_lookup != null and from_lookup.? == .resolved) {
        if (target_lookup.resolved.id == from_lookup.?.resolved.id) {
            return ctx.fail("from and target resolve to the same definition (\"{s}\" in \"{s}\"); a call path needs two distinct definitions", .{
                target_loc.name,
                target_loc.path,
            });
        }
    }

    ctx.rendered = .empty;
    ctx.max_response_bytes = max_bytes;
    // `semidx_impact` is metadata-only even when the server was launched with
    // `--allow-evidence-text`; restore on exit so other tools keep the opt-in.
    const prev_evidence_text = ctx.evidence_text;
    ctx.evidence_text = false;
    defer ctx.evidence_text = prev_evidence_text;

    var locator_truncated = false;
    var locator_echo_growth: usize = 0;

    try beginSnapshotResult(ctx, s, false);
    try s.objectField("target");
    const target_echo = try writeLocatorOutcome(ctx, s, target_loc, target_lookup);
    locator_truncated = locator_truncated or target_echo.truncated;
    locator_echo_growth += target_echo.growth_to_full_echo;
    if (from_opt) |from_loc| {
        try s.objectField("from");
        const from_echo = try writeLocatorOutcome(ctx, s, from_loc, from_lookup.?);
        locator_truncated = locator_truncated or from_echo.truncated;
        locator_echo_growth += from_echo.growth_to_full_echo;
    }

    const target_entity = switch (target_lookup) {
        .resolved => |entity| entity,
        else => {
            if (locator_truncated or s.writer.end >= max_bytes) ctx.budget_exhausted = true;
            try s.objectField("budget_exhausted");
            try s.write(ctx.budget_exhausted);
            if (ctx.budget_exhausted) {
                var early_hints: Hints = .{};
                try early_hints.add(ctx.arena, "response", .raise, raisable(.semidx_impact, "max_response_bytes", max_bytes));
                try early_hints.write(s);
            }
            try s.objectField("budget");
            try s.write(.{ .limit = limit, .mention_limit = mention_limit, .max_response_bytes = max_bytes });
            try s.endObject();
            return;
        },
    };

    var example_omitted = false;
    // When both endpoints resolve, run the call-path search in this snapshot
    // and emit the whole proof (or whole negative witness) before filling
    // supplementary caller lists, so caller lists never crowd out a fitting proof.
    if (from_lookup) |fl| {
        if (fl == .resolved) {
            const from_entity = fl.resolved;
            const path_result = try call_path.searchWithExamplePreference(
                ctx.arena,
                ctx.snapshot,
                from_entity.id,
                target_entity.id,
                .{ .max_hops = max_hops, .max_candidates = limits.max_candidates },
                target_entity.identity.name,
            );

            const Outcome = enum { found, no_path, search_limit_reached, response_limit_reached };
            const call_path_envelope_overhead: usize = 256;
            const proof_budget: usize = if (max_bytes > s.writer.end + call_path_envelope_overhead)
                max_bytes - s.writer.end - call_path_envelope_overhead
            else
                0;

            var outcome: Outcome = undefined;
            var path_json: ?[]const u8 = null;
            var required_bytes: ?u64 = null;
            var example_json: ?[]const u8 = null;
            var example_matched = false;
            var unexamined_at_boundary = false;

            switch (path_result.outcome) {
                .found => |path| {
                    const rendered = if (proof_budget > 0)
                        try renderBounded(ctx, proof_budget, true, writePath, .{path})
                    else
                        try renderBounded(ctx, 1, true, writePath, .{path});
                    if (proof_budget > 0 and rendered.json != null) {
                        outcome = .found;
                        path_json = rendered.json;
                    } else {
                        outcome = .response_limit_reached;
                        required_bytes = @as(u64, s.writer.end + locator_echo_growth + call_path_envelope_overhead) + rendered.size.?;
                        ctx.budget_exhausted = true;
                    }
                },
                .no_path => |none| {
                    outcome = .no_path;
                    unexamined_at_boundary = none.unexamined_at_boundary;
                    if (none.example) |example| {
                        example_matched = example.matched_target_name;
                        if (proof_budget > 0) {
                            const rendered = try renderBounded(ctx, proof_budget, false, writeUnresolvedExample, .{example});
                            if (rendered.json) |json| {
                                example_json = json;
                            } else {
                                example_omitted = true;
                                ctx.budget_exhausted = true;
                            }
                        } else {
                            example_omitted = true;
                            ctx.budget_exhausted = true;
                        }
                    }
                },
                .search_limit_reached => outcome = .search_limit_reached,
            }

            try s.objectField("call_path");
            try s.beginObject();
            try s.objectField("from_entity_id");
            try s.write(@backingInt(from_entity.id));
            try s.objectField("to_entity_id");
            try s.write(@backingInt(target_entity.id));
            try s.objectField("max_hops");
            try s.write(max_hops);
            try s.objectField("candidate_budget");
            try s.write(limits.max_candidates);
            try s.objectField("inspected_candidates");
            try s.write(path_result.inspected);
            try s.objectField("outcome");
            try s.write(@tagName(outcome));
            if (path_json) |json| {
                try s.objectField("path");
                try writeRaw(s, json);
            }
            if (example_json) |json| {
                try s.objectField("unresolved_example");
                try writeRaw(s, json);
                try s.objectField("unresolved_example_matched_target_name");
                try s.write(example_matched);
            }
            if (example_omitted) {
                try s.objectField("unresolved_example_omitted");
                try s.write(true);
            }
            if (required_bytes) |bytes| {
                try s.objectField("required_path_bytes");
                try s.write(bytes);
            }
            const inspect_callers = .{ .action = "inspect_callers", .entity_id = @backingInt(target_entity.id) };
            switch (outcome) {
                .found => {},
                .no_path => if (max_hops != null and unexamined_at_boundary) {
                    try s.objectField("next_step");
                    try s.write(.{ .action = "retry_without_max_hops" });
                },
                .search_limit_reached => {
                    try s.objectField("next_step");
                    try s.write(inspect_callers);
                },
                .response_limit_reached => {
                    try s.objectField("next_step");
                    if (required_bytes.? <= Args(.semidx_impact).maximum("max_response_bytes")) {
                        try s.write(.{ .action = "increase_max_response_bytes", .max_response_bytes = required_bytes.? });
                    } else {
                        try s.write(inspect_callers);
                    }
                },
            }
            try s.endObject();
        }
    }

    ctx.max_response_bytes = max_bytes;
    // The target summary (and any call_path block) is already in the buffer, so
    // list items strictly respect `max_response_bytes`.
    ctx.admitted = 1;
    if (s.writer.end >= max_bytes) ctx.budget_exhausted = true;

    // Collect incoming current facts, partitioning direct CALLS ahead of REFERENCES.
    var seen_incoming: std.AutoHashMapUnmanaged(model.AssertionId, void) = .empty;
    var incoming_calls: std.ArrayList(model.Assertion) = .empty;
    var incoming_refs: std.ArrayList(model.Assertion) = .empty;
    {
        var found = ctx.snapshot.relationships(.{
            .target = target_entity.id,
            .reference_query = true,
            .freshness = .current,
        });
        while (found.next()) |assertion| {
            if (!assertion.resolution.isFact()) continue;
            if (!call_path.evidenceIsCurrent(ctx.snapshot, assertion)) continue;
            if ((try seen_incoming.getOrPut(ctx.arena, assertion.id)).found_existing) continue;
            const rel = assertion.relationship().?;
            if (rel.kind == .calls) {
                try incoming_calls.append(ctx.arena, assertion);
            } else {
                try incoming_refs.append(ctx.arena, assertion);
            }
        }
    }

    const incoming_total = incoming_calls.items.len + incoming_refs.items.len;
    var incoming_selected: usize = 0;
    var incoming_returned: usize = 0;
    var incoming_omitted: usize = 0;
    try s.objectField("incoming_facts");
    try s.beginArray();
    for ([_][]const model.Assertion{ incoming_calls.items, incoming_refs.items }) |bucket| {
        for (bucket) |assertion| {
            if (incoming_selected >= limit) break;
            incoming_selected += 1;
            if (try ctx.append(s, writeImpactIncomingFact, .{assertion})) {
                incoming_returned += 1;
            } else {
                incoming_omitted += 1;
            }
        }
    }
    try s.endArray();
    try s.objectField("incoming_calls_total");
    try s.write(incoming_calls.items.len);
    try s.objectField("incoming_references_total");
    try s.write(incoming_refs.items.len);
    try s.objectField("incoming_facts_total");
    try s.write(incoming_total);
    try s.objectField("incoming_facts_truncated");
    try s.write(incoming_returned < incoming_total);

    // Collect same-language unresolved candidate mentions (CALLS preferred before REFERENCES).
    var seen_mentions: std.AutoHashMapUnmanaged(model.AssertionId, void) = .empty;
    var mention_calls: std.ArrayList(model.Assertion) = .empty;
    var mention_refs: std.ArrayList(model.Assertion) = .empty;
    if (target_entity.identity.name) |anchor| {
        if (target_entity.identity.language) |language| {
            var found = ctx.snapshot.relationships(.{
                .designator = anchor,
                .reference_query = true,
                .freshness = .current,
            });
            while (found.next()) |assertion| {
                if (assertion.resolution.category() != .unresolved) continue;
                if (!call_path.evidenceIsCurrent(ctx.snapshot, assertion)) continue;
                const relationship = assertion.relationship().?;
                const designator = switch (relationship.target) {
                    .designator => |value| value,
                    .entity => continue,
                };
                if (!std.mem.eql(u8, designator.name, anchor)) continue;
                const writer_entity = ctx.snapshot.entityById(relationship.source) orelse continue;
                const writer_language = writer_entity.identity.language orelse continue;
                if (writer_language != language) continue;
                if ((try seen_mentions.getOrPut(ctx.arena, assertion.id)).found_existing) continue;
                if (relationship.kind == .calls) {
                    try mention_calls.append(ctx.arena, assertion);
                } else {
                    try mention_refs.append(ctx.arena, assertion);
                }
            }
        }
    }

    const mention_total = mention_calls.items.len + mention_refs.items.len;
    var mention_selected: usize = 0;
    var mention_returned: usize = 0;
    var mention_omitted: usize = 0;
    try s.objectField("candidate_unresolved_mentions");
    try s.beginArray();
    for ([_][]const model.Assertion{ mention_calls.items, mention_refs.items }) |bucket| {
        for (bucket) |assertion| {
            if (mention_selected >= mention_limit) break;
            mention_selected += 1;
            if (try ctx.append(s, writeImpactCandidateMention, .{assertion})) {
                mention_returned += 1;
            } else {
                mention_omitted += 1;
            }
        }
    }
    try s.endArray();
    try s.objectField("candidate_unresolved_mentions_total");
    try s.write(mention_total);
    try s.objectField("candidate_unresolved_mentions_truncated");
    try s.write(mention_returned < mention_total);

    const unanalyzed = try writeUnanalyzedCalls(ctx, s, &.{target_entity}, .{ .by_name = true, .limit = mention_limit, .lines = true });

    if (locator_truncated) ctx.budget_exhausted = true;
    try writeBudgetOutcome(ctx, s, .{
        .incoming_facts = incoming_omitted,
        .candidate_unresolved_mentions = mention_omitted,
        .unanalyzed_calls = unanalyzed.over_budget,
        .unresolved_example = @as(usize, @intFromBool(example_omitted)),
    });
    var hints: Hints = .{};
    if (incoming_selected < incoming_total) {
        try hints.add(ctx.arena, "incoming_facts", .raise, raisable(.semidx_impact, "limit", limit));
    }
    if (mention_selected < mention_total) {
        try hints.add(ctx.arena, "candidate_unresolved_mentions", .raise, raisable(.semidx_impact, "mention_limit", mention_limit));
    }
    if (unanalyzed.returned < unanalyzed.total) {
        try hints.add(ctx.arena, "unanalyzed_calls", .raise, raisable(.semidx_impact, "mention_limit", mention_limit));
    }
    if (ctx.budget_exhausted) {
        try hints.add(ctx.arena, "response", .raise, raisable(.semidx_impact, "max_response_bytes", max_bytes));
        var lowerable: std.ArrayList([]const u8) = .empty;
        if (limit > 1) try lowerable.append(ctx.arena, "limit");
        if (mention_limit > 1) try lowerable.append(ctx.arena, "mention_limit");
        try hints.add(ctx.arena, "response", .lower, lowerable.items);
    }
    try hints.write(s);
    try s.objectField("budget");
    try s.write(.{
        .limit = limit,
        .mention_limit = mention_limit,
        .candidate_budget = limits.max_candidates,
        .max_response_bytes = max_bytes,
    });
    try s.endObject();
}

test "every tool schema is one line of valid JSON naming exactly the declared arguments" {
    for (definitions) |definition| {
        try std.testing.expect(std.mem.indexOfScalar(u8, definition.input_schema, '\n') == null);
        var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, definition.input_schema, .{});
        defer parsed.deinit();
        const schema = parsed.value.object;
        try std.testing.expectEqualStrings("object", schema.get("type").?.string);
        try std.testing.expect(!schema.get("additionalProperties").?.bool);
        const properties = if (schema.get("properties")) |value| value.object.count() else 0;
        try std.testing.expectEqual(definition.params.len, properties);
        for (definition.params) |param| {
            const property = schema.get("properties").?.object.get(param.name).?.object;
            switch (param.type) {
                .string => try std.testing.expectEqualStrings("string", property.get("type").?.string),
                .entity_id => {
                    try std.testing.expectEqualStrings("integer", property.get("type").?.string);
                    try std.testing.expectEqual(@as(i64, 0), property.get("minimum").?.integer);
                },
                .count => |count| {
                    try std.testing.expectEqualStrings("integer", property.get("type").?.string);
                    try std.testing.expectEqual(@as(i64, 1), property.get("minimum").?.integer);
                    try std.testing.expectEqual(@as(i64, count.maximum), property.get("maximum").?.integer);
                    try std.testing.expectEqual(@as(i64, count.default), property.get("default").?.integer);
                },
                .bound => |bound| {
                    try std.testing.expectEqualStrings("integer", property.get("type").?.string);
                    try std.testing.expectEqual(@as(i64, 1), property.get("minimum").?.integer);
                    try std.testing.expectEqual(@as(i64, bound.maximum), property.get("maximum").?.integer);
                    try std.testing.expect(property.get("default") == null);
                },
                .choice => |choice| {
                    try std.testing.expectEqualStrings("string", property.get("type").?.string);
                    const values = property.get("enum").?.array.items;
                    try std.testing.expectEqual(choice.values.len, values.len);
                    for (choice.values, values) |expected, actual| try std.testing.expectEqualStrings(expected, actual.string);
                    if (choice.default) |default| {
                        try std.testing.expectEqualStrings(default, property.get("default").?.string);
                    } else try std.testing.expect(property.get("default") == null);
                },
                .locator => {
                    try std.testing.expectEqualStrings("object", property.get("type").?.string);
                    try std.testing.expect(!property.get("additionalProperties").?.bool);
                    const loc_props = property.get("properties").?.object;
                    try std.testing.expectEqual(@as(usize, 3), loc_props.count());
                    try std.testing.expectEqualStrings("string", loc_props.get("path").?.object.get("type").?.string);
                    try std.testing.expectEqualStrings("string", loc_props.get("name").?.object.get("type").?.string);
                    try std.testing.expectEqualStrings("integer", loc_props.get("line").?.object.get("type").?.string);
                    try std.testing.expectEqual(@as(i64, 1), loc_props.get("line").?.object.get("minimum").?.integer);
                    const loc_req = property.get("required").?.array.items;
                    try std.testing.expectEqual(@as(usize, 2), loc_req.len);
                },
            }
        }
    }
    try std.testing.expectEqual(std.enums.values(Tool).len, definitions.len);
    for (definitions) |definition| {
        var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, definition.input_schema, .{});
        defer parsed.deinit();
        var required: usize = 0;
        for (definition.params) |param| {
            if (!param.required) continue;
            required += 1;
            const listed = parsed.value.object.get("required").?.array.items;
            for (listed) |name| {
                if (std.mem.eql(u8, name.string, param.name)) break;
            } else return error.TestRequiredArgumentNotListed;
        }
        const listed: usize = if (parsed.value.object.get("required")) |value| value.array.items.len else 0;
        try std.testing.expectEqual(required, listed);
    }
    for (definitions, std.enums.values(Tool)) |definition, tool| try std.testing.expectEqual(tool, definition.tool);
}

test "a bounded sink keeps at most its storage and counts or refuses the rest" {
    var storage: [10]u8 = undefined;
    var counting: BoundedSink = .init(&storage, true);
    try std.testing.expectEqual(@as(usize, 0), counting.writer.buffer.len);
    try counting.writer.writeAll("0123456789");
    try std.testing.expectEqual(@as(u64, 0), counting.overflow);
    try std.testing.expectEqualStrings("0123456789", storage[0..counting.stored]);
    const ninety: [90]u8 = @splat('x');
    try counting.writer.writeAll(&ninety);
    try std.testing.expectEqual(@as(usize, 10), counting.stored);
    try std.testing.expectEqual(@as(u64, 90), counting.overflow);

    var refusing: BoundedSink = .init(&storage, false);
    const eleven: [11]u8 = @splat('x');
    try std.testing.expectError(error.WriteFailed, refusing.writer.writeAll(&eleven));
    try std.testing.expect(refusing.stored <= storage.len);
}

test "a proof too large for any response budget points at smaller segments" {
    const most = Args(.semidx_call_path).maximum("max_response_bytes");
    try std.testing.expect(responseLimitAction(most) == .increase_max_response_bytes);
    try std.testing.expect(responseLimitAction(most + 1) == .inspect_callers);
}
