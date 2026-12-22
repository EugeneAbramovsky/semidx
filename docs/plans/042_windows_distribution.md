---
title: "Windows distribution"
doc_type: "plan"
lifecycle: "active"
status: "planned"
agent_action: "reference_for_context"
updated: "2026-12-21"
---

# 042 Windows Distribution

Ship prebuilt `semidx-mcp.exe` for Windows on x86-64 through npm and GitHub, and
prove it on a real Windows machine. Start after
[Plan 041](041_linux_distribution.md) is completed: this plan reuses its runtime
build, npm layout, launcher, and CI.

Create the progress log at `docs/reports/042_windows_distribution_progress.md`
when execution starts.

## Scope

- Target `x86_64-windows-gnu`, a single `.exe` that needs no separately installed
  runtime.
- A `.zip` with a checksum on the GitHub release, the npm package
  `semidx-win32-x64`, and the existing MCP Registry entry.
- Version `0.3.0`, or the next minor version when the work is ready.

Outside this plan: Windows on arm64, `winget`, Scoop, and Chocolatey, an installer
program, a signing certificate, WSL (it runs the Linux build), and developing
semidx itself on Windows. The build stays on macOS and Linux.

## Evidence From A Trial Build, 2026-12-21

Run on a copy of `94ddb79` on the macOS host with Zig 0.17.1. Nothing was
committed.

| Check | Result |
| --- | --- |
| tree-sitter 0.26.3 runtime for the target | builds |
| `zig build install -Dtarget=x86_64-windows-gnu` | fails in all seven programs on one call: `args.iterate()` is not available on Windows |
| The same build after replacing that call with `iterateAllocator` in the seven programs | exit 0; `semidx-mcp.exe` is produced |

Known from the source:

- Unit paths are joined with `/` by the scanner itself, so the graph should keep
  one path form on every platform.
- The stdio reader has a test with `\r\n` line endings.
- The test client ends a hung server with `kill` and `waitpid`, which Windows
  does not have.
- Several symlink tests skip when the system refuses to create links, as Windows
  does by default.

**The program has not been started on Windows.** Everything below assumes it can
be made to work, and Stage 1 finds out.

## Decisions

- **Cross-build, then test on Windows.** The setup script and the guards are `sh`
  and `bash`. CI builds the program and the test executables on Linux and runs
  them on a Windows runner, so Windows needs no toolchain. The test executables
  contain absolute paths to the server and the fixtures, so Stage 1 makes those
  paths overridable from the environment.
- **Results always use `/`.** A client on Windows gets the same paths as on other
  systems, and `source_state_id` for the same content is the same everywhere.
- **Unsigned at first.** A file downloaded by a browser may trigger a SmartScreen
  warning, like Gatekeeper on macOS. npm is the main documented way to install.
  Stage 3 records what a user actually sees. Buying a certificate is a separate
  operator decision.

## Stages

### Stage 1: Run On Windows

1. Replace the argument call in the seven programs. It is valid on every platform.
2. Give the test client a Windows way to stop and reap the server.
3. Add a CI job that runs the core, full, and stdio tests on `windows-2025`.
4. Test the paths a Windows user has: `--root C:\work\app`, `C:/work/app`, a root
   on another drive, a name with spaces and with non-ASCII letters, and a path
   longer than 260 characters.
5. Test a checkout with `\r\n` line endings, names that differ only by case, and
   a file another program holds open.

DoD: the lanes pass on the runner. Every skipped test is listed with its reason.
Dubbo at `df9c5e1` gives the same definitions, call facts, and README paths as on
Linux.

Stop rule: a difference in graph results stops the plan until it is explained and
fixed. If the standard library lacks something the server needs, record the exact
call and return to the operator before writing a replacement for it.

### Stage 2: Packages

Add the target to `scripts/package-release.sh`, publish the zip and
`semidx-win32-x64`, and add it to the `optionalDependencies` of `semidx`. Prove the
Plan 041 launcher on Windows: npm creates a `.cmd` shim, and signals work
differently, so closing the client must still end the server.

DoD: `npm install -g semidx` from the candidate tarballs starts the server from
`cmd.exe`, PowerShell, and Git Bash.

### Stage 3: A Real Machine

The operator's own Windows machine, with real agents:

1. install Node if it is missing, then semidx from the candidate tarballs;
2. connect it to at least one agent the operator uses there;
3. index a real repository, ask for one call path, edit a file, and ask again;
4. close the agent and check in Task Manager that no `semidx-mcp.exe` remains;
5. download the zip in a browser and record every warning.

Before this stage, record the Windows version and processor. If the machine is not
x86-64 Windows 10 or 11, stop and choose another machine or change the target.

DoD: all five steps are recorded with their results.

### Stage 4: Publish

Start only on the operator's explicit authorization, which names the
destinations. Follow Plan 041 Stage 5 with the additional platform package.

### Stage 5: Align And Close

Update README with the Windows commands, which differ in quoting and in
`command -v`, the MCP reference, the release notes, `MEMORY.md`, the roadmap, and
the backlog.

## Verification

| Risk | Check |
| --- | --- |
| Windows reports a different graph or path form | Lanes on the runner; Dubbo equal to Linux; no `\` in any result path |
| The quick start does not work in Windows shells | Every documented command run in PowerShell and `cmd.exe` on the real machine |
| The server outlives its client | Close stdin, close the agent, and end the launcher; check for a remaining process |
| `\r\n` breaks ranges or messages | A `\r\n` checkout and `\r\n` MCP messages give the same lines and answers |
| Symlinks or junctions let a scan leave the root | The escape tests run with links enabled on the runner |
| The update notice misses a replaced file | Windows locks a running `.exe`: record what `npm install -g` does under a running server, and document it |
| The Linux and macOS builds regress | Their lanes and package checks from Plan 041 |

## Readiness

The order, scope, and stop rules are explicit. ADR 033 from Plan 041 covers the
runtime and the launcher; extend it if Stage 1 changes either. The package name
`semidx-win32-x64` was free on npm on 2026-12-21.

Needs the operator: the Windows version and processor of the test machine before
Stage 3, npm confirmations, and authorization to publish.
