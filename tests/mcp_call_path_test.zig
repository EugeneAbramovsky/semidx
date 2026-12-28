//! Stdio proof for `semidx_call_path`
//! ([Plan 032](../docs/plans/032_bounded_call_paths_for_impact_analysis.md)
//! Stage 4), over `fixtures/call_path`.
//!
//! It drives the built `semidx-mcp` executable: a uniquely shortest cross-file
//! path with every call site checked against the file, a negative answer that
//! cites an unresolved call from its proven prefix, an edit outside the server
//! that breaks and restores the path, compared after each sync with a fresh
//! server over the same files, a restart that reuses revision and ids for a
//! different pair, and the startup override of the candidate budget.

const std = @import("std");
const build_options = @import("build_options");

const testing = std.testing;
const io = testing.io;
const ObjectMap = std.json.ObjectMap;

const stdio_client = @import("mcp_stdio_client.zig");
const Client = stdio_client.Client;
const modern_meta = stdio_client.modern_meta;

const units = [_][]const u8{ "start.zig", "middle.zig", "detour.zig", "finish.zig" };

fn fixture(gpa: std.mem.Allocator, parts: []const []const u8) ![]u8 {
    const path = try std.fs.path.join(gpa, &.{ build_options.fixtures_dir, try std.fs.path.join(gpa, parts) });
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20));
}

/// A server over `root` with its stderr in its own log directory.
const Server = struct {
    log_dir: testing.TmpDir,
    client: *Client,
    next_id: i64 = 1,

    fn start(gpa: std.mem.Allocator, root: []const u8, extra: []const []const u8) !*Server {
        const self = try gpa.create(Server);
        errdefer gpa.destroy(self);
        self.* = .{ .log_dir = testing.tmpDir(.{}), .client = undefined };
        errdefer self.log_dir.cleanup();
        const stderr_file = try self.log_dir.dir.createFile(io, "stderr.log", .{});
        defer stderr_file.close(io);
        self.client = try Client.start(gpa, build_options.mcp_exe, root, extra, self.log_dir.dir, stderr_file);
        return self;
    }

    fn stop(self: *Server, gpa: std.mem.Allocator) void {
        if (self.client.shutdown()) |ended| {
            testing.expectEqual(@as(u8, 0), ended.exit_code) catch std.debug.print("semidx-mcp exited with {d}\n", .{ended.exit_code});
            testing.expectEqualStrings("", ended.trailing) catch std.debug.print("semidx-mcp wrote after its input closed\n", .{});
        } else |err| std.debug.print("semidx-mcp shutdown failed: {t}\n", .{err});
        self.client.destroy();
        self.log_dir.cleanup();
        gpa.destroy(self);
    }

    fn id(self: *Server) i64 {
        defer self.next_id += 1;
        return self.next_id;
    }

    fn call(self: *Server, name: []const u8, args: []const u8) !ObjectMap {
        return self.client.callTool(self.id(), name, args);
    }

    /// The text of a tool error, failing when the call succeeds.
    fn refused(self: *Server, name: []const u8, args: []const u8) ![]const u8 {
        const params = try std.fmt.allocPrint(self.client.arena.allocator(), "{{{s},\"name\":\"{s}\",\"arguments\":{s}}}", .{ modern_meta, name, args });
        const response = try self.client.request(self.id(), "tools/call", params);
        const result = response.object.get("result").?.object;
        try testing.expect(result.get("isError").?.bool);
        return result.get("content").?.array.items[0].object.get("text").?.string;
    }

    const Lookup = struct { id: i64, token: []const u8 };

    fn lookup(self: *Server, path: []const u8, name: []const u8) !Lookup {
        const arguments = try std.fmt.allocPrint(self.client.arena.allocator(), "{{\"path\":\"{s}\",\"name\":\"{s}\",\"resolution\":\"fact\"}}", .{ path, name });
        const result = try self.call("semidx_find_definitions", arguments);
        const definitions = result.get("definitions").?.array.items;
        try testing.expectEqual(@as(usize, 1), definitions.len);
        return .{ .id = definitions[0].object.get("id").?.integer, .token = result.get("snapshot").?.object.get("token").?.string };
    }

    fn pathArguments(self: *Server, from: Lookup, to: Lookup) ![]const u8 {
        return std.fmt.allocPrint(self.client.arena.allocator(), "{{\"from_entity_id\":{d},\"to_entity_id\":{d},\"snapshot_token\":\"{s}\"}}", .{ from.id, to.id, from.token });
    }

    /// The path between two definitions named by path and name, both looked
    /// up fresh in this process.
    fn route(self: *Server, from: [2][]const u8, to: [2][]const u8) !ObjectMap {
        const start_point = try self.lookup(from[0], from[1]);
        const end_point = try self.lookup(to[0], to[1]);
        return self.call("semidx_call_path", try self.pathArguments(start_point, end_point));
    }
};

/// Everything a proof says except process-local ids: per definition its name,
/// unit and lines; per step its kind, resolution, freshness, producer, and
/// call site. Two servers over the same files must agree on it exactly.
fn signature(arena: std.mem.Allocator, result: ObjectMap) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "{s}\n", .{result.get("outcome").?.string});
    const proof = result.get("path") orelse return out.items;
    for (proof.object.get("definitions").?.array.items) |item| {
        const definition = item.object;
        const range = definition.get("range").?.object;
        try out.print(arena, "def {s} {s} {d}-{d}\n", .{ definition.get("name").?.string, definition.get("path").?.string, range.get("start_line").?.integer, range.get("end_line").?.integer });
    }
    for (proof.object.get("steps").?.array.items) |item| {
        const step = item.object;
        const site = step.get("call_site").?.object;
        const range = site.get("range").?.object;
        try out.print(arena, "step {s} {s} {s} {s} {s} {d}-{d}\n", .{
            step.get("kind").?.string,
            step.get("resolution").?.object.get("category").?.string,
            step.get("freshness").?.string,
            step.get("producer").?.object.get("name").?.string,
            site.get("path").?.string,
            range.get("start_line").?.integer,
            range.get("end_line").?.integer,
        });
    }
    return out.items;
}

/// Every step's call site is a line of the file that names the callee.
fn expectCallSites(gpa: std.mem.Allocator, root: std.Io.Dir, result: ObjectMap) !void {
    const proof = result.get("path").?.object;
    const definitions = proof.get("definitions").?.array.items;
    for (proof.get("steps").?.array.items, 0..) |item, i| {
        const site = item.object.get("call_site").?.object;
        const text = try root.readFileAlloc(io, site.get("path").?.string, gpa, .limited(1 << 20));
        defer gpa.free(text);
        const line_number: usize = @intCast(site.get("range").?.object.get("start_line").?.integer);
        var lines = std.mem.splitScalar(u8, text, '\n');
        var line: []const u8 = "";
        for (0..line_number) |_| line = lines.next().?;
        const callee = definitions[i + 1].object.get("name").?.string;
        if (std.mem.indexOf(u8, line, callee) == null) {
            std.debug.print("call site line {d} of {s} does not name {s}: {s}\n", .{ line_number, site.get("path").?.string, callee, line });
            return error.TestCallSiteMismatch;
        }
    }
}

fn names(arena: std.mem.Allocator, result: ObjectMap) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (result.get("path").?.object.get("definitions").?.array.items) |item| try out.append(arena, item.object.get("name").?.string);
    return out.items;
}

fn expectNames(arena: std.mem.Allocator, result: ObjectMap, expected: []const []const u8) !void {
    const actual = try names(arena, result);
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| try testing.expectEqualStrings(e, a);
}

/// The live server's proof agrees with a fresh server's over the same files.
fn expectFreshAgrees(gpa: std.mem.Allocator, arena: std.mem.Allocator, root: []const u8, live: ObjectMap, from: [2][]const u8, to: [2][]const u8) !void {
    const fresh = try Server.start(gpa, root, &.{});
    defer fresh.stop(gpa);
    const answer = try fresh.route(from, to);
    try testing.expectEqualStrings(try signature(arena, answer), try signature(arena, live));
}

const begin = [2][]const u8{ "start.zig", "begin" };
const arrive = [2][]const u8{ "finish.zig", "arrive" };
const elsewhere = [2][]const u8{ "finish.zig", "elsewhere" };

test "semidx_call_path over stdio follows edits and agrees with a fresh index after each sync" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    for (units) |unit| {
        const data = try fixture(arena, &.{ "units", unit });
        try root_dir.dir.writeFile(io, .{ .sub_path = unit, .data = data });
    }
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    const live = try Server.start(gpa, root, &.{});
    defer live.stop(gpa);

    const list = try live.client.request(live.id(), "tools/list", "{" ++ modern_meta ++ "}");
    var offered = false;
    for (list.object.get("result").?.object.get("tools").?.array.items) |tool| {
        if (std.mem.eql(u8, "semidx_call_path", tool.object.get("name").?.string)) offered = true;
    }
    try testing.expect(offered);

    // The uniquely shortest route crosses three files in two calls.
    const shortest = try live.route(begin, arrive);
    try testing.expectEqualStrings("found", shortest.get("outcome").?.string);
    try expectNames(arena, shortest, &.{ "begin", "relay", "arrive" });
    try expectCallSites(arena, root_dir.dir, shortest);
    try testing.expect(std.mem.indexOf(u8, try signature(arena, shortest), "step calls fact current frontend.zig start.zig 9-9") != null);
    try expectFreshAgrees(gpa, arena, root, shortest, begin, arrive);

    // No route to `elsewhere`; the unresolved call in `arrive` is cited with
    // the proven prefix that reached it, and names no target.
    const negative = try live.route(begin, elsewhere);
    try testing.expectEqualStrings("no_path", negative.get("outcome").?.string);
    try testing.expect(negative.get("next_step") == null);
    const example = negative.get("unresolved_example").?.object;
    const prefix_names = example.get("prefix").?.object.get("definitions").?.array.items;
    try testing.expectEqual(@as(usize, 3), prefix_names.len);
    try testing.expectEqualStrings("arrive", prefix_names[2].object.get("name").?.string);
    const cited = example.get("call").?.object;
    try testing.expectEqualStrings("vanish", cited.get("designator").?.object.get("name").?.string);
    try testing.expectEqualStrings("finish.zig", cited.get("call_site").?.object.get("path").?.string);
    try testing.expect(cited.get("target_id") == null);

    // Break the shorter route outside the server.
    const before = try live.lookup(begin[0], begin[1]);
    const before_end = try live.lookup(arrive[0], arrive[1]);
    try root_dir.dir.writeFile(io, .{ .sub_path = "middle.zig", .data = try fixture(arena, &.{ "edits", "middle_without_call.zig" }) });
    const unsynced = try live.refused("semidx_call_path", try live.pathArguments(before, before_end));
    try testing.expect(std.mem.startsWith(u8, unsynced, "semidx_preflight_out_of_date:"));
    _ = try live.call("semidx_sync", "{}");
    const stale_token = try live.refused("semidx_call_path", try live.pathArguments(before, before_end));
    try testing.expect(std.mem.startsWith(u8, stale_token, "semidx_snapshot_token_mismatch:"));

    const broken = try live.route(begin, arrive);
    try testing.expectEqualStrings("found", broken.get("outcome").?.string);
    try expectNames(arena, broken, &.{ "begin", "wander", "stroll", "arrive" });
    try expectCallSites(arena, root_dir.dir, broken);
    try expectFreshAgrees(gpa, arena, root, broken, begin, arrive);

    // Restore it.
    try root_dir.dir.writeFile(io, .{ .sub_path = "middle.zig", .data = try fixture(arena, &.{ "units", "middle.zig" }) });
    _ = try live.call("semidx_sync", "{}");
    const restored = try live.route(begin, arrive);
    try expectNames(arena, restored, &.{ "begin", "relay", "arrive" });
    try expectCallSites(arena, root_dir.dir, restored);
    try testing.expectEqualStrings(try signature(arena, shortest), try signature(arena, restored));
    try expectFreshAgrees(gpa, arena, root, restored, begin, arrive);
}

test "a token from a previous process is refused although revision and ids repeat" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    try root_dir.dir.writeFile(io, .{ .sub_path = "pair.zig", .data = try fixture(arena, &.{ "restart", "before", "pair.zig" }) });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    var first_revision: i64 = undefined;
    var replayed: []const u8 = undefined;
    var old_ids: [2]i64 = undefined;
    {
        const first = try Server.start(gpa, root, &.{});
        defer first.stop(gpa);
        first_revision = (try first.call("semidx_sync", "{}")).get("snapshot").?.object.get("revision").?.integer;
        const old_a = try first.lookup("pair.zig", "oldA");
        const old_b = try first.lookup("pair.zig", "oldB");
        old_ids = .{ old_a.id, old_b.id };
        replayed = try arena.dupe(u8, try first.pathArguments(old_a, old_b));
        try testing.expectEqualStrings("found", (try first.call("semidx_call_path", replayed)).get("outcome").?.string);
    }

    try root_dir.dir.writeFile(io, .{ .sub_path = "pair.zig", .data = try fixture(arena, &.{ "restart", "after", "pair.zig" }) });
    const second = try Server.start(gpa, root, &.{});
    defer second.stop(gpa);
    try testing.expectEqual(first_revision, (try second.call("semidx_sync", "{}")).get("snapshot").?.object.get("revision").?.integer);
    const new_a = try second.lookup("pair.zig", "newA");
    const new_b = try second.lookup("pair.zig", "newB");
    // The same numbers now name a different pair.
    try testing.expectEqual(old_ids[0], new_a.id);
    try testing.expectEqual(old_ids[1], new_b.id);

    const refused = try second.refused("semidx_call_path", replayed);
    try testing.expect(std.mem.startsWith(u8, refused, "semidx_snapshot_token_mismatch:"));
    const answer = try second.call("semidx_call_path", try second.pathArguments(new_a, new_b));
    try testing.expectEqualStrings("found", answer.get("outcome").?.string);
    try expectNames(arena, answer, &.{ "newA", "newB" });
}

test "the candidate budget can be lowered at startup and never raised" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    for (units) |unit| {
        try root_dir.dir.writeFile(io, .{ .sub_path = unit, .data = try fixture(arena, &.{ "units", unit }) });
    }
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    const default = try Server.start(gpa, root, &.{});
    const default_budget = (try default.route(begin, arrive)).get("candidate_budget").?.integer;
    default.stop(gpa);
    try testing.expectEqual(@as(i64, 100_000), default_budget);

    const lowered = try Server.start(gpa, root, &.{ "--call-path-max-candidates", "1" });
    defer lowered.stop(gpa);
    const limited = try lowered.route(begin, arrive);
    try testing.expectEqual(@as(i64, 1), limited.get("candidate_budget").?.integer);
    try testing.expectEqualStrings("search_limit_reached", limited.get("outcome").?.string);
    try testing.expectEqualStrings("inspect_callers", limited.get("next_step").?.object.get("action").?.string);

    // The default is the qualified budget, and nothing may raise it.
    const above = try std.fmt.allocPrint(arena, "{d}", .{default_budget + 1});
    for ([_][]const u8{ "0", above, "many" }) |value| {
        const result = try std.process.run(gpa, io, .{
            .argv = &.{ build_options.mcp_exe, "--root", root, "--call-path-max-candidates", value },
            .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
        });
        defer gpa.free(result.stdout);
        defer gpa.free(result.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 2 }, result.term);
        try testing.expectEqualStrings("", result.stdout);
        try testing.expect(std.mem.indexOf(u8, result.stderr, "--call-path-max-candidates") != null);
    }
}

test "semidx_impact over stdio uses one preflight scan per request and matches semidx_call_path proof" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    for (units) |unit| {
        try root_dir.dir.writeFile(io, .{ .sub_path = unit, .data = try fixture(arena, &.{ "units", unit }) });
    }
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    const server = try Server.start(gpa, root, &.{});
    defer server.stop(gpa);

    _ = try server.call("semidx_sync", "{}");
    const h0 = try server.call("semidx_health", "{\"detail\":\"full\"}");
    const scans_0 = h0.get("preflight_scans").?.integer;

    const impact = try server.call(
        "semidx_impact",
        "{\"target\":{\"path\":\"finish.zig\",\"name\":\"arrive\"},\"from\":{\"path\":\"start.zig\",\"name\":\"begin\"}}",
    );
    const h1 = try server.call("semidx_health", "{\"detail\":\"full\"}");
    const scans_1 = h1.get("preflight_scans").?.integer;
    // `scans_1 - scans_0` counts 1 preflight scan for `semidx_impact` + 1 for `semidx_health`.
    try testing.expectEqual(@as(i64, 2), scans_1 - scans_0);

    // Compare against the legacy 3-call sequence (`find_definitions` x2 + `call_path`), which runs 3 preflight scans.
    const legacy = try server.route(begin, arrive);
    const h2 = try server.call("semidx_health", "{\"detail\":\"full\"}");
    const scans_2 = h2.get("preflight_scans").?.integer;
    try testing.expectEqual(@as(i64, 4), scans_2 - scans_1);

    const impact_cp = impact.get("call_path").?.object;
    try testing.expectEqualStrings("found", impact_cp.get("outcome").?.string);
    try testing.expectEqual(legacy.get("inspected_candidates").?.integer, impact_cp.get("inspected_candidates").?.integer);
    try testing.expectEqualStrings(try signature(arena, legacy), try signature(arena, impact_cp));
    try expectCallSites(gpa, root_dir.dir, impact_cp);
}

test "semidx_impact over stdio reports budget exhaustion for omitted examples and oversized locators" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    for (units) |unit| {
        const data = try fixture(arena, &.{ "units", unit });
        try root_dir.dir.writeFile(io, .{ .sub_path = unit, .data = data });
    }
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    const server = try Server.start(gpa, root, &.{});
    defer server.stop(gpa);

    _ = try server.call("semidx_sync", "{}");

    // 1. Tight budget on no_path omits unresolved_example AND sets budget_exhausted.
    const tight_neg = try server.call(
        "semidx_impact",
        "{\"target\":{\"path\":\"finish.zig\",\"name\":\"elsewhere\"},\"from\":{\"path\":\"start.zig\",\"name\":\"begin\"},\"max_response_bytes\":1200}",
    );
    const cp = tight_neg.get("call_path").?.object;
    try testing.expectEqualStrings("no_path", cp.get("outcome").?.string);
    try testing.expect(cp.get("unresolved_example") == null);
    try testing.expect(cp.get("unresolved_example_omitted").?.bool);
    try testing.expect(tight_neg.get("budget_exhausted").?.bool);
    try testing.expectEqual(@as(i64, 1), tight_neg.get("omitted_by_budget").?.object.get("unresolved_example").?.integer);
    try testing.expect(tight_neg.get("narrowing_hints") != null);

    // 2. Oversized missing target name (4096 bytes) under max_response_bytes: 128
    // bounds the echoed locator and reports budget_exhausted: true.
    const huge_name = try arena.alloc(u8, 4096);
    @memset(huge_name, 'x');
    const huge_args = try std.fmt.allocPrint(
        arena,
        "{{\"target\":{{\"path\":\"start.zig\",\"name\":\"{s}\"}},\"max_response_bytes\":128}}",
        .{huge_name},
    );
    const huge_res = try server.call("semidx_impact", huge_args);
    const encoded = try std.json.Stringify.valueAlloc(arena, std.json.Value{ .object = huge_res }, .{});
    try testing.expect(encoded.len < 1024);
    try testing.expect(huge_res.get("budget_exhausted").?.bool);
    try testing.expect(huge_res.get("narrowing_hints") != null);
    const target_obj = huge_res.get("target").?.object;
    try testing.expectEqualStrings("not_found", target_obj.get("status").?.string);
    const echoed_loc = target_obj.get("locator").?.object;
    try testing.expect(echoed_loc.get("truncated").?.bool);
    try testing.expect(echoed_loc.get("name").?.string.len < huge_name.len);
}

test "semidx_impact over stdio omits source_text even with --allow-evidence-text while other tools keep opt-in" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    try root_dir.dir.writeFile(io, .{
        .sub_path = "sample.ts",
        .data =
        \\export function callee(): number {
        \\  return 42;
        \\}
        \\export function caller(svc: { callee(): number }): number {
        \\  svc.callee();
        \\  return callee();
        \\}
        \\
        ,
    });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    const server = try Server.start(gpa, root, &.{"--allow-evidence-text"});
    defer server.stop(gpa);

    _ = try server.call("semidx_sync", "{}");

    // Other tools preserve `--allow-evidence-text`.
    const found = try server.call("semidx_find_definitions", "{\"path\":\"sample.ts\",\"name\":\"callee\"}");
    const found_json = try std.json.Stringify.valueAlloc(arena, std.json.Value{ .object = found }, .{});
    try testing.expect(std.mem.indexOf(u8, found_json, "\"source_text\"") != null);

    // `semidx_impact` never emits `source_text` on resolved target, from,
    // incoming_facts, candidate_unresolved_mentions, or call_path.
    const impact = try server.call(
        "semidx_impact",
        "{\"target\":{\"path\":\"sample.ts\",\"name\":\"callee\"},\"from\":{\"path\":\"sample.ts\",\"name\":\"caller\"}}",
    );
    const impact_json = try std.json.Stringify.valueAlloc(arena, std.json.Value{ .object = impact }, .{});
    try testing.expect(std.mem.indexOf(u8, impact_json, "\"source_text\"") == null);
    try testing.expectEqualStrings("resolved", impact.get("target").?.object.get("status").?.string);
    try testing.expectEqualStrings("resolved", impact.get("from").?.object.get("status").?.string);
    try testing.expectEqual(@as(usize, 1), impact.get("incoming_facts").?.array.items.len);
    try testing.expectEqual(@as(usize, 1), impact.get("candidate_unresolved_mentions").?.array.items.len);
    try testing.expectEqualStrings("found", impact.get("call_path").?.object.get("outcome").?.string);
}

test "semidx_impact over stdio keeps incoming facts when a valid long locator echo is truncated" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const long_name = try arena.alloc(u8, 300);
    @memset(long_name, 'a');
    const control_name = try arena.alloc(u8, 240);
    @memset(control_name, 'b');

    const source = try std.fmt.allocPrint(
        arena,
        \\export function {s}(): number {{ return 1; }}
        \\export function callLong(): number {{ return {s}(); }}
        \\export function {s}(): number {{ return 2; }}
        \\export function callControl(): number {{ return {s}(); }}
        \\
    ,
        .{ long_name, long_name, control_name, control_name },
    );

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    try root_dir.dir.writeFile(io, .{ .sub_path = "probe.ts", .data = source });
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    const server = try Server.start(gpa, root, &.{});
    defer server.stop(gpa);

    _ = try server.call("semidx_sync", "{}");

    // 300-char valid name: locator echo is truncated and budget_exhausted is
    // reported, yet the fitting incoming fact is still returned.
    const long_args = try std.fmt.allocPrint(
        arena,
        "{{\"target\":{{\"path\":\"probe.ts\",\"name\":\"{s}\"}},\"max_response_bytes\":32000}}",
        .{long_name},
    );
    const long_res = try server.call("semidx_impact", long_args);
    const long_target = long_res.get("target").?.object;
    try testing.expectEqualStrings("resolved", long_target.get("status").?.string);
    try testing.expect(long_target.get("locator").?.object.get("truncated").?.bool);
    try testing.expect(long_res.get("budget_exhausted").?.bool);
    try testing.expectEqual(@as(i64, 1), long_res.get("incoming_calls_total").?.integer);
    try testing.expectEqual(@as(usize, 1), long_res.get("incoming_facts").?.array.items.len);
    try testing.expect(!long_res.get("incoming_facts_truncated").?.bool);
    try testing.expectEqual(@as(i64, 0), long_res.get("omitted_by_budget").?.object.get("incoming_facts").?.integer);

    // 240-char control: locator fits verbatim and budget_exhausted stays false.
    const ctrl_args = try std.fmt.allocPrint(
        arena,
        "{{\"target\":{{\"path\":\"probe.ts\",\"name\":\"{s}\"}},\"max_response_bytes\":32000}}",
        .{control_name},
    );
    const ctrl_res = try server.call("semidx_impact", ctrl_args);
    const ctrl_target = ctrl_res.get("target").?.object;
    try testing.expectEqualStrings("resolved", ctrl_target.get("status").?.string);
    try testing.expect(ctrl_target.get("locator").?.object.get("truncated") == null);
    try testing.expect(!ctrl_res.get("budget_exhausted").?.bool);
    try testing.expectEqual(@as(i64, 1), ctrl_res.get("incoming_calls_total").?.integer);
    try testing.expectEqual(@as(usize, 1), ctrl_res.get("incoming_facts").?.array.items.len);
}

test "semidx_impact over stdio retry with next_step.max_response_bytes fits the whole proof in one retry" {
    const gpa = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root_dir = testing.tmpDir(.{});
    defer root_dir.cleanup();
    for (units) |unit| {
        const data = try fixture(arena, &.{ "units", unit });
        try root_dir.dir.writeFile(io, .{ .sub_path = unit, .data = data });
    }
    const root = try root_dir.dir.realPathFileAlloc(io, ".", arena);

    const server = try Server.start(gpa, root, &.{});
    defer server.stop(gpa);

    _ = try server.call("semidx_sync", "{}");

    const tight = try server.call(
        "semidx_impact",
        "{\"target\":{\"path\":\"finish.zig\",\"name\":\"arrive\"},\"from\":{\"path\":\"start.zig\",\"name\":\"begin\"},\"max_response_bytes\":128}",
    );
    const tight_cp = tight.get("call_path").?.object;
    try testing.expectEqualStrings("response_limit_reached", tight_cp.get("outcome").?.string);
    try testing.expect(tight_cp.get("path") == null);
    try testing.expect(tight.get("budget_exhausted").?.bool);
    const next = tight_cp.get("next_step").?.object;
    try testing.expectEqualStrings("increase_max_response_bytes", next.get("action").?.string);
    const suggested = next.get("max_response_bytes").?.integer;

    // One retry with the advertised budget must return the whole 2-hop proof.
    const retry_args = try std.fmt.allocPrint(
        arena,
        "{{\"target\":{{\"path\":\"finish.zig\",\"name\":\"arrive\"}},\"from\":{{\"path\":\"start.zig\",\"name\":\"begin\"}},\"max_response_bytes\":{d}}}",
        .{suggested},
    );
    const retried = try server.call("semidx_impact", retry_args);
    const retried_cp = retried.get("call_path").?.object;
    try testing.expectEqualStrings("found", retried_cp.get("outcome").?.string);
    try testing.expectEqual(@as(i64, 2), retried_cp.get("path").?.object.get("hops").?.integer);
    try expectNames(arena, retried_cp, &.{ "begin", "relay", "arrive" });
}
