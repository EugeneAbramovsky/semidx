# Plan 038 Stage 0 Evidence: Zig Compiler Probes

Compiler probes for
[the Plan 038 progress log](../038_zig_container_and_typed_receiver_calls_progress.md#stage-0-freeze-the-cases-and-approve-the-rules).
That log and [ADR 031](../../adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
own the interpretation; this file holds the inputs and the observed results.

The sources are kept here as Markdown rather than as `.zig` files so that they
do not become source units of this repository's own index.

## Procedure

Toolchain: Zig 0.17.1, the version in [`.zigversion`](../../../.zigversion),
on macOS arm64, run on 2026-12-06 against baseline `f8b63fd`.

1. Write every source below to one empty directory under the file name in its
   heading. `provider.zig` and `provider2.zig` are imported by the others.
2. In that directory run `zig test <file>` for each `p*.zig` and `n*.zig` file.
3. A probe that compiles runs its tests, which assert the value only the
   intended target returns, so the selected declaration is observable. A probe
   that does not compile is recorded by its first `error:` line.

Zig analyzes a function body only when it is referenced. Every probe therefore
reaches the call under test from a `test` block, except `n17`, which shows that
an unreferenced body is not checked.

## Results

| Probe | Question | Result on Zig 0.17.1 |
| --- | --- | --- |
| `p01_same_file_namespace.zig` | Same-file `S.f()` to a private member, with a top-level `f` decoy | `compiles; All 1 tests passed.` |
| `p02_imported_namespace.zig` | `alias.S.f()` to a `pub fn` of a `pub const` struct, with a provider top-level `f` decoy | `compiles; All 1 tests passed.` |
| `p03_receiver_matrix.zig` | Value, `*T` and `*const T` parameters against `T`, `*T` and `*const T` receiver slots; `self.f()`; `S.f(x)` | `compiles; All 1 tests passed.` |
| `p04_imported_receiver.zig` | Receivers typed `alias.T`, `*alias.T`, `*const alias.T` | `compiles; All 1 tests passed.` |
| `p05_callable_field.zig` | `x.f()` on a function-valued field, with a top-level `f` decoy | `compiles; All 1 tests passed.` |
| `p06_self_alias_and_anytype.zig` | Receiver slots written `*const Self` (`@This()` alias) and `anytype` | `compiles; All 1 tests passed.` |
| `p07_inner_decl_same_name.zig` | A container declaration with the name of a top-level container, used inside it | `error: ambiguous reference` |
| `p08_field_same_name.zig` | A field with the name of a top-level container, and `S.f()` inside that field's struct | `compiles; All 1 tests passed.` (the top-level `S.f`) |
| `p09_inner_only.zig` | `S.f()` where only the enclosing container declares `S` | `compiles; All 1 tests passed.` (the nested `T.S.f`) |
| `p10_parameter_named_like_field.zig` | A receiver parameter named like a field of the enclosing container | `compiles; All 1 tests passed.` |
| `n01_imported_private_member.zig` | `alias.S.hidden()` to a non-`pub` member | `error: 'hidden' is not marked 'pub'` |
| `n02_imported_private_container.zig` | `alias.Hidden.f()` through a non-`pub` container | `error: 'Hidden' is not marked 'pub'` |
| `n03_local_shadows_container.zig` | A local constant with a top-level container's name | `error: local constant shadows declaration of 'S'` |
| `n04_parameter_shadows_container.zig` | A parameter with a top-level container's name | `error: function parameter shadows declaration of 'S'` |
| `n05_field_and_decl_same_name.zig` | A field and a `fn` with the same name in one struct | `error: duplicate struct member name 'f'` |
| `n06_value_receiver_to_mutable_slot.zig` | Value parameter to a `*T` receiver slot | `error: expected type '*T', found '*const T'` |
| `n07_const_pointer_to_mutable_slot.zig` | `*const T` parameter to a `*T` receiver slot | `error: expected type '*T', found '*const T'` |
| `n08_extra_argument.zig` | Receiver call with one argument too many | `error: member function expected 0 argument(s), found 1` |
| `n09_namespace_missing_receiver.zig` | `S.f()` omitting the explicit receiver argument | `error: expected 1 argument(s), found 0` |
| `n10_first_parameter_not_receiver.zig` | Receiver call to a member whose first parameter is not the receiver type | `error: no field or member function named 'f' in 'n10_first_parameter_not_receiver.S'` |
| `n11_optional_pointer_receiver.zig` | Receiver typed `?*const T` | `error: no field or member function named 'byConst' in '?*const n11_optional_pointer_receiver.S'` |
| `n12_double_pointer_receiver.zig` | Receiver typed `*const *const T` | `error: no field or member function named 'byConst' in '*const n12_double_pointer_receiver.S'` |
| `n13_imported_private_method_via_receiver.zig` | Imported receiver calling a non-`pub` method | `error: 'hidden' is not marked 'pub'` |
| `n14_decl_alias_member.zig` | `x.f()` where `f` is `const f = other;` inside the struct | `compiles; All 1 tests passed.` |
| `n15_local_shadows_receiver.zig` | A local constant with the receiver parameter's name | `error: local constant 'x' shadows function parameter from outer scope` |
| `n16_capture_shadows_receiver.zig` | A capture with the receiver parameter's name | `error: capture 'x' shadows function parameter from outer scope` |
| `n17_unreferenced_body_not_analyzed.zig` | A call to a non-`pub` imported member in an unreferenced function | `compiles; All 1 tests passed.` |
| `n18_usingnamespace.zig` | `usingnamespace` inside a struct | `error: expected ',' after field` |

## Pinned Grammar Shapes

`tree-sitter parse --cst` with the pinned grammar checkout
(`.tree-sitter-grammars/tree-sitter-zig` at `6479aa1`) gives these parameter
`type:` shapes. Anonymous tokens are quoted.

| Written type | Parsed shape |
| --- | --- |
| `S` | `identifier` |
| `*S` | `pointer_type("*", identifier)` |
| `*const S` | `pointer_type("*", "const", identifier)` |
| `p.S` | `field_expression(object: identifier p, member: identifier S)` |
| `*p.S` | `field_expression(object: pointer_type("*", identifier p), member: identifier S)` |
| `*const p.S` | `field_expression(object: pointer_type("*", "const", identifier p), member: identifier S)` |
| `*volatile S`, `*align(4) S`, `*allowzero S` | `pointer_type` with the extra anonymous tokens and, for `align`, an `integer` |
| `[*]S` | `pointer_type("[", "*", "]", identifier)` |
| `[]S` | `slice_type` |
| `?*S` | `nullable_type(pointer_type(...))` |
| `*const *const S` | `pointer_type("*", "const", pointer_type(...))` |
| `anytype` | `builtin_type("anytype")` |
| `noalias x: *S` | does not parse: the parameter becomes a `range_expression` with a `MISSING ".."` node |
| `comptime c: S` | `parameter` with an anonymous `comptime` token before `name:` |

Zig's own grammar reads `*p.S` as a pointer to `p.S`; a pointer type has no
field to access without parentheses. The pinned grammar binds `*` to `p`
first, so the `*p.S` and `*const p.S` rows are read as pointer types over the
qualified name. A call `p.S.f(x)` parses as
`field_expression(object: field_expression(p, S), member: f)` and `self.f(x)`
as `field_expression(object: identifier self, member: f)`.

## Sources

### `provider.zig`

```zig
pub const S = struct {
    v: u32,
    pub fn f(x: u32) u32 {
        return x + 100;
    }
    fn hidden(x: u32) u32 {
        return x + 200;
    }
    pub fn byValue(self: S) u32 {
        return self.v + 1000;
    }
    pub fn byPtr(self: *S) u32 {
        return self.v + 2000;
    }
    pub fn byConst(self: *const S) u32 {
        return self.v + 3000;
    }
};
const Hidden = struct {
    pub fn f(x: u32) u32 {
        return x + 300;
    }
};
pub fn f(x: u32) u32 {
    return x + 400;
}
```

### `provider2.zig`

```zig
pub const S = struct { v: u32, fn hidden(self: S) u32 { return self.v; } };
```

### `p01_same_file_namespace.zig`

```zig
const std = @import("std");
const S = struct {
    fn f(x: u32) u32 {
        return x + 10;
    }
};
fn f(x: u32) u32 {
    return x + 20;
}
test "private member of a same-file container, top-level decoy of the same name" {
    try std.testing.expectEqual(@as(u32, 11), S.f(1));
    try std.testing.expectEqual(@as(u32, 21), f(1));
}
```

### `p02_imported_namespace.zig`

```zig
const std = @import("std");
const provider = @import("provider.zig");
test "alias.Container.f selects the member, not the provider's top-level f" {
    try std.testing.expectEqual(@as(u32, 101), provider.S.f(1));
    try std.testing.expectEqual(@as(u32, 401), provider.f(1));
}
```

### `p03_receiver_matrix.zig`

```zig
const std = @import("std");
const S = struct {
    v: u32,
    fn byValue(self: S) u32 {
        return self.v + 1000;
    }
    fn byPtr(self: *S) u32 {
        return self.v + 2000;
    }
    fn byConst(self: *const S) u32 {
        return self.v + 3000;
    }
    fn viaSelf(self: *S) u32 {
        return self.byConst() + self.byValue();
    }
};
fn value(x: S) !void {
    try std.testing.expectEqual(@as(u32, 1001), x.byValue());
    try std.testing.expectEqual(@as(u32, 3001), x.byConst());
}
fn pointer(x: *S) !void {
    try std.testing.expectEqual(@as(u32, 1001), x.byValue());
    try std.testing.expectEqual(@as(u32, 2001), x.byPtr());
    try std.testing.expectEqual(@as(u32, 3001), x.byConst());
    try std.testing.expectEqual(@as(u32, 4002), x.viaSelf());
}
fn constPointer(x: *const S) !void {
    try std.testing.expectEqual(@as(u32, 1001), x.byValue());
    try std.testing.expectEqual(@as(u32, 3001), x.byConst());
}
fn namespaceWithReceiver(x: S) !void {
    try std.testing.expectEqual(@as(u32, 1001), S.byValue(x));
}
test "compatible receiver slots" {
    var s: S = .{ .v = 1 };
    try value(s);
    try pointer(&s);
    try constPointer(&s);
    try namespaceWithReceiver(s);
}
```

### `p04_imported_receiver.zig`

```zig
const std = @import("std");
const provider = @import("provider.zig");
fn value(x: provider.S) !void {
    try std.testing.expectEqual(@as(u32, 1001), x.byValue());
}
fn pointer(x: *provider.S) !void {
    try std.testing.expectEqual(@as(u32, 2001), x.byPtr());
}
fn constPointer(x: *const provider.S) !void {
    try std.testing.expectEqual(@as(u32, 3001), x.byConst());
}
test "receivers typed alias.T" {
    var s: provider.S = .{ .v = 1 };
    try value(s);
    try pointer(&s);
    try constPointer(&s);
}
```

### `p05_callable_field.zig`

```zig
const std = @import("std");
fn seven() u32 {
    return 7;
}
fn f() u32 {
    return 9;
}
const S = struct {
    f: *const fn () u32,
};
fn call(x: S) u32 {
    return x.f();
}
test "x.f() on a function-valued field calls the field" {
    try std.testing.expectEqual(@as(u32, 7), call(.{ .f = &seven }));
}
```

### `p06_self_alias_and_anytype.zig`

```zig
const std = @import("std");
const S = struct {
    const Self = @This();
    v: u32,
    fn viaAlias(self: *const Self) u32 {
        return self.v + 5;
    }
    fn generic(self: anytype) u32 {
        return self.v + 6;
    }
};
fn call(x: *const S) !void {
    try std.testing.expectEqual(@as(u32, 6), x.viaAlias());
    try std.testing.expectEqual(@as(u32, 7), x.generic());
}
test "receiver slots not written as T still compile (excluded shapes)" {
    const s: S = .{ .v = 1 };
    try call(&s);
}
```

### `p07_inner_decl_same_name.zig`

```zig
const std = @import("std");
const S = struct {
    fn f() u32 {
        return 1;
    }
};
const T = struct {
    const S = struct {
        fn f() u32 {
            return 2;
        }
    };
    fn g() u32 {
        return S.f();
    }
};
test "a container declaration with an outer declaration's name" {
    try std.testing.expectEqual(@as(u32, 2), T.g());
    _ = S;
}
```

### `p08_field_same_name.zig`

```zig
const std = @import("std");
const S = struct {
    fn f() u32 {
        return 1;
    }
};
const T = struct {
    S: u32,
    fn g() u32 {
        return S.f();
    }
};
test "a field with a top-level container's name does not hide it" {
    try std.testing.expectEqual(@as(u32, 1), T.g());
}
```

### `p09_inner_only.zig`

```zig
const std = @import("std");
const T = struct {
    const S = struct {
        fn f() u32 {
            return 2;
        }
    };
    fn g() u32 {
        return S.f();
    }
};
test "an inner declaration alone is what the name means" {
    try std.testing.expectEqual(@as(u32, 2), T.g());
}
```

### `p10_parameter_named_like_field.zig`

```zig
const std = @import("std");
const S = struct {
    v: u32,
    fn get(self: S) u32 {
        return self.v;
    }
};
const T = struct {
    s: S,
    fn g(s: S) u32 {
        return s.get();
    }
};
test "a parameter named like a field of the enclosing container" {
    try std.testing.expectEqual(@as(u32, 3), T.g(.{ .v = 3 }));
}
```

### `n01_imported_private_member.zig`

```zig
const provider = @import("provider.zig");
test { _ = provider.S.hidden(1); }
```

### `n02_imported_private_container.zig`

```zig
const provider = @import("provider.zig");
test { _ = provider.Hidden.f(1); }
```

### `n03_local_shadows_container.zig`

```zig
const S = struct { fn f() u32 { return 1; } };
fn g() u32 { const S = struct { fn f() u32 { return 2; } }; return S.f(); }
test { _ = g(); }
```

### `n04_parameter_shadows_container.zig`

```zig
const S = struct { fn f() u32 { return 1; } };
fn g(S: u32) u32 { return S; }
test { _ = g(1); }
```

### `n05_field_and_decl_same_name.zig`

```zig
const S = struct { f: u32, fn f(self: S) u32 { return self.f; } };
test { const s: S = .{ .f = 1 }; _ = s.f(); }
```

### `n06_value_receiver_to_mutable_slot.zig`

```zig
const S = struct { v: u32, fn byPtr(self: *S) u32 { return self.v; } };
fn g(x: S) u32 { return x.byPtr(); }
test { _ = g(.{ .v = 1 }); }
```

### `n07_const_pointer_to_mutable_slot.zig`

```zig
const S = struct { v: u32, fn byPtr(self: *S) u32 { return self.v; } };
fn g(x: *const S) u32 { return x.byPtr(); }
test { const s: S = .{ .v = 1 }; _ = g(&s); }
```

### `n08_extra_argument.zig`

```zig
const S = struct { v: u32, fn byValue(self: S) u32 { return self.v; } };
fn g(x: S) u32 { return x.byValue(1); }
test { _ = g(.{ .v = 1 }); }
```

### `n09_namespace_missing_receiver.zig`

```zig
const S = struct { v: u32, fn byValue(self: S) u32 { return self.v; } };
fn g() u32 { return S.byValue(); }
test { _ = g(); }
```

### `n10_first_parameter_not_receiver.zig`

```zig
const S = struct { v: u32, fn f(a: u32) u32 { return a; } };
fn g(x: S) u32 { return x.f(); }
test { _ = g(.{ .v = 1 }); }
```

### `n11_optional_pointer_receiver.zig`

```zig
const S = struct { v: u32, fn byConst(self: *const S) u32 { return self.v; } };
fn g(x: ?*const S) u32 { return x.byConst(); }
test { const s: S = .{ .v = 1 }; _ = g(&s); }
```

### `n12_double_pointer_receiver.zig`

```zig
const S = struct { v: u32, fn byConst(self: *const S) u32 { return self.v; } };
fn g(x: *const *const S) u32 { return x.byConst(); }
test { const s: S = .{ .v = 1 }; const p = &s; _ = g(&p); }
```

### `n13_imported_private_method_via_receiver.zig`

```zig
const provider = @import("provider2.zig");
fn g(x: provider.S) u32 { return x.hidden(); }
test { _ = g(.{ .v = 1 }); }
```

### `n14_decl_alias_member.zig`

```zig
const std = @import("std");
fn other(self: S) u32 { return self.v + 50; }
const S = struct { v: u32, const f = other; };
fn g(x: S) u32 { return x.f(); }
test { try std.testing.expectEqual(@as(u32, 51), g(.{ .v = 1 })); }
```

### `n15_local_shadows_receiver.zig`

```zig
const S = struct { v: u32, fn byValue(self: S) u32 { return self.v; } };
fn g(x: S) u32 { const x = S{ .v = 2 }; return x.byValue(); }
test { _ = g(.{ .v = 1 }); }
```

### `n16_capture_shadows_receiver.zig`

```zig
const S = struct { v: u32, fn byValue(self: S) u32 { return self.v; } };
fn g(x: S, o: ?S) u32 { if (o) |x| return x.byValue(); return x.byValue(); }
test { _ = g(.{ .v = 1 }, null); }
```

### `n17_unreferenced_body_not_analyzed.zig`

```zig
const provider = @import("provider.zig");
fn never() u32 { return provider.S.hidden(1); }
test { }
```

### `n18_usingnamespace.zig`

```zig
const S = struct { usingnamespace struct {}; };
test { _ = S; }
```
