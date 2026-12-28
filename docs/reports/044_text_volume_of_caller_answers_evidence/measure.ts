// How many characters an agent receives for "who calls this method" from a text
// search and from semidx_references, on a sample of the methods of a Java tree.
//
//   bun measure.ts <semidx-mcp> <root> <methods per group> <group 0..3>
//
// A group is the number of files that define the name. The sample is fixed: the
// methods of the main source trees, ordered by a hash of path and name.
const [server, root, sampleText, groupText] = process.argv.slice(2);
if (!server || !root || !sampleText || !groupText) throw new Error("usage: bun measure.ts <semidx-mcp> <root> <methods per group> <group 0..3>");
const groups: { label: string; fits: (files: number) => boolean }[] = [
  { label: "1 file", fits: (n) => n === 1 },
  { label: "2 to 5 files", fits: (n) => n > 1 && n <= 5 },
  { label: "6 to 20 files", fits: (n) => n > 5 && n <= 20 },
  { label: "more than 20 files", fits: (n) => n > 20 },
];
const group = groups[Number(groupText)];
if (!group) throw new Error(`no group ${groupText}`);

const child = Bun.spawn([server, "--root", root], { stdin: "pipe", stdout: "pipe", stderr: "ignore" });
const reader = child.stdout.getReader();
const decoder = new TextDecoder();
let buffer = "";
let lastId = 0;

// One request at a time: the answers share one stream.
async function request(method: string, params: unknown): Promise<any> {
  lastId += 1;
  child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: lastId, method, params }) + "\n");
  await child.stdin.flush();
  for (;;) {
    const end = buffer.indexOf("\n");
    if (end < 0) {
      const { value, done } = await reader.read();
      if (done) throw new Error("the server closed its output");
      buffer += decoder.decode(value, { stream: true });
      continue;
    }
    const message = JSON.parse(buffer.slice(0, end));
    buffer = buffer.slice(end + 1);
    if (message.id === lastId) return message;
  }
}

/** The text an MCP client hands to its agent. */
async function tool(name: string, args: object): Promise<string> {
  const { result, error } = await request("tools/call", { name, arguments: args });
  if (error || result.isError) throw new Error(JSON.stringify(error ?? result).slice(0, 400));
  return result.content[0].text;
}

async function textSearch(name: string): Promise<string> {
  const search = Bun.spawn(["rg", "-n", "--no-heading", "-F", `${name}(`, "-g", "*.java", "."], { cwd: root, stdin: "ignore", stdout: "pipe" });
  return (await new Response(search.stdout).text()).replace(/^\.\//gm, "");
}

const median = (values: number[]) => [...values].sort((a, b) => a - b)[Math.floor((values.length - 1) / 2)]!;

await request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "volume", version: "1" } });
child.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n');
await tool("semidx_sync", {});

const filesOf = new Map<string, Set<string>>();
let cursor: string | undefined;
do {
  const page = JSON.parse(await tool("semidx_find_definitions", { language: "java", role: "method", limit: 500, max_response_bytes: 2_000_000, ...(cursor ? { cursor } : {}) }));
  for (const { name, evidence } of page.definitions) filesOf.set(name, (filesOf.get(name) ?? new Set()).add(evidence.unit.path));
  cursor = page.next_cursor;
} while (cursor);

const order = (item: { name: string; path: string }) => Bun.hash(`${item.path}#${item.name}`);
const methods = [...filesOf]
  .flatMap(([name, paths]) => [...paths].filter((path) => path.includes("src/main/java/")).map((path) => ({ name, path, files: paths.size })))
  .sort((a, b) => (order(a) < order(b) ? -1 : 1));
const candidates = methods.filter((method) => group.fits(method.files));

const text: number[] = [];
const lines: number[] = [];
const usual: number[] = [];
const whole: number[] = [];
let shorter = 0;
let cut = 0;
for (const { name, path } of candidates.slice(0, Number(sampleText))) {
  const found = textSearch(name);
  const short = await tool("semidx_references", { name, path });
  const full = await tool("semidx_references", { name, path, limit: 500, mention_limit: 500, max_response_bytes: 2_000_000 });
  const { length } = await found;
  text.push(length);
  lines.push((await found).split("\n").length - 1);
  usual.push(short.length);
  whole.push(full.length);
  if (full.length < length) shorter += 1;
  if (JSON.parse(short).narrowing_hints?.length) cut += 1;
}
child.kill();
console.log(JSON.stringify({
  files_defining_the_name: group.label, methods: candidates.length, all_methods: methods.length, asked: text.length,
  text_search_lines: median(lines), text_search_characters: median(text), semidx_characters: median(whole),
  semidx_characters_default_limits: median(usual), semidx_shorter: shorter, cut_by_default_limits: cut,
}));
