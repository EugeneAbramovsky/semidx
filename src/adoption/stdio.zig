//! Bounded subprocess I/O, simultaneous stdout/stderr draining, periodic
//! macOS RSS sampling, and dual-era MCP JSON-RPC client for Plan 017 Stage 1.
//!
//! Uses only OS interfaces and the caller's `std.Io` (never `std.testing.io`).
//! Transcripts stream directly to log files so driver memory stays bounded.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const ProtocolEra = enum {
    modern_2026_07_28,
    legacy_2025_06_18,

    pub fn parse(text: []const u8) error{UnknownProtocolEra}!ProtocolEra {
        if (std.mem.eql(u8, text, "2026-07-28")) return .modern_2026_07_28;
        if (std.mem.eql(u8, text, "2025-06-18")) return .legacy_2025_06_18;
        return error.UnknownProtocolEra;
    }

    pub fn label(self: ProtocolEra) []const u8 {
        return switch (self) {
            .modern_2026_07_28 => "2026-07-28",
            .legacy_2025_06_18 => "2025-06-18",
        };
    }
};

pub const RssReaderFn = *const fn (pid: std.posix.pid_t) error{RssUnavailable}!u64;

const proc_pidtaskinfo_flavor: c_int = 4;
const proc_taskinfo_size: usize = 96;
const pti_resident_size_offset: usize = 8;

extern "c" fn proc_pidinfo(
    pid: c_int,
    flavor: c_int,
    arg: u64,
    buffer: ?*anyopaque,
    buffersize: c_int,
) c_int;

extern "c" fn getpid() c_int;

pub fn selfPid() std.posix.pid_t {
    if (builtin.os.tag == .macos) return @intCast(getpid());
    return 0;
}

pub fn macosRssBytes(pid: std.posix.pid_t) error{RssUnavailable}!u64 {
    if (builtin.os.tag != .macos) return error.RssUnavailable;
    var buf: [proc_taskinfo_size]u8 align(8) = undefined;
    const ret = proc_pidinfo(@intCast(pid), proc_pidtaskinfo_flavor, 0, &buf, @intCast(proc_taskinfo_size));
    if (ret != @as(c_int, @intCast(proc_taskinfo_size))) return error.RssUnavailable;
    return std.mem.readInt(u64, buf[pti_resident_size_offset..][0..8], .little);
}

pub fn monotonicNs(io: Io) u64 {
    const raw = Io.Timestamp.now(io, .awake).nanoseconds;
    return if (raw <= 0) 0 else @intCast(raw);
}

pub const RssStats = struct {
    sample_count: u64 = 0,
    missing_count: u64 = 0,
    peak_server_rss_bytes: u64 = 0,
    last_server_rss_bytes: ?u64 = null,
    peak_driver_rss_bytes: u64 = 0,
    driver_baseline_rss_bytes: ?u64 = null,
    last_driver_rss_bytes: ?u64 = null,
    last_sample_ns: ?u64 = null,
    max_gap_ns: u64 = 0,
};

pub const ExitInfo = struct {
    exit_code: ?u8 = null,
    signal: ?u32 = null,
    killed: bool = false,
};

pub const ChildConfig = struct {
    sample_interval_ms: u64 = 250,
    max_line_bytes: usize = 16 * 1024 * 1024,
    server_rss_cap_bytes: u64 = 4 * 1024 * 1024 * 1024,
    driver_rss_growth_cap_bytes: u64 = 256 * 1024 * 1024,
    rss_reader: RssReaderFn = macosRssBytes,
    require_rss: bool = true,
};

pub const BoundedChild = struct {
    gpa: Allocator,
    io: Io,
    child: std.process.Child,
    config: ChildConfig,
    stdout_log: Io.File,
    stderr_log: Io.File,
    rss_log: ?Io.File,
    label: []const u8,
    stdout_buf: std.ArrayList(u8) = .empty,
    stdout_eof: bool = false,
    stderr_eof: bool = false,
    stdin_closed: bool = false,
    next_rss_sample_ns: u64,
    started_ns: u64,
    rss: RssStats = .{},
    max_stdout_buf_len: usize = 0,

    pub fn spawn(
        gpa: Allocator,
        io: Io,
        argv: []const []const u8,
        log_dir: Io.Dir,
        label: []const u8,
        rss_log: ?Io.File,
        config: ChildConfig,
    ) !BoundedChild {
        var name_buf: [256]u8 = undefined;
        const stdout_name = try std.fmt.bufPrint(&name_buf, "{s}_stdout.log", .{label});
        const stdout_log = try log_dir.createFile(io, stdout_name, .{ .truncate = true });
        errdefer stdout_log.close(io);

        var err_name_buf: [256]u8 = undefined;
        const stderr_name = try std.fmt.bufPrint(&err_name_buf, "{s}_stderr.log", .{label});
        const stderr_log = try log_dir.createFile(io, stderr_name, .{ .truncate = true });
        errdefer stderr_log.close(io);

        const child = try std.process.spawn(io, .{
            .argv = argv,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        const now = monotonicNs(io);
        var self: BoundedChild = .{
            .gpa = gpa,
            .io = io,
            .child = child,
            .config = config,
            .stdout_log = stdout_log,
            .stderr_log = stderr_log,
            .rss_log = rss_log,
            .label = try gpa.dupe(u8, label),
            .next_rss_sample_ns = now,
            .started_ns = now,
        };
        errdefer self.deinit();

        // Capture initial driver baseline and server RSS immediately.
        self.sampleRss(now) catch |err| switch (err) {
            error.RssUnavailable => if (config.require_rss) {
                _ = self.killAndReap();
                return err;
            },
            else => {
                _ = self.killAndReap();
                return err;
            },
        };
        return self;
    }

    pub fn deinit(self: *BoundedChild) void {
        if (self.child.id != null) _ = self.killAndReap();
        if (!self.stdin_closed) {
            if (self.child.stdin) |f| f.close(self.io);
            self.stdin_closed = true;
        }
        if (self.child.stdout) |f| f.close(self.io);
        if (self.child.stderr) |f| f.close(self.io);
        self.stdout_log.close(self.io);
        self.stderr_log.close(self.io);
        self.stdout_buf.deinit(self.gpa);
        self.gpa.free(self.label);
    }

    pub fn killAndReap(self: *BoundedChild) ExitInfo {
        const pid = self.child.id orelse return .{};
        std.posix.kill(pid, .KILL) catch {};
        var status: c_int = 0;
        _ = std.c.waitpid(pid, &status, 0);
        self.child.id = null;
        return decodeWaitStatus(status, true);
    }

    pub fn sampleRss(self: *BoundedChild, now_ns: u64) !void {
        const pid = self.child.id orelse return;
        const interval_ns = self.config.sample_interval_ms * std.time.ns_per_ms;
        const gap_ns: u64 = if (self.rss.last_sample_ns) |prev| now_ns -| prev else 0;
        if (self.rss.last_sample_ns != null and gap_ns > self.rss.max_gap_ns) {
            self.rss.max_gap_ns = gap_ns;
        }
        self.rss.last_sample_ns = now_ns;
        self.next_rss_sample_ns = now_ns + interval_ns;

        const server_rss: ?u64 = self.config.rss_reader(pid) catch null;
        const driver_rss: ?u64 = self.config.rss_reader(selfPid()) catch null;
        const available = server_rss != null and driver_rss != null;

        self.rss.sample_count += 1;
        if (!available) self.rss.missing_count += 1;

        if (server_rss) |s| {
            self.rss.last_server_rss_bytes = s;
            if (s > self.rss.peak_server_rss_bytes) self.rss.peak_server_rss_bytes = s;
        }
        if (driver_rss) |d| {
            self.rss.last_driver_rss_bytes = d;
            if (self.rss.driver_baseline_rss_bytes == null) self.rss.driver_baseline_rss_bytes = d;
            if (d > self.rss.peak_driver_rss_bytes) self.rss.peak_driver_rss_bytes = d;
        }

        if (self.rss_log) |log_file| {
            var line_buf: [512]u8 = undefined;
            const line = std.fmt.bufPrint(
                &line_buf,
                "{{\"label\":\"{s}\",\"timestamp_ns\":{d},\"elapsed_ns\":{d},\"gap_ns\":{d},\"server_rss_bytes\":{?d},\"driver_rss_bytes\":{?d},\"available\":{}}}\n",
                .{
                    self.label,
                    now_ns,
                    now_ns -| self.started_ns,
                    gap_ns,
                    server_rss,
                    driver_rss,
                    available,
                },
            ) catch null;
            if (line) |bytes| {
                log_file.writeStreamingAll(self.io, bytes) catch {};
            }
        }

        if (!available and self.config.require_rss) {
            return error.RssUnavailable;
        }
        if (driver_rss) |d| {
            if (self.rss.driver_baseline_rss_bytes) |base| {
                if (d > base and d - base > self.config.driver_rss_growth_cap_bytes) {
                    return error.DriverRssCapExceeded;
                }
            }
        }
        if (server_rss) |s| {
            if (s > self.config.server_rss_cap_bytes) {
                _ = self.killAndReap();
                return error.ServerRssCapExceeded;
            }
        }
    }

    pub fn writeLine(self: *BoundedChild, line: []const u8) !void {
        if (self.stdin_closed) return error.BrokenPipe;
        const stdin = self.child.stdin orelse return error.BrokenPipe;
        try stdin.writeStreamingAll(self.io, line);
        try stdin.writeStreamingAll(self.io, "\n");
    }

    fn drainStderrOnce(self: *BoundedChild) !void {
        const stderr_fd = self.child.stderr.?.handle;
        var tmp: [8192]u8 = undefined;
        const n = std.c.read(stderr_fd, &tmp, tmp.len);
        if (n <= 0) {
            self.stderr_eof = true;
            return;
        }
        try self.stderr_log.writeStreamingAll(self.io, tmp[0..@intCast(n)]);
    }

    fn drainStdoutOnce(self: *BoundedChild) !void {
        const stdout_fd = self.child.stdout.?.handle;
        var tmp: [16384]u8 = undefined;
        const n = std.c.read(stdout_fd, &tmp, tmp.len);
        if (n <= 0) {
            self.stdout_eof = true;
            return;
        }
        const chunk = tmp[0..@intCast(n)];
        if (self.stdout_buf.items.len + chunk.len > self.config.max_line_bytes) {
            return error.LineTooLong;
        }
        try self.stdout_buf.appendSlice(self.gpa, chunk);
        if (self.stdout_buf.items.len > self.max_stdout_buf_len) {
            self.max_stdout_buf_len = self.stdout_buf.items.len;
        }
    }

    fn popBufferedLine(self: *BoundedChild, arena: Allocator) !?[]const u8 {
        const nl = std.mem.indexOfScalar(u8, self.stdout_buf.items, '\n') orelse return null;
        const raw_line = self.stdout_buf.items[0..nl];
        try self.stdout_log.writeStreamingAll(self.io, raw_line);
        try self.stdout_log.writeStreamingAll(self.io, "\n");
        const duped = try arena.dupe(u8, raw_line);
        const remaining = self.stdout_buf.items.len - (nl + 1);
        if (remaining > 0) {
            std.mem.copyForwards(u8, self.stdout_buf.items[0..remaining], self.stdout_buf.items[nl + 1 ..]);
        }
        self.stdout_buf.shrinkRetainingCapacity(remaining);
        return duped;
    }

    /// Reads one complete newline-delimited line from stdout while draining
    /// stderr and running the periodic RSS sampler on schedule even when
    /// stdout stays completely idle.
    pub fn readLine(self: *BoundedChild, arena: Allocator, timeout_ms: u64) ![]const u8 {
        const deadline_ns = monotonicNs(self.io) + timeout_ms * std.time.ns_per_ms;
        while (true) {
            if (try self.popBufferedLine(arena)) |line| return line;
            if (self.stdout_eof) {
                if (self.stdout_buf.items.len > 0) {
                    try self.stdout_log.writeStreamingAll(self.io, self.stdout_buf.items);
                    self.stdout_buf.clearRetainingCapacity();
                }
                return error.UnexpectedEof;
            }

            const now = monotonicNs(self.io);
            if (now >= self.next_rss_sample_ns) {
                try self.sampleRss(now);
            }
            if (now >= deadline_ns) {
                _ = self.killAndReap();
                return error.RequestTimedOut;
            }

            const rem_deadline_ms: u64 = (deadline_ns - now + std.time.ns_per_ms - 1) / std.time.ns_per_ms;
            const rem_rss_ms: u64 = if (self.next_rss_sample_ns > now)
                (self.next_rss_sample_ns - now + std.time.ns_per_ms - 1) / std.time.ns_per_ms
            else
                1;
            const wait_ms: c_int = @intCast(@max(1, @min(@min(rem_deadline_ms, rem_rss_ms), 250)));

            var fds: [2]std.c.pollfd = undefined;
            var nfds: usize = 0;
            var stdout_idx: ?usize = null;
            var stderr_idx: ?usize = null;
            if (!self.stdout_eof) {
                stdout_idx = nfds;
                fds[nfds] = .{ .fd = self.child.stdout.?.handle, .events = std.c.POLL.IN, .revents = 0 };
                nfds += 1;
            }
            if (!self.stderr_eof) {
                stderr_idx = nfds;
                fds[nfds] = .{ .fd = self.child.stderr.?.handle, .events = std.c.POLL.IN, .revents = 0 };
                nfds += 1;
            }
            if (nfds == 0) return error.UnexpectedEof;

            const ready = std.c.poll(&fds, @intCast(nfds), wait_ms);
            if (ready > 0) {
                if (stderr_idx) |si| {
                    if (fds[si].revents & (std.c.POLL.IN | std.c.POLL.HUP | std.c.POLL.ERR) != 0) {
                        try self.drainStderrOnce();
                    }
                }
                if (stdout_idx) |oi| {
                    if (fds[oi].revents & (std.c.POLL.IN | std.c.POLL.HUP | std.c.POLL.ERR) != 0) {
                        try self.drainStdoutOnce();
                    }
                }
            }
        }
    }

    pub fn shutdown(self: *BoundedChild, shutdown_timeout_ms: u64) ExitInfo {
        if (!self.stdin_closed) {
            if (self.child.stdin) |f| f.close(self.io);
            self.child.stdin = null;
            self.stdin_closed = true;
        }
        const deadline_ns = monotonicNs(self.io) + shutdown_timeout_ms * std.time.ns_per_ms;

        // Drain remaining stdout and stderr until EOF or deadline.
        while (!self.stdout_eof or !self.stderr_eof) {
            const now = monotonicNs(self.io);
            if (now >= deadline_ns) return self.killAndReap();
            const rem_ms: c_int = @intCast(@max(1, @min((deadline_ns - now + std.time.ns_per_ms - 1) / std.time.ns_per_ms, 50)));
            var fds: [2]std.c.pollfd = undefined;
            var nfds: usize = 0;
            var stdout_idx: ?usize = null;
            var stderr_idx: ?usize = null;
            if (!self.stdout_eof) {
                stdout_idx = nfds;
                fds[nfds] = .{ .fd = self.child.stdout.?.handle, .events = std.c.POLL.IN, .revents = 0 };
                nfds += 1;
            }
            if (!self.stderr_eof) {
                stderr_idx = nfds;
                fds[nfds] = .{ .fd = self.child.stderr.?.handle, .events = std.c.POLL.IN, .revents = 0 };
                nfds += 1;
            }
            if (nfds == 0) break;
            const ready = std.c.poll(&fds, @intCast(nfds), rem_ms);
            if (ready > 0) {
                if (stderr_idx) |si| {
                    if (fds[si].revents & (std.c.POLL.IN | std.c.POLL.HUP | std.c.POLL.ERR) != 0) {
                        self.drainStderrOnce() catch {
                            self.stderr_eof = true;
                        };
                    }
                }
                if (stdout_idx) |oi| {
                    if (fds[oi].revents & (std.c.POLL.IN | std.c.POLL.HUP | std.c.POLL.ERR) != 0) {
                        self.drainStdoutOnce() catch {
                            self.stdout_eof = true;
                        };
                        if (self.stdout_buf.items.len > 0) {
                            self.stdout_log.writeStreamingAll(self.io, self.stdout_buf.items) catch {};
                            self.stdout_buf.clearRetainingCapacity();
                        }
                    }
                }
            }
        }

        const pid = self.child.id orelse return .{};
        var status: c_int = 0;
        while (true) {
            const reaped = std.c.waitpid(pid, &status, std.c.W.NOHANG);
            if (reaped == pid) {
                self.child.id = null;
                return decodeWaitStatus(status, false);
            }
            if (reaped < 0) {
                self.child.id = null;
                return .{ .killed = false };
            }
            if (monotonicNs(self.io) >= deadline_ns) {
                return self.killAndReap();
            }
            self.io.sleep(.fromMilliseconds(10), .awake) catch {};
        }
    }
};

fn decodeWaitStatus(status: c_int, killed: bool) ExitInfo {
    const raw: u32 = @bitCast(status);
    if (std.c.W.IFEXITED(raw)) {
        return .{ .exit_code = std.c.W.EXITSTATUS(raw), .killed = killed };
    }
    if (std.c.W.IFSIGNALED(raw)) {
        return .{ .signal = @backingInt(std.c.W.TERMSIG(raw)), .killed = killed };
    }
    return .{ .killed = killed };
}

pub const ToolCallOutcome = struct {
    duration_ns: u64,
    request_bytes: usize,
    response_bytes: usize,
    is_error: bool,
    error_category: ?[]const u8,
    error_text: ?[]const u8,
    structured_content: ?std.json.ObjectMap,
};

pub const McpClient = struct {
    proc: BoundedChild,
    era: ProtocolEra,
    next_id: i64 = 1,

    const modern_meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"," ++
        "\"io.modelcontextprotocol/clientCapabilities\":{},\"io.modelcontextprotocol/clientInfo\":{\"name\":\"semidx-adoption-measure\",\"version\":\"1\"}}";

    pub fn start(
        gpa: Allocator,
        io: Io,
        exe: []const u8,
        root: []const u8,
        era: ProtocolEra,
        log_dir: Io.Dir,
        label: []const u8,
        rss_log: ?Io.File,
        config: ChildConfig,
    ) !McpClient {
        const argv: [3][]const u8 = .{ exe, "--root", root };
        return .{
            .proc = try BoundedChild.spawn(gpa, io, &argv, log_dir, label, rss_log, config),
            .era = era,
        };
    }

    pub fn deinit(self: *McpClient) void {
        self.proc.deinit();
    }

    pub fn initialize(self: *McpClient, arena: Allocator, timeout_ms: u64) !void {
        if (self.era == .modern_2026_07_28) return;
        const id = self.next_id;
        self.next_id += 1;
        const req = try std.fmt.allocPrint(
            arena,
            "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"initialize\",\"params\":{{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{{}},\"clientInfo\":{{\"name\":\"semidx-adoption-measure\",\"version\":\"1\"}}}}}}",
            .{id},
        );
        try self.proc.writeLine(req);
        const resp_line = try self.proc.readLine(arena, timeout_ms);
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, resp_line, .{}) catch return error.MalformedJson;
        if (parsed != .object) return error.MalformedJson;
        const jrpc = parsed.object.get("jsonrpc") orelse return error.MalformedJson;
        if (jrpc != .string or !std.mem.eql(u8, jrpc.string, "2.0")) return error.MalformedJson;
        const rid = parsed.object.get("id") orelse return error.MalformedJson;
        if (rid != .integer or rid.integer != id) return error.MalformedJson;
        try self.proc.writeLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\",\"params\":{}}");
    }

    pub fn callTool(
        self: *McpClient,
        arena: Allocator,
        tool_name: []const u8,
        arguments_json: []const u8,
        timeout_ms: u64,
    ) !ToolCallOutcome {
        const id = self.next_id;
        self.next_id += 1;
        const req = switch (self.era) {
            .modern_2026_07_28 => try std.fmt.allocPrint(
                arena,
                "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{{s},\"name\":\"{s}\",\"arguments\":{s}}}}}",
                .{ id, modern_meta, tool_name, arguments_json },
            ),
            .legacy_2025_06_18 => try std.fmt.allocPrint(
                arena,
                "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{s}}}}}",
                .{ id, tool_name, arguments_json },
            ),
        };
        const t0 = monotonicNs(self.proc.io);
        try self.proc.writeLine(req);
        const resp_line = try self.proc.readLine(arena, timeout_ms);
        const t1 = monotonicNs(self.proc.io);

        const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, resp_line, .{}) catch return error.MalformedJson;
        if (parsed != .object) return error.MalformedJson;
        const jrpc = parsed.object.get("jsonrpc") orelse return error.MalformedJson;
        if (jrpc != .string or !std.mem.eql(u8, jrpc.string, "2.0")) return error.MalformedJson;
        const rid = parsed.object.get("id") orelse return error.MalformedJson;
        if (rid != .integer or rid.integer != id) return error.MalformedJson;

        if (parsed.object.get("error")) |rpc_err| {
            const msg = if (rpc_err == .object)
                if (rpc_err.object.get("message")) |m| if (m == .string) m.string else "rpc_error" else "rpc_error"
            else
                "rpc_error";
            return .{
                .duration_ns = t1 -| t0,
                .request_bytes = req.len + 1,
                .response_bytes = resp_line.len + 1,
                .is_error = true,
                .error_category = "jsonrpc_error",
                .error_text = msg,
                .structured_content = null,
            };
        }

        const result_val = parsed.object.get("result") orelse return error.MalformedJson;
        if (result_val != .object) return error.MalformedJson;
        const is_error = if (result_val.object.get("isError")) |ie| ie == .bool and ie.bool else false;
        var error_text: ?[]const u8 = null;
        var error_category: ?[]const u8 = null;
        if (is_error) {
            if (result_val.object.get("content")) |content| {
                if (content == .array and content.array.items.len > 0 and content.array.items[0] == .object) {
                    if (content.array.items[0].object.get("text")) |t| {
                        if (t == .string) error_text = t.string;
                    }
                }
            }
            if (error_text) |txt| {
                if (std.mem.indexOfScalar(u8, txt, ':')) |colon| {
                    error_category = txt[0..colon];
                } else {
                    error_category = "tool_error";
                }
            } else {
                error_category = "tool_error";
            }
        }
        const sc: ?std.json.ObjectMap = if (result_val.object.get("structuredContent")) |sc_val|
            if (sc_val == .object) sc_val.object else null
        else
            null;

        return .{
            .duration_ns = t1 -| t0,
            .request_bytes = req.len + 1,
            .response_bytes = resp_line.len + 1,
            .is_error = is_error,
            .error_category = error_category,
            .error_text = error_text,
            .structured_content = sc,
        };
    }

    pub fn shutdown(self: *McpClient, shutdown_timeout_ms: u64) ExitInfo {
        return self.proc.shutdown(shutdown_timeout_ms);
    }
};
