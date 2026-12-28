// Qualification session for a packaged semidx-mcp (Plan 040 Stage 3, Plan 041 Stage 4).
// Usage: node session.mjs <command or binary> <fixture root>
// Creates the TypeScript and Zig fixture under <fixture root>, traces one
// cross-file path in each language, breaks both chains, syncs, restores them,
// syncs again, and checks that stdout carries only protocol messages.
import { spawn } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [bin, root] = process.argv.slice(2);
if (!bin || !root) {
  console.error("usage: node session.mjs <semidx-mcp command> <fixture root>");
  process.exit(2);
}

mkdirSync(join(root, "lib"), { recursive: true });
const files = {
  "start.ts": 'import { relay } from "./lib/middle";\nexport function begin() {\n  return relay();\n}\n',
  "lib/middle.ts": 'import { arrive } from "./finish";\nexport function relay() {\n  return arrive();\n}\n',
  "lib/finish.ts": "export function arrive() { return 1; }\n",
  "start.zig": 'const srv = @import("lib/server.zig");\npub fn beginZ(s: *srv.Server) void {\n    s.handle();\n}\n',
  "lib/server.zig":
    "pub const Server = struct {\n    pub fn handle(self: *Server) void {\n        self.respond();\n    }\n    pub fn respond(self: *Server) void {\n        _ = self;\n    }\n};\n",
};
for (const [p, text] of Object.entries(files)) writeFileSync(join(root, p), text);

const meta = {
  "io.modelcontextprotocol/protocolVersion": "2026-07-28",
  "io.modelcontextprotocol/clientCapabilities": {},
};
const child = spawn(bin, ["--root", root], { stdio: ["pipe", "pipe", "pipe"] });
let stderr = "";
child.stderr.on("data", (d) => (stderr += d));
const exited = new Promise((resolve) => child.on("exit", (code, signal) => resolve(signal ?? code)));

let buffer = "";
let lines = 0;
let nonProtocol = 0;
const waiting = [];
child.stdout.on("data", (d) => {
  buffer += d;
  for (let i = buffer.indexOf("\n"); i >= 0; i = buffer.indexOf("\n")) {
    const line = buffer.slice(0, i);
    buffer = buffer.slice(i + 1);
    lines++;
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      nonProtocol++;
      continue;
    }
    if (message.jsonrpc !== "2.0") nonProtocol++;
    waiting.shift()?.(message);
  }
});

let id = 0;
async function call(name, args = {}) {
  const reply = new Promise((resolve) => waiting.push(resolve));
  child.stdin.write(
    JSON.stringify({ jsonrpc: "2.0", id: ++id, method: "tools/call", params: { _meta: meta, name, arguments: args } }) + "\n",
  );
  const message = await reply;
  if (message.error || message.result?.isError) throw new Error(`${name}: ${JSON.stringify(message).slice(0, 400)}`);
  return message.result.structuredContent;
}

async function definition(name, path) {
  const found = await call("semidx_find_definitions", { name, path });
  return [found.definitions[0].id, found.snapshot.token];
}

async function trace(from, to) {
  const [start, token] = await definition(...from);
  const [end] = await definition(...to);
  const result = await call("semidx_call_path", { from_entity_id: start, to_entity_id: end, snapshot_token: token });
  const steps = (result.path?.steps ?? []).map((s) => `${s.call_site.path}:${s.call_site.range.start_line}`);
  return `${result.outcome} ${steps.join(" > ")}`.trim();
}

async function both(label) {
  const ts = await trace(["begin", "start.ts"], ["arrive", "lib/finish.ts"]);
  const zig = await trace(["beginZ", "start.zig"], ["respond", "lib/server.zig"]);
  console.log(`${label} | ts ${ts} | zig ${zig}`);
}

const health = await call("semidx_health", { detail: "full" });
console.log(
  health.product_version,
  health.languages.map((l) => `${l.language}:${l.parser.available}`).join(" "),
);
console.log("updates", JSON.stringify(health.updates));
await both("original");
const middle = join(root, "lib/middle.ts");
const server = join(root, "lib/server.zig");
const middleText = readFileSync(middle, "utf8");
const serverText = readFileSync(server, "utf8");
writeFileSync(middle, middleText.replace("return arrive();", "return 0;"));
writeFileSync(server, serverText.replace("self.respond();", "_ = self;"));
await call("semidx_sync");
await both("broken");
writeFileSync(middle, middleText);
writeFileSync(server, serverText);
await call("semidx_sync");
await both("restored");
child.stdin.end();
console.log("exit", await exited, "stdout lines", lines, "non-protocol", nonProtocol, "trailing bytes", buffer.length);
if (stderr.trim()) console.log("stderr:", stderr.trim().slice(0, 400));
