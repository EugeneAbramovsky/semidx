//! Tests for the opt-in Plan 017 Stage 1 measurement driver.
//!
//! Covers the macOS concurrent stdout/stderr + 250ms RSS feasibility probe,
//! malformed JSON, unexpected EOF, late crash, hung child, wrong edit hashes,
//! root escape, missing RSS, binary hash mismatch, bounded transcript
//! retention, pinned nearest-rank quantiles, and real fixture replay over both
//! supported MCP protocol eras (`2026-07-28` and `2025-06-18`).

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const adoption_measure = @import("adoption_measure");
const adoption_stdio = adoption_measure.stdio;

const testing = std.testing;
const io = testing.io;

fn failingRss(_: std.posix.pid_t) error{RssUnavailable}!u64 {
    return error.RssUnavailable;
}

fn copyFixtures(src_path: []const u8, dest_dir: std.Io.Dir) !void {
    var src_dir = try std.Io.Dir.cwd().openDir(io, src_path, .{ .iterate = true });
    defer src_dir.close(io);
    var walker = try src_dir.walk(testing.allocator);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        switch (entry.kind) {
            .directory => try dest_dir.createDirPath(io, entry.path),
            .file => {
                if (std.Io.Dir.path.dirname(entry.path)) |parent| {
                    try dest_dir.createDirPath(io, parent);
                }
                const bytes = try src_dir.readFileAlloc(io, entry.path, testing.allocator, .limited(4 * 1024 * 1024));
                defer testing.allocator.free(bytes);
                try dest_dir.writeFile(io, .{ .sub_path = entry.path, .data = bytes });
            },
            else => {},
        }
    }
}

test "macOS feasibility probe: concurrent stdout/stderr, 250ms RSS during idle stdout, deadline kill and reap" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const rss_log = try tmp.dir.createFile(io, "rss.jsonl", .{ .truncate = true });
    defer rss_log.close(io);

    // Emit stdout & stderr bursts, sleep ~700ms with stdout idle so >= 2 RSS
    // samples fire on the 250ms schedule, then sleep past the deadline.
    const argv: [3][]const u8 = .{
        "/bin/sh",
        "-c",
        "printf 'ready\\n'; printf 'err-burst-1\\n' >&2; sleep 0.7; printf 'err-burst-2\\n' >&2; sleep 10",
    };
    var child = try adoption_stdio.BoundedChild.spawn(
        testing.allocator,
        io,
        &argv,
        tmp.dir,
        "feasibility",
        rss_log,
        .{ .sample_interval_ms = 250, .require_rss = true },
    );
    defer child.deinit();

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const first = try child.readLine(arena_state.allocator(), 2000);
    try testing.expectEqualStrings("ready", first);

    // Next read waits while stdout is completely idle, samples RSS, drains stderr,
    // then hits the 1100ms deadline and kills/reaps the child.
    try testing.expectError(error.RequestTimedOut, child.readLine(arena_state.allocator(), 1100));
    try testing.expect(child.child.id == null);
    try testing.expect(child.rss.sample_count >= 3);
    try testing.expect(child.rss.missing_count == 0);
    try testing.expect(child.rss.peak_server_rss_bytes > 0);
    try testing.expect(child.rss.peak_driver_rss_bytes > 0);
    try testing.expect(child.rss.max_gap_ns > 0);

    const stderr_text = try tmp.dir.readFileAlloc(io, "feasibility_stderr.log", testing.allocator, .limited(65536));
    defer testing.allocator.free(stderr_text);
    try testing.expect(std.mem.indexOf(u8, stderr_text, "err-burst-1") != null);
    try testing.expect(std.mem.indexOf(u8, stderr_text, "err-burst-2") != null);
}

test "malformed JSON, unexpected EOF, and late non-zero exit" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // Malformed JSON
    {
        const child = try adoption_stdio.BoundedChild.spawn(
            testing.allocator,
            io,
            &.{ "/bin/sh", "-c", "printf '{bad json\\n'" },
            tmp.dir,
            "malformed",
            null,
            .{ .require_rss = false },
        );
        var client: adoption_stdio.McpClient = .{ .proc = child, .era = .modern_2026_07_28 };
        defer client.deinit();
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();
        try testing.expectError(error.MalformedJson, client.callTool(arena_state.allocator(), "semidx_sync", "{}", 2000));
        _ = client.shutdown(2000);
    }

    // Unexpected EOF
    {
        var child = try adoption_stdio.BoundedChild.spawn(
            testing.allocator,
            io,
            &.{ "/bin/sh", "-c", "exit 0" },
            tmp.dir,
            "eof",
            null,
            .{ .require_rss = false },
        );
        defer child.deinit();
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();
        try testing.expectError(error.UnexpectedEof, child.readLine(arena_state.allocator(), 2000));
        _ = child.shutdown(2000);
    }

    // Late crash (non-zero exit after response)
    {
        var child = try adoption_stdio.BoundedChild.spawn(
            testing.allocator,
            io,
            &.{ "/bin/sh", "-c", "printf 'ok\\n'; exit 17" },
            tmp.dir,
            "late_crash",
            null,
            .{ .require_rss = false },
        );
        defer child.deinit();
        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();
        const line = try child.readLine(arena_state.allocator(), 2000);
        try testing.expectEqualStrings("ok", line);
        const exit_info = child.shutdown(2000);
        try testing.expectEqual(@as(?u8, 17), exit_info.exit_code);
        try testing.expect(!exit_info.killed);
    }
}

test "missing RSS fails explicitly" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try testing.expectError(
        error.RssUnavailable,
        adoption_stdio.BoundedChild.spawn(
            testing.allocator,
            io,
            &.{ "/bin/sh", "-c", "sleep 1" },
            tmp.dir,
            "missing_rss",
            null,
            .{ .rss_reader = failingRss, .require_rss = true },
        ),
    );
}

test "bounded transcript retention streams 2000 lines without growing buffer" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var child = try adoption_stdio.BoundedChild.spawn(
        testing.allocator,
        io,
        &.{ "/bin/sh", "-c", "i=0; while [ $i -lt 2000 ]; do printf 'line-%04d-payload\\n' $i; i=$((i+1)); done" },
        tmp.dir,
        "bounded",
        null,
        .{ .require_rss = false },
    );
    defer child.deinit();

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var count: usize = 0;
    while (count < 2000) : (count += 1) {
        const line = try child.readLine(arena_state.allocator(), 5000);
        try testing.expect(std.mem.startsWith(u8, line, "line-"));
        _ = arena_state.reset(.retain_capacity);
    }
    try testing.expect(child.max_stdout_buf_len < 65536);
    const exit_info = child.shutdown(2000);
    try testing.expectEqual(@as(?u8, 0), exit_info.exit_code);

    const log_bytes = try tmp.dir.readFileAlloc(io, "bounded_stdout.log", testing.allocator, .limited(256 * 1024));
    defer testing.allocator.free(log_bytes);
    try testing.expectEqual(@as(usize, 2000), std.mem.count(u8, log_bytes, "\n"));
}

test "root escape, edit hash mismatch, and binary hash mismatch fail closed" {
    try testing.expectError(error.RootEscape, adoption_measure.verifyRelativePath("../escape.java"));
    try testing.expectError(error.RootEscape, adoption_measure.verifyRelativePath("/etc/passwd"));
    try testing.expectError(error.RootEscape, adoption_measure.verifyRelativePath("a/../b.java"));
    try testing.expectError(error.RootEscape, adoption_measure.verifyRelativePath("a\\b.java"));
    try adoption_measure.verifyRelativePath("src/main/java/Demo.java");

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const initial = "class A {}\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "A.java", .data = initial });
    const init_sha = adoption_measure.sha256BytesHex(initial);
    const wrong_sha = "0000000000000000000000000000000000000000000000000000000000000000";

    const bad_init: adoption_measure.EditSpec = .{
        .edit_id = "bad_init",
        .corpus = "test",
        .path = "A.java",
        .initial_sha256 = wrong_sha,
        .byte_offset = 0,
        .delete_len = 0,
        .replacement_utf8 = "// x\n",
        .final_sha256 = wrong_sha,
        .inverse_offset = 0,
        .inverse_delete_len = 5,
        .inverse_replacement_utf8 = "",
    };
    try testing.expectError(error.EditInitialHashMismatch, adoption_measure.applyEdit(testing.allocator, io, tmp.dir, bad_init));

    const bad_final: adoption_measure.EditSpec = .{
        .edit_id = "bad_final",
        .corpus = "test",
        .path = "A.java",
        .initial_sha256 = &init_sha,
        .byte_offset = 0,
        .delete_len = 0,
        .replacement_utf8 = "// x\n",
        .final_sha256 = wrong_sha,
        .inverse_offset = 0,
        .inverse_delete_len = 5,
        .inverse_replacement_utf8 = "",
    };
    try testing.expectError(error.EditFinalHashMismatch, adoption_measure.applyEdit(testing.allocator, io, tmp.dir, bad_final));

    const after = try tmp.dir.readFileAlloc(io, "A.java", testing.allocator, .limited(1024));
    defer testing.allocator.free(after);
    try testing.expectEqualStrings(initial, after);

    // Server binary hash mismatch
    try testing.expectError(
        error.ServerBinaryHashMismatch,
        adoption_measure.verifyServerBinary(testing.allocator, io, build_options.mcp_exe, wrong_sha),
    );
}

test "nearest-rank p50 and p95 match pinned expected values" {
    try testing.expectEqual(@as(?u64, null), adoption_measure.nearestRankPercentile(&.{}, 50, 100));
    try testing.expectEqual(@as(?u64, 42), adoption_measure.nearestRankPercentile(&.{42}, 50, 100));
    try testing.expectEqual(@as(?u64, 42), adoption_measure.nearestRankPercentile(&.{42}, 95, 100));

    const s2 = [_]u64{ 10, 20 };
    try testing.expectEqual(@as(?u64, 10), adoption_measure.nearestRankPercentile(&s2, 50, 100));
    try testing.expectEqual(@as(?u64, 20), adoption_measure.nearestRankPercentile(&s2, 95, 100));

    const s10 = [_]u64{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
    try testing.expectEqual(@as(?u64, 5), adoption_measure.nearestRankPercentile(&s10, 50, 100));
    try testing.expectEqual(@as(?u64, 10), adoption_measure.nearestRankPercentile(&s10, 95, 100));

    var s20: [20]u64 = undefined;
    for (&s20, 0..) |*v, i| v.* = @intCast((i + 1) * 10);
    try testing.expectEqual(@as(?u64, 100), adoption_measure.nearestRankPercentile(&s20, 50, 100));
    try testing.expectEqual(@as(?u64, 190), adoption_measure.nearestRankPercentile(&s20, 95, 100));

    var s30: [30]u64 = undefined;
    for (&s30, 0..) |*v, i| v.* = @intCast(i + 1);
    try testing.expectEqual(@as(?u64, 15), adoption_measure.nearestRankPercentile(&s30, 50, 100));
    try testing.expectEqual(@as(?u64, 29), adoption_measure.nearestRankPercentile(&s30, 95, 100));
}

test "real fixture root replay over both MCP eras with edit, stale rejection, sync, and restore" {
    const eras = [_]adoption_stdio.ProtocolEra{ .modern_2026_07_28, .legacy_2025_06_18 };
    for (eras) |era| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.createDirPath(io, "corpus");
        try tmp.dir.createDirPath(io, "logs");
        var corpus_dir = try tmp.dir.openDir(io, "corpus", .{});
        defer corpus_dir.close(io);
        var logs_dir = try tmp.dir.openDir(io, "logs", .{});
        defer logs_dir.close(io);

        try copyFixtures(build_options.fixtures_dir, corpus_dir);
        const corpus_abs = try tmp.dir.realPathFileAlloc(io, "corpus", testing.allocator);
        defer testing.allocator.free(corpus_abs);

        const rss_log = try logs_dir.createFile(io, "rss.jsonl", .{ .truncate = true });
        defer rss_log.close(io);

        var client = try adoption_stdio.McpClient.start(
            testing.allocator,
            io,
            build_options.mcp_exe,
            corpus_abs,
            era,
            logs_dir,
            era.label(),
            rss_log,
            .{ .require_rss = builtin.os.tag == .macos },
        );
        defer client.deinit();

        var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena_state.deinit();

        try client.initialize(arena_state.allocator(), 10000);
        const sync0 = try client.callTool(arena_state.allocator(), "semidx_sync", "{}", 10000);
        try testing.expect(!sync0.is_error);
        const initial_state = try testing.allocator.dupe(
            u8,
            sync0.structured_content.?.get("snapshot").?.object.get("source_state_id").?.string,
        );
        defer testing.allocator.free(initial_state);

        const find0 = try client.callTool(arena_state.allocator(), "semidx_find_definitions", "{\"path\":\"java/Greeter.java\",\"name\":\"greet\"}", 10000);
        try testing.expect(!find0.is_error);
        const entity_id = find0.structured_content.?.get("definitions").?.array.items[0].object.get("id").?.integer;

        const refs0 = try client.callTool(arena_state.allocator(), "semidx_references", try std.fmt.allocPrint(arena_state.allocator(), "{{\"entity_id\":{d},\"direction\":\"incoming\",\"detail\":\"compact\"}}", .{entity_id}), 10000);
        try testing.expect(!refs0.is_error);
        try testing.expect(refs0.structured_content.?.get("relationships") != null);

        const ctx0 = try client.callTool(arena_state.allocator(), "semidx_context", try std.fmt.allocPrint(arena_state.allocator(), "{{\"entity_id\":{d},\"depth\":1}}", .{entity_id}), 10000);
        try testing.expect(!ctx0.is_error);

        // Apply verified edit to java/Greeter.java
        const orig_bytes = try corpus_dir.readFileAlloc(io, "java/Greeter.java", testing.allocator, .limited(65536));
        defer testing.allocator.free(orig_bytes);
        const init_sha = adoption_measure.sha256BytesHex(orig_bytes);
        const insert_text = "\n// semidx evaluation body edit\n";
        const edited_bytes = try std.mem.concat(testing.allocator, u8, &.{ orig_bytes, insert_text });
        defer testing.allocator.free(edited_bytes);
        const final_sha = adoption_measure.sha256BytesHex(edited_bytes);
        const edit: adoption_measure.EditSpec = .{
            .edit_id = "greeter-edit",
            .corpus = "fixture",
            .path = "java/Greeter.java",
            .initial_sha256 = &init_sha,
            .byte_offset = orig_bytes.len,
            .delete_len = 0,
            .replacement_utf8 = insert_text,
            .final_sha256 = &final_sha,
            .inverse_offset = orig_bytes.len,
            .inverse_delete_len = insert_text.len,
            .inverse_replacement_utf8 = "",
        };
        try adoption_measure.applyEdit(testing.allocator, io, corpus_dir, edit);

        // Pre-sync read must fail closed with semidx_preflight_out_of_date.
        const stale = try client.callTool(arena_state.allocator(), "semidx_context", try std.fmt.allocPrint(arena_state.allocator(), "{{\"entity_id\":{d},\"depth\":1}}", .{entity_id}), 10000);
        try testing.expect(stale.is_error);
        try testing.expectEqualStrings("semidx_preflight_out_of_date", stale.error_category.?);

        // Sync after edit changes source_state_id and preserves query capability.
        const sync1 = try client.callTool(arena_state.allocator(), "semidx_sync", "{}", 10000);
        try testing.expect(!sync1.is_error);
        const edited_state = sync1.structured_content.?.get("snapshot").?.object.get("source_state_id").?.string;
        try testing.expect(!std.mem.eql(u8, initial_state, edited_state));

        // Restore original bytes and confirm original source_state_id returns.
        try adoption_measure.restoreEdit(testing.allocator, io, corpus_dir, edit);
        const sync2 = try client.callTool(arena_state.allocator(), "semidx_sync", "{}", 10000);
        try testing.expect(!sync2.is_error);
        const restored_state = sync2.structured_content.?.get("snapshot").?.object.get("source_state_id").?.string;
        try testing.expectEqualStrings(initial_state, restored_state);

        if (builtin.os.tag == .macos) {
            try testing.expect(client.proc.rss.peak_server_rss_bytes > 0);
        }
        const exit_info = client.shutdown(5000);
        try testing.expectEqual(@as(?u8, 0), exit_info.exit_code);
    }
}

test "computeMemoryCycleCount matches pinned Plan 017 Stage 3 calibration values" {
    try testing.expectEqual(@as(u32, 0), adoption_measure.computeMemoryCycleCount(0.0, 10.0));
    try testing.expectEqual(@as(u32, 0), adoption_measure.computeMemoryCycleCount(-1.0, 10.0));
    try testing.expectEqual(@as(u32, 0), adoption_measure.computeMemoryCycleCount(std.math.inf(f64), 10.0));
    try testing.expectEqual(@as(u32, 0), adoption_measure.computeMemoryCycleCount(2.0, 2700.0));
    try testing.expectEqual(@as(u32, 0), adoption_measure.computeMemoryCycleCount(2.0, 2800.0));
    // Budget-limited (< 100): 0.8 * (2700 - 200) / 25 = 80
    try testing.expectEqual(@as(u32, 80), adoption_measure.computeMemoryCycleCount(25.0, 200.0));
    // Intermediate: floor(0.8 * (2700 - 20) / 3) = floor(714.666...) = 714
    try testing.expectEqual(@as(u32, 714), adoption_measure.computeMemoryCycleCount(3.0, 20.0));
    // Capped at 1000: floor(0.8 * (2700 - 15) / 1) = 2148 -> 1000
    try testing.expectEqual(@as(u32, 1000), adoption_measure.computeMemoryCycleCount(1.0, 15.0));
}

test "single 6-sync memory churn cycle restores exact bytes, paths, and source_state_id" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "corpus");
    try tmp.dir.createDirPath(io, "logs");
    var corpus_dir = try tmp.dir.openDir(io, "corpus", .{});
    defer corpus_dir.close(io);
    var logs_dir = try tmp.dir.openDir(io, "logs", .{});
    defer logs_dir.close(io);

    try copyFixtures(build_options.fixtures_dir, corpus_dir);
    const corpus_abs = try tmp.dir.realPathFileAlloc(io, "corpus", testing.allocator);
    defer testing.allocator.free(corpus_abs);

    const orig_bytes = try corpus_dir.readFileAlloc(io, "java/Greeter.java", testing.allocator, .limited(65536));
    defer testing.allocator.free(orig_bytes);
    const init_sha = adoption_measure.sha256BytesHex(orig_bytes);
    const insert_text = "\n// semidx evaluation body edit\n";
    const edited_bytes = try std.mem.concat(testing.allocator, u8, &.{ orig_bytes, insert_text });
    defer testing.allocator.free(edited_bytes);
    const final_sha = adoption_measure.sha256BytesHex(edited_bytes);

    const recipe: adoption_measure.MemoryChurnRecipe = .{
        .corpus = "fixture",
        .edit_spec = .{
            .edit_id = "greeter-churn-edit",
            .corpus = "fixture",
            .path = "java/Greeter.java",
            .initial_sha256 = &init_sha,
            .byte_offset = orig_bytes.len,
            .delete_len = 0,
            .replacement_utf8 = insert_text,
            .final_sha256 = &final_sha,
            .inverse_offset = orig_bytes.len,
            .inverse_delete_len = insert_text.len,
            .inverse_replacement_utf8 = "",
        },
        .temp_dir = "java",
        .temp_package = "demo",
        .temp_name_prefix = "MemChurnTmp",
        .rename_source_path = "java/Greeter.java",
        .rename_dir = "java",
        .rename_prefix = "G",
        .rename_suffix = ".java",
        .rename_source_sha256 = &init_sha,
        .pilot_cycles = 1,
        .health_interval_cycles = 100,
        .baseline_unchanged_syncs = 1,
        .baseline_rss_samples = 1,
        .min_headroom_bytes = 0,
        .min_growth_allowance_bytes = 0,
        .excess_growth_min_bytes = 0,
    };

    var client = try adoption_stdio.McpClient.start(
        testing.allocator,
        io,
        build_options.mcp_exe,
        corpus_abs,
        .modern_2026_07_28,
        logs_dir,
        "churn_test",
        null,
        .{ .require_rss = builtin.os.tag == .macos },
    );
    defer client.deinit();

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const sync0 = try client.callTool(arena_state.allocator(), "semidx_sync", "{}", 10000);
    try testing.expect(!sync0.is_error);
    const baseline_sid = try testing.allocator.dupe(
        u8,
        sync0.structured_content.?.get("snapshot").?.object.get("source_state_id").?.string,
    );
    defer testing.allocator.free(baseline_sid);

    const res = try adoption_measure.runSingleChurnCycle(
        testing.allocator,
        io,
        corpus_dir,
        &client,
        arena_state.allocator(),
        recipe,
        1,
        baseline_sid,
        10000,
        null,
        "churn_test",
        1,
    );
    defer if (res.final_source_state_id) |s| testing.allocator.free(s);

    try testing.expect(res.restored_state_match);
    try testing.expectEqualStrings(baseline_sid, res.final_source_state_id.?);
    try testing.expectError(error.FileNotFound, corpus_dir.access(io, "java/MemChurnTmp000001.java", .{}));
    try testing.expectError(error.FileNotFound, corpus_dir.access(io, "java/G000001.java", .{}));
    const after_sha = try adoption_measure.sha256FileHex(testing.allocator, io, corpus_dir, "java/Greeter.java");
    try testing.expectEqualStrings(&init_sha, &after_sha);

    const exit_info = client.shutdown(5000);
    try testing.expectEqual(@as(?u8, 0), exit_info.exit_code);
}
