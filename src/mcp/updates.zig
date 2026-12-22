//! What the server can say about updates without a network connection
//! ([Plan 041](../../docs/plans/041_linux_distribution.md) Stage 2).
//!
//! semidx promises no network connection by default, so it never learns that a
//! newer release exists. It knows two things: how old a release build is, and
//! whether the file it was started from has been replaced, which happens when a
//! package manager installs another version under a running server.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Days after its release at which a release build suggests looking for a
/// newer one. The first releases came two weeks apart, so there is no steady
/// rhythm to derive a value from; three months avoids a reminder between
/// ordinary releases. `--update-reminder-days` changes it and `0` turns it off.
pub const default_reminder_days: u32 = 90;

/// The parts of a file's status that change when a package manager installs a
/// new file at the same path.
pub const Identity = struct {
    inode: Io.File.INode,
    size: u64,
    mtime: i96,

    fn of(stat: Io.File.Stat) Identity {
        return .{ .inode = stat.inode, .size = stat.size, .mtime = stat.mtime.toNanoseconds() };
    }

    fn eql(a: Identity, b: Identity) bool {
        return a.inode == b.inode and a.size == b.size and a.mtime == b.mtime;
    }
};

/// The file the server was started from, by the path it was started with.
///
/// The path is kept unresolved: Homebrew installs a new version by switching a
/// symlink, and the resolved path would keep naming the old file.
pub const Launch = union(enum) {
    known: struct { path: []const u8, identity: Identity },
    /// Why the file cannot be watched. No notice is ever given for it.
    unknown: []const u8,
};

pub const BinaryState = enum { current, replaced, missing, unknown };

/// Finds the file behind `argv0`: a path when it holds a separator, otherwise
/// the first match on `path_variable`. Accepts it only when it is the file this
/// process runs, so a misleading `argv0` gives `unknown` rather than a notice.
pub fn locate(gpa: Allocator, io: Io, argv0: []const u8, path_variable: ?[]const u8) Allocator.Error!Launch {
    const running = runningIdentity(io) catch return .{ .unknown = "the running executable could not be identified" };

    if (std.mem.indexOfScalar(u8, argv0, std.fs.path.sep) != null) {
        const path = absolute(gpa, io, argv0) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .unknown = "the current directory is unavailable" },
        };
        return confirm(gpa, io, path, running);
    }

    var directories = std.mem.tokenizeScalar(u8, path_variable orelse "", std.fs.path.delimiter);
    while (directories.next()) |directory| {
        if (!std.fs.path.isAbsolute(directory)) continue;
        const path = try std.fs.path.join(gpa, &.{ directory, argv0 });
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch {
            gpa.free(path);
            continue;
        };
        if (Identity.of(stat).eql(running)) return .{ .known = .{ .path = path, .identity = running } };
        gpa.free(path);
    }
    return .{ .unknown = "the started command was not found on PATH" };
}

fn confirm(gpa: Allocator, io: Io, path: []const u8, running: Identity) Allocator.Error!Launch {
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch {
        gpa.free(path);
        return .{ .unknown = "the started path could not be read" };
    };
    if (!Identity.of(stat).eql(running)) {
        gpa.free(path);
        return .{ .unknown = "the started path names another file than the running one" };
    }
    return .{ .known = .{ .path = path, .identity = running } };
}

fn runningIdentity(io: Io) !Identity {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try std.process.executablePath(io, &buffer);
    return Identity.of(try Io.Dir.cwd().statFile(io, buffer[0..length], .{}));
}

fn absolute(gpa: Allocator, io: Io, path: []const u8) ![]const u8 {
    if (std.fs.path.isAbsolute(path)) return gpa.dupe(u8, path);
    const cwd = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd);
    return std.fs.path.join(gpa, &.{ cwd, path });
}

/// Compares the file at the started path with the one that was there at start.
pub fn check(io: Io, launch: Launch) BinaryState {
    const known = switch (launch) {
        .known => |known| known,
        .unknown => return .unknown,
    };
    const stat = Io.Dir.cwd().statFile(io, known.path, .{}) catch |err| return switch (err) {
        error.FileNotFound => .missing,
        else => .unknown,
    };
    return if (Identity.of(stat).eql(known.identity)) .current else .replaced;
}

/// How old a release build is.
pub const Age = union(enum) {
    /// A source build: only release builds carry a release time.
    source_build,
    /// The clock is behind the release time, so the age is not known.
    clock_before_release,
    days: u64,
};

pub fn age(release_time_s: ?i64, now_s: i64) Age {
    const released = release_time_s orelse return .source_build;
    if (now_s < released) return .clock_before_release;
    return .{ .days = @intCast(@divTrunc(now_s - released, std.time.s_per_day)) };
}

/// Whether to suggest looking for a newer release. `reminder_days` 0 never does.
pub fn remind(build_age: Age, reminder_days: u32) bool {
    if (reminder_days == 0) return false;
    return switch (build_age) {
        .days => |days| days >= reminder_days,
        else => false,
    };
}

/// `YYYY-MM-DD` in UTC.
pub fn formatDate(buffer: *[10]u8, time_s: i64) []const u8 {
    const seconds: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(time_s, 0)) };
    const day = seconds.getEpochDay().calculateYearDay();
    const month_day = day.calculateMonthDay();
    return std.fmt.bufPrint(buffer, "{d:0>4}-{d:0>2}-{d:0>2}", .{
        day.year, month_day.month.numeric(), @as(u32, month_day.day_index) + 1,
    }) catch unreachable;
}

pub const restart_action = "Restart the agent, or reconnect this MCP server, to run the installed semidx-mcp.";
pub const update_action = "Check for a newer release: brew outdated semidx, npm outdated -g semidx, or " ++
    "https://github.com/EugeneAbramovsky/semidx/releases.";

// -- tests ------------------------------------------------------------------

const testing = std.testing;

test "a source build has no age and never reminds" {
    try testing.expectEqual(Age.source_build, age(null, 1_800_000_000));
    try testing.expect(!remind(age(null, 1_800_000_000), default_reminder_days));
}

test "a fresh release build does not remind and an old one does" {
    const released: i64 = 1_796_000_000;
    const fresh = age(released, released + 10 * std.time.s_per_day);
    try testing.expectEqual(@as(u64, 10), fresh.days);
    try testing.expect(!remind(fresh, default_reminder_days));

    const old = age(released, released + 95 * std.time.s_per_day);
    try testing.expectEqual(@as(u64, 95), old.days);
    try testing.expect(remind(old, default_reminder_days));
    try testing.expect(remind(age(released, released + 90 * std.time.s_per_day), 90));
}

test "a clock behind the release time gives no age and no reminder" {
    const released: i64 = 1_796_000_000;
    try testing.expectEqual(Age.clock_before_release, age(released, released - 1));
    try testing.expect(!remind(age(released, released - 1), 1));
}

test "a reminder of zero days is off" {
    const released: i64 = 1_796_000_000;
    try testing.expect(!remind(age(released, released + 1000 * std.time.s_per_day), 0));
}

test "dates are written in UTC" {
    var buffer: [10]u8 = undefined;
    try testing.expectEqualStrings("2026-12-27", formatDate(&buffer, 1_798_329_600));
    try testing.expectEqualStrings("1970-01-01", formatDate(&buffer, 0));
}

fn statIdentity(dir: Io.Dir, name: []const u8) !Identity {
    return Identity.of(try dir.statFile(testing.io, name, .{}));
}

fn launchAt(tmp: *testing.TmpDir, name: []const u8) !Launch {
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);
    const path = try std.fs.path.join(testing.allocator, &.{ root, name });
    return .{ .known = .{ .path = path, .identity = try statIdentity(tmp.dir, name) } };
}

test "the started file is current until it is replaced or removed" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "semidx-mcp", .data = "version one" });
    const launch = try launchAt(&tmp, "semidx-mcp");
    defer testing.allocator.free(launch.known.path);
    try testing.expectEqual(BinaryState.current, check(testing.io, launch));

    // A package manager writes the new file beside the old one and renames it.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "semidx-mcp.new", .data = "version two, longer" });
    try tmp.dir.rename("semidx-mcp.new", tmp.dir, "semidx-mcp", testing.io);
    try testing.expectEqual(BinaryState.replaced, check(testing.io, launch));

    try tmp.dir.deleteFile(testing.io, "semidx-mcp");
    try testing.expectEqual(BinaryState.missing, check(testing.io, launch));
}

test "switching the symlink the server was started through counts as replaced" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "0.1.0", .data = "version one" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "0.2.0", .data = "version two" });
    tmp.dir.symLink(testing.io, "0.1.0", "semidx-mcp", .{}) catch |err| switch (err) {
        error.AccessDenied, error.Unexpected => return error.SkipZigTest,
        else => return err,
    };
    const launch = try launchAt(&tmp, "semidx-mcp");
    defer testing.allocator.free(launch.known.path);
    try testing.expectEqual(BinaryState.current, check(testing.io, launch));

    try tmp.dir.deleteFile(testing.io, "semidx-mcp");
    try tmp.dir.symLink(testing.io, "0.2.0", "semidx-mcp", .{});
    try testing.expectEqual(BinaryState.replaced, check(testing.io, launch));
}

test "an unknown start is never reported as replaced" {
    try testing.expectEqual(BinaryState.unknown, check(testing.io, .{ .unknown = "test" }));
}

test "locating the test runner by its own path finds it, and a wrong path does not" {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try std.process.executablePath(testing.io, &buffer);
    const found = try locate(testing.allocator, testing.io, buffer[0..length], null);
    defer if (found == .known) testing.allocator.free(found.known.path);
    try testing.expect(found == .known);
    try testing.expectEqual(BinaryState.current, check(testing.io, found));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "other", .data = "not the runner" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);
    const other = try std.fs.path.join(testing.allocator, &.{ root, "other" });
    defer testing.allocator.free(other);
    try testing.expect(try locate(testing.allocator, testing.io, other, null) == .unknown);

    // A bare name is looked up on PATH; with no PATH it cannot be found.
    try testing.expect(try locate(testing.allocator, testing.io, "semidx-mcp-test-runner", null) == .unknown);
    const directory = std.fs.path.dirname(buffer[0..length]).?;
    const by_name = try locate(testing.allocator, testing.io, std.fs.path.basename(buffer[0..length]), directory);
    defer if (by_name == .known) testing.allocator.free(by_name.known.path);
    try testing.expect(by_name == .known);
}
