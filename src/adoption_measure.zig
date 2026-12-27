//! Opt-in local measurement driver for
//! [Plan 017](../docs/plans/017_adoption_baseline_and_priority_selection.md)
//! Stage 1.
//!
//! No build lane, hook, launcher, or default install depends on this command.
//! It spawns an immutable `semidx-mcp` executable with `--root`, enforces
//! bounded deadlines, streams transcripts to disk, samples server/driver RSS
//! every 250 ms on macOS, validates edits by SHA-256, and summarizes nearest-rank
//! quantiles without substituting timeouts into latency statistics.

const std = @import("std");
pub const stdio = @import("adoption/stdio.zig");
pub const measure = @import("adoption/measure.zig");

const usage =
    \\usage: semidx-adoption-measure \
    \\         --manifest <manifest.json> \
    \\         --roots <local-roots.json> \
    \\         --server <immutable-semidx-mcp> \
    \\         --mode probe|replay|memory \
    \\         [--phase pilot|measured] \
    \\         [--cards <cards.json>] \
    \\         [--edits <edits.json>] \
    \\         [--calibration <memory_calibration.json>] \
    \\         [--corpus <id>] \
    \\         [--card <id>] \
    \\         --output <directory>
    \\
;

fn parseArgs(args: anytype) !measure.RunOptions {
    var manifest_path: ?[]const u8 = null;
    var roots_path: ?[]const u8 = null;
    var server_path: ?[]const u8 = null;
    var mode: ?measure.RunMode = null;
    var phase: ?measure.MemoryPhase = null;
    var cards_path: ?[]const u8 = null;
    var edits_path: ?[]const u8 = null;
    var calibration_path: ?[]const u8 = null;
    var corpus_filter: ?[]const u8 = null;
    var card_filter: ?[]const u8 = null;
    var output_dir: ?[]const u8 = null;

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return error.ShowHelp;
        if (std.mem.eql(u8, arg, "--manifest")) {
            manifest_path = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--roots")) {
            roots_path = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--server")) {
            server_path = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--mode")) {
            const raw = args.next() orelse return error.MissingValue;
            mode = std.meta.stringToEnum(measure.RunMode, raw) orelse return error.UnknownMode;
        } else if (std.mem.eql(u8, arg, "--phase")) {
            const raw = args.next() orelse return error.MissingValue;
            phase = std.meta.stringToEnum(measure.MemoryPhase, raw) orelse return error.UnknownPhase;
        } else if (std.mem.eql(u8, arg, "--cards")) {
            cards_path = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--edits")) {
            edits_path = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--calibration")) {
            calibration_path = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--corpus")) {
            corpus_filter = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--card")) {
            card_filter = args.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--output")) {
            output_dir = args.next() orelse return error.MissingValue;
        } else {
            return error.UnknownArgument;
        }
    }

    const m = mode orelse return error.MissingMode;
    if (m == .memory and phase == null) return error.MissingMemoryPhase;
    return .{
        .manifest_path = manifest_path orelse return error.MissingManifest,
        .roots_path = roots_path orelse return error.MissingRoots,
        .server_path = server_path orelse return error.MissingServer,
        .mode = m,
        .phase = phase,
        .cards_path = cards_path,
        .edits_path = edits_path,
        .calibration_path = calibration_path,
        .corpus_filter = corpus_filter,
        .card_filter = card_filter,
        .output_dir = output_dir orelse return error.MissingOutput,
    };
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var stdout_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buf);
    const out = &stdout.interface;

    var args = init.minimal.args.iterate();
    defer args.deinit();
    _ = args.skip();

    const opts = parseArgs(&args) catch |err| {
        try out.print("{s}", .{usage});
        try out.flush();
        if (err == error.ShowHelp) return;
        return err;
    };
    try measure.run(gpa, io, opts, out);
    try out.flush();
}
