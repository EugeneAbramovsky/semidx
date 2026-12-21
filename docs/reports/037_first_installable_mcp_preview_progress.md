---
title: "First installable MCP preview progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-06"
---

# 037: First Installable MCP Preview Progress

Progress log for
[Plan 037](../plans/037_first_installable_mcp_preview.md).

## Preconditions And Plan Readiness Gate, 2026-12-06

| Item | State |
| --- | --- |
| Starting revision | `e63e976` on `dev`, clean working tree, 22 commits ahead of `origin/dev` |
| Toolchain | Zig 0.17.1 (`.zigversion`); tree-sitter runtime 0.26.3 from the Homebrew prefix `/opt/homebrew/opt/tree-sitter` |
| Build host | macOS 27.2.1 (`26B131`), arm64, Xcode SDK 27.2 |
| Existing tags | `v0.1.0-preview.1` to `v0.1.0-preview.4` on `origin`; no GitHub Release exists for any of them |
| GitHub | `EugeneAbramovsky/semidx` is public; the authenticated account `EugeneAbramovsky` has admin rights. The tap repository `EugeneAbramovsky/homebrew-tap` does not exist yet |
| npm | The name `semidx` is unregistered (`npm view semidx` returns 404). This machine has no npm login |
| MCP Registry | The proposed name `io.github.eugeneabramovsky/semidx` falls under the GitHub namespace of the authenticated account |
| Plan 034 | `in_progress`. Review fix cycle 2 (`33d3f69`) waits for its independent recheck, which Stage 2 requires before tagging |

No hard fail remains after the operator decisions below. Every external
action has a stop and resume rule: publication waits for a separate
operator authorization, and the tag waits for the Plan 034 recheck.

Operator decisions, 2026-12-06:

- **Minimum macOS version: 15.0.** The statically linked
  `libtree-sitter.a` in the Homebrew prefix is built with `minos 15.0`
  (`vtool -show-build`), so a lower deployment target would be untrue for the
  linked runtime. The binary is built for `aarch64-macos.15.0`.
- **Clean environment: a macOS 15 virtual machine under `tart`.** It has no
  Zig, tree-sitter or Node, and runs the archive and Homebrew flows.
- **Swift recheck: an independent operator session.** This executor does not
  perform it. Stages 1 and 2 proceed up to the tag.
- **Publication: stop before Stage 3.** No push, tag, release, tap creation,
  npm publish or registry submission happens without a further explicit
  request.

Execution decisions inside the plan's boundary:

- **npm launcher without a JavaScript runtime.** The package `bin` entry
  points at the native `semidx-mcp` binary itself. npm links it into the
  `bin` directory and marks it executable, so arguments, stdio and the exit
  status reach the process unchanged and no Node code runs at start. The
  `os: ["darwin"]` and `cpu: ["arm64"]` fields make npm refuse the install on
  any other platform with `EBADPLATFORM`. This keeps repository tooling to
  `sh` and Zig ([tooling policy](../agent-policy/tooling.md#runtime-budget-for-repository-tooling)).
- **Registry arguments as two positional values.** The 2025-12-11
  `server.json` schema describes a named argument as `--flag={value}`, which
  `semidx-mcp` does not accept. The manifest declares `--root` and the
  repository path as two positional arguments instead.
- **Packaging tool.** `scripts/package-release.sh` is POSIX `sh`. It builds
  from `git archive` of a named commit, so uncommitted files cannot reach the
  artifact. It requires `npm` only for `npm pack`, and fails loudly when
  absent.

## Risk Matrix

| Requirement / guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
| --- | --- | --- | --- | --- | --- |
| One version across tag, binary, assets and packages | The npm, formula or registry version drifts from `--version` | Runtime smoke on each installed binary | `semidx-mcp --version` from each install path | A package built from a different commit or version | Stage 2 install table |
| Same bytes on every channel | npm or Homebrew installs a different binary | Digest comparison | SHA-256 of each installed `semidx-mcp` against the archive copy | An npm tarball repacked from another build | Stage 2 digest table |
| Runs without build tools | The binary loads a dynamic library from Homebrew tree-sitter or needs Zig | Runtime smoke in a clean VM | `otool -L` lists only system libraries; the VM run starts and answers | VM has no Zig, tree-sitter or Node | Stage 2 VM record |
| Minimum macOS 15 | The binary or a linked object requires a newer macOS | Runtime smoke on macOS 15 | `vtool -show-build` reports `minos 15.0`; the VM runs it | Build host is macOS 27 | Stage 1 artifact record, Stage 2 VM record |
| Unsupported platform fails clearly | npm installs a binary that cannot run | Install smoke | npm run with `process.platform` and `process.arch` overridden to another platform refuses the tarball with `EBADPLATFORM` | Forced install is out of scope | Stage 2 npm record |
| Clean MCP stdout | A launcher or install message reaches stdout | Stdio smoke | `zig build test-mcp` and a stdio session through each installed binary | Any non-protocol stdout line | Stage 2 stdio record |
| Call path through a real client | The installed server cannot trace a cross-file path in Claude Code | Runtime smoke with the client | `semidx_sync`, endpoint lookup, `semidx_call_path` with file and line per step | Broken chain reports no exact path, then recovers | Stage 2 client record |
| Swift analyzer qualified | Plan 034 fix cycle 2 is wrong | Independent review | Recheck of the plugin reproduction and its positive control | The tag waits until it passes | Plan 034 log |

The unsupported-platform row was first planned as `npm install --os=linux
--cpu=x64`. npm 11.11.0 installed the tarball under those flags, which select
optional dependencies and do not override the platform check for the package
itself, so the row now names the probe Stage 2 ran.

## Stage 1 — Prepare The Release Artifact, 2026-12-06

Status: complete for the candidate below. A rebuild is needed only if the
Plan 034 recheck changes the source.

Changes:

- `60664a1` sets the product version to `0.1.0-preview.5` in `build.zig.zon`,
  in the pinned expectation of `tests/mcp_smoke_test.zig`, and in the version
  lines of the [MCP reference](../mcp/local_preview.md) and the
  [capability matrix](../spec/capability_matrix.md).
- `0a1af6b` adds [`scripts/package-release.sh`](../../scripts/package-release.sh)
  and ignores its `dist/` output. The script exports the commit with
  `git archive`, checks the Zig pin, every grammar checkout against its pin
  in `setup-tree-sitter-grammars.sh`, and the `minos` of `libtree-sitter.a`.
  It builds `zig build install -Doptimize=ReleaseSafe
  -Dtarget=aarch64-macos.15.0`. It checks that the binary is arm64 only,
  has `minos 15.0`, links only `/usr/lib` libraries, has a valid signature
  and reports the version. It then writes the archive and its checksum, the
  npm tarball (checking that its binary has the archive binary's digest),
  the Homebrew formula for the release URL and a copy reading the local
  archive, the MCP Registry `server.json`, and `BUILD_INFO.txt`. Third-party
  notices cover the Zig standard library, the tree-sitter runtime, and the
  seven grammars (MIT, Apache-2.0 with its `NOTICE` for Elixir, CC0-1.0 for
  Clojure).
- [Release notes draft](../releases/v0.1.0-preview.5.md) with platform,
  install channels, changes since preview.4, data boundary and limits.

Candidate, built by `./scripts/package-release.sh` from `0a1af6b` into
`dist/0.1.0-preview.5/` (kept outside git until publication):

| Item | Value |
| --- | --- |
| Commit | `0a1af6b456e39ad8ad8b44cabcb41e54fa43bcc0` |
| Target | `aarch64-macos.15.0`, ReleaseSafe, binary `minos 15.0` |
| Zig | 0.17.1 |
| tree-sitter runtime | 0.26.3, `libtree-sitter.a` `minos 15.0` |
| Grammar pins | clojure `e43eff8`, java `e10607b`, zig `6479aa1`, python `293fdc0`, elixir `e2d9e6e`, kotlin `77dd60e`, swift `82bb3a5`; all checkouts clean |
| Linked libraries | `/usr/lib/libSystem.B.dylib` |
| `bin/semidx-mcp` SHA-256 | `e8ddd7ab9ab31a25f4bfed9af7061a0a274c4a1db418b853db7a2e7ab14a7d20` (13,747,976 bytes) |
| `semidx-0.1.0-preview.5-macos-arm64.tar.gz` SHA-256 | `868129d758657ab6651241984498845b4763d3cb2ef0c15982583c3f4949fe29` |
| `semidx-0.1.0-preview.5.tgz` SHA-256 | `6c752c6301c4890641f4719bbdbdf66ae438fda7536d04b8c8cfed052e76fadd` |

The build is not bit-for-bit reproducible. Two trial builds of `60664a1`
produced binaries that differ in about 920,000 bytes. The debug map names
object files in the temporary build directory, and stripping it with
`strip -S` still leaves different code bytes. The plan does not require
reproducibility, so the candidate is identified by the bytes of one run, and
those bytes are what every channel ships. The release notes state the limit.

Script checks: `--help` prints the header, an unknown argument exits 1, and
a non-empty output directory exits 1 before building.

## Stage 2 — Qualify The Installed Preview, 2026-12-06

Status: complete for the candidate built from `0a1af6b`, except the Plan 034
Swift recheck, which the operator runs in a separate session before the tag.
If that recheck changes the source, the candidate is rebuilt and this stage
is repeated for the new bytes.

### Host Gates

Run on the macOS 27 build host from the candidate commit, with an empty Zig
cache for the full run:

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches `.zigversion` |
| `zig fmt --check build.zig src tests` | exit 0 |
| `zig build test-core -Dgrammars-dir=/nonexistent` | 6/6 steps, exit 0 |
| `zig build test test-mcp preview-gate` with the pinned grammar checkouts | 41/41 steps, 534 of 536 tests passed, 2 skipped, no `gate: FAIL`, exit 0 |

### Clean macOS 15.0 Guest

The guest is a tart 2.42.0 VM cloned from
`ghcr.io/cirruslabs/macos-sequoia-vanilla:15.0`: macOS 15.0, build `24A5289g`
(a 15.0 seed build, not the release build `24A335`), arm64. Before the
Homebrew flow it had no Zig, tree-sitter, Node, npm, Homebrew or Command Line
Tools; `/usr/bin/python3` is the system stub. The candidate files reached it
through a read-only shared directory, and the commands ran over SSH.

| Flow | Install | `--version` | `semidx-mcp` SHA-256 | Stdio session |
| --- | --- | --- | --- | --- |
| Archive | `shasum -a 256 -c` on the `.sha256` file: OK; `tar -xzf` | `semidx-mcp 0.1.0-preview.5` | `e8ddd7ab…4a7d20` | exit 0, 3 responses, 0 non-protocol stdout lines, `semidx_sync` `isError:false`, 4 source units indexed |
| Homebrew | Homebrew 7.0.19 installed by its official script, then the release formula in a local tap with only `url` pointed at `file://` of the candidate archive; `brew install` exit 0 | `semidx-mcp 0.1.0-preview.5`; `brew test` exit 0 | `e8ddd7ab…4a7d20` | exit 0, 3 responses, 0 non-protocol stdout lines, `semidx_sync` `isError:false` |
| npm | Node 26.14.0 and npm 11.21.3 from Homebrew; `npm install -g --prefix <dir> semidx-0.1.0-preview.5.tgz` exit 0, output `added 1 package` | `semidx-mcp 0.1.0-preview.5` | `e8ddd7ab…4a7d20` | exit 0, 2 responses, 0 non-protocol stdout lines, `serverInfo.version` `0.1.0-preview.5` |

The formula kept the release checksum: the only line that differs from
`dist/0.1.0-preview.5/semidx.rb` is `url`. Homebrew printed two warnings that
did not affect the install: the guest's Command Line Tools are older than the
ones it recommends, and the configuration is Tier 2. The Homebrew install
placed `LICENSE` in the keg and `THIRD_PARTY_NOTICES.md` in
`share/doc/semidx`. After the Homebrew flow, `brew list --formula` showed only
`semidx`, and Zig, tree-sitter, Node and npm were still absent.

Unsupported platform, in the guest with npm 11.21.3: the same install with
`process.platform` and `process.arch` overridden to `linux` and `x64` through
a `NODE_OPTIONS` preload exits 1 with `EBADPLATFORM` and `wanted
{"os":"darwin","cpu":"arm64"} (current: {"os":"linux","cpu":"x64"})`. On the
host with npm 11.11.0 and Node 25.6.1, the same probe for `linux`/`x64` and
for `darwin`/`x64` refuses the package the same way, and a normal install
passes the same version, digest and stdio checks as in the guest.

Quarantine, as a browser download leaves it: an archive with
`com.apple.quarantine` set extracts to a binary that carries the attribute.
`spctl --assess --type exec` reports that binary `rejected`, because its
signature is ad hoc and linker-generated with no team identifier. Started
directly from the SSH session, the quarantined binary still printed its
version and exited 0. Its behavior when started from Terminal.app in a
graphical session was not observed. The Homebrew and npm installs carried no
quarantine attribute. The release notes state the observed assessment and the
`xattr -d` remedy, not a claim about Terminal.app.

### Claude Code Exercising The Call Path

Client: Claude Code 2.1.326 with model `claude-opus-5-5`, run with `claude -p`
on the host. The server was the binary installed from the candidate npm
tarball into a temporary prefix, registered from the fixture root with:

```sh
claude mcp add --transport stdio --scope local semidx -- "$(command -v semidx-mcp)" --root "$PWD"
```

The fixture root is a separate copy of `fixtures/call_path/units`, outside the
repository. The registration was removed after the run.

| Step | Tool calls | Outcome |
| --- | --- | --- |
| 1 | `semidx_sync`, `semidx_find_definitions` for `begin` in `start.zig` and `arrive` in `finish.zig` (ids 10 and 7), `semidx_call_path` | revision 6; `found`, 2 hops `begin` → `relay` → `arrive`: call sites `start.zig:9` and `middle.zig:4`, each `fact` and `current` |
| 2 | Replace `middle.zig` and `detour.zig` with versions that break the chain, then the same four calls | revision 11, 2 changed units, endpoint ids unchanged; `no_path` after 3 inspected candidates |
| 3 | Restore both files, then the same four calls | revision 16 with the source state id of revision 6; `found` with the same steps and call sites |

The two runs cost USD 0.43 and USD 0.33. The first stopped when a file copy
outside the session directory needed approval; the second, run with
`--add-dir` for the edit sources, is the one recorded above.

### Homebrew Dry Run On The Host

Before the guest run, the local formula was installed through a temporary tap
on the host: `brew install` and `brew test` passed, the installed binary had
the candidate digest, and `brew audit --strict` reported nothing. The tap was
removed afterwards.

### MCP Registry Metadata

`dist/0.1.0-preview.5/server.json` validates against the registry schema
`2025-12-11` with no errors. Submission belongs to Stage 3.

## Independent Stage 2 Review, 2026-12-06

Reviewed `7150428` and the candidate built from `0a1af6b`. The Swift gate is
accepted. The exact packaged `0.1.0-preview.5` binary reproduced the plugin
attach, detach and reattach sequence, the `unsafeFlags` case, and all seven
call paths on the review host. The source contains the reviewed Swift fix
`33d3f69`. See the
[Plan 034 closure evidence](034_cross_file_call_paths_for_all_preview_languages_progress.md#independent-recheck-of-fix-cycle-2-and-closure-2026-12-06).

### Findings

1. **P2, release qualification gap.** The plan requires a clean run on the
   oldest advertised macOS version. The tested guest was seed `24A5289g`,
   whereas the release notes advertise macOS 15.0 or later. `LC_BUILD_VERSION`
   confirms the binary targets `minos 15.0` and `otool -L` shows only
   `/usr/lib/libSystem.B.dylib`. This leaves runtime execution on the public
   15.0 build `24A335` unverified. Before tagging with that minimum, use the
   same candidate bytes on released macOS 15.0 arm64 and repeat the three
   installation and stdio checks. Record the exact build, or set the advertised
   minimum from a verified released environment and align all channel metadata.
   The draft release notes now identify the seed and the pending public OS run.
2. **P3, future packaging check.** The `ts_minos` guard at
   [package-release.sh](../../scripts/package-release.sh#L117) can accept missing
   output. Running the existing line-count and comparison expressions with an
   empty value returned `1` and `no`, the values that pass both checks. The
   current build record contains an observed runtime minimum of 15.0. Require
   valid minimum-version metadata before comparing versions in a future build.

The review checked both tarball digests, checked the native binary inside
each package against the recorded SHA-256, and confirmed the local Homebrew
formula differs only in the archive URL. The archive's version, Mach-O
minimum, linked library and code signature were checked on the host. An
offline install of the npm tarball into a new prefix also returned the
expected version and native binary digest. The guest and Claude Code
transcript are prior execution evidence. This review did not repeat those
runs. The link between the public Homebrew install and Claude Code remains
a Stage 3 public smoke check.

The archive quarantine observation establishes `spctl` rejection and SSH
execution on the seed. Keep Homebrew and npm as the documented quick start.
Test a browser download from a normal user session before describing that
route as verified, and tell users to verify archive integrity before any
manual override. The `MEMORY.md` line-count finding was resolved as part of
recording the review and Plan 034 closure.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | The exact candidate passes the Swift and seven-language probes with the expected resolution. |
| Supported coverage | 1 | Archive, npm and Homebrew were exercised on the seed. The advertised public minimum OS remains to be verified. |
| Incremental equivalence | 2 | The packaged binary matches fresh results after Swift manifest changes and Swift and Clojure provider withdrawal and recovery. |
| Failure handling | 1 | Prior unsupported-platform checks passed. The empty archive deployment-target guard accepts missing evidence. |

**Decision: Stage 2 acceptance blocked on the minimum advertised macOS
version.** The Swift prerequisite is satisfied. Resume with the public
minimum OS proof and align the release notes. Stage 3 publication requires
the operator's explicit instruction.

## Candidate 2 And Stage 2 Rerun, 2026-12-06

### Decisions

After the Stage 2 review the operator decided to:

- include `538d16e`, the Kotlin closed-root fix of
  [Follow-up 030](../followups/030_kotlin_closed_root_skipped_directories.md)
  accepted in [review 038](038_kotlin_closed_root_skipped_directories_review.md),
  because the first candidate can still publish a false `CALLS` fact;
- report the opt-in closed roots in full `semidx_health` (`46c839a`), the
  discovery gap review 038 deferred;
- build one new candidate and qualify it on the public macOS 15.0 build.

Finding 2 of the Stage 2 review is fixed in `3a29aef`: the packaging script
now refuses an empty or malformed `minos` of `libtree-sitter.a` before
comparing it. An empty value, `garbage`, `15`, `15.0` and `15.0.1` were run
through the new check: the first two are refused.

### Candidate 2

Built by `./scripts/package-release.sh --commit 3a29aef` into
`dist/0.1.0-preview.5/`. The first candidate was set aside as
`dist/0.1.0-preview.5-superseded-0a1af6b/` and is not to be published.

| Item | Value |
| --- | --- |
| Commit | `3a29aef942566d98de6e22d32f711cf62267fe11` |
| Target, toolchain, grammar pins, linked libraries | unchanged from the first candidate |
| `bin/semidx-mcp` SHA-256 | `ce0390610d04b9d1b9bae6277c091fb2c9215b0e8e7b5a4df7a65ea401e4e55a` |
| `semidx-0.1.0-preview.5-macos-arm64.tar.gz` SHA-256 | `cdb01a7699603cd221fc728aae94829d74f5e816afd40760d4aa6f72b580a7b7` |
| `semidx-0.1.0-preview.5.tgz` SHA-256 | `4ab3e4fe0ce2fd4084992461f4a03f80ef5fe4a5285f97e0742422be64a9b3fa` |

The npm tarball's binary has the archive binary's digest. The release
formula differs from the first candidate's only in `sha256`; `server.json` is
unchanged.

Host gates at `3a29aef`, with a new empty Zig cache: the Zig pin check and
`zig fmt --check` passed; `zig build test-core -Dgrammars-dir=/nonexistent`
passed 117 of 118 tests with 1 skipped; `zig build test test-mcp
preview-gate` passed 41 of 41 steps, 423 of 424 tests with 1 skipped, and no
`gate: FAIL`.

Host npm, npm 11.11.0 and Node 25.6.1: the tarball installs into a new prefix
with `--version` `semidx-mcp 0.1.0-preview.5` and the candidate digest, the
`linux`/`x64` override probe exits 1 with `EBADPLATFORM`, and a stdio session
answers `semidx_health` with `detail: "full"` on two lines with no other
stdout. For a root `kt` holding a skipped `kt/build`, it reports
`{"path":"kt","state":"open","reason":"omitted_directory","reason_path":"kt/build"}`.

Claude Code 2.1.332 with model `claude-opus-5-5` repeated the recorded
client protocol through the npm-installed candidate 2 binary: revision 6
`found` with call sites `start.zig:9` and `middle.zig:4`, both `fact`;
revision 11 `no_path` after the chain was broken; revision 16 `found` with
the same steps and endpoint ids 10 and 7. Cost USD 0.36. The local
registration was removed afterwards.

### macOS 15.0.1 Guest

The cirruslabs tag `15.0-rc` was expected to hold the release build of 15.0.
Its guest reports macOS 15.0.1, build `24A348`, a public release build but not
the advertised minimum. The same scripts as the first run, over SSH, with no
Zig, tree-sitter, Node, npm, Homebrew or Command Line Tools before the
Homebrew flow:

| Flow | Result |
| --- | --- |
| Archive | checksum OK; `--version` `semidx-mcp 0.1.0-preview.5`; digest `ce039061…e4e55a`; stdio exit 0, 3 responses, 0 non-protocol lines, `semidx_sync` `isError:false` |
| Homebrew 7.0.19 | release formula with only `url` pointed at the local archive; `brew install` and `brew test` exit 0; same version and digest; stdio exit 0 with 0 non-protocol lines; only `semidx` installed, Zig, tree-sitter, Node and npm absent |
| npm, Node 26.14.0 and npm 11.21.3 from Homebrew | install exit 0; same version and digest; stdio exit 0 with 0 non-protocol lines; the `linux`/`x64` probe exits 1 with `EBADPLATFORM` |

As on the seed, a quarantined copy of the archive binary still started from
the SSH session, and `spctl --assess --type exec` reported it `rejected`.

### macOS 15.0 Guest, Build 24A335

The operator chose to create a guest from Apple's
`UniversalMac_15.0_24A335_Restore.ipsw`. Its SHA-1 `24fb273caae55fe9f878f8b3edc32e1be119379a` matched the published one,
and `tart create --from-ipsw` installed it. The operator completed Setup
Assistant by hand and enabled Remote Login; passwordless `sudo` was then
added for the Homebrew installer, as the cirruslabs images have it. The guest
reports macOS 15.0, build `24A335`, the advertised minimum.

The same scripts and the same candidate 2 bytes, over SSH, with no Zig,
tree-sitter, Node, npm, Homebrew or Command Line Tools before the Homebrew
flow:

| Flow | Result |
| --- | --- |
| Archive | checksum OK; `--version` `semidx-mcp 0.1.0-preview.5`; digest `ce039061…e4e55a`; stdio exit 0, 3 responses, 0 non-protocol lines, `semidx_sync` `isError:false` |
| Homebrew 7.0.19, Command Line Tools 16.2 installed by it | release formula with only `url` pointed at the local archive; `brew install` and `brew test` exit 0; same version and digest; stdio exit 0 with 0 non-protocol lines; only `semidx` installed, Zig, tree-sitter, Node and npm absent |
| npm, Node 26.14.0 and npm 11.21.3 from Homebrew | install exit 0; same version and digest; stdio exit 0 with 0 non-protocol lines; the `linux`/`x64` probe exits 1 with `EBADPLATFORM` |

Unlike the seed and 15.0.1 guests, 15.0 refused to start the quarantined copy
of the archive binary: `--version` was killed with `SIGKILL` (exit 137) and
the desktop showed the "semidx-mcp Not Opened" Gatekeeper dialog. After
`xattr -d com.apple.quarantine` the same binary printed its version with exit
0. `spctl --assess --type execute` reported it `rejected`. The Known Limits of
the release notes already describe this case and its workaround.

Stage 2 for candidate 2 is complete on the advertised minimum OS. Stage 3
waits for the operator's instruction.

## Stage 3 — Publish And Verify The Public Install Paths, 2026-12-06

Status: complete for GitHub Releases, npm and Homebrew. The MCP Registry
listing failed and is deferred to the next preview by operator decision.

The operator authorized Stage 3 and chose to push `dev` with the tag, so the
release text can link to the candidate 2 evidence. `dev` was pushed as
`79cde25` (`origin/dev` `4fe4834..79cde25`, fast-forward). The annotated tag
`v0.1.0-preview.5` (`0de0465`) points at `3a29aef`, the commit the candidate
was built from. The `gh` token belongs to `EugeneAbramovsky` (user id
74620139); `gh auth status` still shows the account's former login
`EvgeniyA777`.

Every public check ran on the macOS 27 host from the public addresses.

| Channel | Publication | Public check |
| --- | --- | --- |
| GitHub Releases | [`v0.1.0-preview.5`](https://github.com/EugeneAbramovsky/semidx/releases/tag/v0.1.0-preview.5), prerelease, not marked latest; author and asset uploader `EugeneAbramovsky`; assets: the archive and its `.sha256`. The body is the release notes with links made absolute on `dev` | Archive downloaded from the release URL without authentication: SHA-256 `cdb01a76…80a7b7`, equal to the `.sha256` asset and to the API `digest`; extracted `bin/semidx-mcp` `ce039061…e4e55a`, `--version` `semidx-mcp 0.1.0-preview.5` |
| Homebrew | New public repository [`EugeneAbramovsky/homebrew-tap`](https://github.com/EugeneAbramovsky/homebrew-tap), commit `30b72cc` with `Formula/semidx.rb` (the candidate's release formula, unchanged), a README, and the `.pre-commit-config.yaml` the operator's global pre-commit hook adds to every new repository | Homebrew 7.0.19: `brew install eugeneabramovsky/tap/semidx` exit 0 without a trust step, though `brew tap-info` lists the tap as `Untrusted`; installed binary `ce039061…e4e55a`, `--version` `semidx-mcp 0.1.0-preview.5`; `brew test` exit 0; keg holds `LICENSE` and `share/doc/semidx/THIRD_PARTY_NOTICES.md`. Uninstalled and untapped afterwards |
| npm | `npm publish` of the candidate tarball with `--tag preview --access public`, by `eugene.abramovsky` after browser authentication of the account's second factor | Registry: dist-tags `latest` and `preview` both `0.1.0-preview.5`; `_npmUser` `eugene.abramovsky`; `mcpName`, `os`, `cpu` and `bin` as packed; `dist.shasum` `674ff042…`, the SHA-1 of the candidate tarball. Tarball downloaded from the registry: SHA-256 `4ab3e4fe…a9b3fa`. `npm install -g semidx@preview` into a new prefix with a new cache: binary `ce039061…e4e55a`, `--version` `semidx-mcp 0.1.0-preview.5`, stdio exit 0 with 2 responses, `serverInfo.version` `0.1.0-preview.5`, `semidx_sync` `isError:false`, 0 non-protocol stdout lines |
| MCP Registry | `mcp-publisher` 1.8.23: `validate` reported `server.json` valid; `login github` succeeded; `publish` returned 403 | Not listed. See below |

npm, observed and not explained: `npm publish` first created a version
`0.0.0-stage` ("Temporary package placeholder for staged publishing"), with
`latest` on it, and reported that the package was being processed. About 80
seconds later `0.1.0-preview.5` appeared and both dist-tags moved to it. The
placeholder stays in the version list. A first attempt with a one-time code
failed with `EOTP` and published nothing.

### MCP Registry Failure

The registry refused `io.github.eugeneabramovsky/semidx`: the account may
publish `io.github.EugeneAbramovsky/*`, and the namespace comparison is
case-sensitive. The Preconditions check above assumed a case-insensitive
namespace. The published npm package declares the lowercase name as
`mcpName`, and npm versions are immutable, so preview.5 cannot be listed
without a new version.

Operator decision: no registry listing for preview.5. `scripts/package-release.sh`
now writes `io.github.EugeneAbramovsky/semidx` to `mcpName` and `server.json`,
and the listing is published with the next preview. The release notes and
the plan's distribution table state this.

### Claude Code Through The Public Homebrew Install

Claude Code 2.1.332 with model `claude-opus-5-5`, `claude -p` on the host,
connected to `/opt/homebrew/bin/semidx-mcp` from `brew install
eugeneabramovsky/tap/semidx`, with the same registration command as Stage 2
from a copy of `fixtures/call_path/units`. Broken versions of `middle.zig`
(`fixtures/call_path/edits/middle_without_call.zig`) and of `detour.zig`
(with `stroll` emptied) were copied in by the client and then replaced by the
originals.

| Round | Revision | `begin` / `arrive` ids | `semidx_call_path` |
| --- | --- | --- | --- |
| Original | 6 | 10 / 7 | `found`, `start.zig:9` → `middle.zig:4`, both `fact` and `current` |
| Chain broken | 11, 2 units changed, entity ids preserved | 10 / 7 | `no_path` after 3 inspected candidates |
| Restored | 16, source state id of revision 6 | 10 / 7 | `found`, same steps and call sites |

Cost USD 0.54, no permission denials. The registration was removed
afterwards.

## Stage 4 — Put The Verified Quick Start At The Top Of README, 2026-12-06

Status: complete.

README now opens with **Follow the call path before you change the code.**, a
one-sentence description of the local graph, and the two commands Stage 3
verified from the public tap: `brew install eugeneabramovsky/tap/semidx` and
the `claude mcp add` registration, run from the repository root. A short
prompt asks the agent to trace the calls between two definitions with the
file and line of each step. npm and the release archive follow as other
install routes, and other platforms point at the build from source.

The Dubbo example could not be linked as the plan's links do:
`scripts/check-readme-stewardship.sh` refuses `docs/reports/` and `Plan NNN`
in README. README shows the three steps of the Plan 034 Stage 0 Java replay
(`SingleRouterChain.java` lines 150, 158 and 289) and links to the
[Call Paths](../mcp/local_preview.md#call-paths) section of the MCP
reference, which now names that path and links to its evidence. README says
the result came from `semidx_call_path`, not from a client session.

Rest of README: the seven-language table stays after the quick start with
its scores and links to the capability matrix. "Current Preview" names the
prebuilt platform and the preview.5 release notes. The former source "Quick
Start" is now "Build From Source", and the MCP client section starts from the
installed `semidx-mcp`. The README makes no performance claim.

Checks: `./scripts/check-readme-stewardship.sh --text README README.md`
passed; every relative README link resolves to a file, and the
`#build-from-source` anchor matches its heading.

## Closure, 2026-12-06

Decision: **Plan 037 is complete.** The operator asked for closure after
Stage 4 was pushed and merged into `main` (`24ee73b`).

| Acceptance criterion | Evidence |
| --- | --- |
| One version and binary across the public install paths | Stage 3: the GitHub archive, the npm package and the Homebrew install each give `semidx-mcp` `ce039061…e4e55a` reporting `0.1.0-preview.5`, built from `3a29aef`, the tagged commit |
| A verified two-command install and connect experience | Stage 3: `brew install eugeneabramovsky/tap/semidx` from the public tap and the `claude mcp add` command from the quick start; Stage 4 put exactly these commands at the top of README |
| A working example from the installed package | Stage 3: Claude Code through the Homebrew-installed binary found the two-hop path, lost it after the chain was broken, and found it again after the restore |

Not delivered: the MCP Registry listing. It failed on the namespace case and
is deferred by operator decision to the next preview, tracked as
[Follow-up 031](../followups/031_mcp_registry_listing_namespace_case.md).

Documents updated for the shipped platform and installation options:

- [MCP reference](../mcp/local_preview.md): a new Install section with the
  three channels, the version check, the platform refusal and the
  Gatekeeper limit; Build now reads as the source alternative; Configure A
  Local Client leads with the Claude Code command for an installed binary.
- [Release notes](../releases/v0.1.0-preview.5.md): updated in Stage 3 with
  the published channels, the registry deferral and the public checks.
- `MEMORY.md`: the published preview, the closed plan and Follow-up 031.
- [Roadmap](../design/001_project_roadmap.md): the current preview is
  preview.5 with its prebuilt binary, in Current Position and the M5 row.
- [BACKLOG](../BACKLOG.md): the Plan 037 entry states what it delivered and
  links Follow-up 031.

Drift control: `SPEC.md` still says packaging, distribution and product
versioning remain to specify; that stays true, because this release ships
under the plan without a specified packaging requirement, so it is left
unchanged. The constitution, ADRs, `CORE.md`, `CONFORMANCE.md`, `GLOSSARY.md`
and the capability matrix are unaffected: the release adds no coverage,
contract, core kind, or durable term, and `semantic_contract_version` stays
`null`. Observed and left to the operator: item 2 of the BACKLOG's "After
Plan 037" order asks to expose the Kotlin and Clojure closed roots in full
MCP health, which `46c839a` already did for their state.

Review: Stages 1 and 2 had an independent review. Stages 3 and 4 and this
closure were not independently reviewed.

Checks: `./scripts/check-plan-status.sh`, `./scripts/check-register-status.sh`
and `./scripts/check-readme-stewardship.sh --all` with the closure changes.
