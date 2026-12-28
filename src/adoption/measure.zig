//! Manifest/edit validation, exact nearest-rank percentiles, and the
//! `probe`, `replay`, and `memory` modes for Plan 017 Stage 1–3.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
pub const stdio = @import("stdio.zig");

pub const Sha256Hex = [64]u8;

pub const EditSpec = struct {
    edit_id: []const u8,
    corpus: []const u8,
    path: []const u8,
    initial_sha256: []const u8,
    byte_offset: usize,
    delete_len: usize,
    replacement_utf8: []const u8,
    final_sha256: []const u8,
    inverse_offset: usize,
    inverse_delete_len: usize,
    inverse_replacement_utf8: []const u8,
};

pub const MemoryChurnRecipe = struct {
    corpus: []const u8,
    edit_spec: EditSpec,
    temp_dir: []const u8,
    temp_package: []const u8,
    temp_name_prefix: []const u8,
    rename_source_path: []const u8,
    rename_dir: []const u8,
    rename_prefix: []const u8,
    rename_suffix: []const u8,
    rename_source_sha256: []const u8,
    pilot_cycles: u32,
    health_interval_cycles: u32,
    baseline_unchanged_syncs: u32,
    baseline_rss_samples: u32,
    min_headroom_bytes: u64,
    min_growth_allowance_bytes: u64,
    excess_growth_min_bytes: u64,
};

pub fn sha256BytesHex(bytes: []const u8) Sha256Hex {
    var digest: [32]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(bytes);
    hasher.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

pub fn sha256FileHex(gpa: Allocator, io: Io, dir: Io.Dir, rel_path: []const u8) !Sha256Hex {
    try verifyRelativePath(rel_path);
    const bytes = try dir.readFileAlloc(io, rel_path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(bytes);
    return sha256BytesHex(bytes);
}

pub fn verifyRelativePath(rel_path: []const u8) error{RootEscape}!void {
    if (rel_path.len == 0) return error.RootEscape;
    if (rel_path[0] == '/') return error.RootEscape;
    if (std.mem.indexOfScalar(u8, rel_path, 0) != null) return error.RootEscape;
    if (std.mem.indexOfScalar(u8, rel_path, '\\') != null) return error.RootEscape;
    var it = std.mem.splitScalar(u8, rel_path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) {
            return error.RootEscape;
        }
    }
}

pub fn verifyServerBinary(gpa: Allocator, io: Io, server_path: []const u8, expected_sha256: []const u8) !Sha256Hex {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, server_path, gpa, .limited(256 * 1024 * 1024));
    defer gpa.free(bytes);
    const actual = sha256BytesHex(bytes);
    if (!std.mem.eql(u8, &actual, expected_sha256)) {
        return error.ServerBinaryHashMismatch;
    }
    return actual;
}

/// Ensures writable modes (`replay` with edits, `memory`) never touch the
/// live `semidx` repository checkout or the current working directory.
pub fn rejectNonDisposableRoot(io: Io, root_path: []const u8) !void {
    var root_dir = try Io.Dir.cwd().openDir(io, root_path, .{});
    defer root_dir.close(io);
    const has_git = if (root_dir.access(io, ".git", .{})) |_| true else |_| false;
    const has_const = if (root_dir.access(io, "ARCHITECTURE_CONSTITUTION.md", .{})) |_| true else |_| false;
    if (has_git and has_const) return error.NonDisposableRoot;
}

pub fn applySplice(
    gpa: Allocator,
    io: Io,
    root_dir: Io.Dir,
    rel_path: []const u8,
    expected_initial_sha256: []const u8,
    byte_offset: usize,
    delete_len: usize,
    replacement_utf8: []const u8,
    expected_final_sha256: []const u8,
) !void {
    try verifyRelativePath(rel_path);
    const orig = try root_dir.readFileAlloc(io, rel_path, gpa, .limited(64 * 1024 * 1024));
    defer gpa.free(orig);

    const init_sha = sha256BytesHex(orig);
    if (!std.mem.eql(u8, &init_sha, expected_initial_sha256)) {
        return error.EditInitialHashMismatch;
    }
    if (byte_offset > orig.len or delete_len > orig.len - byte_offset) {
        return error.EditOutOfBounds;
    }

    const new_len = orig.len - delete_len + replacement_utf8.len;
    const updated = try gpa.alloc(u8, new_len);
    defer gpa.free(updated);
    @memcpy(updated[0..byte_offset], orig[0..byte_offset]);
    @memcpy(updated[byte_offset .. byte_offset + replacement_utf8.len], replacement_utf8);
    @memcpy(updated[byte_offset + replacement_utf8.len ..], orig[byte_offset + delete_len ..]);

    const final_sha = sha256BytesHex(updated);
    if (!std.mem.eql(u8, &final_sha, expected_final_sha256)) {
        return error.EditFinalHashMismatch;
    }
    try root_dir.writeFile(io, .{ .sub_path = rel_path, .data = updated });
}

pub fn applyEdit(gpa: Allocator, io: Io, root_dir: Io.Dir, edit: EditSpec) !void {
    return applySplice(
        gpa,
        io,
        root_dir,
        edit.path,
        edit.initial_sha256,
        edit.byte_offset,
        edit.delete_len,
        edit.replacement_utf8,
        edit.final_sha256,
    );
}

pub fn restoreEdit(gpa: Allocator, io: Io, root_dir: Io.Dir, edit: EditSpec) !void {
    return applySplice(
        gpa,
        io,
        root_dir,
        edit.path,
        edit.final_sha256,
        edit.inverse_offset,
        edit.inverse_delete_len,
        edit.inverse_replacement_utf8,
        edit.initial_sha256,
    );
}

/// Exact nearest-rank quantile on a sorted ascending slice:
/// index `ceil(p_num / p_den * n) - 1`.
pub fn nearestRankPercentile(sorted: []const u64, p_num: u64, p_den: u64) ?u64 {
    if (sorted.len == 0 or p_den == 0) return null;
    const n: u128 = @intCast(sorted.len);
    const num: u128 = @as(u128, p_num) * n;
    const den: u128 = @intCast(p_den);
    const rank: u128 = (num + den - 1) / den;
    const idx: usize = @intCast(if (rank == 0) 0 else rank - 1);
    return sorted[@min(idx, sorted.len - 1)];
}

/// Plan 017 Stage 3 calibration formula:
/// `N = min(1000, floor(0.8 * max(0, 2700 - o) / c))`.
pub fn computeMemoryCycleCount(c_sec: f64, o_sec: f64) u32 {
    if (!std.math.isFinite(c_sec) or !std.math.isFinite(o_sec)) return 0;
    if (c_sec <= 0.0 or o_sec >= 2700.0) return 0;
    const raw = @floor(0.8 * (2700.0 - o_sec) / c_sec);
    if (raw <= 0.0) return 0;
    if (raw >= 1000.0) return 1000;
    return @intFromFloat(raw);
}

pub const RunMode = enum { probe, replay, memory };
pub const MemoryPhase = enum { pilot, measured };

pub const RunOptions = struct {
    manifest_path: []const u8,
    roots_path: []const u8,
    server_path: []const u8,
    mode: RunMode,
    phase: ?MemoryPhase = null,
    cards_path: ?[]const u8 = null,
    edits_path: ?[]const u8 = null,
    calibration_path: ?[]const u8 = null,
    corpus_filter: ?[]const u8 = null,
    card_filter: ?[]const u8 = null,
    output_dir: []const u8,
};

fn getObj(root: std.json.ObjectMap, key: []const u8) !std.json.ObjectMap {
    const v = root.get(key) orelse return error.MissingManifestField;
    if (v != .object) return error.InvalidManifestField;
    return v.object;
}

fn getStr(root: std.json.ObjectMap, key: []const u8) ![]const u8 {
    const v = root.get(key) orelse return error.MissingManifestField;
    if (v != .string) return error.InvalidManifestField;
    return v.string;
}

fn getU64(root: std.json.ObjectMap, key: []const u8) !u64 {
    const v = root.get(key) orelse return error.MissingManifestField;
    if (v != .integer or v.integer < 0) return error.InvalidManifestField;
    return @intCast(v.integer);
}

fn getF64(root: std.json.ObjectMap, key: []const u8) !f64 {
    const v = root.get(key) orelse return error.MissingManifestField;
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => error.InvalidManifestField,
    };
}

fn getSourceStateId(sc: ?std.json.ObjectMap) ?[]const u8 {
    const obj = sc orelse return null;
    const snap = obj.get("snapshot") orelse return null;
    if (snap != .object) return null;
    const sid = snap.object.get("source_state_id") orelse return null;
    return if (sid == .string) sid.string else null;
}

fn isTruncated(sc: ?std.json.ObjectMap) bool {
    const obj = sc orelse return false;
    if (obj.get("truncated")) |v| if (v == .bool and v.bool) return true;
    if (obj.get("budget_exhausted")) |v| if (v == .bool and v.bool) return true;
    inline for (.{ "omitted_count", "relationships_omitted", "mentions_omitted" }) |k| {
        if (obj.get(k)) |v| {
            if (v == .integer and v.integer > 0) return true;
        }
    }
    if (obj.get("next_cursor")) |v| {
        if (v == .string and v.string.len > 0) return true;
    }
    return false;
}

fn writeOpRecord(
    io: Io,
    file: Io.File,
    arena: Allocator,
    corpus: []const u8,
    card_id: []const u8,
    block: u32,
    rep: u32,
    op_name: []const u8,
    outcome: stdio.ToolCallOutcome,
    source_state_id: ?[]const u8,
    rss: stdio.RssStats,
    truncated: bool,
    censored_reason: ?[]const u8,
) !void {
    var out: std.ArrayList(u8) = .empty;
    var w: std.Io.Writer.Allocating = .init(arena);
    defer w.deinit();
    var s: std.json.Stringify = .{ .writer = &w.writer };
    try s.beginObject();
    try s.objectField("corpus");
    try s.write(corpus);
    try s.objectField("card_id");
    try s.write(card_id);
    try s.objectField("block");
    try s.write(block);
    try s.objectField("repetition");
    try s.write(rep);
    try s.objectField("op");
    try s.write(op_name);
    try s.objectField("duration_ns");
    try s.write(outcome.duration_ns);
    try s.objectField("request_bytes");
    try s.write(outcome.request_bytes);
    try s.objectField("response_bytes");
    try s.write(outcome.response_bytes);
    try s.objectField("is_error");
    try s.write(outcome.is_error);
    try s.objectField("error_category");
    try s.write(outcome.error_category);
    try s.objectField("truncated");
    try s.write(truncated);
    try s.objectField("source_state_id");
    try s.write(source_state_id);
    try s.objectField("server_rss_last_bytes");
    try s.write(rss.last_server_rss_bytes);
    try s.objectField("server_rss_peak_bytes");
    try s.write(rss.peak_server_rss_bytes);
    try s.objectField("driver_rss_last_bytes");
    try s.write(rss.last_driver_rss_bytes);
    try s.objectField("driver_rss_peak_bytes");
    try s.write(rss.peak_driver_rss_bytes);
    try s.objectField("censored_reason");
    try s.write(censored_reason);
    try s.endObject();
    try out.appendSlice(arena, w.written());
    try out.append(arena, '\n');
    try file.writeStreamingAll(io, out.items);
}

fn writeCensoredOpRecord(
    io: Io,
    file: Io.File,
    arena: Allocator,
    corpus: []const u8,
    card_id: []const u8,
    block: u32,
    rep: u32,
    op_name: []const u8,
    duration_ns: u64,
    rss: stdio.RssStats,
    censored_reason: []const u8,
) !void {
    const empty: stdio.ToolCallOutcome = .{
        .duration_ns = duration_ns,
        .request_bytes = 0,
        .response_bytes = 0,
        .is_error = true,
        .error_category = censored_reason,
        .error_text = null,
        .structured_content = null,
    };
    try writeOpRecord(io, file, arena, corpus, card_id, block, rep, op_name, empty, null, rss, false, censored_reason);
}

fn jsonEscapeAlloc(arena: Allocator, text: []const u8) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(arena);
    var s: std.json.Stringify = .{ .writer = &w.writer };
    try s.write(text);
    return try arena.dupe(u8, w.written());
}

fn siblingPath(gpa: Allocator, base_file: []const u8, name: []const u8) ![]u8 {
    const dir = Io.Dir.path.dirname(base_file) orelse ".";
    return std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir, name });
}

fn parseEditSpec(obj: std.json.ObjectMap) !EditSpec {
    const inv = try getObj(obj, "inverse");
    return .{
        .edit_id = try getStr(obj, "edit_id"),
        .corpus = try getStr(obj, "corpus"),
        .path = try getStr(obj, "path"),
        .initial_sha256 = try getStr(obj, "initial_sha256"),
        .byte_offset = @intCast(try getU64(obj, "byte_offset")),
        .delete_len = @intCast(try getU64(obj, "delete_len")),
        .replacement_utf8 = try getStr(obj, "replacement_utf8"),
        .final_sha256 = try getStr(obj, "final_sha256"),
        .inverse_offset = @intCast(try getU64(inv, "byte_offset")),
        .inverse_delete_len = @intCast(try getU64(inv, "delete_len")),
        .inverse_replacement_utf8 = try getStr(inv, "replacement_utf8"),
    };
}

fn loadEditsMap(gpa: Allocator, edits_root: std.json.ObjectMap) !std.StringHashMapUnmanaged(EditSpec) {
    var edits_by_id: std.StringHashMapUnmanaged(EditSpec) = .empty;
    if (edits_root.get("edits")) |earr| {
        if (earr == .array) {
            for (earr.array.items) |ev| {
                const spec = try parseEditSpec(ev.object);
                try edits_by_id.put(gpa, spec.edit_id, spec);
            }
        }
    }
    return edits_by_id;
}

fn lookupUniqueEntityId(
    client: *stdio.McpClient,
    arena: Allocator,
    path: []const u8,
    name: []const u8,
    max_response_bytes: u64,
    timeout_ms: u64,
) !struct { id: i64, outcome: stdio.ToolCallOutcome, source_state_id: ?[]const u8 } {
    const esc_path = try jsonEscapeAlloc(arena, path);
    const esc_name = try jsonEscapeAlloc(arena, name);
    const args = try std.fmt.allocPrint(
        arena,
        "{{\"path\":{s},\"name\":{s},\"max_response_bytes\":{d}}}",
        .{ esc_path, esc_name, max_response_bytes },
    );
    const outcome = try client.callTool(arena, "semidx_find_definitions", args, timeout_ms);
    if (outcome.is_error) return error.FindDefinitionsFailed;
    const sc = outcome.structured_content orelse return error.MalformedJson;
    const defs = sc.get("definitions") orelse return error.MalformedJson;
    if (defs != .array or defs.array.items.len != 1) return error.AmbiguousOrMissingEntity;
    const def = defs.array.items[0];
    if (def != .object) return error.MalformedJson;
    const id_val = def.object.get("id") orelse return error.MalformedJson;
    if (id_val != .integer) return error.MalformedJson;
    return .{
        .id = id_val.integer,
        .outcome = outcome,
        .source_state_id = getSourceStateId(sc),
    };
}

fn mapChildError(err: anyerror, is_startup: bool) ?struct { censored: []const u8, class: []const u8 } {
    return switch (err) {
        error.RequestTimedOut => .{
            .censored = if (is_startup) "startup_timeout" else "request_timeout",
            .class = "measurement_censored",
        },
        error.ServerRssCapExceeded => .{
            .censored = "server_rss_cap_exceeded",
            .class = "capacity_limited",
        },
        error.UnexpectedEof => .{
            .censored = "unexpected_eof",
            .class = "protocol_or_crash_failure",
        },
        error.MalformedJson => .{
            .censored = "malformed_json",
            .class = "protocol_or_crash_failure",
        },
        error.LineTooLong => .{
            .censored = "line_too_long",
            .class = "protocol_or_crash_failure",
        },
        else => null,
    };
}

const OpStats = struct {
    op_name: []const u8,
    durations: std.ArrayList(u64) = .empty,
    n_failed: u32 = 0,
    truncated_count: u32 = 0,

    fn deinit(self: *OpStats, gpa: Allocator) void {
        self.durations.deinit(gpa);
    }

    fn record(self: *OpStats, gpa: Allocator, outcome: stdio.ToolCallOutcome, truncated: bool, is_measured: bool) !void {
        if (!is_measured) return;
        if (truncated) self.truncated_count += 1;
        if (outcome.is_error) {
            self.n_failed += 1;
        } else {
            try self.durations.append(gpa, outcome.duration_ns);
        }
    }
};

fn buildOpNames(card_type: []const u8) [4][]const u8 {
    if (std.mem.eql(u8, card_type, "locate")) {
        return .{ "semidx_sync", "semidx_outline", "semidx_repo_map", "semidx_find_definitions" };
    } else if (std.mem.eql(u8, card_type, "impact")) {
        return .{ "semidx_sync", "semidx_find_definitions", "semidx_references", "semidx_context" };
    } else {
        return .{ "semidx_context_stale", "semidx_sync_after_edit", "semidx_find_definitions_after_edit", "semidx_context_after_edit" };
    }
}

pub const ChurnCycleResult = struct {
    duration_ns: u64,
    sync_durations_ns: [6]u64,
    final_source_state_id: ?[]u8,
    restored_state_match: bool,
};

fn makeTempJavaSource(buf: []u8, package: []const u8, class_name: []const u8) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "package {s};\n\npublic final class {s} {{\n    public static int probeValue() {{\n        return 0;\n    }}\n}}\n",
        .{ package, class_name },
    );
}

fn ensureSafeCleanup(
    gpa: Allocator,
    io: Io,
    root_dir: Io.Dir,
    edit_spec: EditSpec,
    edit_applied: *bool,
    tmp_rel_path: ?[]const u8,
    tmp_created: *bool,
    rename_src_path: []const u8,
    moved_rel_path: ?[]const u8,
    file_moved: *bool,
) void {
    if (file_moved.*) {
        if (moved_rel_path) |mp| {
            Io.Dir.rename(root_dir, mp, root_dir, rename_src_path, io) catch {};
        }
        file_moved.* = false;
    }
    if (tmp_created.*) {
        if (tmp_rel_path) |tp| {
            root_dir.deleteFile(io, tp) catch {};
        }
        tmp_created.* = false;
    }
    if (edit_applied.*) {
        restoreEdit(gpa, io, root_dir, edit_spec) catch {};
        edit_applied.* = false;
    }
}

/// Executes one exact Plan 017 Stage 3 six-sync churn cycle:
///   1) apply edit -> sync
///   2) restore edit -> sync
///   3) create temp `<prefix><6digits>.java` -> sync
///   4) delete temp file -> sync
///   5) equal-length rename source unchanged -> sync
///   6) rename back unchanged -> sync (verify baseline `source_state_id`)
pub fn runSingleChurnCycle(
    gpa: Allocator,
    io: Io,
    root_dir: Io.Dir,
    client: *stdio.McpClient,
    arena: Allocator,
    recipe: MemoryChurnRecipe,
    id_num: u32,
    baseline_state_id: []const u8,
    req_timeout_ms: u64,
    runs_log: ?Io.File,
    run_label: []const u8,
    cycle_idx: u32,
) !ChurnCycleResult {
    try verifyRelativePath(recipe.temp_dir);
    try verifyRelativePath(recipe.rename_source_path);
    try verifyRelativePath(recipe.rename_dir);

    var id_buf: [6]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>6}", .{id_num});

    var tmp_class_buf: [128]u8 = undefined;
    const tmp_class = try std.fmt.bufPrint(&tmp_class_buf, "{s}{s}", .{ recipe.temp_name_prefix, id_str });

    var tmp_path_buf: [512]u8 = undefined;
    const tmp_rel_path = try std.fmt.bufPrint(&tmp_path_buf, "{s}/{s}.java", .{ recipe.temp_dir, tmp_class });
    try verifyRelativePath(tmp_rel_path);

    var moved_name_buf: [256]u8 = undefined;
    const moved_name = try std.fmt.bufPrint(&moved_name_buf, "{s}{s}{s}", .{ recipe.rename_prefix, id_str, recipe.rename_suffix });
    const src_base = Io.Dir.path.basename(recipe.rename_source_path);
    if (moved_name.len != src_base.len) return error.RenameLengthMismatch;

    var moved_path_buf: [512]u8 = undefined;
    const moved_rel_path = try std.fmt.bufPrint(&moved_path_buf, "{s}/{s}", .{ recipe.rename_dir, moved_name });
    try verifyRelativePath(moved_rel_path);

    var edit_applied = false;
    var tmp_created = false;
    var file_moved = false;
    defer ensureSafeCleanup(
        gpa,
        io,
        root_dir,
        recipe.edit_spec,
        &edit_applied,
        tmp_rel_path,
        &tmp_created,
        recipe.rename_source_path,
        moved_rel_path,
        &file_moved,
    );

    const t_cycle0 = stdio.monotonicNs(io);
    var sync_ns: [6]u64 = .{ 0, 0, 0, 0, 0, 0 };

    // 1) Fixed body edit -> sync
    try applyEdit(gpa, io, root_dir, recipe.edit_spec);
    edit_applied = true;
    const s1 = try client.callTool(arena, "semidx_sync", "{}", req_timeout_ms);
    sync_ns[0] = s1.duration_ns;
    if (runs_log) |f| try writeOpRecord(io, f, arena, recipe.corpus, run_label, cycle_idx, 1, "churn_sync_1_edit", s1, getSourceStateId(s1.structured_content), client.proc.rss, isTruncated(s1.structured_content), null);
    if (s1.is_error) return error.MemorySyncFailed;

    // 2) Restore edit -> sync
    try restoreEdit(gpa, io, root_dir, recipe.edit_spec);
    edit_applied = false;
    const s2 = try client.callTool(arena, "semidx_sync", "{}", req_timeout_ms);
    sync_ns[1] = s2.duration_ns;
    if (runs_log) |f| try writeOpRecord(io, f, arena, recipe.corpus, run_label, cycle_idx, 2, "churn_sync_2_restore", s2, getSourceStateId(s2.structured_content), client.proc.rss, isTruncated(s2.structured_content), null);
    if (s2.is_error) return error.MemorySyncFailed;

    // 3) Create temporary unit -> sync
    var src_buf: [512]u8 = undefined;
    const tmp_src = try makeTempJavaSource(&src_buf, recipe.temp_package, tmp_class);
    try root_dir.writeFile(io, .{ .sub_path = tmp_rel_path, .data = tmp_src });
    tmp_created = true;
    const s3 = try client.callTool(arena, "semidx_sync", "{}", req_timeout_ms);
    sync_ns[2] = s3.duration_ns;
    if (runs_log) |f| try writeOpRecord(io, f, arena, recipe.corpus, run_label, cycle_idx, 3, "churn_sync_3_create", s3, getSourceStateId(s3.structured_content), client.proc.rss, isTruncated(s3.structured_content), null);
    if (s3.is_error) return error.MemorySyncFailed;

    // 4) Remove temporary unit -> sync
    try root_dir.deleteFile(io, tmp_rel_path);
    tmp_created = false;
    const s4 = try client.callTool(arena, "semidx_sync", "{}", req_timeout_ms);
    sync_ns[3] = s4.duration_ns;
    if (runs_log) |f| try writeOpRecord(io, f, arena, recipe.corpus, run_label, cycle_idx, 4, "churn_sync_4_delete", s4, getSourceStateId(s4.structured_content), client.proc.rss, isTruncated(s4.structured_content), null);
    if (s4.is_error) return error.MemorySyncFailed;

    // 5) Equal-length rename unchanged -> sync
    const pre_sha = try sha256FileHex(gpa, io, root_dir, recipe.rename_source_path);
    if (!std.mem.eql(u8, &pre_sha, recipe.rename_source_sha256)) return error.RenameHashMismatch;
    try Io.Dir.rename(root_dir, recipe.rename_source_path, root_dir, moved_rel_path, io);
    file_moved = true;
    const moved_sha = try sha256FileHex(gpa, io, root_dir, moved_rel_path);
    if (!std.mem.eql(u8, &moved_sha, recipe.rename_source_sha256)) return error.RenameHashMismatch;
    const s5 = try client.callTool(arena, "semidx_sync", "{}", req_timeout_ms);
    sync_ns[4] = s5.duration_ns;
    if (runs_log) |f| try writeOpRecord(io, f, arena, recipe.corpus, run_label, cycle_idx, 5, "churn_sync_5_move", s5, getSourceStateId(s5.structured_content), client.proc.rss, isTruncated(s5.structured_content), null);
    if (s5.is_error) return error.MemorySyncFailed;

    // 6) Rename back unchanged -> sync
    try Io.Dir.rename(root_dir, moved_rel_path, root_dir, recipe.rename_source_path, io);
    file_moved = false;
    const restored_sha = try sha256FileHex(gpa, io, root_dir, recipe.rename_source_path);
    if (!std.mem.eql(u8, &restored_sha, recipe.rename_source_sha256)) return error.RenameHashMismatch;
    const s6 = try client.callTool(arena, "semidx_sync", "{}", req_timeout_ms);
    sync_ns[5] = s6.duration_ns;
    const final_sid = getSourceStateId(s6.structured_content);
    if (runs_log) |f| try writeOpRecord(io, f, arena, recipe.corpus, run_label, cycle_idx, 6, "churn_sync_6_move_back", s6, final_sid, client.proc.rss, isTruncated(s6.structured_content), null);
    if (s6.is_error) return error.MemorySyncFailed;

    const t_cycle1 = stdio.monotonicNs(io);
    const state_match = if (final_sid) |sid| std.mem.eql(u8, sid, baseline_state_id) else false;
    return .{
        .duration_ns = t_cycle1 -| t_cycle0,
        .sync_durations_ns = sync_ns,
        .final_source_state_id = if (final_sid) |sid| try gpa.dupe(u8, sid) else null,
        .restored_state_match = state_match,
    };
}

const HealthSnapshot = struct {
    cycle: u32,
    duration_ns: u64,
    server_rss_bytes: ?u64,
    source_state_id: ?[]u8,
    units_json: ?[]u8,
    diagnostics_json: ?[]u8,
    graph_json: ?[]u8,

    fn deinit(self: *HealthSnapshot, gpa: Allocator) void {
        if (self.source_state_id) |s| gpa.free(s);
        if (self.units_json) |s| gpa.free(s);
        if (self.diagnostics_json) |s| gpa.free(s);
        if (self.graph_json) |s| gpa.free(s);
    }
};

fn dupJsonField(gpa: Allocator, obj: std.json.ObjectMap, key: []const u8) !?[]u8 {
    const val = obj.get(key) orelse return null;
    var w: std.Io.Writer.Allocating = .init(gpa);
    defer w.deinit();
    var s: std.json.Stringify = .{ .writer = &w.writer };
    try s.write(val);
    return try gpa.dupe(u8, w.written());
}

fn takeHealthSnapshot(
    gpa: Allocator,
    client: *stdio.McpClient,
    arena: Allocator,
    cycle: u32,
    timeout_ms: u64,
    io: Io,
    runs_log: Io.File,
    corpus: []const u8,
    run_label: []const u8,
) !HealthSnapshot {
    const h_out = try client.callTool(arena, "semidx_health", "{\"detail\":\"full\"}", timeout_ms);
    const sid = getSourceStateId(h_out.structured_content);
    try writeOpRecord(io, runs_log, arena, corpus, run_label, cycle, 0, "semidx_health", h_out, sid, client.proc.rss, isTruncated(h_out.structured_content), null);
    if (h_out.is_error) return error.HealthCheckFailed;
    const sc = h_out.structured_content orelse return error.MalformedJson;
    return .{
        .cycle = cycle,
        .duration_ns = h_out.duration_ns,
        .server_rss_bytes = client.proc.rss.last_server_rss_bytes,
        .source_state_id = if (sid) |s| try gpa.dupe(u8, s) else null,
        .units_json = try dupJsonField(gpa, sc, "units"),
        .diagnostics_json = try dupJsonField(gpa, sc, "diagnostics"),
        .graph_json = try dupJsonField(gpa, sc, "graph"),
    };
}

fn sampleMedianRss(
    io: Io,
    client: *stdio.McpClient,
    sample_count: u32,
    interval_ms: u64,
) !u64 {
    const n = @max(1, @min(sample_count, 15));
    var buf: [15]u64 = undefined;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (i > 0) io.sleep(.fromMilliseconds(@intCast(interval_ms)), .awake) catch {};
        try client.proc.sampleRss(stdio.monotonicNs(io));
        buf[i] = client.proc.rss.last_server_rss_bytes orelse return error.RssUnavailable;
    }
    std.mem.sort(u64, buf[0..n], {}, comptime std.sort.asc(u64));
    return buf[n / 2];
}

const MemoryRunResult = struct {
    run_label: []const u8,
    kind: []const u8,
    status: []const u8,
    target_cycles: u32,
    completed_cycles: u32,
    all_states_restored: bool,
    startup_and_baseline_ns: u64,
    cleanup_ns: u64,
    total_wall_ns: u64,
    max_cycle_ns: u64,
    max_health_ns: u64,
    baseline_rss_median_bytes: ?u64,
    end_rss_median_bytes: ?u64,
    peak_server_rss_bytes: u64,
    peak_driver_rss_bytes: u64,
    effective_server_rss_cap_bytes: u64,
    baseline_source_state_id: ?[]u8,
    rss_samples: u64,
    rss_missing: u64,
    exit_code: ?u8,
    signal: ?u32,
    killed: bool,
    health_snapshots: std.ArrayList(HealthSnapshot) = .empty,

    fn deinit(self: *MemoryRunResult, gpa: Allocator) void {
        if (self.baseline_source_state_id) |s| gpa.free(s);
        for (self.health_snapshots.items) |*snap| snap.deinit(gpa);
        self.health_snapshots.deinit(gpa);
    }

    fn writeJson(self: *const MemoryRunResult, sj: *std.json.Stringify) !void {
        try sj.beginObject();
        try sj.objectField("run_label");
        try sj.write(self.run_label);
        try sj.objectField("kind");
        try sj.write(self.kind);
        try sj.objectField("status");
        try sj.write(self.status);
        try sj.objectField("target_cycles");
        try sj.write(self.target_cycles);
        try sj.objectField("completed_cycles");
        try sj.write(self.completed_cycles);
        try sj.objectField("all_states_restored");
        try sj.write(self.all_states_restored);
        try sj.objectField("startup_and_baseline_ns");
        try sj.write(self.startup_and_baseline_ns);
        try sj.objectField("cleanup_ns");
        try sj.write(self.cleanup_ns);
        try sj.objectField("total_wall_ns");
        try sj.write(self.total_wall_ns);
        try sj.objectField("max_cycle_ns");
        try sj.write(self.max_cycle_ns);
        try sj.objectField("max_health_ns");
        try sj.write(self.max_health_ns);
        try sj.objectField("baseline_rss_median_bytes");
        try sj.write(self.baseline_rss_median_bytes);
        try sj.objectField("end_rss_median_bytes");
        try sj.write(self.end_rss_median_bytes);
        try sj.objectField("peak_server_rss_bytes");
        try sj.write(self.peak_server_rss_bytes);
        try sj.objectField("peak_driver_rss_bytes");
        try sj.write(self.peak_driver_rss_bytes);
        try sj.objectField("effective_server_rss_cap_bytes");
        try sj.write(self.effective_server_rss_cap_bytes);
        try sj.objectField("baseline_source_state_id");
        try sj.write(self.baseline_source_state_id);
        try sj.objectField("rss_samples");
        try sj.write(self.rss_samples);
        try sj.objectField("rss_missing");
        try sj.write(self.rss_missing);
        try sj.objectField("exit_code");
        try sj.write(self.exit_code);
        try sj.objectField("signal");
        try sj.write(self.signal);
        try sj.objectField("killed");
        try sj.write(self.killed);
        try sj.objectField("health_snapshots");
        try sj.beginArray();
        for (self.health_snapshots.items) |snap| {
            try sj.beginObject();
            try sj.objectField("cycle");
            try sj.write(snap.cycle);
            try sj.objectField("duration_ns");
            try sj.write(snap.duration_ns);
            try sj.objectField("server_rss_bytes");
            try sj.write(snap.server_rss_bytes);
            try sj.objectField("source_state_id");
            try sj.write(snap.source_state_id);
            if (snap.units_json) |uj| {
                try sj.objectField("units");
                try sj.beginWriteRaw();
                try sj.writer.writeAll(uj);
                sj.endWriteRaw();
            }
            if (snap.diagnostics_json) |dj| {
                try sj.objectField("diagnostics");
                try sj.beginWriteRaw();
                try sj.writer.writeAll(dj);
                sj.endWriteRaw();
            }
            if (snap.graph_json) |gj| {
                try sj.objectField("graph");
                try sj.beginWriteRaw();
                try sj.writer.writeAll(gj);
                sj.endWriteRaw();
            }
            try sj.endObject();
        }
        try sj.endArray();
        try sj.endObject();
    }
};

fn runMemorySession(
    gpa: Allocator,
    io: Io,
    opts: RunOptions,
    era: stdio.ProtocolEra,
    root_path: []const u8,
    root_dir: Io.Dir,
    out_dir: Io.Dir,
    rss_log: Io.File,
    runs_log: Io.File,
    base_cfg: stdio.ChildConfig,
    recipe: MemoryChurnRecipe,
    run_label: []const u8,
    kind: []const u8,
    is_churn: bool,
    target_cycles: u32,
    id_base: u32,
    startup_ms: u64,
    req_ms: u64,
    shutdown_ms: u64,
    run_timeout_ns: u64,
    lane_deadline_ns: u64,
    out: *Io.Writer,
) !MemoryRunResult {
    var result: MemoryRunResult = .{
        .run_label = run_label,
        .kind = kind,
        .status = "in_progress",
        .target_cycles = target_cycles,
        .completed_cycles = 0,
        .all_states_restored = true,
        .startup_and_baseline_ns = 0,
        .cleanup_ns = 0,
        .total_wall_ns = 0,
        .max_cycle_ns = 0,
        .max_health_ns = 0,
        .baseline_rss_median_bytes = null,
        .end_rss_median_bytes = null,
        .peak_server_rss_bytes = 0,
        .peak_driver_rss_bytes = 0,
        .effective_server_rss_cap_bytes = base_cfg.server_rss_cap_bytes,
        .baseline_source_state_id = null,
        .rss_samples = 0,
        .rss_missing = 0,
        .exit_code = null,
        .signal = null,
        .killed = false,
    };

    const H = base_cfg.server_rss_cap_bytes;
    const t_run0 = stdio.monotonicNs(io);
    const run_deadline_ns = t_run0 +| run_timeout_ns;

    var client = try stdio.McpClient.start(gpa, io, opts.server_path, root_path, era, out_dir, run_label, rss_log, base_cfg);
    defer client.deinit();

    var req_arena = std.heap.ArenaAllocator.init(gpa);
    defer req_arena.deinit();

    var failed = false;

    // Initialize + initial sync + 5 unchanged syncs + 5×250ms RSS median B.
    blk_init: {
        client.initialize(req_arena.allocator(), startup_ms) catch |err| {
            if (mapChildError(err, true)) |m| {
                result.status = m.censored;
                try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, 0, 0, "initialize", stdio.monotonicNs(io) -| t_run0, client.proc.rss, m.censored);
                failed = true;
                break :blk_init;
            }
            return err;
        };
        const init_sync = client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms) catch |err| {
            if (mapChildError(err, true)) |m| {
                result.status = m.censored;
                try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, 0, 0, "semidx_sync_init", stdio.monotonicNs(io) -| t_run0, client.proc.rss, m.censored);
                failed = true;
                break :blk_init;
            }
            return err;
        };
        if (init_sync.is_error) {
            result.status = "sync_error";
            failed = true;
            break :blk_init;
        }
        if (getSourceStateId(init_sync.structured_content)) |sid| {
            result.baseline_source_state_id = try gpa.dupe(u8, sid);
        }
        try writeOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, 0, 0, "semidx_sync_init", init_sync, result.baseline_source_state_id, client.proc.rss, isTruncated(init_sync.structured_content), null);
        _ = req_arena.reset(.retain_capacity);

        var si: u32 = 0;
        while (si < recipe.baseline_unchanged_syncs) : (si += 1) {
            const s_out = client.callTool(req_arena.allocator(), "semidx_sync", "{}", req_ms) catch |err| {
                if (mapChildError(err, false)) |m| {
                    result.status = m.censored;
                    try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, 0, si + 1, "baseline_sync", stdio.monotonicNs(io) -| t_run0, client.proc.rss, m.censored);
                    failed = true;
                    break :blk_init;
                }
                return err;
            };
            try writeOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, 0, si + 1, "baseline_sync", s_out, getSourceStateId(s_out.structured_content), client.proc.rss, isTruncated(s_out.structured_content), null);
            if (s_out.is_error) {
                result.status = "sync_error";
                failed = true;
                break :blk_init;
            }
            _ = req_arena.reset(.retain_capacity);
        }

        const b_median = sampleMedianRss(io, &client, recipe.baseline_rss_samples, base_cfg.sample_interval_ms) catch |err| {
            if (mapChildError(err, false)) |m| {
                result.status = m.censored;
                failed = true;
                break :blk_init;
            }
            return err;
        };
        result.baseline_rss_median_bytes = b_median;
        result.startup_and_baseline_ns = stdio.monotonicNs(io) -| t_run0;

        if (H < b_median or H - b_median < recipe.min_headroom_bytes) {
            result.status = "capacity_limited_before_churn";
            failed = true;
            break :blk_init;
        }
        const effective_cap = @min(H, b_median +| @max(b_median, recipe.min_growth_allowance_bytes));
        client.proc.config.server_rss_cap_bytes = effective_cap;
        result.effective_server_rss_cap_bytes = effective_cap;

        const snap0 = takeHealthSnapshot(gpa, &client, req_arena.allocator(), 0, req_ms, io, runs_log, recipe.corpus, run_label) catch |err| {
            if (mapChildError(err, false)) |m| {
                result.status = m.censored;
                failed = true;
                break :blk_init;
            }
            return err;
        };
        if (snap0.duration_ns > result.max_health_ns) result.max_health_ns = snap0.duration_ns;
        try result.health_snapshots.append(gpa, snap0);
        _ = req_arena.reset(.retain_capacity);
    }

    if (!failed and target_cycles > 0) {
        const baseline_sid = result.baseline_source_state_id orelse "";
        const progress_every: u32 = if (target_cycles <= 20) 5 else 25;
        var last_health_cycle: u32 = 0;

        var ci: u32 = 0;
        while (ci < target_cycles) : (ci += 1) {
            const now_ns = stdio.monotonicNs(io);
            if (now_ns >= run_deadline_ns or now_ns >= lane_deadline_ns) {
                result.status = "measurement_censored";
                failed = true;
                break;
            }
            if (is_churn) {
                const c_res = runSingleChurnCycle(
                    gpa,
                    io,
                    root_dir,
                    &client,
                    req_arena.allocator(),
                    recipe,
                    id_base + ci,
                    baseline_sid,
                    req_ms,
                    runs_log,
                    run_label,
                    ci + 1,
                ) catch |err| {
                    if (mapChildError(err, false)) |m| {
                        result.status = m.censored;
                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, ci + 1, 0, "churn_cycle", stdio.monotonicNs(io) -| now_ns, client.proc.rss, m.censored);
                        failed = true;
                        break;
                    }
                    if (err == error.MemorySyncFailed) {
                        result.status = "sync_error";
                        failed = true;
                        break;
                    }
                    return err;
                };
                defer if (c_res.final_source_state_id) |s| gpa.free(s);
                if (c_res.duration_ns > result.max_cycle_ns) result.max_cycle_ns = c_res.duration_ns;
                if (!c_res.restored_state_match) result.all_states_restored = false;
                result.completed_cycles = ci + 1;
            } else {
                const t_c0 = stdio.monotonicNs(io);
                var s_idx: u32 = 0;
                var ctrl_ok = true;
                while (s_idx < 6) : (s_idx += 1) {
                    const s_out = client.callTool(req_arena.allocator(), "semidx_sync", "{}", req_ms) catch |err| {
                        if (mapChildError(err, false)) |m| {
                            result.status = m.censored;
                            try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, ci + 1, s_idx + 1, "control_sync", stdio.monotonicNs(io) -| t_c0, client.proc.rss, m.censored);
                            ctrl_ok = false;
                            failed = true;
                            break;
                        }
                        return err;
                    };
                    const sid = getSourceStateId(s_out.structured_content);
                    try writeOpRecord(io, runs_log, req_arena.allocator(), recipe.corpus, run_label, ci + 1, s_idx + 1, "control_sync", s_out, sid, client.proc.rss, isTruncated(s_out.structured_content), null);
                    if (s_out.is_error) {
                        result.status = "sync_error";
                        ctrl_ok = false;
                        failed = true;
                        break;
                    }
                    if (sid) |s| {
                        if (baseline_sid.len > 0 and !std.mem.eql(u8, s, baseline_sid)) {
                            result.all_states_restored = false;
                        }
                    }
                }
                if (!ctrl_ok) break;
                const c_ns = stdio.monotonicNs(io) -| t_c0;
                if (c_ns > result.max_cycle_ns) result.max_cycle_ns = c_ns;
                result.completed_cycles = ci + 1;
            }

            if ((ci + 1) % recipe.health_interval_cycles == 0) {
                const snap = takeHealthSnapshot(gpa, &client, req_arena.allocator(), ci + 1, req_ms, io, runs_log, recipe.corpus, run_label) catch |err| {
                    if (mapChildError(err, false)) |m| {
                        result.status = m.censored;
                        failed = true;
                        break;
                    }
                    return err;
                };
                if (snap.duration_ns > result.max_health_ns) result.max_health_ns = snap.duration_ns;
                try result.health_snapshots.append(gpa, snap);
                last_health_cycle = ci + 1;
            }

            if ((ci + 1) % progress_every == 0 or (ci + 1) == target_cycles) {
                try out.print("memory {s}: cycle {d}/{d} max_cycle_ms={d} rss_last={?d} rss_peak={d}\n", .{
                    run_label,
                    ci + 1,
                    target_cycles,
                    result.max_cycle_ns / std.time.ns_per_ms,
                    client.proc.rss.last_server_rss_bytes,
                    client.proc.rss.peak_server_rss_bytes,
                });
                try out.flush();
            }
            _ = req_arena.reset(.retain_capacity);
        }

        if (!failed) {
            if (last_health_cycle != target_cycles) {
                const snap_end_opt: ?HealthSnapshot = takeHealthSnapshot(gpa, &client, req_arena.allocator(), target_cycles, req_ms, io, runs_log, recipe.corpus, run_label) catch |err| blk: {
                    if (mapChildError(err, false)) |m| {
                        result.status = m.censored;
                        failed = true;
                        break :blk null;
                    }
                    return err;
                };
                if (snap_end_opt) |snap_end| {
                    if (snap_end.duration_ns > result.max_health_ns) result.max_health_ns = snap_end.duration_ns;
                    try result.health_snapshots.append(gpa, snap_end);
                }
            }
            if (!failed) {
                const end_med_opt: ?u64 = sampleMedianRss(io, &client, recipe.baseline_rss_samples, base_cfg.sample_interval_ms) catch |err| blk: {
                    if (mapChildError(err, false)) |m| {
                        result.status = m.censored;
                        failed = true;
                        break :blk null;
                    }
                    return err;
                };
                if (end_med_opt) |end_med| {
                    result.end_rss_median_bytes = end_med;
                    result.status = "completed";
                }
            }
        }
    } else if (!failed and target_cycles == 0) {
        result.end_rss_median_bytes = result.baseline_rss_median_bytes;
        result.status = "completed";
    }

    const t_shut0 = stdio.monotonicNs(io);
    const exit_info = client.shutdown(shutdown_ms);
    result.cleanup_ns = stdio.monotonicNs(io) -| t_shut0;
    result.total_wall_ns = stdio.monotonicNs(io) -| t_run0;
    result.peak_server_rss_bytes = client.proc.rss.peak_server_rss_bytes;
    result.peak_driver_rss_bytes = client.proc.rss.peak_driver_rss_bytes;
    result.rss_samples = client.proc.rss.sample_count;
    result.rss_missing = client.proc.rss.missing_count;
    result.exit_code = exit_info.exit_code;
    result.signal = exit_info.signal;
    result.killed = exit_info.killed;

    try out.print("memory {s} done: status={s} cycles={d}/{d} B={?d} end={?d} peak={d} wall_ms={d} exit={?d}\n", .{
        run_label,
        result.status,
        result.completed_cycles,
        result.target_cycles,
        result.baseline_rss_median_bytes,
        result.end_rss_median_bytes,
        result.peak_server_rss_bytes,
        result.total_wall_ns / std.time.ns_per_ms,
        result.exit_code,
    });
    try out.flush();
    return result;
}

fn parseMemoryChurnRecipe(manifest: std.json.ObjectMap, edits_by_id: *const std.StringHashMapUnmanaged(EditSpec)) !MemoryChurnRecipe {
    const mc = try getObj(manifest, "memory_churn");
    const edit_id = try getStr(mc, "edit_id");
    const edit_spec = edits_by_id.get(edit_id) orelse return error.UnknownEditId;
    return .{
        .corpus = try getStr(mc, "corpus"),
        .edit_spec = edit_spec,
        .temp_dir = try getStr(mc, "temp_dir"),
        .temp_package = try getStr(mc, "temp_package"),
        .temp_name_prefix = try getStr(mc, "temp_name_prefix"),
        .rename_source_path = try getStr(mc, "rename_source_path"),
        .rename_dir = try getStr(mc, "rename_dir"),
        .rename_prefix = try getStr(mc, "rename_prefix"),
        .rename_suffix = try getStr(mc, "rename_suffix"),
        .rename_source_sha256 = try getStr(mc, "rename_source_sha256"),
        .pilot_cycles = @intCast(try getU64(mc, "pilot_cycles")),
        .health_interval_cycles = @intCast(try getU64(mc, "health_interval_cycles")),
        .baseline_unchanged_syncs = @intCast(try getU64(mc, "baseline_unchanged_syncs")),
        .baseline_rss_samples = @intCast(try getU64(mc, "baseline_rss_samples")),
        .min_headroom_bytes = try getU64(mc, "min_headroom_bytes"),
        .min_growth_allowance_bytes = try getU64(mc, "min_growth_allowance_bytes"),
        .excess_growth_min_bytes = try getU64(mc, "excess_growth_min_bytes"),
    };
}

pub fn run(gpa: Allocator, io: Io, opts: RunOptions, out: *Io.Writer) !void {
    if (opts.mode == .memory and opts.phase == null) return error.MissingMemoryPhase;

    // Parse manifest & roots.
    const manifest_bytes = try Io.Dir.cwd().readFileAlloc(io, opts.manifest_path, gpa, .limited(16 * 1024 * 1024));
    defer gpa.free(manifest_bytes);
    var manifest_parsed = try std.json.parseFromSlice(std.json.Value, gpa, manifest_bytes, .{});
    defer manifest_parsed.deinit();
    if (manifest_parsed.value != .object) return error.InvalidManifestField;
    const manifest = manifest_parsed.value.object;
    const build_obj = try getObj(manifest, "build");
    const expected_server_sha = try getStr(build_obj, "server_binary_sha256");
    const budgets_obj = try getObj(manifest, "budgets");
    const era = try stdio.ProtocolEra.parse(try getStr(manifest, "protocol_era"));

    _ = try verifyServerBinary(gpa, io, opts.server_path, expected_server_sha);

    const roots_bytes = try Io.Dir.cwd().readFileAlloc(io, opts.roots_path, gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(roots_bytes);
    var roots_parsed = try std.json.parseFromSlice(std.json.Value, gpa, roots_bytes, .{});
    defer roots_parsed.deinit();
    if (roots_parsed.value != .object) return error.InvalidManifestField;
    const roots_map = roots_parsed.value.object;

    try Io.Dir.cwd().createDirPath(io, opts.output_dir);
    var out_dir = try Io.Dir.cwd().openDir(io, opts.output_dir, .{});
    defer out_dir.close(io);

    const child_cfg: stdio.ChildConfig = .{
        .sample_interval_ms = try getU64(budgets_obj, "rss_sample_interval_ms"),
        .server_rss_cap_bytes = try getU64(budgets_obj, "server_rss_ceiling_H_bytes"),
        .driver_rss_growth_cap_bytes = try getU64(budgets_obj, "driver_rss_growth_cap_bytes"),
    };
    const startup_ms = (try getU64(budgets_obj, "startup_timeout_seconds")) * 1000;
    const req_ms = (try getU64(budgets_obj, "request_timeout_seconds")) * 1000;
    const shutdown_ms = (try getU64(budgets_obj, "shutdown_timeout_seconds")) * 1000;
    const replay_card_timeout_ns = (getU64(budgets_obj, "replay_card_timeout_seconds") catch 1200) * std.time.ns_per_s;
    const memory_pilot_timeout_ns = (getU64(budgets_obj, "memory_pilot_timeout_seconds") catch 600) * std.time.ns_per_s;
    const memory_run_timeout_ns = (getU64(budgets_obj, "memory_run_timeout_seconds") catch 2700) * std.time.ns_per_s;
    const memory_lane_timeout_ns = (getU64(budgets_obj, "memory_lane_timeout_seconds") catch 9600) * std.time.ns_per_s;

    const rss_log = try out_dir.createFile(io, "rss_samples.jsonl", .{ .truncate = true });
    defer rss_log.close(io);
    const runs_log = try out_dir.createFile(io, "runs.jsonl", .{ .truncate = true });
    defer runs_log.close(io);

    switch (opts.mode) {
        .probe => {
            const corpora_val = manifest.get("corpora") orelse return error.MissingManifestField;
            if (corpora_val != .array) return error.InvalidManifestField;
            var req_arena = std.heap.ArenaAllocator.init(gpa);
            defer req_arena.deinit();

            var summary_w: std.Io.Writer.Allocating = .init(gpa);
            defer summary_w.deinit();
            var sj: std.json.Stringify = .{ .writer = &summary_w.writer, .options = .{ .whitespace = .indent_2 } };
            try sj.beginObject();
            try sj.objectField("schema_version");
            try sj.write("017-probe-summary-v1");
            try sj.objectField("server_binary_sha256");
            try sj.write(expected_server_sha);
            try sj.objectField("protocol_era");
            try sj.write(era.label());
            try sj.objectField("corpora");
            try sj.beginArray();

            for (corpora_val.array.items) |cval| {
                if (cval != .object) continue;
                const cid = try getStr(cval.object, "id");
                if (opts.corpus_filter) |flt| if (!std.mem.eql(u8, cid, flt)) continue;
                const root_path = try getStr(roots_map, cid);
                const role = try getStr(cval.object, "role");
                const expected_files = getU64(cval.object, "tracked_lang_files") catch 0;

                const t_spawn = stdio.monotonicNs(io);
                var client = try stdio.McpClient.start(gpa, io, opts.server_path, root_path, era, out_dir, cid, rss_log, child_cfg);
                defer client.deinit();

                var censored_reason: ?[]const u8 = null;
                var classification: []const u8 = "complete";
                var sync_state: ?[]u8 = null;
                defer if (sync_state) |s| gpa.free(s);
                var sync_ns: u64 = 0;
                var sync_is_error = false;
                var health_is_error = false;
                var startup_to_health_ns: ?u64 = null;
                var map_pages: u32 = 0;
                var map_files_seen: u64 = 0;
                var map_files_total: ?u64 = null;
                var map_truncated_error = false;
                var units_total: u64 = 0;
                var unit_limit_hit = false;

                var working_copy_json: ?[]u8 = null;
                defer if (working_copy_json) |s| gpa.free(s);
                var units_json: ?[]u8 = null;
                defer if (units_json) |s| gpa.free(s);
                var diagnostics_json: ?[]u8 = null;
                defer if (diagnostics_json) |s| gpa.free(s);
                var graph_json: ?[]u8 = null;
                defer if (graph_json) |s| gpa.free(s);
                var last_scan_json: ?[]u8 = null;
                defer if (last_scan_json) |s| gpa.free(s);
                var recovery_json: ?[]u8 = null;
                defer if (recovery_json) |s| gpa.free(s);

                blk_probe: {
                    client.initialize(req_arena.allocator(), startup_ms) catch |err| {
                        if (mapChildError(err, true)) |m| {
                            censored_reason = m.censored;
                            classification = m.class;
                            try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), cid, "probe", 0, 0, "initialize", stdio.monotonicNs(io) -| t_spawn, client.proc.rss, m.censored);
                            break :blk_probe;
                        }
                        return err;
                    };
                    _ = req_arena.reset(.retain_capacity);

                    const sync_out = client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms) catch |err| {
                        if (mapChildError(err, true)) |m| {
                            censored_reason = m.censored;
                            classification = m.class;
                            sync_ns = stdio.monotonicNs(io) -| t_spawn;
                            sync_is_error = true;
                            try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), cid, "probe", 0, 0, "semidx_sync", sync_ns, client.proc.rss, m.censored);
                            break :blk_probe;
                        }
                        return err;
                    };
                    sync_ns = sync_out.duration_ns;
                    sync_is_error = sync_out.is_error;
                    if (getSourceStateId(sync_out.structured_content)) |s| sync_state = try gpa.dupe(u8, s);
                    try writeOpRecord(io, runs_log, req_arena.allocator(), cid, "probe", 0, 0, "semidx_sync", sync_out, sync_state, client.proc.rss, isTruncated(sync_out.structured_content), null);

                    const health_out = client.callTool(req_arena.allocator(), "semidx_health", "{\"detail\":\"full\"}", req_ms) catch |err| {
                        if (mapChildError(err, false)) |m| {
                            censored_reason = m.censored;
                            classification = m.class;
                            health_is_error = true;
                            try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), cid, "probe", 0, 0, "semidx_health", stdio.monotonicNs(io) -| t_spawn, client.proc.rss, m.censored);
                            break :blk_probe;
                        }
                        return err;
                    };
                    const t_health = stdio.monotonicNs(io);
                    startup_to_health_ns = t_health -| t_spawn;
                    health_is_error = health_out.is_error;
                    try writeOpRecord(io, runs_log, req_arena.allocator(), cid, "probe", 0, 0, "semidx_health", health_out, getSourceStateId(health_out.structured_content), client.proc.rss, isTruncated(health_out.structured_content), null);

                    if (health_out.structured_content) |hsc| {
                        working_copy_json = try dupJsonField(gpa, hsc, "working_copy");
                        units_json = try dupJsonField(gpa, hsc, "units");
                        diagnostics_json = try dupJsonField(gpa, hsc, "diagnostics");
                        graph_json = try dupJsonField(gpa, hsc, "graph");
                        last_scan_json = try dupJsonField(gpa, hsc, "last_scan");
                        recovery_json = try dupJsonField(gpa, hsc, "recovery");
                        if (hsc.get("units")) |uv| {
                            if (uv == .object) {
                                if (uv.object.get("total")) |tv| if (tv == .integer and tv.integer >= 0) {
                                    units_total = @intCast(tv.integer);
                                };
                            }
                        }
                        if (hsc.get("last_scan")) |lsv| {
                            if (lsv == .object) {
                                if (lsv.object.get("unit_limit_reached")) |ulr| {
                                    if (ulr == .bool and ulr.bool) unit_limit_hit = true;
                                }
                                if (lsv.object.get("truncated")) |tr| {
                                    if (tr == .bool and tr.bool) unit_limit_hit = true;
                                }
                            }
                        }
                    }

                    var map_arena = std.heap.ArenaAllocator.init(gpa);
                    defer map_arena.deinit();
                    var cursor_owned: ?[]u8 = null;
                    defer if (cursor_owned) |c| gpa.free(c);
                    while (map_pages < 100) {
                        const args = if (cursor_owned) |cur| blk: {
                            const esc = try jsonEscapeAlloc(map_arena.allocator(), cur);
                            break :blk try std.fmt.allocPrint(map_arena.allocator(), "{{\"detail\":\"compact\",\"limit\":1000,\"max_response_bytes\":2000000,\"cursor\":{s}}}", .{esc});
                        } else "{\"detail\":\"compact\",\"limit\":1000,\"max_response_bytes\":2000000}";
                        const m_out = client.callTool(map_arena.allocator(), "semidx_repo_map", args, req_ms) catch |err| {
                            if (mapChildError(err, false)) |m| {
                                censored_reason = m.censored;
                                classification = m.class;
                                map_truncated_error = true;
                                try writeCensoredOpRecord(io, runs_log, map_arena.allocator(), cid, "probe", 0, map_pages, "semidx_repo_map", stdio.monotonicNs(io) -| t_spawn, client.proc.rss, m.censored);
                                break :blk_probe;
                            }
                            return err;
                        };
                        try writeOpRecord(io, runs_log, map_arena.allocator(), cid, "probe", 0, map_pages, "semidx_repo_map", m_out, getSourceStateId(m_out.structured_content), client.proc.rss, isTruncated(m_out.structured_content), null);
                        if (m_out.is_error) {
                            map_truncated_error = true;
                            break;
                        }
                        map_pages += 1;
                        const sc = m_out.structured_content orelse break;
                        if (sc.get("files")) |fv| {
                            if (fv == .array) map_files_seen += fv.array.items.len;
                        }
                        if (sc.get("files_total")) |ft| {
                            if (ft == .integer and ft.integer >= 0) map_files_total = @intCast(ft.integer);
                        }
                        if (cursor_owned) |c| {
                            gpa.free(c);
                            cursor_owned = null;
                        }
                        if (sc.get("next_cursor")) |nc| {
                            if (nc == .string and nc.string.len > 0) {
                                cursor_owned = try gpa.dupe(u8, nc.string);
                            } else break;
                        } else break;
                        _ = map_arena.reset(.retain_capacity);
                    }

                    classification = if (std.mem.eql(u8, cid, "camel"))
                        (if (unit_limit_hit or units_total >= 20000 or units_total < expected_files) "known_boundary_confirmed" else "boundary_not_observed")
                    else
                        (if (unit_limit_hit or health_is_error or sync_is_error) "capacity_limited" else "complete");
                }

                const elapsed_ns = stdio.monotonicNs(io) -| t_spawn;
                const exit_info = client.shutdown(shutdown_ms);

                try sj.beginObject();
                try sj.objectField("corpus");
                try sj.write(cid);
                try sj.objectField("role");
                try sj.write(role);
                try sj.objectField("classification");
                try sj.write(classification);
                try sj.objectField("censored_reason");
                try sj.write(censored_reason);
                try sj.objectField("expected_tracked_lang_files");
                try sj.write(expected_files);
                try sj.objectField("source_state_id");
                try sj.write(sync_state);
                try sj.objectField("elapsed_ns");
                try sj.write(elapsed_ns);
                try sj.objectField("startup_to_health_ns");
                try sj.write(startup_to_health_ns);
                try sj.objectField("sync_ns");
                try sj.write(sync_ns);
                try sj.objectField("sync_is_error");
                try sj.write(sync_is_error);
                try sj.objectField("health_is_error");
                try sj.write(health_is_error);
                try sj.objectField("repo_map_pages");
                try sj.write(map_pages);
                try sj.objectField("repo_map_files_seen");
                try sj.write(map_files_seen);
                try sj.objectField("repo_map_files_total");
                try sj.write(map_files_total);
                try sj.objectField("repo_map_error");
                try sj.write(map_truncated_error);
                try sj.objectField("last_server_rss_bytes");
                try sj.write(client.proc.rss.last_server_rss_bytes);
                try sj.objectField("peak_server_rss_bytes");
                try sj.write(client.proc.rss.peak_server_rss_bytes);
                try sj.objectField("peak_driver_rss_bytes");
                try sj.write(client.proc.rss.peak_driver_rss_bytes);
                try sj.objectField("rss_samples");
                try sj.write(client.proc.rss.sample_count);
                try sj.objectField("rss_missing");
                try sj.write(client.proc.rss.missing_count);
                try sj.objectField("exit_code");
                try sj.write(exit_info.exit_code);
                try sj.objectField("signal");
                try sj.write(exit_info.signal);
                try sj.objectField("killed");
                try sj.write(exit_info.killed);
                if (working_copy_json) |j| {
                    try sj.objectField("working_copy");
                    try sj.beginWriteRaw();
                    try sj.writer.writeAll(j);
                    sj.endWriteRaw();
                }
                if (units_json) |j| {
                    try sj.objectField("units");
                    try sj.beginWriteRaw();
                    try sj.writer.writeAll(j);
                    sj.endWriteRaw();
                }
                if (diagnostics_json) |j| {
                    try sj.objectField("diagnostics");
                    try sj.beginWriteRaw();
                    try sj.writer.writeAll(j);
                    sj.endWriteRaw();
                }
                if (graph_json) |j| {
                    try sj.objectField("graph");
                    try sj.beginWriteRaw();
                    try sj.writer.writeAll(j);
                    sj.endWriteRaw();
                }
                if (last_scan_json) |j| {
                    try sj.objectField("last_scan");
                    try sj.beginWriteRaw();
                    try sj.writer.writeAll(j);
                    sj.endWriteRaw();
                }
                if (recovery_json) |j| {
                    try sj.objectField("recovery");
                    try sj.beginWriteRaw();
                    try sj.writer.writeAll(j);
                    sj.endWriteRaw();
                }
                try sj.endObject();

                try out.print("probe {s} ({s}): class={s} censored={s} units={d} map_seen={d}/{?d} pages={d} sync_ms={d} peak_rss={d} exit={?d}\n", .{
                    cid,
                    role,
                    classification,
                    censored_reason orelse "none",
                    units_total,
                    map_files_seen,
                    map_files_total,
                    map_pages,
                    sync_ns / std.time.ns_per_ms,
                    client.proc.rss.peak_server_rss_bytes,
                    exit_info.exit_code,
                });
                try out.flush();
                _ = req_arena.reset(.retain_capacity);
            }
            try sj.endArray();
            try sj.endObject();
            try summary_w.writer.writeByte('\n');
            try out_dir.writeFile(io, .{ .sub_path = "probe_summary.json", .data = summary_w.written() });
        },
        .replay => {
            const owned_cards_path = if (opts.cards_path) |p| try gpa.dupe(u8, p) else try siblingPath(gpa, opts.manifest_path, "cards.json");
            defer gpa.free(owned_cards_path);
            const owned_edits_path = if (opts.edits_path) |p| try gpa.dupe(u8, p) else try siblingPath(gpa, opts.manifest_path, "edits.json");
            defer gpa.free(owned_edits_path);

            const cards_bytes = try Io.Dir.cwd().readFileAlloc(io, owned_cards_path, gpa, .limited(16 * 1024 * 1024));
            defer gpa.free(cards_bytes);
            var cards_parsed = try std.json.parseFromSlice(std.json.Value, gpa, cards_bytes, .{});
            defer cards_parsed.deinit();
            const cards_root = cards_parsed.value.object;
            const replay_params = try getObj(cards_root, "canonical_replay_parameters");
            const blocks: u32 = @intCast(try getU64(replay_params, "blocks_per_card"));
            const warmups: u32 = @intCast(try getU64(replay_params, "warmups_per_block"));
            const measured: u32 = @intCast(try getU64(replay_params, "measured_reps_per_block"));
            const startup_runs: u32 = @intCast(getU64(replay_params, "startup_fresh_processes_per_root") catch 3);
            const max_response_bytes = getU64(replay_params, "max_response_bytes") catch 32000;
            const detail_str = getStr(replay_params, "detail") catch "compact";
            const ref_limit = getU64(replay_params, "references_limit") catch 100;
            const ref_mention_limit = getU64(replay_params, "references_mention_limit") catch 50;
            const ctx_depth = getU64(replay_params, "context_depth") catch 2;
            const ctx_rel_limit = getU64(replay_params, "context_relationship_limit") catch 50;

            const edits_bytes = try Io.Dir.cwd().readFileAlloc(io, owned_edits_path, gpa, .limited(16 * 1024 * 1024));
            defer gpa.free(edits_bytes);
            var edits_parsed = try std.json.parseFromSlice(std.json.Value, gpa, edits_bytes, .{});
            defer edits_parsed.deinit();
            var edits_by_id = try loadEditsMap(gpa, edits_parsed.value.object);
            defer edits_by_id.deinit(gpa);

            var req_arena = std.heap.ArenaAllocator.init(gpa);
            defer req_arena.deinit();

            var summary_w: std.Io.Writer.Allocating = .init(gpa);
            defer summary_w.deinit();
            var sj: std.json.Stringify = .{ .writer = &summary_w.writer, .options = .{ .whitespace = .indent_2 } };
            try sj.beginObject();
            try sj.objectField("schema_version");
            try sj.write("017-replay-summary-v1");
            try sj.objectField("server_binary_sha256");
            try sj.write(expected_server_sha);
            try sj.objectField("protocol_era");
            try sj.write(era.label());
            try sj.objectField("parameters");
            try sj.beginObject();
            try sj.objectField("detail");
            try sj.write(detail_str);
            try sj.objectField("max_response_bytes");
            try sj.write(max_response_bytes);
            try sj.objectField("references_limit");
            try sj.write(ref_limit);
            try sj.objectField("references_mention_limit");
            try sj.write(ref_mention_limit);
            try sj.objectField("context_depth");
            try sj.write(ctx_depth);
            try sj.objectField("context_relationship_limit");
            try sj.write(ctx_rel_limit);
            try sj.objectField("blocks_per_card");
            try sj.write(blocks);
            try sj.objectField("warmups_per_block");
            try sj.write(warmups);
            try sj.objectField("measured_reps_per_block");
            try sj.write(measured);
            try sj.endObject();

            // 3 fresh-process startup timings per eligible replay root (excluding camel).
            try sj.objectField("startup_probes");
            try sj.beginArray();
            if (opts.card_filter == null) {
                const startup_corpora = [_][]const u8{ "petclinic", "dubbo", "hadoop", "semidx" };
                for (startup_corpora) |scid| {
                    if (opts.corpus_filter) |flt| if (!std.mem.eql(u8, scid, flt)) continue;
                    const root_path = getStr(roots_map, scid) catch continue;
                    var s_times: std.ArrayList(u64) = .empty;
                    defer s_times.deinit(gpa);
                    var s_failed: u32 = 0;
                    var s_peak_rss: u64 = 0;
                    var si: u32 = 0;
                    while (si < startup_runs) : (si += 1) {
                        var label_buf: [64]u8 = undefined;
                        const label = try std.fmt.bufPrint(&label_buf, "startup_{s}_{d}", .{ scid, si });
                        const t0 = stdio.monotonicNs(io);
                        var client = try stdio.McpClient.start(gpa, io, opts.server_path, root_path, era, out_dir, label, rss_log, child_cfg);
                        defer client.deinit();

                        var ok = true;
                        blk_st: {
                            client.initialize(req_arena.allocator(), startup_ms) catch |err| {
                                if (mapChildError(err, true)) |m| {
                                    try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), scid, "startup", si, 0, "initialize", stdio.monotonicNs(io) -| t0, client.proc.rss, m.censored);
                                    ok = false;
                                    break :blk_st;
                                }
                                return err;
                            };
                            const s_out = client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms) catch |err| {
                                if (mapChildError(err, true)) |m| {
                                    try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), scid, "startup", si, 0, "semidx_sync", stdio.monotonicNs(io) -| t0, client.proc.rss, m.censored);
                                    ok = false;
                                    break :blk_st;
                                }
                                return err;
                            };
                            const h_out = client.callTool(req_arena.allocator(), "semidx_health", "{\"detail\":\"full\"}", req_ms) catch |err| {
                                if (mapChildError(err, false)) |m| {
                                    try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), scid, "startup", si, 0, "semidx_health", stdio.monotonicNs(io) -| t0, client.proc.rss, m.censored);
                                    ok = false;
                                    break :blk_st;
                                }
                                return err;
                            };
                            const t1 = stdio.monotonicNs(io);
                            try writeOpRecord(io, runs_log, req_arena.allocator(), scid, "startup", si, 0, "startup_to_health", h_out, getSourceStateId(s_out.structured_content), client.proc.rss, isTruncated(h_out.structured_content), null);
                            if (!s_out.is_error and !h_out.is_error) {
                                try s_times.append(gpa, t1 -| t0);
                            } else {
                                ok = false;
                            }
                        }
                        if (!ok) s_failed += 1;
                        if (client.proc.rss.peak_server_rss_bytes > s_peak_rss) s_peak_rss = client.proc.rss.peak_server_rss_bytes;
                        _ = client.shutdown(shutdown_ms);
                        _ = req_arena.reset(.retain_capacity);
                    }
                    const raw_copy = try gpa.dupe(u64, s_times.items);
                    defer gpa.free(raw_copy);
                    std.mem.sort(u64, s_times.items, {}, comptime std.sort.asc(u64));
                    try sj.beginObject();
                    try sj.objectField("corpus");
                    try sj.write(scid);
                    try sj.objectField("n_success");
                    try sj.write(s_times.items.len);
                    try sj.objectField("n_failed");
                    try sj.write(s_failed);
                    try sj.objectField("durations_ns");
                    try sj.write(raw_copy);
                    try sj.objectField("p50_ns");
                    try sj.write(nearestRankPercentile(s_times.items, 50, 100));
                    try sj.objectField("p95_ns");
                    try sj.write(nearestRankPercentile(s_times.items, 95, 100));
                    try sj.objectField("peak_server_rss_bytes");
                    try sj.write(s_peak_rss);
                    try sj.endObject();
                    try out.print("startup {s}: n={d} failed={d} p50_ms={?d} p95_ms={?d} peak_rss={d}\n", .{
                        scid,
                        s_times.items.len,
                        s_failed,
                        if (nearestRankPercentile(s_times.items, 50, 100)) |v| v / std.time.ns_per_ms else null,
                        if (nearestRankPercentile(s_times.items, 95, 100)) |v| v / std.time.ns_per_ms else null,
                        s_peak_rss,
                    });
                    try out.flush();
                }
            }
            try sj.endArray();

            try sj.objectField("cards");
            try sj.beginArray();
            const cards_arr = cards_root.get("cards") orelse return error.MissingManifestField;
            for (cards_arr.array.items) |card_val| {
                const card = card_val.object;
                const card_id = try getStr(card, "card_id");
                const corpus = try getStr(card, "corpus");
                const card_type = try getStr(card, "card_type");
                if (opts.corpus_filter) |flt| if (!std.mem.eql(u8, corpus, flt)) continue;
                if (opts.card_filter) |flt| if (!std.mem.eql(u8, card_id, flt)) continue;

                const root_path = try getStr(roots_map, corpus);
                const is_edit = std.mem.eql(u8, card_type, "edit");
                if (is_edit) try rejectNonDisposableRoot(io, root_path);
                var root_dir = try Io.Dir.cwd().openDir(io, root_path, .{});
                defer root_dir.close(io);

                const replay_obj = try getObj(card, "replay");
                const find_obj = try getObj(replay_obj, "find_definitions");
                const t_path = try getStr(find_obj, "path");
                const t_name = try getStr(find_obj, "name");
                const edit_spec_opt: ?EditSpec = if (is_edit) blk: {
                    const eid = try getStr(replay_obj, "edit_id");
                    break :blk edits_by_id.get(eid) orelse return error.UnknownEditId;
                } else null;

                const op_names = buildOpNames(card_type);
                var op_stats: [4]OpStats = .{
                    .{ .op_name = op_names[0] },
                    .{ .op_name = op_names[1] },
                    .{ .op_name = op_names[2] },
                    .{ .op_name = op_names[3] },
                };
                defer for (&op_stats) |*os| os.deinit(gpa);

                const t_card0 = stdio.monotonicNs(io);
                const card_deadline_ns = t_card0 +| replay_card_timeout_ns;

                var durations: std.ArrayList(u64) = .empty;
                defer durations.deinit(gpa);
                var measured_seq_sum_ns: u64 = 0;
                var n_failed: u32 = 0;
                var edit_id_preserved_all = true;
                var edit_state_restored_all = true;
                var max_peak_rss: u64 = 0;
                var card_censored: ?[]const u8 = null;

                try sj.beginObject();
                try sj.objectField("card_id");
                try sj.write(card_id);
                try sj.objectField("corpus");
                try sj.write(corpus);
                try sj.objectField("card_type");
                try sj.write(card_type);
                try sj.objectField("blocks");
                try sj.beginArray();

                var blk: u32 = 0;
                while (blk < blocks and card_censored == null) : (blk += 1) {
                    var label_buf: [128]u8 = undefined;
                    const label = try std.fmt.bufPrint(&label_buf, "{s}_b{d}", .{ card_id, blk });
                    var client = try stdio.McpClient.start(gpa, io, opts.server_path, root_path, era, out_dir, label, rss_log, child_cfg);
                    defer client.deinit();

                    var rss_start: ?u64 = null;
                    var blk_durations: std.ArrayList(u64) = .empty;
                    defer blk_durations.deinit(gpa);
                    var blk_failed: u32 = 0;
                    var baseline_state: ?[]u8 = null;
                    defer if (baseline_state) |bs| gpa.free(bs);
                    var edit_applied = false;
                    defer if (edit_applied) {
                        if (edit_spec_opt) |es| restoreEdit(gpa, io, root_dir, es) catch {};
                    };

                    blk_run: {
                        client.initialize(req_arena.allocator(), startup_ms) catch |err| {
                            if (mapChildError(err, true)) |m| {
                                card_censored = m.censored;
                                try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, 0, "initialize", stdio.monotonicNs(io) -| t_card0, client.proc.rss, m.censored);
                                break :blk_run;
                            }
                            return err;
                        };
                        rss_start = client.proc.rss.last_server_rss_bytes;
                        _ = req_arena.reset(.retain_capacity);

                        const total_reps = warmups + measured;
                        var rep: u32 = 0;
                        while (rep < total_reps) : (rep += 1) {
                            if (stdio.monotonicNs(io) >= card_deadline_ns) {
                                card_censored = "card_timeout";
                                break;
                            }
                            const is_measured = rep >= warmups;
                            const sync_timeout = if (rep == 0) startup_ms else req_ms;
                            var seq_ns: u64 = 0;
                            var rep_ok = true;

                            if (std.mem.eql(u8, card_type, "locate")) {
                                const s_out = client.callTool(req_arena.allocator(), "semidx_sync", "{}", sync_timeout) catch |err| {
                                    if (mapChildError(err, rep == 0)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += s_out.duration_ns;
                                if (s_out.is_error) rep_ok = false;
                                const s_tr = isTruncated(s_out.structured_content);
                                try op_stats[0].record(gpa, s_out, s_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync", s_out, getSourceStateId(s_out.structured_content), client.proc.rss, s_tr, null);

                                const pref = try jsonEscapeAlloc(req_arena.allocator(), try getStr(replay_obj, "outline_path_prefix"));
                                const o_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"path_prefix\":{s},\"max_response_bytes\":{d}}}", .{ pref, max_response_bytes });
                                const o_out = client.callTool(req_arena.allocator(), "semidx_outline", o_args, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_outline", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += o_out.duration_ns;
                                if (o_out.is_error) rep_ok = false;
                                const o_tr = isTruncated(o_out.structured_content);
                                try op_stats[1].record(gpa, o_out, o_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_outline", o_out, getSourceStateId(o_out.structured_content), client.proc.rss, o_tr, null);

                                const mpref = try jsonEscapeAlloc(req_arena.allocator(), try getStr(replay_obj, "repo_map_path_prefix"));
                                const m_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"path_prefix\":{s},\"detail\":\"{s}\",\"max_response_bytes\":{d}}}", .{ mpref, detail_str, max_response_bytes });
                                const m_out = client.callTool(req_arena.allocator(), "semidx_repo_map", m_args, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_repo_map", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += m_out.duration_ns;
                                if (m_out.is_error) rep_ok = false;
                                const m_tr = isTruncated(m_out.structured_content);
                                try op_stats[2].record(gpa, m_out, m_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_repo_map", m_out, getSourceStateId(m_out.structured_content), client.proc.rss, m_tr, null);

                                const f_res = lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, max_response_bytes, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += f_res.outcome.duration_ns;
                                if (f_res.outcome.is_error) rep_ok = false;
                                const f_tr = isTruncated(f_res.outcome.structured_content);
                                try op_stats[3].record(gpa, f_res.outcome, f_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions", f_res.outcome, f_res.source_state_id, client.proc.rss, f_tr, null);
                            } else if (std.mem.eql(u8, card_type, "impact")) {
                                const s_out = client.callTool(req_arena.allocator(), "semidx_sync", "{}", sync_timeout) catch |err| {
                                    if (mapChildError(err, rep == 0)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += s_out.duration_ns;
                                if (s_out.is_error) rep_ok = false;
                                const s_tr = isTruncated(s_out.structured_content);
                                try op_stats[0].record(gpa, s_out, s_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync", s_out, getSourceStateId(s_out.structured_content), client.proc.rss, s_tr, null);

                                const f_res = lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, max_response_bytes, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += f_res.outcome.duration_ns;
                                if (f_res.outcome.is_error) rep_ok = false;
                                const f_tr = isTruncated(f_res.outcome.structured_content);
                                try op_stats[1].record(gpa, f_res.outcome, f_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions", f_res.outcome, f_res.source_state_id, client.proc.rss, f_tr, null);

                                const r_args = try std.fmt.allocPrint(
                                    req_arena.allocator(),
                                    "{{\"entity_id\":{d},\"direction\":\"incoming\",\"detail\":\"{s}\",\"limit\":{d},\"mention_limit\":{d},\"max_response_bytes\":{d}}}",
                                    .{ f_res.id, detail_str, ref_limit, ref_mention_limit, max_response_bytes },
                                );
                                const r_out = client.callTool(req_arena.allocator(), "semidx_references", r_args, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_references", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += r_out.duration_ns;
                                if (r_out.is_error) rep_ok = false;
                                const r_tr = isTruncated(r_out.structured_content);
                                try op_stats[2].record(gpa, r_out, r_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_references", r_out, getSourceStateId(r_out.structured_content), client.proc.rss, r_tr, null);

                                const c_args = try std.fmt.allocPrint(
                                    req_arena.allocator(),
                                    "{{\"entity_id\":{d},\"depth\":{d},\"relationship_limit\":{d},\"detail\":\"{s}\",\"max_response_bytes\":{d}}}",
                                    .{ f_res.id, ctx_depth, ctx_rel_limit, detail_str, max_response_bytes },
                                );
                                const c_out = client.callTool(req_arena.allocator(), "semidx_context", c_args, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += c_out.duration_ns;
                                if (c_out.is_error) rep_ok = false;
                                const c_tr = isTruncated(c_out.structured_content);
                                try op_stats[3].record(gpa, c_out, c_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context", c_out, getSourceStateId(c_out.structured_content), client.proc.rss, c_tr, null);
                            } else if (is_edit) {
                                const edit_spec = edit_spec_opt.?;
                                // Ensure baseline untimed before applying edit.
                                const b_sync = client.callTool(req_arena.allocator(), "semidx_sync", "{}", sync_timeout) catch |err| {
                                    if (mapChildError(err, rep == 0)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync_baseline", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                if (getSourceStateId(b_sync.structured_content)) |bs| {
                                    if (baseline_state) |expected| {
                                        if (!std.mem.eql(u8, expected, bs)) edit_state_restored_all = false;
                                    } else {
                                        baseline_state = try gpa.dupe(u8, bs);
                                    }
                                }
                                const base_f = lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, max_response_bytes, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions_baseline", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                try applyEdit(gpa, io, root_dir, edit_spec);
                                edit_applied = true;

                                const stale_args = try std.fmt.allocPrint(
                                    req_arena.allocator(),
                                    "{{\"entity_id\":{d},\"depth\":{d},\"relationship_limit\":{d},\"detail\":\"{s}\",\"max_response_bytes\":{d}}}",
                                    .{ base_f.id, ctx_depth, ctx_rel_limit, detail_str, max_response_bytes },
                                );
                                const stale_out = client.callTool(req_arena.allocator(), "semidx_context", stale_args, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context_stale", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += stale_out.duration_ns;
                                const stale_ok = stale_out.is_error and stale_out.error_category != null and std.mem.eql(u8, stale_out.error_category.?, "semidx_preflight_out_of_date");
                                if (is_measured) {
                                    if (stale_ok) {
                                        try op_stats[0].durations.append(gpa, stale_out.duration_ns);
                                    } else {
                                        op_stats[0].n_failed += 1;
                                    }
                                }
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context_stale", stale_out, null, client.proc.rss, false, null);
                                if (!stale_ok) return error.ExpectedStaleRejection;

                                const s_out = client.callTool(req_arena.allocator(), "semidx_sync", "{}", req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync_after_edit", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += s_out.duration_ns;
                                if (s_out.is_error) rep_ok = false;
                                const s_tr = isTruncated(s_out.structured_content);
                                try op_stats[1].record(gpa, s_out, s_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync_after_edit", s_out, getSourceStateId(s_out.structured_content), client.proc.rss, s_tr, null);

                                const new_f = lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, max_response_bytes, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions_after_edit", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += new_f.outcome.duration_ns;
                                if (new_f.outcome.is_error) rep_ok = false;
                                if (new_f.id != base_f.id) edit_id_preserved_all = false;
                                const nf_tr = isTruncated(new_f.outcome.structured_content);
                                try op_stats[2].record(gpa, new_f.outcome, nf_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions_after_edit", new_f.outcome, new_f.source_state_id, client.proc.rss, nf_tr, null);

                                const c_args = try std.fmt.allocPrint(
                                    req_arena.allocator(),
                                    "{{\"entity_id\":{d},\"depth\":{d},\"relationship_limit\":{d},\"detail\":\"{s}\",\"max_response_bytes\":{d}}}",
                                    .{ new_f.id, ctx_depth, ctx_rel_limit, detail_str, max_response_bytes },
                                );
                                const c_out = client.callTool(req_arena.allocator(), "semidx_context", c_args, req_ms) catch |err| {
                                    if (mapChildError(err, false)) |m| {
                                        card_censored = m.censored;
                                        try writeCensoredOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context_after_edit", 0, client.proc.rss, m.censored);
                                        break;
                                    }
                                    return err;
                                };
                                seq_ns += c_out.duration_ns;
                                if (c_out.is_error) rep_ok = false;
                                const c_tr = isTruncated(c_out.structured_content);
                                try op_stats[3].record(gpa, c_out, c_tr, is_measured);
                                try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context_after_edit", c_out, getSourceStateId(c_out.structured_content), client.proc.rss, c_tr, null);

                                try restoreEdit(gpa, io, root_dir, edit_spec);
                                edit_applied = false;
                            }

                            if (is_measured) {
                                measured_seq_sum_ns += seq_ns;
                                if (rep_ok) {
                                    try durations.append(gpa, seq_ns);
                                    try blk_durations.append(gpa, seq_ns);
                                } else {
                                    n_failed += 1;
                                    blk_failed += 1;
                                }
                            }
                            _ = req_arena.reset(.retain_capacity);
                        }
                    }

                    const rss_end = client.proc.rss.last_server_rss_bytes;
                    const rss_peak = client.proc.rss.peak_server_rss_bytes;
                    if (rss_peak > max_peak_rss) max_peak_rss = rss_peak;
                    const exit_info = client.shutdown(shutdown_ms);

                    const f5_len = @min(blk_durations.items.len, 5);
                    const l5_start = if (blk_durations.items.len > 5) blk_durations.items.len - 5 else 0;
                    try sj.beginObject();
                    try sj.objectField("block");
                    try sj.write(blk);
                    try sj.objectField("n_success");
                    try sj.write(blk_durations.items.len);
                    try sj.objectField("n_failed");
                    try sj.write(blk_failed);
                    try sj.objectField("first_5_ns");
                    try sj.write(blk_durations.items[0..f5_len]);
                    try sj.objectField("last_5_ns");
                    try sj.write(blk_durations.items[l5_start..]);
                    try sj.objectField("rss_start_bytes");
                    try sj.write(rss_start);
                    try sj.objectField("rss_peak_bytes");
                    try sj.write(rss_peak);
                    try sj.objectField("rss_end_bytes");
                    try sj.write(rss_end);
                    try sj.objectField("exit_code");
                    try sj.write(exit_info.exit_code);
                    try sj.endObject();
                }
                try sj.endArray();

                const wall_ns = stdio.monotonicNs(io) -| t_card0;
                const reset_and_startup_ns = wall_ns -| measured_seq_sum_ns;
                std.mem.sort(u64, durations.items, {}, comptime std.sort.asc(u64));
                const p50 = nearestRankPercentile(durations.items, 50, 100);
                const p95 = nearestRankPercentile(durations.items, 95, 100);
                try sj.objectField("censored_reason");
                try sj.write(card_censored);
                try sj.objectField("wall_ns");
                try sj.write(wall_ns);
                try sj.objectField("reset_and_startup_ns");
                try sj.write(reset_and_startup_ns);
                try sj.objectField("n_success");
                try sj.write(durations.items.len);
                try sj.objectField("n_failed");
                try sj.write(n_failed);
                try sj.objectField("p50_ns");
                try sj.write(p50);
                try sj.objectField("p95_ns");
                try sj.write(p95);
                try sj.objectField("peak_server_rss_bytes");
                try sj.write(max_peak_rss);
                if (is_edit) {
                    try sj.objectField("edit_entity_id_preserved");
                    try sj.write(edit_id_preserved_all);
                    try sj.objectField("edit_baseline_state_restored");
                    try sj.write(edit_state_restored_all);
                }
                try sj.objectField("per_op_stats");
                try sj.beginArray();
                for (&op_stats) |*os| {
                    std.mem.sort(u64, os.durations.items, {}, comptime std.sort.asc(u64));
                    try sj.beginObject();
                    try sj.objectField("op");
                    try sj.write(os.op_name);
                    try sj.objectField("n_success");
                    try sj.write(os.durations.items.len);
                    try sj.objectField("n_failed");
                    try sj.write(os.n_failed);
                    try sj.objectField("truncated_count");
                    try sj.write(os.truncated_count);
                    try sj.objectField("p50_ns");
                    try sj.write(nearestRankPercentile(os.durations.items, 50, 100));
                    try sj.objectField("p95_ns");
                    try sj.write(nearestRankPercentile(os.durations.items, 95, 100));
                    try sj.endObject();
                }
                try sj.endArray();
                try sj.endObject();
                try out.print("replay {s}: n={d} failed={d} censored={s} p50_ms={?d} p95_ms={?d} peak_rss={d} wall_ms={d}\n", .{
                    card_id,
                    durations.items.len,
                    n_failed,
                    card_censored orelse "none",
                    if (p50) |v| v / std.time.ns_per_ms else null,
                    if (p95) |v| v / std.time.ns_per_ms else null,
                    max_peak_rss,
                    wall_ns / std.time.ns_per_ms,
                });
                try out.flush();
            }
            try sj.endArray();
            try sj.endObject();
            try summary_w.writer.writeByte('\n');
            try out_dir.writeFile(io, .{ .sub_path = "replay_summary.json", .data = summary_w.written() });
        },
        .memory => {
            const phase = opts.phase orelse return error.MissingMemoryPhase;
            const owned_edits_path = if (opts.edits_path) |p| try gpa.dupe(u8, p) else try siblingPath(gpa, opts.manifest_path, "edits.json");
            defer gpa.free(owned_edits_path);
            const edits_bytes = try Io.Dir.cwd().readFileAlloc(io, owned_edits_path, gpa, .limited(16 * 1024 * 1024));
            defer gpa.free(edits_bytes);
            var edits_parsed = try std.json.parseFromSlice(std.json.Value, gpa, edits_bytes, .{});
            defer edits_parsed.deinit();
            var edits_by_id = try loadEditsMap(gpa, edits_parsed.value.object);
            defer edits_by_id.deinit(gpa);

            const recipe = try parseMemoryChurnRecipe(manifest, &edits_by_id);
            if (opts.corpus_filter) |flt| {
                if (!std.mem.eql(u8, flt, recipe.corpus)) return error.MemoryCorpusMismatch;
            }
            const root_path = try getStr(roots_map, recipe.corpus);
            try rejectNonDisposableRoot(io, root_path);
            var root_dir = try Io.Dir.cwd().openDir(io, root_path, .{});
            defer root_dir.close(io);

            const lane_start_ns = stdio.monotonicNs(io);
            const lane_deadline_ns = lane_start_ns +| memory_lane_timeout_ns;

            switch (phase) {
                .pilot => {
                    var pilot_churn = try runMemorySession(
                        gpa,
                        io,
                        opts,
                        era,
                        root_path,
                        root_dir,
                        out_dir,
                        rss_log,
                        runs_log,
                        child_cfg,
                        recipe,
                        "pilot_churn",
                        "churn",
                        true,
                        recipe.pilot_cycles,
                        1,
                        startup_ms,
                        req_ms,
                        shutdown_ms,
                        memory_pilot_timeout_ns,
                        lane_deadline_ns,
                        out,
                    );
                    defer pilot_churn.deinit(gpa);

                    var pilot_control = try runMemorySession(
                        gpa,
                        io,
                        opts,
                        era,
                        root_path,
                        root_dir,
                        out_dir,
                        rss_log,
                        runs_log,
                        child_cfg,
                        recipe,
                        "pilot_control",
                        "control",
                        false,
                        recipe.pilot_cycles,
                        1,
                        startup_ms,
                        req_ms,
                        shutdown_ms,
                        memory_pilot_timeout_ns,
                        lane_deadline_ns,
                        out,
                    );
                    defer pilot_control.deinit(gpa);

                    const max_cycle_ns = @max(pilot_churn.max_cycle_ns, pilot_control.max_cycle_ns);
                    const max_health_ns = @max(pilot_churn.max_health_ns, pilot_control.max_health_ns);
                    const max_cycle_sec = @as(f64, @floatFromInt(max_cycle_ns)) / @as(f64, std.time.ns_per_s);
                    const max_health_sec = @as(f64, @floatFromInt(max_health_ns)) / @as(f64, std.time.ns_per_s);
                    const c_sec = max_cycle_sec + max_health_sec / 100.0;
                    const churn_overhead_sec = @as(f64, @floatFromInt(pilot_churn.startup_and_baseline_ns + pilot_churn.cleanup_ns)) / @as(f64, std.time.ns_per_s);
                    const ctrl_overhead_sec = @as(f64, @floatFromInt(pilot_control.startup_and_baseline_ns + pilot_control.cleanup_ns)) / @as(f64, std.time.ns_per_s);
                    const o_sec = @max(churn_overhead_sec, ctrl_overhead_sec) + 2.0 * max_health_sec;
                    const derived_n = computeMemoryCycleCount(c_sec, o_sec);
                    const pilots_ok = std.mem.eql(u8, pilot_churn.status, "completed") and std.mem.eql(u8, pilot_control.status, "completed");
                    const budget_status: []const u8 = if (!pilots_ok)
                        "pilot_failed"
                    else if (derived_n < 100)
                        "measurement_budget_limited"
                    else
                        "ready_for_measured";

                    var cal_w: std.Io.Writer.Allocating = .init(gpa);
                    defer cal_w.deinit();
                    var sj: std.json.Stringify = .{ .writer = &cal_w.writer, .options = .{ .whitespace = .indent_2 } };
                    try sj.beginObject();
                    try sj.objectField("schema_version");
                    try sj.write("017-memory-calibration-v1");
                    try sj.objectField("corpus");
                    try sj.write(recipe.corpus);
                    try sj.objectField("server_binary_sha256");
                    try sj.write(expected_server_sha);
                    try sj.objectField("protocol_era");
                    try sj.write(era.label());
                    try sj.objectField("pilot_cycles");
                    try sj.write(recipe.pilot_cycles);
                    try sj.objectField("max_cycle_sec");
                    try sj.write(max_cycle_sec);
                    try sj.objectField("max_health_sec");
                    try sj.write(max_health_sec);
                    try sj.objectField("c_sec");
                    try sj.write(c_sec);
                    try sj.objectField("o_sec");
                    try sj.write(o_sec);
                    try sj.objectField("derived_N");
                    try sj.write(derived_n);
                    try sj.objectField("budget_status");
                    try sj.write(budget_status);
                    try sj.objectField("formula");
                    try sj.write("N = min(1000, floor(0.8 * max(0, 2700 - o) / c))");
                    try sj.objectField("pilot_runs");
                    try sj.beginArray();
                    try pilot_churn.writeJson(&sj);
                    try pilot_control.writeJson(&sj);
                    try sj.endArray();
                    try sj.endObject();
                    try cal_w.writer.writeByte('\n');
                    try out_dir.writeFile(io, .{ .sub_path = "memory_calibration.json", .data = cal_w.written() });

                    try out.print("calibration complete: c_sec={d:.6} o_sec={d:.6} derived_N={d} status={s}\n", .{
                        c_sec, o_sec, derived_n, budget_status,
                    });
                    try out.flush();
                },
                .measured => {
                    const cal_path = opts.calibration_path orelse return error.MissingCalibrationFile;
                    const cal_bytes = try Io.Dir.cwd().readFileAlloc(io, cal_path, gpa, .limited(16 * 1024 * 1024));
                    defer gpa.free(cal_bytes);
                    const cal_sha = sha256BytesHex(cal_bytes);
                    var cal_parsed = try std.json.parseFromSlice(std.json.Value, gpa, cal_bytes, .{});
                    defer cal_parsed.deinit();
                    if (cal_parsed.value != .object) return error.InvalidCalibrationFile;
                    const cal = cal_parsed.value.object;

                    const cal_server_sha = try getStr(cal, "server_binary_sha256");
                    if (!std.mem.eql(u8, cal_server_sha, expected_server_sha)) return error.ServerBinaryHashMismatch;
                    const c_sec = try getF64(cal, "c_sec");
                    const o_sec = try getF64(cal, "o_sec");
                    const derived_n: u32 = @intCast(try getU64(cal, "derived_N"));
                    if (computeMemoryCycleCount(c_sec, o_sec) != derived_n) return error.CalibrationFormulaMismatch;

                    var sum_w: std.Io.Writer.Allocating = .init(gpa);
                    defer sum_w.deinit();
                    var sj: std.json.Stringify = .{ .writer = &sum_w.writer, .options = .{ .whitespace = .indent_2 } };
                    try sj.beginObject();
                    try sj.objectField("schema_version");
                    try sj.write("017-memory-summary-v1");
                    try sj.objectField("corpus");
                    try sj.write(recipe.corpus);
                    try sj.objectField("server_binary_sha256");
                    try sj.write(expected_server_sha);
                    try sj.objectField("protocol_era");
                    try sj.write(era.label());
                    try sj.objectField("calibration_sha256");
                    try sj.write(&cal_sha);
                    try sj.objectField("c_sec");
                    try sj.write(c_sec);
                    try sj.objectField("o_sec");
                    try sj.write(o_sec);
                    try sj.objectField("frozen_N");
                    try sj.write(derived_n);

                    if (derived_n < 100) {
                        try sj.objectField("status");
                        try sj.write("measurement_budget_limited");
                        try sj.objectField("allocation_study_triggered");
                        try sj.write(false);
                        try sj.objectField("runs");
                        try sj.beginArray();
                        try sj.endArray();
                        try sj.endObject();
                        try sum_w.writer.writeByte('\n');
                        try out_dir.writeFile(io, .{ .sub_path = "memory_summary.json", .data = sum_w.written() });
                        try out.print("memory measured skipped: frozen_N={d} < 100 (measurement_budget_limited)\n", .{derived_n});
                        try out.flush();
                        return;
                    }

                    var churn1 = try runMemorySession(
                        gpa,
                        io,
                        opts,
                        era,
                        root_path,
                        root_dir,
                        out_dir,
                        rss_log,
                        runs_log,
                        child_cfg,
                        recipe,
                        "measured_churn_1",
                        "churn",
                        true,
                        derived_n,
                        100001,
                        startup_ms,
                        req_ms,
                        shutdown_ms,
                        memory_run_timeout_ns,
                        lane_deadline_ns,
                        out,
                    );
                    defer churn1.deinit(gpa);

                    var churn2 = try runMemorySession(
                        gpa,
                        io,
                        opts,
                        era,
                        root_path,
                        root_dir,
                        out_dir,
                        rss_log,
                        runs_log,
                        child_cfg,
                        recipe,
                        "measured_churn_2",
                        "churn",
                        true,
                        derived_n,
                        200001,
                        startup_ms,
                        req_ms,
                        shutdown_ms,
                        memory_run_timeout_ns,
                        lane_deadline_ns,
                        out,
                    );
                    defer churn2.deinit(gpa);

                    var control = try runMemorySession(
                        gpa,
                        io,
                        opts,
                        era,
                        root_path,
                        root_dir,
                        out_dir,
                        rss_log,
                        runs_log,
                        child_cfg,
                        recipe,
                        "measured_control",
                        "control",
                        false,
                        derived_n,
                        1,
                        startup_ms,
                        req_ms,
                        shutdown_ms,
                        memory_run_timeout_ns,
                        lane_deadline_ns,
                        out,
                    );
                    defer control.deinit(gpa);

                    var fresh = try runMemorySession(
                        gpa,
                        io,
                        opts,
                        era,
                        root_path,
                        root_dir,
                        out_dir,
                        rss_log,
                        runs_log,
                        child_cfg,
                        recipe,
                        "fresh_comparison",
                        "fresh_comparison",
                        false,
                        0,
                        1,
                        startup_ms,
                        req_ms,
                        shutdown_ms,
                        memory_run_timeout_ns,
                        lane_deadline_ns,
                        out,
                    );
                    defer fresh.deinit(gpa);

                    const all_complete = std.mem.eql(u8, churn1.status, "completed") and
                        std.mem.eql(u8, churn2.status, "completed") and
                        std.mem.eql(u8, control.status, "completed");

                    var control_growth: ?i128 = null;
                    var churn1_excess: ?i128 = null;
                    var churn2_excess: ?i128 = null;
                    var threshold_1: ?u64 = null;
                    var threshold_2: ?u64 = null;
                    var triggered = false;

                    if (all_complete) {
                        const cb = @as(i128, @intCast(control.baseline_rss_median_bytes.?));
                        const ce = @as(i128, @intCast(control.end_rss_median_bytes.?));
                        const c1b = @as(i128, @intCast(churn1.baseline_rss_median_bytes.?));
                        const c1e = @as(i128, @intCast(churn1.end_rss_median_bytes.?));
                        const c2b = @as(i128, @intCast(churn2.baseline_rss_median_bytes.?));
                        const c2e = @as(i128, @intCast(churn2.end_rss_median_bytes.?));
                        const cg = ce - cb;
                        const e1 = (c1e - c1b) - cg;
                        const e2 = (c2e - c2b) - cg;
                        const t1 = @max(churn1.baseline_rss_median_bytes.? / 4, recipe.excess_growth_min_bytes);
                        const t2 = @max(churn2.baseline_rss_median_bytes.? / 4, recipe.excess_growth_min_bytes);
                        control_growth = cg;
                        churn1_excess = e1;
                        churn2_excess = e2;
                        threshold_1 = t1;
                        threshold_2 = t2;
                        triggered = (e1 > @as(i128, @intCast(t1))) and (e2 > @as(i128, @intCast(t2)));
                    }

                    const fresh_state_matches = if (control.baseline_source_state_id != null and fresh.baseline_source_state_id != null)
                        std.mem.eql(u8, control.baseline_source_state_id.?, fresh.baseline_source_state_id.?)
                    else
                        false;

                    try sj.objectField("status");
                    try sj.write(if (all_complete) "completed" else "incomplete");
                    try sj.objectField("control_growth_bytes");
                    try sj.write(if (control_growth) |v| @as(?i64, @intCast(v)) else null);
                    try sj.objectField("churn_1_excess_growth_bytes");
                    try sj.write(if (churn1_excess) |v| @as(?i64, @intCast(v)) else null);
                    try sj.objectField("churn_2_excess_growth_bytes");
                    try sj.write(if (churn2_excess) |v| @as(?i64, @intCast(v)) else null);
                    try sj.objectField("churn_1_threshold_bytes");
                    try sj.write(threshold_1);
                    try sj.objectField("churn_2_threshold_bytes");
                    try sj.write(threshold_2);
                    try sj.objectField("allocation_study_triggered");
                    try sj.write(triggered);
                    try sj.objectField("fresh_comparison_state_matches_baseline");
                    try sj.write(fresh_state_matches);
                    try sj.objectField("runs");
                    try sj.beginArray();
                    try churn1.writeJson(&sj);
                    try churn2.writeJson(&sj);
                    try control.writeJson(&sj);
                    try sj.endArray();
                    try sj.objectField("fresh_comparison");
                    try fresh.writeJson(&sj);
                    try sj.endObject();
                    try sum_w.writer.writeByte('\n');
                    try out_dir.writeFile(io, .{ .sub_path = "memory_summary.json", .data = sum_w.written() });

                    try out.print("memory measured done: status={s} N={d} churn1_excess={?d} churn2_excess={?d} triggered={}\n", .{
                        if (all_complete) "completed" else "incomplete",
                        derived_n,
                        if (churn1_excess) |v| @as(?i64, @intCast(v)) else null,
                        if (churn2_excess) |v| @as(?i64, @intCast(v)) else null,
                        triggered,
                    });
                    try out.flush();
                },
            }
        },
    }
}
