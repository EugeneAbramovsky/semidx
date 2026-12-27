//! Manifest/edit validation, exact nearest-rank percentiles, and the
//! `probe`, `replay`, and `memory` modes for Plan 017 Stage 1.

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

fn getSourceStateId(sc: ?std.json.ObjectMap) ?[]const u8 {
    const obj = sc orelse return null;
    const snap = obj.get("snapshot") orelse return null;
    if (snap != .object) return null;
    const sid = snap.object.get("source_state_id") orelse return null;
    return if (sid == .string) sid.string else null;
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

fn lookupUniqueEntityId(
    client: *stdio.McpClient,
    arena: Allocator,
    path: []const u8,
    name: []const u8,
    timeout_ms: u64,
) !struct { id: i64, outcome: stdio.ToolCallOutcome, source_state_id: ?[]const u8 } {
    const esc_path = try jsonEscapeAlloc(arena, path);
    const esc_name = try jsonEscapeAlloc(arena, name);
    const args = try std.fmt.allocPrint(arena, "{{\"path\":{s},\"name\":{s}}}", .{ esc_path, esc_name });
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

            for (corpora_val.array.items) |cval| {
                if (cval != .object) continue;
                const cid = try getStr(cval.object, "id");
                if (opts.corpus_filter) |flt| if (!std.mem.eql(u8, cid, flt)) continue;
                const root_path = try getStr(roots_map, cid);
                const role = try getStr(cval.object, "role");

                var client = try stdio.McpClient.start(gpa, io, opts.server_path, root_path, era, out_dir, cid, rss_log, child_cfg);
                defer client.deinit();
                try client.initialize(req_arena.allocator(), startup_ms);
                _ = req_arena.reset(.retain_capacity);

                const sync_out = try client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms);
                try writeOpRecord(io, runs_log, req_arena.allocator(), cid, "probe", 0, 0, "semidx_sync", sync_out, getSourceStateId(sync_out.structured_content), client.proc.rss, null);
                _ = req_arena.reset(.retain_capacity);

                const health_out = try client.callTool(req_arena.allocator(), "semidx_health", "{\"detail\":\"full\"}", req_ms);
                try writeOpRecord(io, runs_log, req_arena.allocator(), cid, "probe", 0, 0, "semidx_health", health_out, getSourceStateId(health_out.structured_content), client.proc.rss, null);
                const exit_info = client.shutdown(shutdown_ms);
                try out.print("probe {s} ({s}): sync_ms={d} health_err={} peak_rss={d} exit={?d}\n", .{
                    cid,
                    role,
                    sync_out.duration_ns / std.time.ns_per_ms,
                    health_out.is_error,
                    client.proc.rss.peak_server_rss_bytes,
                    exit_info.exit_code,
                });
                _ = req_arena.reset(.retain_capacity);
            }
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

            const edits_bytes = try Io.Dir.cwd().readFileAlloc(io, owned_edits_path, gpa, .limited(16 * 1024 * 1024));
            defer gpa.free(edits_bytes);
            var edits_parsed = try std.json.parseFromSlice(std.json.Value, gpa, edits_bytes, .{});
            defer edits_parsed.deinit();
            var edits_by_id: std.StringHashMapUnmanaged(EditSpec) = .empty;
            defer edits_by_id.deinit(gpa);
            if (edits_parsed.value.object.get("edits")) |earr| {
                for (earr.array.items) |ev| {
                    const spec = try parseEditSpec(ev.object);
                    try edits_by_id.put(gpa, spec.edit_id, spec);
                }
            }

            var req_arena = std.heap.ArenaAllocator.init(gpa);
            defer req_arena.deinit();

            const cards_arr = cards_root.get("cards") orelse return error.MissingManifestField;
            for (cards_arr.array.items) |card_val| {
                const card = card_val.object;
                const card_id = try getStr(card, "card_id");
                const corpus = try getStr(card, "corpus");
                const card_type = try getStr(card, "card_type");
                if (opts.corpus_filter) |flt| if (!std.mem.eql(u8, corpus, flt)) continue;
                if (opts.card_filter) |flt| if (!std.mem.eql(u8, card_id, flt)) continue;

                const root_path = try getStr(roots_map, corpus);
                if (std.mem.eql(u8, card_type, "edit")) try rejectNonDisposableRoot(io, root_path);
                var root_dir = try Io.Dir.cwd().openDir(io, root_path, .{});
                defer root_dir.close(io);

                const replay_obj = try getObj(card, "replay");
                const find_obj = try getObj(replay_obj, "find_definitions");
                const t_path = try getStr(find_obj, "path");
                const t_name = try getStr(find_obj, "name");

                var durations: std.ArrayList(u64) = .empty;
                defer durations.deinit(gpa);

                var blk: u32 = 0;
                while (blk < blocks) : (blk += 1) {
                    var label_buf: [128]u8 = undefined;
                    const label = try std.fmt.bufPrint(&label_buf, "{s}_b{d}", .{ card_id, blk });
                    var client = try stdio.McpClient.start(gpa, io, opts.server_path, root_path, era, out_dir, label, rss_log, child_cfg);
                    defer client.deinit();
                    try client.initialize(req_arena.allocator(), startup_ms);
                    _ = req_arena.reset(.retain_capacity);

                    const total_reps = warmups + measured;
                    var rep: u32 = 0;
                    while (rep < total_reps) : (rep += 1) {
                        var seq_ns: u64 = 0;
                        if (std.mem.eql(u8, card_type, "locate")) {
                            const s_out = try client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms);
                            seq_ns += s_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync", s_out, getSourceStateId(s_out.structured_content), client.proc.rss, null);

                            const pref = try jsonEscapeAlloc(req_arena.allocator(), try getStr(replay_obj, "outline_path_prefix"));
                            const o_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"path_prefix\":{s}}}", .{pref});
                            const o_out = try client.callTool(req_arena.allocator(), "semidx_outline", o_args, req_ms);
                            seq_ns += o_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_outline", o_out, getSourceStateId(o_out.structured_content), client.proc.rss, null);

                            const mpref = try jsonEscapeAlloc(req_arena.allocator(), try getStr(replay_obj, "repo_map_path_prefix"));
                            const m_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"path_prefix\":{s}}}", .{mpref});
                            const m_out = try client.callTool(req_arena.allocator(), "semidx_repo_map", m_args, req_ms);
                            seq_ns += m_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_repo_map", m_out, getSourceStateId(m_out.structured_content), client.proc.rss, null);

                            const f_res = try lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, req_ms);
                            seq_ns += f_res.outcome.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions", f_res.outcome, f_res.source_state_id, client.proc.rss, null);
                        } else if (std.mem.eql(u8, card_type, "impact")) {
                            const s_out = try client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms);
                            seq_ns += s_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync", s_out, getSourceStateId(s_out.structured_content), client.proc.rss, null);

                            const f_res = try lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, req_ms);
                            seq_ns += f_res.outcome.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions", f_res.outcome, f_res.source_state_id, client.proc.rss, null);

                            const r_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"entity_id\":{d},\"direction\":\"incoming\",\"detail\":\"compact\",\"limit\":100,\"mention_limit\":50}}", .{f_res.id});
                            const r_out = try client.callTool(req_arena.allocator(), "semidx_references", r_args, req_ms);
                            seq_ns += r_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_references", r_out, getSourceStateId(r_out.structured_content), client.proc.rss, null);

                            const c_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"entity_id\":{d},\"depth\":2,\"relationship_limit\":50}}", .{f_res.id});
                            const c_out = try client.callTool(req_arena.allocator(), "semidx_context", c_args, req_ms);
                            seq_ns += c_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context", c_out, getSourceStateId(c_out.structured_content), client.proc.rss, null);
                        } else if (std.mem.eql(u8, card_type, "edit")) {
                            const edit_id = try getStr(replay_obj, "edit_id");
                            const edit_spec = edits_by_id.get(edit_id) orelse return error.UnknownEditId;
                            // Ensure baseline untimed before applying edit.
                            _ = try client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms);
                            const base_f = try lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, req_ms);
                            try applyEdit(gpa, io, root_dir, edit_spec);
                            errdefer restoreEdit(gpa, io, root_dir, edit_spec) catch {};

                            const stale_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"entity_id\":{d},\"depth\":2,\"relationship_limit\":50}}", .{base_f.id});
                            const stale_out = try client.callTool(req_arena.allocator(), "semidx_context", stale_args, req_ms);
                            seq_ns += stale_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context_stale", stale_out, null, client.proc.rss, null);
                            if (!stale_out.is_error or stale_out.error_category == null or !std.mem.eql(u8, stale_out.error_category.?, "semidx_preflight_out_of_date")) {
                                return error.ExpectedStaleRejection;
                            }

                            const s_out = try client.callTool(req_arena.allocator(), "semidx_sync", "{}", startup_ms);
                            seq_ns += s_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_sync_after_edit", s_out, getSourceStateId(s_out.structured_content), client.proc.rss, null);

                            const new_f = try lookupUniqueEntityId(&client, req_arena.allocator(), t_path, t_name, req_ms);
                            seq_ns += new_f.outcome.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_find_definitions_after_edit", new_f.outcome, new_f.source_state_id, client.proc.rss, null);

                            const c_args = try std.fmt.allocPrint(req_arena.allocator(), "{{\"entity_id\":{d},\"depth\":2,\"relationship_limit\":50}}", .{new_f.id});
                            const c_out = try client.callTool(req_arena.allocator(), "semidx_context", c_args, req_ms);
                            seq_ns += c_out.duration_ns;
                            try writeOpRecord(io, runs_log, req_arena.allocator(), corpus, card_id, blk, rep, "semidx_context_after_edit", c_out, getSourceStateId(c_out.structured_content), client.proc.rss, null);

                            try restoreEdit(gpa, io, root_dir, edit_spec);
                        }
                        if (rep >= warmups) try durations.append(gpa, seq_ns);
                        _ = req_arena.reset(.retain_capacity);
                    }
                    _ = client.shutdown(shutdown_ms);
                }
                std.mem.sort(u64, durations.items, {}, comptime std.sort.asc(u64));
                const p50 = nearestRankPercentile(durations.items, 50, 100) orelse 0;
                const p95 = nearestRankPercentile(durations.items, 95, 100) orelse 0;
                try out.print("replay {s}: n={d} p50_ms={d} p95_ms={d}\n", .{ card_id, durations.items.len, p50 / std.time.ns_per_ms, p95 / std.time.ns_per_ms });
            }
        },
        .memory => {
            // Memory pilot/measured lane is invoked explicitly in Stage 3; keep CLI explicit.
            return error.MemoryLaneRequiresCalibrationInputs;
        },
    }
}
