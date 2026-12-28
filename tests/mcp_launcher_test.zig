//! Tests for `scripts/semidx-mcp.sh` and its compatibility aliases.
//!
//! Each test copies the launcher scripts into an isolated temporary checkout
//! with synthetic `semidx-mcp` executables and a controlled `PATH` and fallback
//! prefix list, so host installations under `/opt/homebrew` or `/usr/local`
//! cannot mask missing-binary or source-build fallback regressions.

const std = @import("std");
const build_options = @import("build_options");

const testing = std.testing;
const io = testing.io;

const LauncherFixture = struct {
    tmp: testing.TmpDir,
    root: [:0]u8,
    checkout: []u8,
    launcher: []u8,
    stdio_alias: []u8,
    start_alias: []u8,
    source_bin_dir: []u8,
    source_exe: []u8,
    installed_bin_dir: []u8,
    installed_exe: []u8,
    homebrew_bin_dir: []u8,
    homebrew_exe: []u8,
    symlink_bin_dir: []u8,
    sysbin_dir: []u8,
    external_repo: []u8,
    external_subdir: []u8,
    plain_dir: []u8,

    fn init(gpa: std.mem.Allocator) !LauncherFixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();

        for ([_][]const u8{
            "checkout/scripts",
            "checkout/src",
            "checkout/zig-out/bin",
            "installed/bin",
            "homebrew/bin",
            "symlink/bin",
            "sysbin",
            "external/src",
            "plain",
        }) |sub_dir| {
            try tmp.dir.createDirPath(io, sub_dir);
        }

        // Copy the real launcher scripts from the repository.
        for ([_][]const u8{ "semidx-mcp.sh", "mcp-stdio.sh", "start-mcp-server.sh" }) |script_name| {
            const src_path = try std.fs.path.join(gpa, &.{ build_options.scripts_dir, script_name });
            defer gpa.free(src_path);
            const contents = try std.Io.Dir.cwd().readFileAlloc(io, src_path, gpa, .limited(1 << 18));
            defer gpa.free(contents);
            const dst_sub = try std.fs.path.join(gpa, &.{ "checkout/scripts", script_name });
            defer gpa.free(dst_sub);
            try tmp.dir.writeFile(io, .{
                .sub_path = dst_sub,
                .data = contents,
                .flags = .{ .permissions = .executable_file },
            });
        }

        try writeStub(tmp.dir, "checkout/zig-out/bin/semidx-mcp", "dev");
        try writeStub(tmp.dir, "installed/bin/semidx-mcp", "installed");
        try writeStub(tmp.dir, "homebrew/bin/semidx-mcp", "homebrew");

        const root = try tmp.dir.realPathFileAlloc(io, ".", gpa);
        errdefer gpa.free(root);

        const checkout = try std.fs.path.join(gpa, &.{ root, "checkout" });
        errdefer gpa.free(checkout);
        const launcher = try std.fs.path.join(gpa, &.{ checkout, "scripts", "semidx-mcp.sh" });
        errdefer gpa.free(launcher);
        const stdio_alias = try std.fs.path.join(gpa, &.{ checkout, "scripts", "mcp-stdio.sh" });
        errdefer gpa.free(stdio_alias);
        const start_alias = try std.fs.path.join(gpa, &.{ checkout, "scripts", "start-mcp-server.sh" });
        errdefer gpa.free(start_alias);
        const source_bin_dir = try std.fs.path.join(gpa, &.{ checkout, "zig-out", "bin" });
        errdefer gpa.free(source_bin_dir);
        const source_exe = try std.fs.path.join(gpa, &.{ source_bin_dir, "semidx-mcp" });
        errdefer gpa.free(source_exe);
        const installed_bin_dir = try std.fs.path.join(gpa, &.{ root, "installed", "bin" });
        errdefer gpa.free(installed_bin_dir);
        const installed_exe = try std.fs.path.join(gpa, &.{ installed_bin_dir, "semidx-mcp" });
        errdefer gpa.free(installed_exe);
        const homebrew_bin_dir = try std.fs.path.join(gpa, &.{ root, "homebrew", "bin" });
        errdefer gpa.free(homebrew_bin_dir);
        const homebrew_exe = try std.fs.path.join(gpa, &.{ homebrew_bin_dir, "semidx-mcp" });
        errdefer gpa.free(homebrew_exe);
        const symlink_bin_dir = try std.fs.path.join(gpa, &.{ root, "symlink", "bin" });
        errdefer gpa.free(symlink_bin_dir);
        const sysbin_dir = try std.fs.path.join(gpa, &.{ root, "sysbin" });
        errdefer gpa.free(sysbin_dir);
        const external_repo = try std.fs.path.join(gpa, &.{ root, "external" });
        errdefer gpa.free(external_repo);
        const external_subdir = try std.fs.path.join(gpa, &.{ external_repo, "src" });
        errdefer gpa.free(external_subdir);
        const plain_dir = try std.fs.path.join(gpa, &.{ root, "plain" });
        errdefer gpa.free(plain_dir);

        // Populate `sysbin` with only the POSIX utilities `semidx-mcp.sh` calls,
        // so `PATH=sysbin` never accidentally exposes a host `semidx-mcp`.
        for ([_][]const u8{ "dirname", "readlink", "git" }) |tool| {
            const target_path = try findSystemTool(gpa, tool);
            defer gpa.free(target_path);
            const link_sub = try std.fs.path.join(gpa, &.{ "sysbin", tool });
            defer gpa.free(link_sub);
            try tmp.dir.symLink(io, target_path, link_sub, .{});
        }

        try initGitRepo(gpa, checkout);
        try initGitRepo(gpa, external_repo);

        return .{
            .tmp = tmp,
            .root = root,
            .checkout = checkout,
            .launcher = launcher,
            .stdio_alias = stdio_alias,
            .start_alias = start_alias,
            .source_bin_dir = source_bin_dir,
            .source_exe = source_exe,
            .installed_bin_dir = installed_bin_dir,
            .installed_exe = installed_exe,
            .homebrew_bin_dir = homebrew_bin_dir,
            .homebrew_exe = homebrew_exe,
            .symlink_bin_dir = symlink_bin_dir,
            .sysbin_dir = sysbin_dir,
            .external_repo = external_repo,
            .external_subdir = external_subdir,
            .plain_dir = plain_dir,
        };
    }

    fn deinit(self: *LauncherFixture, gpa: std.mem.Allocator) void {
        gpa.free(self.plain_dir);
        gpa.free(self.external_subdir);
        gpa.free(self.external_repo);
        gpa.free(self.sysbin_dir);
        gpa.free(self.symlink_bin_dir);
        gpa.free(self.homebrew_exe);
        gpa.free(self.homebrew_bin_dir);
        gpa.free(self.installed_exe);
        gpa.free(self.installed_bin_dir);
        gpa.free(self.source_exe);
        gpa.free(self.source_bin_dir);
        gpa.free(self.start_alias);
        gpa.free(self.stdio_alias);
        gpa.free(self.launcher);
        gpa.free(self.checkout);
        gpa.free(self.root);
        self.tmp.cleanup();
    }

    const RunConfig = struct {
        script: ?[]const u8 = null,
        args: []const []const u8 = &.{},
        cwd: ?[]const u8 = null,
        path: []const u8,
        fallback_bindirs: []const u8 = "",
        semidx_root: ?[]const u8 = null,
    };

    fn run(self: *const LauncherFixture, gpa: std.mem.Allocator, cfg: RunConfig) !std.process.RunResult {
        var env = std.process.Environ.Map.init(gpa);
        defer env.deinit();
        try env.put("PATH", cfg.path);
        try env.put("SEMIDX_MCP_FALLBACK_BINDIRS", cfg.fallback_bindirs);
        if (cfg.semidx_root) |sr| try env.put("SEMIDX_ROOT", sr);

        const script = cfg.script orelse self.launcher;
        const argv = try std.mem.concat(gpa, []const u8, &.{ &.{ "/bin/sh", script }, cfg.args });
        defer gpa.free(argv);

        return std.process.run(gpa, io, .{
            .argv = argv,
            .cwd = if (cfg.cwd) |dir| .{ .path = dir } else .{ .path = self.plain_dir },
            .environ_map = &env,
            .timeout = .{ .duration = .{ .raw = .fromSeconds(15), .clock = .awake } },
        });
    }
};

fn writeStub(dir: std.Io.Dir, sub_path: []const u8, label: []const u8) !void {
    var buf: [256]u8 = undefined;
    const script = try std.fmt.bufPrint(
        &buf,
        "#!/bin/sh\nprintf 'kind={s}\\n'\nfor a in \"$@\"; do printf 'arg=%s\\n' \"$a\"; done\n",
        .{label},
    );
    try dir.writeFile(io, .{
        .sub_path = sub_path,
        .data = script,
        .flags = .{ .permissions = .executable_file },
    });
}

fn findSystemTool(gpa: std.mem.Allocator, name: []const u8) ![]u8 {
    for ([_][]const u8{ "/usr/bin", "/bin", "/opt/homebrew/bin", "/usr/local/bin" }) |dir| {
        const candidate = try std.fs.path.join(gpa, &.{ dir, name });
        errdefer gpa.free(candidate);
        if (std.Io.Dir.cwd().access(io, candidate, .{})) |_| {
            return candidate;
        } else |_| {
            gpa.free(candidate);
        }
    }
    return error.SystemToolNotFound;
}

fn initGitRepo(gpa: std.mem.Allocator, dir_path: []const u8) !void {
    const git = try findSystemTool(gpa, "git");
    defer gpa.free(git);
    const result = try std.process.run(gpa, io, .{
        .argv = &.{ git, "init", "-q" },
        .cwd = .{ .path = dir_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(15), .clock = .awake } },
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
}

test "semidx-mcp.sh runs the installed release by default and ignores zig-out" {
    const gpa = testing.allocator;
    var fx = try LauncherFixture.init(gpa);
    defer fx.deinit(gpa);

    const path = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ fx.installed_bin_dir, fx.sysbin_dir });
    defer gpa.free(path);

    // Explicit --root against an external repository, with zig-out/bin/semidx-mcp present.
    {
        const res = try fx.run(gpa, .{
            .args = &.{ "--root", fx.external_repo, "--allow-evidence-text" },
            .path = path,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        const expected = try std.fmt.allocPrint(
            gpa,
            "kind=installed\narg=--root\narg={s}\narg=--allow-evidence-text\n",
            .{fx.external_repo},
        );
        defer gpa.free(expected);
        try testing.expectEqualStrings(expected, res.stdout);
        try testing.expect(std.mem.indexOf(u8, res.stderr, fx.installed_exe) != null);
    }

    // Without --root, resolves the Git root of the working directory (how Antigravity starts it globally).
    {
        const res = try fx.run(gpa, .{
            .cwd = fx.external_subdir,
            .path = path,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        const expected = try std.fmt.allocPrint(
            gpa,
            "kind=installed\narg=--root\narg={s}\n",
            .{fx.external_repo},
        );
        defer gpa.free(expected);
        try testing.expectEqualStrings(expected, res.stdout);
    }

    // --version passes straight through without requiring a Git root or printing launcher logs.
    {
        const res = try fx.run(gpa, .{
            .args = &.{"--version"},
            .cwd = fx.plain_dir,
            .path = path,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        try testing.expectEqualStrings("kind=installed\narg=--version\n", res.stdout);
        try testing.expectEqualStrings("", res.stderr);
    }
}

test "semidx-mcp.sh falls back to Homebrew prefixes when PATH omits them" {
    const gpa = testing.allocator;
    var fx = try LauncherFixture.init(gpa);
    defer fx.deinit(gpa);

    const fallbacks = try std.fmt.allocPrint(gpa, "::{s}", .{fx.homebrew_bin_dir});
    defer gpa.free(fallbacks);

    const res = try fx.run(gpa, .{
        .args = &.{ "--root", fx.external_repo },
        .path = fx.sysbin_dir,
        .fallback_bindirs = fallbacks,
    });
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
    const expected = try std.fmt.allocPrint(
        gpa,
        "kind=homebrew\narg=--root\narg={s}\n",
        .{fx.external_repo},
    );
    defer gpa.free(expected);
    try testing.expectEqualStrings(expected, res.stdout);
    try testing.expect(std.mem.indexOf(u8, res.stderr, fx.homebrew_exe) != null);
}

test "semidx-mcp.sh keeps --installed and compatibility aliases working" {
    const gpa = testing.allocator;
    var fx = try LauncherFixture.init(gpa);
    defer fx.deinit(gpa);

    const path = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ fx.installed_bin_dir, fx.sysbin_dir });
    defer gpa.free(path);
    const expected = try std.fmt.allocPrint(
        gpa,
        "kind=installed\narg=--root\narg={s}\n",
        .{fx.external_repo},
    );
    defer gpa.free(expected);

    for ([_][]const u8{ fx.launcher, fx.stdio_alias, fx.start_alias }) |script| {
        const res = try fx.run(gpa, .{
            .script = script,
            .args = &.{ "--installed", "--root", fx.external_repo },
            .path = path,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        try testing.expectEqualStrings(expected, res.stdout);
    }
}

test "semidx-mcp.sh fails closed with exit 1 when no release is installed even if zig-out exists" {
    const gpa = testing.allocator;
    var fx = try LauncherFixture.init(gpa);
    defer fx.deinit(gpa);

    for ([_][]const []const u8{
        &.{ "--root", fx.checkout },
        &.{ "--installed", "--root", fx.checkout },
    }) |args| {
        const res = try fx.run(gpa, .{
            .args = args,
            .path = fx.sysbin_dir,
            .fallback_bindirs = "",
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 1 }, res.term);
        try testing.expectEqualStrings("", res.stdout);
        try testing.expect(std.mem.indexOf(u8, res.stderr, "brew install") != null);
    }
}

test "semidx-mcp.sh rejects zig-out/bin on PATH or symlinked on PATH without --dev" {
    const gpa = testing.allocator;
    var fx = try LauncherFixture.init(gpa);
    defer fx.deinit(gpa);

    const path_with_zig_out = try std.fmt.allocPrint(
        gpa,
        "{s}:{s}:{s}",
        .{ fx.source_bin_dir, fx.installed_bin_dir, fx.sysbin_dir },
    );
    defer gpa.free(path_with_zig_out);

    for ([_][]const []const u8{
        &.{ "--root", fx.checkout },
        &.{ "--installed", "--root", fx.checkout },
    }) |args| {
        const res = try fx.run(gpa, .{
            .args = args,
            .path = path_with_zig_out,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 1 }, res.term);
        try testing.expectEqualStrings("", res.stdout);
        try testing.expect(std.mem.indexOf(u8, res.stderr, "zig-out/bin") != null);
    }

    // Also reject a symlink on PATH that points into zig-out/bin/semidx-mcp.
    try fx.tmp.dir.symLink(io, "../../checkout/zig-out/bin/semidx-mcp", "symlink/bin/semidx-mcp", .{});
    const path_with_symlink = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ fx.symlink_bin_dir, fx.sysbin_dir });
    defer gpa.free(path_with_symlink);

    const symlink_res = try fx.run(gpa, .{
        .args = &.{ "--root", fx.checkout },
        .path = path_with_symlink,
    });
    defer gpa.free(symlink_res.stdout);
    defer gpa.free(symlink_res.stderr);
    try testing.expectEqual(std.process.Child.Term{ .exited = 1 }, symlink_res.term);
    try testing.expectEqualStrings("", symlink_res.stdout);
    try testing.expect(std.mem.indexOf(u8, symlink_res.stderr, "zig-out/bin") != null);
}

test "semidx-mcp.sh --dev runs zig-out only for the semidx checkout itself" {
    const gpa = testing.allocator;
    var fx = try LauncherFixture.init(gpa);
    defer fx.deinit(gpa);

    const checkout_subdir = try std.fs.path.join(gpa, &.{ fx.checkout, "src" });
    defer gpa.free(checkout_subdir);
    const expected = try std.fmt.allocPrint(
        gpa,
        "kind=dev\narg=--root\narg={s}\n",
        .{fx.checkout},
    );
    defer gpa.free(expected);

    // Explicit --root pointing at the checkout.
    {
        const res = try fx.run(gpa, .{
            .args = &.{ "--dev", "--root", fx.checkout },
            .path = fx.sysbin_dir,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        try testing.expectEqualStrings(expected, res.stdout);
        try testing.expect(std.mem.indexOf(u8, res.stderr, fx.source_exe) != null);
    }

    // No --root, discovered via Git top-level from a subdirectory of the checkout.
    {
        const res = try fx.run(gpa, .{
            .args = &.{"--dev"},
            .cwd = checkout_subdir,
            .path = fx.sysbin_dir,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        try testing.expectEqualStrings(expected, res.stdout);
    }

    // SEMIDX_ROOT pointing at the checkout.
    {
        const res = try fx.run(gpa, .{
            .args = &.{"--dev"},
            .cwd = fx.plain_dir,
            .path = fx.sysbin_dir,
            .semidx_root = fx.checkout,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        try testing.expectEqualStrings(expected, res.stdout);
    }

    // --dev --version inside the checkout.
    {
        const res = try fx.run(gpa, .{
            .args = &.{ "--dev", "--version" },
            .cwd = fx.checkout,
            .path = fx.sysbin_dir,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, res.term);
        try testing.expectEqualStrings("kind=dev\narg=--version\n", res.stdout);
        try testing.expectEqualStrings("", res.stderr);
    }

    // Missing zig-out binary exits 1 with build instructions.
    try fx.tmp.dir.deleteFile(io, "checkout/zig-out/bin/semidx-mcp");
    {
        const res = try fx.run(gpa, .{
            .args = &.{ "--dev", "--root", fx.checkout },
            .path = fx.sysbin_dir,
        });
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 1 }, res.term);
        try testing.expectEqualStrings("", res.stdout);
        try testing.expect(std.mem.indexOf(u8, res.stderr, "zig build") != null);
    }
}

test "semidx-mcp.sh --dev refuses external repositories and invalid option combinations" {
    const gpa = testing.allocator;
    var fx = try LauncherFixture.init(gpa);
    defer fx.deinit(gpa);

    const path = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ fx.installed_bin_dir, fx.sysbin_dir });
    defer gpa.free(path);
    const eq_root = try std.fmt.allocPrint(gpa, "--root={s}", .{fx.external_repo});
    defer gpa.free(eq_root);

    const cases = [_]LauncherFixture.RunConfig{
        .{ .args = &.{ "--dev", "--root", fx.external_repo }, .path = path },
        .{ .args = &.{ "--dev", eq_root }, .path = path },
        // Later --root overriding an earlier checkout --root must not bypass the guard.
        .{ .args = &.{ "--dev", "--root", fx.checkout, "--root", fx.external_repo }, .path = path },
        .{ .args = &.{"--dev"}, .cwd = fx.external_subdir, .path = path },
        .{ .args = &.{"--dev"}, .cwd = fx.checkout, .path = path, .semidx_root = fx.external_repo },
        .{ .args = &.{ "--dev", "--installed", "--root", fx.checkout }, .path = path },
        .{ .args = &.{ "--dev", "--root" }, .cwd = fx.checkout, .path = path },
    };

    for (cases) |cfg| {
        const res = try fx.run(gpa, cfg);
        defer gpa.free(res.stdout);
        defer gpa.free(res.stderr);
        try testing.expectEqual(std.process.Child.Term{ .exited = 2 }, res.term);
        try testing.expectEqualStrings("", res.stdout);
        try testing.expect(res.stderr.len > 0);
    }
}
