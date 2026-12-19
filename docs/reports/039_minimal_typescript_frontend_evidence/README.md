# Plan 039 Stage 0 Evidence: TypeScript Compiler, Runtime, And Grammar Probes

Oracle probes and pinned CST shapes for
[the Plan 039 progress log](../039_minimal_typescript_frontend_progress.md#stage-0-freeze-grammar-pin-oracle-probes-and-real-replay-cards)
and [ADR 032](../../adr/032_add_minimal_typescript_frontend.md).

Probe sources stay in Markdown so they are not ingested into `semidx`'s own
repository index once `.ts` and `.tsx` discovery is enabled in Stage 1.

## Procedure

Toolchains verified locally on macOS arm64 on 2026-12-19 against `semidx`
baseline `904984a`:

- TypeScript compiler: `tsc 5.9.3` (`--noEmit --strict --target es2022 --lib es2022`)
- Runtime: `Bun 1.3.11`
- Parser CLI and grammar: `tree-sitter 0.26.3` over
  `tree-sitter/tree-sitter-typescript` tag `v0.23.2`, commit
  `f975a621f4e7f532fe322e13c4f79495e0a7b2e7` (`LANGUAGE_VERSION 14` in both
  `typescript/src/parser.c` and `tsx/src/parser.c`; `LICENSE`,
  `common/scanner.h`, and both `parser.c`/`scanner.c` pairs verified present)

1. Materialize all shared modules (`provider.ts`, `sub/index.ts`, `dup.ts`,
   `dup/index.ts`, `sib.ts`, `sib.js`) and probe files (`p01`–`p10`, `n01`–`n09`)
   into one isolated scratch directory.
2. Check each probe with `tsc 5.9.3` (`--module esnext --moduleResolution bundler`,
   plus `--module nodenext --moduleResolution nodenext` for `.js` specifier
   probes `p05`/`n08`, `--allowImportingTsExtensions` for `.ts` specifier probe
   `p06`, and `--jsx preserve` for `.tsx` probes) and execute runtime assertions
   with `bun 1.3.11`.
3. Parse syntax probes through `tree-sitter parse --cst` against both
   `typescript/` and `tsx/`.

## Results

| Probe | Question | `tsc 5.9.3` | `Bun 1.3.11` | Rule confirmed |
| --- | --- | --- | --- | --- |
| `p01_same_file_callables.ts` | Bare calls to top-level `function`, `const` arrow, and `const` function expression (including inside nested `.map(v => ...)` callback) | `exit 0` | `exit 0` (`61`) | ADR 032 Definitions & Rule 1 |
| `p02_dual_space_homonym.ts` | `interface helper` + `function helper` and `type aliasFn` + `const aliasFn` in one unit | `exit 0` | `exit 0` (`1`) | ADR 032 Rule 1.3 & Rule 3.2 (separate value and type spaces) |
| `p03_overload_signatures.ts` | Two bodyless `function parseVal(...)` overload signatures above one implementation | `exit 0` | `exit 0` (`104`, `207`) | ADR 032 Definitions (`function_signature` merges into `function_declaration`) |
| `p04_relative_extensionless.ts` | `import { add, sub as minus } from "./provider"` alongside local `function sub` | `exit 0` | `exit 0` (`311`) | ADR 032 Rule 2.3 (extensionless relative named + aliased import) |
| `p05_relative_js_specifier.ts` | `import { add } from "./provider.js"` resolving to `provider.ts` when no `provider.js` exists | `exit 0` (`nodenext`) | `exit 0` (`107`) | ADR 032 Rule 2.2 (ESM `.js` -> `.ts`) |
| `p06_relative_ts_specifier.ts` | `import { add } from "./provider.ts"` | `exit 0` (`allowImportingTsExtensions`) | `exit 0` (`130`) | ADR 032 Rule 2.1 (explicit `.ts` extension) |
| `p07_relative_namespace_and_index.ts` | `import * as ns from "./provider"` (`ns.add`, `ns.sub`) and `import { boot } from "./sub"` -> `sub/index.ts` | `exit 0` | `exit 0` (`1082`) | ADR 032 Rule 2.3 (`index.ts` directory resolution & namespace calls) |
| `p08_type_references_and_import_type.ts` | `import type { Item }` and inline `import { type Entry, add }` in `interface extends`, `class implements`, and method signature | `exit 0` | `exit 0` (`102`, `"ok"`) | ADR 032 Rule 3 (type-space `REFERENCES`) |
| `p09_tsx_component.tsx` | `.tsx` `interface Props`, `function formatLabel`, and `const Badge` arrow component | `exit 0` (`--jsx preserve`) | `exit 0` (`"HI"`) | ADR 032 `.tsx` unit coverage |
| `p10_ts_generic_arrow.ts` & `angle.ts` | `<T>(x: T): T => x` and `<number>x` in `.ts` vs `.tsx` | `.ts`: `exit 0`; `.tsx`: `TS17008: JSX element 'T' has no corresponding closing tag` | `exit 0` in `.ts` | Dual grammar selection: `Grammar.typescript` parses `<number>x` cleanly; `Grammar.tsx` fails (`ERROR`, exit 1) |
| `n01_param_and_destructured_shadowing.ts` | Plain parameter `helper` and destructured `{ helper }` shadow top-level `function helper` | `exit 0` | `exit 0` (calls parameter, not top-level `helper`) | ADR 032 Rule 1.1 (parameter and destructuring bindings withhold bare call) |
| `n02_let_reassignment.ts` | `let mutableFn = ...; mutableFn = ...;` | `exit 0` | `exit 0` (`51`, calls rebound target) | ADR 032 Rule 1.4 (`let`/`var` callables stay unresolved) |
| `n03_class_without_new.ts` | Calling `Greeter()` without `new` | `exit 2` (`TS2348: Value of type 'typeof Greeter' is not callable`) | `exit 1` (`TypeError: Cannot call a class constructor Greeter without \|new\|`) | ADR 032 Rule 1.4 (`class` is not a bare-call target) |
| `n04_type_import_called_as_value.ts` | `import type { add } from "./provider"; add(1, 2)` | `exit 2` (`TS1361: 'add' cannot be used as a value because it was imported using 'import type'`) | `exit 1` (`ReferenceError: add is not defined` when invoked) | ADR 032 Rule 1.3 & Rule 2 (`import type` excluded from value space) |
| `n05_unexported_provider_fn.ts` | `import { secret } from "./provider"` where `secret` is not exported | `exit 2` (`TS2459: declares 'secret' locally, but it is not exported`) | `exit 1` (`SyntaxError: Export named 'secret' not found`) | ADR 032 Rule 2 (`typescript.exported = named` required) |
| `n06_type_param_shadows_type.ts` | `function wrap<Item>(value: Item): Item` alongside top-level `interface Item` | `exit 0` | `exit 0` (`123`, not `interface Item`) | ADR 032 Rule 3.1 (`type_parameters` shadow module type names) |
| `n07_competing_file_and_index.ts` | `./dup` when both `dup.ts` and `dup/index.ts` exist | `exit 0` (selects `dup.ts` under bundler/node) | `exit 0` (`picked=from_file`) | ADR 032 Rule 2.3 keeps multi-candidate extensionless paths `unresolved` (`ambiguous_relative_module`) because no `tsconfig.json` resolution mode is read |
| `n08_js_sibling_shadowing.ts` | `import { who } from "./sib.js"` when both `sib.ts` and `sib.js` exist | `exit 0` (without `allowJs`, checks `sib.ts`) | `exit 0` (`winner=js_sibling`, executes `sib.js`!) | ADR 032 Rule 4 sibling guard (`shadowed_by_unindexed_sibling`) prevents a false fact to `sib.ts` |
| `n09_named_fn_expr_inner_name.ts` | `const holder = function innerName(x) { ... innerName(x - 1) ... }` with outer `function innerName` | `exit 0` | `exit 0` (`holder(2) === 3`, outer `innerName(2) === 502`) | ADR 032 Rule 1.1 includes a `function_expression`'s own inner `name` in local bindings |

## Pinned Grammar CST Shapes (`v0.23.2`, `f975a621f4e7f532fe322e13c4f79495e0a7b2e7`, ABI 14)

Verified with `tree-sitter parse --cst` against `typescript/` and `tsx/`:

| Source form | CST node & key fields / tokens |
| --- | --- |
| Root | `program` |
| `import { a, b as c } from "./x"` | `import_statement` -> `import_clause` -> `named_imports` -> `import_specifier(name: identifier, ["as", alias: identifier])`, `source: string(string_fragment)` |
| `import type { T } from "./x"` | `import_statement` with anonymous `"type"` child before `import_clause` |
| `import { type T, f } from "./x"` | `import_specifier` with leading anonymous `"type"` child on `T` only |
| `import * as ns from "./x"` | `import_statement` -> `import_clause` -> `namespace_import("*", "as", identifier)`, `source: string` |
| `export <decl>` / `export default <decl>` | `export_statement` with optional anonymous `"default"` token and `declaration:` child |
| `export { a, b as c }` | `export_statement` -> `export_clause` -> `export_specifier(name: identifier, [alias: identifier])`; `from` `source: string` present when it is a re-export |
| `export * from "./x"` | `export_statement` with anonymous `"*"` and `source: string` |
| Overload signature `function f(x: string): number;` | `function_signature(name: identifier, parameters: formal_parameters, return_type: type_annotation)` — distinct node kind from `function_declaration` |
| Function / generator | `function_declaration` / `generator_function_declaration` (`["async"]`, `name: identifier`, `[type_parameters]`, `parameters: formal_parameters`, `[return_type: type_annotation]`, `body: statement_block`) |
| `const f = (x: T): R => ...` | `lexical_declaration("const", variable_declarator(name: identifier, value: arrow_function([type_parameters], parameters, [return_type], body)))` (`let`/`var` use `lexical_declaration("let", ...)` or `variable_declaration("var", ...)`) |
| `const f = function g(x: T) { ... }` | `variable_declarator(name: identifier, value: function_expression([name: identifier], parameters, [return_type], body: statement_block))` |
| Class / abstract class | `class_declaration` / `abstract_class_declaration` (`name: type_identifier`, `[type_parameters]`, `[class_heritage(extends_clause, implements_clause)]`, `body: class_body`) |
| Class members | `method_definition` (`["static"]`, `["async"]`, `["*"]`, `["get"\|"set"]`, `name: property_identifier \| private_property_identifier \| computed_property_name`, `parameters`, `[return_type]`, `body`); abstract bodyless methods parse as `abstract_method_signature` |
| Interface / type alias / enum | `interface_declaration(name: type_identifier, [type_parameters], [extends_type_clause], body: interface_body)`, `type_alias_declaration(name: type_identifier, [type_parameters], value: <type>)`, `enum_declaration(name: identifier, body: enum_body)` |
| Calls | `call_expression(function: identifier \| member_expression(object: identifier, ".", property: property_identifier) \| ..., arguments: arguments)` |
| Angle-bracket cast `<number>x` | `type_assertion` in `Grammar.typescript`; `ERROR` (unclosed JSX tag) in `Grammar.tsx` |

## Probe Sources

```ts
// provider.ts
export interface Item { id: number; }
export type Entry = { tag: string };
export function add(a: number, b: number): number { return a + b + 100; }
export const sub = (a: number, b: number): number => a - b + 200;
function secret(a: number): number { return a + 999; }
export function keepSecret(a: number): number { return secret(a); }

// sub/index.ts
export function boot(): number { return 777; }

// dup.ts & dup/index.ts
export function pick(): string { return "from_file"; } // dup.ts
export function pick(): string { return "from_dir_index"; } // dup/index.ts

// sib.ts & sib.js
export function who(): string { return "ts_unit"; } // sib.ts
export function who() { return "js_sibling"; } // sib.js
```

```ts
// p01_same_file_callables.ts
function topFn(x: number): number { return x + 10; }
const arrowFn = (x: number): number => x + 20;
const exprFn = function innerName(x: number): number { return topFn(x) + 30; };
export function runP01(): number {
  const viaNested = [1].map(v => arrowFn(v))[0]!;
  return exprFn(viaNested);
}

// p02_dual_space_homonym.ts
export interface helper { tag: string; }
export type aliasFn = { count: number };
function helper(x: number): helper { return { tag: String(x + 5) }; }
const aliasFn = (h: helper): aliasFn => ({ count: h.tag.length });
export function runP02(): number { return aliasFn(helper(4)).count; }

// p03_overload_signatures.ts
export function parseVal(x: string): number;
export function parseVal(x: number): number;
export function parseVal(x: string | number): number {
  return typeof x === "string" ? x.length + 100 : x + 200;
}

// p04_relative_extensionless.ts
import { add, sub as minus } from "./provider";
function sub(a: number, b: number): number { return a * b; }
export function runP04(): number { return add(1, 2) + minus(5, 3) + sub(2, 3); }

// p05_relative_js_specifier.ts
import { add } from "./provider.js";
export function runP05(): number { return add(3, 4); }

// p06_relative_ts_specifier.ts
import { add } from "./provider.ts";
export function runP06(): number { return add(10, 20); }

// p07_relative_namespace_and_index.ts
import * as ns from "./provider";
import { boot } from "./sub";
export function runP07(): number { return ns.add(1, 1) + ns.sub(4, 1) + boot(); }

// p08_type_references_and_import_type.ts
import type { Item } from "./provider";
import { type Entry, add } from "./provider";
export interface LocalItem extends Item { extra: Entry; }
export class Box implements Item {
  id = 1;
  compute(e: Entry): LocalItem { return { id: add(this.id, 1), extra: e }; }
}

// p09_tsx_component.tsx
export interface Props { label: string; }
export function formatLabel(p: Props): string { return p.label.toUpperCase(); }
export const Badge = (p: Props) => formatLabel(p);

// p10_ts_generic_arrow.ts
export const id = <T>(x: T): T => x;

// n01..n09
// n01: plain param `helper` and destructured `{ helper }` shadow outer `function helper`
// n02: `let mutableFn = ...; mutableFn = ...` rebinds at runtime
// n03: `Greeter()` without `new` -> TS2348 / TypeError
// n04: `import type { add }` called as `add(1, 2)` -> TS1361 / ReferenceError
// n05: `import { secret }` for non-exported `secret` -> TS2459 / SyntaxError
// n06: `function wrap<Item>(value: Item): Item` shadows top-level `interface Item`
// n07: `./dup` with both `dup.ts` and `dup/index.ts` present
// n08: `./sib.js` with both `sib.ts` and `sib.js` present (`tsc` checks `sib.ts`, `bun` loads `sib.js`)
// n09: `const holder = function innerName(x) { return x <= 0 ? 1 : innerName(x - 1) + 1; }` binds `innerName` locally
```
