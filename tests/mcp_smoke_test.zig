//! Runtime smoke test for the local MCP stdio preview.
//!
//! It drives the built `semidx-mcp` executable as a client would: over its real
//! stdin and stdout, with stderr captured to a file. It passes only when every
//! stdout line is a JSON-RPC response to the request just sent, nothing else
//! reaches stdout before end of stream, the process exits with status 0, and
//! the whole stderr stream has been read.

const std = @import("std");
const build_options = @import("build_options");

const testing = std.testing;
const io = testing.io;
const Value = std.json.Value;

const stdio_client = @import("mcp_stdio_client.zig");
const Client = stdio_client.Client;
const modern_meta = stdio_client.modern_meta;

/// Text from the fixture's function bodies. The server never reads unit
/// contents into a result, so none of it may appear.
const fixture_body_text = [_][]const u8{ "self.name", "hello" };

test "semidx-mcp --version prints the product version to stdout and exits" {
    const gpa = testing.allocator;
    const result = try std.process.run(gpa, io, .{
        .argv = &.{ build_options.mcp_exe, "--version" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
    // The release this tree prepares. The version itself is defined once, in
    // build.zig.zon; this pins what the gate expects of it.
    try testing.expectEqualStrings("0.2.0", build_options.product_version);
    try testing.expectEqualStrings("semidx-mcp 0.2.0\n", result.stdout);
    try testing.expectEqualStrings("", result.stderr);
}

/// Creates `name` with `earlier` already written, leaving the file offset after
/// it, as a shell does for the second command of `(a; b) > file`.
fn fileWithEarlierOutput(dir: std.Io.Dir, name: []const u8, earlier: []const u8) !std.Io.File {
    const file = try dir.createFile(io, name, .{});
    errdefer file.close(io);
    try file.writeStreamingAll(io, earlier);
    return file;
}

test "semidx-mcp writes after the output a redirected file already holds" {
    const gpa = testing.allocator;
    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    var log_dir = testing.tmpDir(.{});
    defer log_dir.cleanup();
    try root_dir.dir.writeFile(io, .{ .sub_path = "greeter.zig", .data = "pub fn greet() void {}\n" });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);
    try log_dir.dir.writeFile(io, .{
        .sub_path = "requests.jsonl",
        .data = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/discover\",\"params\":{" ++ modern_meta ++ "}}\n",
    });

    const earlier = "earlier output\n";
    // `--version` and serving open stdout separately, so both run.
    const runs = [_]struct { argv: []const []const u8, stdout_start: []const u8, stderr_end: []const u8 }{
        .{
            .argv = &.{ build_options.mcp_exe, "--version" },
            .stdout_start = "semidx-mcp " ++ build_options.product_version ++ "\n",
            .stderr_end = "",
        },
        .{
            .argv = &.{ build_options.mcp_exe, "--root", root },
            .stdout_start = "{\"jsonrpc\":\"2.0\"",
            .stderr_end = "semidx-mcp: input closed; exiting\n",
        },
    };
    for (runs) |run| {
        {
            const stdin_file = try log_dir.dir.openFile(io, "requests.jsonl", .{});
            defer stdin_file.close(io);
            const stdout_file = try fileWithEarlierOutput(log_dir.dir, "stdout.log", earlier);
            defer stdout_file.close(io);
            const stderr_file = try fileWithEarlierOutput(log_dir.dir, "stderr.log", earlier);
            defer stderr_file.close(io);
            var child = try std.process.spawn(io, .{
                .argv = run.argv,
                .stdin = .{ .file = stdin_file },
                .stdout = .{ .file = stdout_file },
                .stderr = .{ .file = stderr_file },
            });
            try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(io));
        }
        const stdout_text = try log_dir.dir.readFileAlloc(io, "stdout.log", gpa, .limited(1 << 20));
        defer gpa.free(stdout_text);
        try testing.expectStringStartsWith(stdout_text, earlier);
        try testing.expectStringStartsWith(stdout_text[earlier.len..], run.stdout_start);
        const stderr_text = try log_dir.dir.readFileAlloc(io, "stderr.log", gpa, .limited(1 << 20));
        defer gpa.free(stderr_text);
        try testing.expectStringStartsWith(stderr_text, earlier);
        try testing.expectStringEndsWith(stderr_text, run.stderr_end);
    }
}

fn errorCode(response: Value) i64 {
    return response.object.get("error").?.object.get("code").?.integer;
}

test "semidx-mcp serves both protocol eras over stdio with nothing but protocol on stdout" {
    const gpa = testing.allocator;

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    var log_dir = testing.tmpDir(.{});
    defer log_dir.cleanup();

    const fixture_path = try std.fs.path.join(gpa, &.{ build_options.fixtures_dir, "zig", "greeter.zig" });
    defer gpa.free(fixture_path);
    const fixture = try std.Io.Dir.cwd().readFileAlloc(io, fixture_path, gpa, .limited(1 << 20));
    defer gpa.free(fixture);
    try root_dir.dir.writeFile(io, .{ .sub_path = "greeter.zig", .data = fixture });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);

    const stderr_file = try log_dir.dir.createFile(io, "stderr.log", .{});
    const client = client: {
        defer stderr_file.close(io);
        break :client try Client.start(gpa, build_options.mcp_exe, root, &.{}, log_dir.dir, stderr_file);
    };
    defer client.destroy();

    // -- 2026-07-28: stateless, per-request _meta ---------------------------
    const discover = try client.request(1, "server/discover", "{" ++ modern_meta ++ "}");
    const discovered = discover.object.get("result").?.object;
    try testing.expectEqualStrings("complete", discovered.get("resultType").?.string);
    try testing.expectEqualStrings("2026-07-28", discovered.get("supportedVersions").?.array.items[0].string);
    try testing.expect(discovered.get("capabilities").?.object.get("tools") != null);

    const list = try client.request(2, "tools/list", "{" ++ modern_meta ++ "}");
    const listed = list.object.get("result").?.object.get("tools").?.array.items;
    const expected_tools = [_][]const u8{ "semidx_health", "semidx_outline", "semidx_repo_map", "semidx_find_definitions", "semidx_references", "semidx_context", "semidx_refresh", "semidx_sync", "semidx_call_path", "semidx_impact" };
    try testing.expectEqual(expected_tools.len, listed.len);
    for (expected_tools, listed) |name, tool| try testing.expectEqualStrings(name, tool.object.get("name").?.string);

    const health = try client.callTool(3, "semidx_health", "{}");
    const first_revision = health.get("snapshot").?.object.get("revision").?.integer;
    try testing.expect(first_revision > 0);
    try testing.expectEqual(@as(i64, 1), health.get("units").?.object.get("current").?.integer);
    try testing.expect(!health.get("evidence_text").?.object.get("enabled").?.bool);
    try testing.expectEqualStrings(build_options.product_version, health.get("product_version").?.string);
    try testing.expect(health.get("semantic_contract_version").? == .null);
    // Started by its absolute path, the server watches that file. A test build
    // is a source build and carries no release time.
    const watched = health.get("updates").?.object;
    try testing.expectEqualStrings("current", watched.get("running_binary").?.object.get("state").?.string);
    // A relative start path is kept as the absolute path it named at start.
    const watched_path = watched.get("running_binary").?.object.get("path").?.string;
    try testing.expect(std.fs.path.isAbsolute(watched_path));
    try testing.expect(std.mem.endsWith(u8, watched_path, build_options.mcp_exe));
    try testing.expect(watched.get("release").?.object.get("age_days").? == .null);
    for (health.get("languages").?.array.items) |language| {
        try testing.expect(language.object.get("parser").?.object.get("available").?.bool);
    }

    // The top-level `greet` and the `greet` member of `Greeter`, told apart by
    // their container path.
    const definitions = try client.callTool(4, "semidx_find_definitions", "{\"name\":\"greet\",\"language\":\"zig\"}");
    try testing.expectEqual(@as(i64, 2), definitions.get("total").?.integer);
    var members: usize = 0;
    for (definitions.get("definitions").?.array.items) |item| {
        const greet = item.object;
        try testing.expectEqualStrings("greeter.zig", greet.get("evidence").?.object.get("unit").?.object.get("path").?.string);
        try testing.expectEqualStrings("fact", greet.get("existence").?.object.get("resolution").?.object.get("category").?.string);
        const container_path = greet.get("container_path").?.array.items;
        if (container_path.len == 1 and std.mem.eql(u8, "Greeter", container_path[0].string)) members += 1;
    }
    try testing.expectEqual(@as(usize, 1), members);

    const context = try client.callTool(5, "semidx_context", "{\"name\":\"announce\"}");
    const focus = context.get("focus").?.array.items[0].object;
    var saw_unresolved = false;
    var saw_fact = false;
    for (focus.get("outgoing").?.array.items) |relationship| {
        const category = relationship.object.get("resolution").?.object.get("category").?.string;
        const target = relationship.object.get("target").?.object;
        if (std.mem.eql(u8, category, "unresolved")) {
            saw_unresolved = true;
            // An unresolved claim keeps its designator and names no entity.
            try testing.expect(target.get("designator") != null and target.get("entity") == null);
        }
        if (std.mem.eql(u8, category, "fact")) saw_fact = true;
        try testing.expectEqualStrings("frontend.zig", relationship.object.get("producer").?.object.get("name").?.string);
        try testing.expectEqualStrings("current", relationship.object.get("freshness").?.string);
    }
    try testing.expect(saw_unresolved and saw_fact);
    try testing.expect(focus.get("diagnostics").?.array.items.len > 0);

    const unsupported = try client.request(6, "tools/list", "{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"1900-01-01\",\"io.modelcontextprotocol/clientCapabilities\":{}}}");
    try testing.expectEqual(@as(i64, -32022), errorCode(unsupported));
    const no_capabilities = try client.request(7, "tools/list", "{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"}}");
    try testing.expectEqual(@as(i64, -32602), errorCode(no_capabilities));

    // A notification gets no response; the next line answers the next request.
    try client.sendLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":5}}");
    try client.sendLine("{not json");
    const parse_error_line = try client.readLine("a parse error response");
    try testing.expect(std.mem.indexOf(u8, parse_error_line, "-32700") != null);

    // -- 2025-06-18: initialize, then requests without _meta -----------------
    const early = try client.request(8, "tools/list", "{}");
    try testing.expectEqual(@as(i64, -32602), errorCode(early));
    const initialize = try client.request(9, "initialize", "{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"smoke\",\"version\":\"1\"}}");
    const initialized = initialize.object.get("result").?.object;
    try testing.expectEqualStrings("2025-06-18", initialized.get("protocolVersion").?.string);
    try testing.expectEqualStrings("semidx", initialized.get("serverInfo").?.object.get("name").?.string);
    try client.sendLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}");
    const legacy_list = try client.request(10, "tools/list", "{}");
    try testing.expectEqual(expected_tools.len, legacy_list.object.get("result").?.object.get("tools").?.array.items.len);
    const legacy_call = try client.request(11, "tools/call", "{\"name\":\"semidx_repo_map\",\"arguments\":{}}");
    const legacy_result = legacy_call.object.get("result").?.object;
    try testing.expect(!legacy_result.get("isError").?.bool);
    try testing.expectEqual(@as(i64, 1), legacy_result.get("structuredContent").?.object.get("files_total").?.integer);

    // -- refresh observes an edit through a new snapshot ---------------------
    try root_dir.dir.writeFile(io, .{ .sub_path = "farewell.zig", .data = "pub fn farewell() void {}\n" });
    const refreshed = try client.callTool(12, "semidx_refresh", "{}");
    const second_revision = refreshed.get("snapshot").?.object.get("revision").?.integer;
    try testing.expect(second_revision > first_revision);
    try testing.expectEqual(first_revision, refreshed.get("previous_revision").?.integer);
    const farewell = try client.callTool(13, "semidx_find_definitions", "{\"name\":\"farewell\"}");
    try testing.expectEqual(second_revision, farewell.get("snapshot").?.object.get("revision").?.integer);
    try testing.expectEqual(@as(i64, 1), farewell.get("total").?.integer);

    // -- shutdown: close stdin, drain both streams, check the exit status ----
    const ended = try client.shutdown();
    try testing.expectEqualStrings("", ended.trailing);
    try testing.expectEqual(@as(u8, 0), ended.exit_code);

    const stderr_text = try log_dir.dir.readFileAlloc(io, "stderr.log", gpa, .limited(1 << 20));
    defer gpa.free(stderr_text);
    try testing.expect(std.unicode.utf8ValidateSlice(stderr_text));
    try testing.expect(std.mem.indexOf(u8, stderr_text, "semidx-mcp: indexed 1 source units") != null);
    try testing.expect(std.mem.indexOf(u8, stderr_text, "semidx-mcp: input closed; exiting") != null);

    // Default output carried locations and graph context, never body text.
    for (fixture_body_text) |text| {
        try testing.expect(std.mem.indexOf(u8, client.transcript.items, text) == null);
    }
    try testing.expect(std.unicode.utf8ValidateSlice(client.transcript.items));
}

// -- Plan 015 Stage 1: default-off Jev ranking consent -----------------------

fn envWithKey(gpa: std.mem.Allocator, key_value: ?[]const u8) !std.process.Environ.Map {
    var map = std.process.Environ.Map.init(gpa);
    errdefer map.deinit();
    if (key_value) |value| try map.put("TYPESAFE_API_KEY", value);
    return map;
}

test "semidx-mcp fails before serving when --enable-jev-ranking is given alone" {
    const gpa = testing.allocator;
    const result = try std.process.run(gpa, io, .{
        .argv = &.{ build_options.mcp_exe, "--root", ".", "--enable-jev-ranking" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 2 }, result.term);
    try testing.expectEqualStrings("", result.stdout);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "--jev-endpoint is required") != null);
}

test "semidx-mcp rejects incomplete Jev consent naming the missing item, not the key" {
    const gpa = testing.allocator;
    var env = try envWithKey(gpa, null);
    defer env.deinit();
    const result = try std.process.run(gpa, io, .{
        .argv = &.{
            build_options.mcp_exe,  "--root",         ".",
            "--enable-jev-ranking", "--jev-endpoint", "https://api.typesafe.ai/v1/systemone",
            "--jev-model",          "jev-1.13.0",
        },
        .environ_map = &env,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 2 }, result.term);
    // Endpoint and model are both valid, so --jev-send, the next item the
    // fixed check order looks at, is the named violation.
    try testing.expect(std.mem.indexOf(u8, result.stderr, "--jev-send is required") != null);
}

test "semidx-mcp rejects a moving model alias even with a complete consent set and a key" {
    const gpa = testing.allocator;
    var env = try envWithKey(gpa, "unused-test-key-value");
    defer env.deinit();
    const result = try std.process.run(gpa, io, .{
        .argv = &.{
            build_options.mcp_exe,       "--root",         ".",
            "--enable-jev-ranking",      "--jev-endpoint", "https://api.typesafe.ai/v1/systemone",
            "--jev-model",               "jev-latest",     "--jev-send",
            "query-text,graph-metadata",
        },
        .environ_map = &env,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 2 }, result.term);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "moving alias") != null);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "unused-test-key-value") == null);
}

test "semidx-mcp stays default-off even when the key is present without the enable flag" {
    const gpa = testing.allocator;
    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    var log_dir = testing.tmpDir(.{});
    defer log_dir.cleanup();
    try root_dir.dir.writeFile(io, .{ .sub_path = "greeter.zig", .data = "pub fn greet() void {}\n" });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);

    var env = try envWithKey(gpa, "unused-test-key-value");
    defer env.deinit();
    const stderr_file = try log_dir.dir.createFile(io, "stderr.log", .{});
    const client = client: {
        defer stderr_file.close(io);
        break :client try stdio_client.Client.startWithEnviron(gpa, build_options.mcp_exe, root, &.{}, log_dir.dir, stderr_file, &env);
    };
    defer client.destroy();

    const list = try client.request(1, "tools/list", "{" ++ modern_meta ++ "}");
    const listed = list.object.get("result").?.object.get("tools").?.array.items;
    // The default tools, semidx_call_path, and semidx_impact; no semidx_rank_context.
    try testing.expectEqual(@as(usize, 10), listed.len);

    const health = try client.callTool(2, "semidx_health", "{}");
    try testing.expect(health.get("outbound_projection") == null);

    const rank_call = try client.request(3, "tools/call", "{" ++ modern_meta ++ ",\"name\":\"semidx_rank_context\",\"arguments\":{}}");
    try testing.expectEqual(@as(i64, -32602), errorCode(rank_call));
    try testing.expect(std.mem.indexOf(u8, rank_call.object.get("error").?.object.get("message").?.string, "Unknown tool") != null);

    const ended = try client.shutdown();
    try testing.expectEqual(@as(u8, 0), ended.exit_code);

    const stderr_text = try log_dir.dir.readFileAlloc(io, "stderr.log", gpa, .limited(1 << 20));
    defer gpa.free(stderr_text);
    try testing.expect(std.mem.indexOf(u8, stderr_text, "Jev") == null);
    try testing.expect(std.mem.indexOf(u8, stderr_text, "unused-test-key-value") == null);
}

test "semidx-mcp advertises and serves semidx_rank_context under complete consent, always falling back" {
    const gpa = testing.allocator;
    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    var log_dir = testing.tmpDir(.{});
    defer log_dir.cleanup();
    try root_dir.dir.writeFile(io, .{ .sub_path = "greeter.zig", .data = "pub fn greet() void {}\n" });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);

    var env = try envWithKey(gpa, "unused-test-key-value");
    defer env.deinit();
    const stderr_file = try log_dir.dir.createFile(io, "stderr.log", .{});
    const client = client: {
        defer stderr_file.close(io);
        break :client try stdio_client.Client.startWithEnviron(gpa, build_options.mcp_exe, root, &.{
            "--enable-jev-ranking",
            "--jev-endpoint",
            "https://api.typesafe.ai/v1/systemone",
            "--jev-model",
            "jev-1.13.0",
            "--jev-send",
            "graph-metadata,query-text",
        }, log_dir.dir, stderr_file, &env);
    };
    defer client.destroy();

    const list = try client.request(1, "tools/list", "{" ++ modern_meta ++ "}");
    const listed = list.object.get("result").?.object.get("tools").?.array.items;
    try testing.expectEqual(@as(usize, 11), listed.len);
    var saw_rank_tool = false;
    for (listed) |tool| {
        if (std.mem.eql(u8, tool.object.get("name").?.string, "semidx_rank_context")) saw_rank_tool = true;
    }
    try testing.expect(saw_rank_tool);

    const health = try client.callTool(2, "semidx_health", "{}");
    const projection = health.get("outbound_projection").?.object;
    try testing.expectEqualStrings("https://api.typesafe.ai", projection.get("destination_origin").?.string);
    try testing.expectEqualStrings("jev-1.13.0", projection.get("model").?.string);
    const categories = projection.get("categories").?.array.items;
    try testing.expectEqualStrings("query-text", categories[0].string);
    try testing.expectEqualStrings("graph-metadata", categories[1].string);

    // No adapter is wired in before Plan 015 Stage 3, so even fully consented
    // and advertised, the tool always falls back visibly: every candidate
    // still comes back, in original graph order, with an honest reason.
    const ranked = try client.callTool(3, "semidx_rank_context", "{\"query\":\"who calls greet?\",\"name\":\"greet\"}");
    const ranking = ranked.get("ranking").?.object;
    try testing.expectEqualStrings("approximate_projection", ranking.get("kind").?.string);
    try testing.expectEqualStrings("unavailable", ranking.get("status").?.string);
    try testing.expectEqualStrings("https://api.typesafe.ai", ranking.get("destination_origin").?.string);
    try testing.expect(ranking.get("reason").?.string.len > 0);
    try testing.expect(ranked.get("focus").?.array.items.len > 0);

    const ended = try client.shutdown();
    try testing.expectEqual(@as(u8, 0), ended.exit_code);

    const stderr_text = try log_dir.dir.readFileAlloc(io, "stderr.log", gpa, .limited(1 << 20));
    defer gpa.free(stderr_text);
    try testing.expect(std.mem.indexOf(u8, stderr_text, "Jev ranking is enabled") != null);
    try testing.expect(std.mem.indexOf(u8, stderr_text, "unused-test-key-value") == null);
}

test "two independent server processes over the same content report the same source_state_id" {
    // Follow-up 021 / ADR 014 D2: a source-state identity is comparable across
    // processes, unlike snapshot.revision. This proves it with two real
    // semidx-mcp processes, not two scans inside one test process.
    const gpa = testing.allocator;

    const fixture_path = try std.fs.path.join(gpa, &.{ build_options.fixtures_dir, "zig", "greeter.zig" });
    defer gpa.free(fixture_path);
    const fixture = try std.Io.Dir.cwd().readFileAlloc(io, fixture_path, gpa, .limited(1 << 20));
    defer gpa.free(fixture);

    const Instance = struct {
        root_dir: testing.TmpDir,
        root: [:0]u8,
        log_dir: testing.TmpDir,
        client: *Client,

        fn start(contents: []const u8) !@This() {
            var root_dir = testing.tmpDir(.{});
            errdefer root_dir.cleanup();
            try root_dir.dir.writeFile(io, .{ .sub_path = "greeter.zig", .data = contents });
            const root = try root_dir.dir.realPathFileAlloc(io, ".", gpa);
            errdefer gpa.free(root);

            var log_dir = testing.tmpDir(.{});
            errdefer log_dir.cleanup();
            const stderr_file = try log_dir.dir.createFile(io, "stderr.log", .{});
            const client = client: {
                defer stderr_file.close(io);
                break :client try Client.start(gpa, build_options.mcp_exe, root, &.{}, log_dir.dir, stderr_file);
            };
            return .{ .root_dir = root_dir, .root = root, .log_dir = log_dir, .client = client };
        }

        fn deinit(self: *@This()) void {
            self.client.destroy();
            self.log_dir.cleanup();
            gpa.free(self.root);
            self.root_dir.cleanup();
        }
    };

    var a = try Instance.start(fixture);
    defer a.deinit();
    var b = try Instance.start(fixture);
    defer b.deinit();

    const health_a = try a.client.callTool(1, "semidx_health", "{}");
    const health_b = try b.client.callTool(1, "semidx_health", "{}");
    const id_a = health_a.get("snapshot").?.object.get("source_state_id").?.string;
    const id_b = health_b.get("snapshot").?.object.get("source_state_id").?.string;
    try testing.expectEqual(@as(usize, 64), id_a.len);
    try testing.expectEqualStrings(id_a, id_b);
}

test "two servers over different roots can publish the same revision, distinguished only by source_state_id" {
    // Follow-up 021: a revision alone does not identify content across
    // processes. Two structurally identical but differently-named single-unit
    // roots reach the same revision (nothing content-specific drives how many
    // times a fresh index republishes before its first snapshot), while their
    // source_state_id values differ because the content differs.
    const gpa = testing.allocator;

    const Instance = struct {
        root_dir: testing.TmpDir,
        root: [:0]u8,
        log_dir: testing.TmpDir,
        client: *Client,

        fn start(contents: []const u8) !@This() {
            var root_dir = testing.tmpDir(.{});
            errdefer root_dir.cleanup();
            try root_dir.dir.writeFile(io, .{ .sub_path = "a.zig", .data = contents });
            const root = try root_dir.dir.realPathFileAlloc(io, ".", gpa);
            errdefer gpa.free(root);

            var log_dir = testing.tmpDir(.{});
            errdefer log_dir.cleanup();
            const stderr_file = try log_dir.dir.createFile(io, "stderr.log", .{});
            const client = client: {
                defer stderr_file.close(io);
                break :client try Client.start(gpa, build_options.mcp_exe, root, &.{}, log_dir.dir, stderr_file);
            };
            return .{ .root_dir = root_dir, .root = root, .log_dir = log_dir, .client = client };
        }

        fn deinit(self: *@This()) void {
            self.client.destroy();
            self.log_dir.cleanup();
            gpa.free(self.root);
            self.root_dir.cleanup();
        }
    };

    var a = try Instance.start("pub fn a() void {}\n");
    defer a.deinit();
    var b = try Instance.start("pub fn totallyDifferentName() void {\n    return;\n}\n");
    defer b.deinit();

    const health_a = try a.client.callTool(1, "semidx_health", "{}");
    const health_b = try b.client.callTool(1, "semidx_health", "{}");
    try testing.expectEqual(health_a.get("snapshot").?.object.get("revision").?.integer, health_b.get("snapshot").?.object.get("revision").?.integer);
    try testing.expect(!std.mem.eql(u8, health_a.get("snapshot").?.object.get("source_state_id").?.string, health_b.get("snapshot").?.object.get("source_state_id").?.string));
}

test "a server restarted over unchanged content does not resume the revision it had before" {
    // Follow-up 021: nothing persists the revision counter across restarts.
    const gpa = testing.allocator;

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    try root_dir.dir.writeFile(io, .{ .sub_path = "a.zig", .data = "pub fn a() void {}\n" });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);

    var log_dir = testing.tmpDir(.{});
    defer log_dir.cleanup();

    const first_stderr = try log_dir.dir.createFile(io, "stderr.log", .{});
    const first_revision = revision: {
        const client = client: {
            defer first_stderr.close(io);
            break :client try Client.start(gpa, build_options.mcp_exe, root, &.{}, log_dir.dir, first_stderr);
        };
        defer client.destroy();
        const health = try client.callTool(1, "semidx_health", "{}");
        break :revision health.get("snapshot").?.object.get("revision").?.integer;
    };

    const second_stderr = try log_dir.dir.createFile(io, "stderr.log", .{});
    const second_revision = revision: {
        const client = client: {
            defer second_stderr.close(io);
            break :client try Client.start(gpa, build_options.mcp_exe, root, &.{}, log_dir.dir, second_stderr);
        };
        defer client.destroy();
        const health = try client.callTool(1, "semidx_health", "{}");
        break :revision health.get("snapshot").?.object.get("revision").?.integer;
    };

    try testing.expectEqual(first_revision, second_revision);
}

test "semidx-mcp.sh serves MCP over stdio from an installed binary by default and from zig-out with --dev" {
    const gpa = testing.allocator;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "checkout/scripts");
    try tmp.dir.createDirPath(io, "checkout/zig-out/bin");
    try tmp.dir.createDirPath(io, "installed/bin");
    try tmp.dir.createDirPath(io, "external");

    const script_src = try std.fs.path.join(gpa, &.{ build_options.scripts_dir, "semidx-mcp.sh" });
    defer gpa.free(script_src);
    const script_data = try std.Io.Dir.cwd().readFileAlloc(io, script_src, gpa, .limited(1 << 18));
    defer gpa.free(script_data);
    try tmp.dir.writeFile(io, .{
        .sub_path = "checkout/scripts/semidx-mcp.sh",
        .data = script_data,
        .flags = .{ .permissions = .executable_file },
    });

    const mcp_exe_abs = try std.Io.Dir.cwd().realPathFileAlloc(io, build_options.mcp_exe, gpa);
    defer gpa.free(mcp_exe_abs);
    try tmp.dir.writeFile(io, .{ .sub_path = "checkout/a.zig", .data = "pub fn inCheckout() void {}\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "external/b.zig", .data = "pub fn inExternal() void {}\n" });
    try tmp.dir.symLink(io, mcp_exe_abs, "installed/bin/semidx-mcp", .{});
    try tmp.dir.symLink(io, mcp_exe_abs, "checkout/zig-out/bin/semidx-mcp", .{});

    const base = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(base);
    const launcher = try std.fs.path.join(gpa, &.{ base, "checkout", "scripts", "semidx-mcp.sh" });
    defer gpa.free(launcher);
    const checkout = try std.fs.path.join(gpa, &.{ base, "checkout" });
    defer gpa.free(checkout);
    const external = try std.fs.path.join(gpa, &.{ base, "external" });
    defer gpa.free(external);
    const installed_bin = try std.fs.path.join(gpa, &.{ base, "installed", "bin" });
    defer gpa.free(installed_bin);
    const path = try std.fmt.allocPrint(gpa, "{s}:/usr/bin:/bin", .{installed_bin});
    defer gpa.free(path);

    var env = std.process.Environ.Map.init(gpa);
    defer env.deinit();
    try env.put("PATH", path);
    try env.put("SEMIDX_MCP_FALLBACK_BINDIRS", "");

    // Default launcher mode serves an external repository through the installed binary.
    {
        var log_dir = testing.tmpDir(.{});
        defer log_dir.cleanup();
        const stderr_file = try log_dir.dir.createFile(io, "stderr.log", .{});
        const client = client: {
            defer stderr_file.close(io);
            break :client try Client.startWithEnviron(gpa, launcher, external, &.{}, log_dir.dir, stderr_file, &env);
        };
        defer client.destroy();
        const health = try client.callTool(1, "semidx_health", "{}");
        try testing.expectEqualStrings(build_options.product_version, health.get("product_version").?.string);
        try testing.expectEqualStrings(external, health.get("root").?.string);
    }

    // Developer mode (--dev) serves the semidx checkout itself from zig-out/bin.
    {
        var dev_env = std.process.Environ.Map.init(gpa);
        defer dev_env.deinit();
        try dev_env.put("PATH", "/usr/bin:/bin");
        try dev_env.put("SEMIDX_MCP_FALLBACK_BINDIRS", "");

        var log_dir = testing.tmpDir(.{});
        defer log_dir.cleanup();
        const stderr_file = try log_dir.dir.createFile(io, "stderr.log", .{});
        const client = client: {
            defer stderr_file.close(io);
            break :client try Client.startWithEnviron(gpa, launcher, checkout, &.{"--dev"}, log_dir.dir, stderr_file, &dev_env);
        };
        defer client.destroy();
        const health = try client.callTool(1, "semidx_health", "{}");
        try testing.expectEqualStrings(build_options.product_version, health.get("product_version").?.string);
        try testing.expectEqualStrings(checkout, health.get("root").?.string);
    }
}
