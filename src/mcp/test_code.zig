//! Which places the MCP answers count as test code.
//!
//! This is a reading convention of this consumer, not a graph claim: it says
//! where a place is listed or counted in an answer, and it never adds, drops,
//! or resolves a relationship. A frontend that records tests gives them the
//! role below; everything else is told by where the file is and what it is
//! called. A project with another layout names its places with `--test-path`.

const std = @import("std");

/// The role a frontend gives a test it recorded as a definition.
pub const role = "test";

/// A file anywhere below a directory of one of these names.
pub const directories = [_][]const u8{ "test", "tests", "Tests", "__tests__" };

/// A Gradle source set such as `src/commonTest`: a directory directly below
/// `src` whose name ends in this.
pub const source_set_suffix = "Test";

/// File names, where `*` stands for any text.
pub const file_names = [_][]const u8{
    "*_test.exs", "test_*.py",   "*_test.py", "conftest.py", "*.test.ts",    "*.test.tsx", "*.spec.ts",   "*.spec.tsx", "*_test.ts",
    "*Test.java", "*Tests.java", "*Test.kt",  "*Tests.kt",   "*Tests.swift", "*_test.clj", "*_test.cljc", "*_test.zig",
};

/// Whether a root-relative path is test code by the conventions above or by
/// the root-relative files and directories the operator configured.
pub fn isTestPath(path: []const u8, configured: []const []const u8) bool {
    for (configured) |place| if (isUnder(path, place)) return true;
    var previous: []const u8 = "";
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |segment| {
        if (segments.peek() == null) {
            for (file_names) |pattern| if (matches(pattern, segment)) return true;
            return false;
        }
        for (directories) |directory| if (std.mem.eql(u8, segment, directory)) return true;
        if (std.mem.eql(u8, previous, "src") and std.mem.endsWith(u8, segment, source_set_suffix)) return true;
        previous = segment;
    }
    return false;
}

pub fn isUnder(path: []const u8, place: []const u8) bool {
    if (!std.mem.startsWith(u8, path, place)) return false;
    return path.len == place.len or path[place.len] == '/';
}

fn matches(pattern: []const u8, name: []const u8) bool {
    const star = std.mem.indexOfScalar(u8, pattern, '*') orelse return std.mem.eql(u8, pattern, name);
    const before = pattern[0..star];
    const after = pattern[star + 1 ..];
    return name.len >= before.len + after.len and std.mem.startsWith(u8, name, before) and std.mem.endsWith(u8, name, after);
}

test "test code is told by directory, source set, file name, and configured place" {
    const expect = std.testing.expect;
    for ([_][]const u8{
        "test/ai/backlog_test.exs",      "test/support/helper.ex",     "apps/web/test/a.exs", "src/test/java/A.java",
        "src/commonTest/kotlin/Case.kt", "Tests/AppTests/Login.swift", "tests/run.zig",       "pkg/test_io.py",
        "pkg/conftest.py",               "src/__tests__/button.tsx",   "src/button.test.ts",  "app/BookTest.java",
    }) |path| try expect(isTestPath(path, &.{}));
    for ([_][]const u8{
        "lib/ai/backlog.ex", "src/latest/run.ts", "src/contest.py", "src/Contest.java", "lib/testing/run.ex", "test", "commonTest/A.kt",
    }) |path| try expect(!isTestPath(path, &.{}));
    try expect(isTestPath("qa/smoke.ts", &.{"qa"}));
    try expect(isTestPath("lib/check.ex", &.{ "qa", "lib/check.ex" }));
    try expect(!isTestPath("qa2/smoke.ts", &.{"qa"}));
}
