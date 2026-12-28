//! `semidx-mcp`: the local MCP stdio preview server.
//!
//! stdout carries MCP messages and nothing else. Everything meant for a person
//! — usage, startup summary, failures — goes to stderr.

const std = @import("std");
const mcp = @import("semidx_mcp");

/// A stripped build cannot name functions in a crash report. It still prints
/// their addresses, which lead to the functions in an unstripped build of the
/// same commit (ADR 033).
pub const std_options: std.Options = .{ .allow_stack_tracing = true };

const usage =
    \\usage: semidx-mcp [--root <dir>] [--kotlin-closed-root <dir>]... [--clojure-closed-root <dir>]
    \\                  [--test-path <path>]... [--exclude <dir>]... [--allow-evidence-text]
    \\                  [--call-path-max-candidates <n>]
    \\                  [--update-reminder-days <n>] [--version]
    \\                  [--enable-jev-ranking --jev-endpoint <https-url>
    \\                   --jev-model <versioned-id> --jev-send <categories>]
    \\
    \\Indexes <dir> (default: the current directory) into an in-memory semantic
    \\graph and serves it as an MCP server over stdio.
    \\
    \\  --root <dir>                  source tree to index; result paths are relative to it
    \\  --kotlin-closed-root <dir>    repeatable root-relative directory declaring an
    \\                                independent Kotlin/JVM compilation ("." for whole root)
    \\  --clojure-closed-root <dir>   root-relative directory you assert is the only project
    \\                                source entry on the Clojure classpath ("." for whole root)
    \\  --test-path <path>            repeatable root-relative file or directory that holds test
    \\                                code, besides the usual names; semidx_references counts
    \\                                calls from tests apart. semidx_health shows the rule
    \\  --exclude <dir>               repeatable root-relative directory to leave out of the
    \\                                index, such as generated copies git ignores; semidx does
    \\                                not read .gitignore. semidx_health lists what is left out
    \\  --allow-evidence-text         let tool results include the source text producers
    \\                                recorded as evidence, bounded per claim; off by default
    \\  --call-path-max-candidates <n>
    \\                                lower the candidate budget of semidx_call_path; at
    \\                                least 1 and at most the qualified default
    \\  --update-reminder-days <n>    days after its release at which a release build suggests
    \\                                looking for a newer one, reported in semidx_health; 0 turns
    \\                                the reminder off (default 90). semidx never checks online
    \\  --version                     print the product version to stdout and exit
    \\
    \\Optional Jev ranking projection (ADR 013; off by default, no outbound
    \\attempt unless all four inputs below are present and valid):
    \\  --enable-jev-ranking      advertise and allow semidx_rank_context
    \\  --jev-endpoint <url>      the exact consented HTTPS destination, e.g.
    \\                            https://api.typesafe.ai/v1/systemone
    \\  --jev-model <id>          a versioned model id, e.g. jev-1.13.0; moving
    \\                            aliases such as jev-latest are rejected
    \\  --jev-send <categories>   exactly "query-text,graph-metadata"
    \\  TYPESAFE_API_KEY          environment variable read only when
    \\                            --enable-jev-ranking is present
    \\
;

pub fn main(init: std.process.Init) !void {
    const gpa = mcp.server_allocator.choose(init.gpa);
    const io = init.io;

    var stderr_buffer: [4096]u8 = undefined;
    var stderr = std.Io.File.stderr().writerStreaming(io, &stderr_buffer);
    const log = &stderr.interface;

    var options: mcp.Options = .{ .root = ".", .call_path = .{ .max_candidates = mcp.qualified_call_path_max_candidates } };
    var root_owned: ?[]u8 = null;
    defer if (root_owned) |root| gpa.free(root);
    var kotlin_closed_roots: std.ArrayList([]const u8) = .empty;
    defer {
        for (kotlin_closed_roots.items) |dir| gpa.free(dir);
        kotlin_closed_roots.deinit(gpa);
    }

    var test_paths: std.ArrayList([]const u8) = .empty;
    defer {
        for (test_paths.items) |place| gpa.free(place);
        test_paths.deinit(gpa);
    }

    var excluded_paths: std.ArrayList([]const u8) = .empty;
    defer {
        for (excluded_paths.items) |dir| gpa.free(dir);
        excluded_paths.deinit(gpa);
    }

    var clojure_closed_root: ?[]u8 = null;
    defer if (clojure_closed_root) |dir| gpa.free(dir);

    var enable_jev_ranking = false;
    var jev_endpoint: []const u8 = "";
    var jev_model: []const u8 = "";
    var jev_send: []const u8 = "";

    var arguments = init.minimal.args.iterate();
    defer arguments.deinit();
    // The path the server was started with, for the replaced-binary notice.
    const argv0 = arguments.next() orelse "";
    while (arguments.next()) |argument| {
        if (std.mem.eql(u8, argument, "--root")) {
            const root = arguments.next() orelse return fail(log, "--root needs a directory");
            if (root_owned) |previous| gpa.free(previous);
            root_owned = try gpa.dupe(u8, root);
            options.root = root_owned.?;
        } else if (std.mem.eql(u8, argument, "--kotlin-closed-root")) {
            const dir = arguments.next() orelse return fail(log, "--kotlin-closed-root needs a root-relative directory");
            try kotlin_closed_roots.append(gpa, try gpa.dupe(u8, dir));
            options.kotlin_closed_roots = kotlin_closed_roots.items;
        } else if (std.mem.eql(u8, argument, "--clojure-closed-root")) {
            const dir = arguments.next() orelse return fail(log, "--clojure-closed-root needs a root-relative directory");
            if (clojure_closed_root != null) return fail(log, "--clojure-closed-root may be given once");
            clojure_closed_root = try gpa.dupe(u8, dir);
            options.clojure_closed_root = clojure_closed_root.?;
        } else if (std.mem.eql(u8, argument, "--exclude")) {
            const given = arguments.next() orelse return fail(log, "--exclude needs a root-relative directory");
            const dir = std.mem.trimEnd(u8, given, "/");
            if (!mcp.tools.isValidNormalizedRelativePath(dir)) return fail(log, "--exclude must be a normalized directory relative to --root, such as data or tools/generated");
            try excluded_paths.append(gpa, try gpa.dupe(u8, dir));
            options.excluded_paths = excluded_paths.items;
        } else if (std.mem.eql(u8, argument, "--test-path")) {
            const given = arguments.next() orelse return fail(log, "--test-path needs a root-relative path");
            const place = std.mem.trimEnd(u8, given, "/");
            if (!mcp.tools.isValidNormalizedRelativePath(place)) return fail(log, "--test-path must be a normalized path relative to --root, such as qa or lib/checks");
            try test_paths.append(gpa, try gpa.dupe(u8, place));
            options.test_paths = test_paths.items;
        } else if (std.mem.eql(u8, argument, "--call-path-max-candidates")) {
            const value = arguments.next() orelse return fail(log, "--call-path-max-candidates needs a number");
            const budget = std.fmt.parseInt(u64, value, 10) catch return fail(log, "--call-path-max-candidates needs a whole number");
            // Only a lower budget is accepted: the default is the qualified one.
            if (budget == 0 or budget > mcp.qualified_call_path_max_candidates) {
                try log.print("semidx-mcp: --call-path-max-candidates must be between 1 and {d}\n", .{mcp.qualified_call_path_max_candidates});
                return fail(log, null);
            }
            options.call_path = .{ .max_candidates = budget };
        } else if (std.mem.eql(u8, argument, "--update-reminder-days")) {
            const value = arguments.next() orelse return fail(log, "--update-reminder-days needs a number");
            options.update_reminder_days = std.fmt.parseInt(u32, value, 10) catch
                return fail(log, "--update-reminder-days needs a whole number of days");
        } else if (std.mem.eql(u8, argument, "--allow-evidence-text")) {
            options.evidence_text = true;
        } else if (std.mem.eql(u8, argument, "--enable-jev-ranking")) {
            enable_jev_ranking = true;
        } else if (std.mem.eql(u8, argument, "--jev-endpoint")) {
            jev_endpoint = arguments.next() orelse return fail(log, "--jev-endpoint needs a URL");
        } else if (std.mem.eql(u8, argument, "--jev-model")) {
            jev_model = arguments.next() orelse return fail(log, "--jev-model needs a versioned model id");
        } else if (std.mem.eql(u8, argument, "--jev-send")) {
            jev_send = arguments.next() orelse return fail(log, "--jev-send needs a comma-separated category list");
        } else if (std.mem.eql(u8, argument, "--version")) {
            // Not serving, so stdout is free: a version belongs where scripts
            // read it.
            var stdout_buffer: [128]u8 = undefined;
            var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
            try stdout.interface.print("semidx-mcp {s}\n", .{mcp.protocol.product_version});
            try stdout.interface.flush();
            return;
        } else if (std.mem.eql(u8, argument, "--help") or std.mem.eql(u8, argument, "-h")) {
            try log.writeAll(usage);
            try log.flush();
            return;
        } else {
            try log.print("semidx-mcp: unknown argument {s}\n", .{argument});
            return fail(log, null);
        }
    }

    // Read the secret only when the enable flag is present. Its value is
    // never logged or printed; it is used only to construct the Jev adapter
    // `Server.init` owns, never copied anywhere else.
    var jev_api_key: ?[]const u8 = null;
    if (enable_jev_ranking) {
        const key = init.environ_map.get("TYPESAFE_API_KEY");
        const key_present = if (key) |value| value.len > 0 else false;
        options.jev = mcp.jev_consent.validate(jev_endpoint, jev_model, jev_send, key_present) catch |err| {
            return fail(log, mcp.jev_consent.describe(err));
        };
        jev_api_key = key;
    }

    options.launch = try mcp.updates.locate(gpa, io, argv0, init.environ_map.get("PATH"));
    defer switch (options.launch) {
        .known => |known| gpa.free(known.path),
        .unknown => {},
    };
    if (options.launch == .unknown) {
        try log.print("semidx-mcp: an installed update will not be noticed: {s}\n", .{options.launch.unknown});
        try log.flush();
    }

    var server = mcp.Server.init(gpa, io, options, log, jev_api_key) catch |err| {
        try log.print("semidx-mcp: could not index {s}: {t}\n", .{ options.root, err });
        try log.flush();
        std.process.exit(1);
    };
    defer server.deinit();
    server.wireJevProvider();
    if (server.owned_kotlin_closed_roots.len > 0) {
        try log.print("semidx-mcp: Kotlin closed roots enabled ({d}) for {s}\n", .{ server.owned_kotlin_closed_roots.len, options.root });
        try log.flush();
    }
    if (server.index.clojureClosedRoot()) |dir| {
        try log.print("semidx-mcp: Clojure closed root {s} enabled for {s}\n", .{ dir, options.root });
        try log.flush();
    }
    if (options.evidence_text) {
        try log.print("semidx-mcp: evidence text is enabled for {s}\n", .{options.root});
        try log.flush();
    }
    if (options.jev) |consent| {
        try log.print("semidx-mcp: Jev ranking is enabled; destination {s}, model {s}\n", .{ consent.origin, consent.model });
        try log.flush();
    }

    const stdin_buffer = try gpa.alloc(u8, mcp.protocol.max_message_bytes);
    defer gpa.free(stdin_buffer);
    var stdin = std.Io.File.stdin().reader(io, stdin_buffer);
    var stdout_buffer: [64 * 1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);

    try server.serve(&stdin.interface, &stdout.interface);
    try log.print("semidx-mcp: input closed; exiting\n", .{});
    try log.flush();
}

fn fail(log: *std.Io.Writer, message: ?[]const u8) !void {
    if (message) |text| try log.print("semidx-mcp: {s}\n", .{text});
    try log.writeAll(usage);
    try log.flush();
    std.process.exit(2);
}
