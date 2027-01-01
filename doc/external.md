# Task — unhardcode `print`/GC builtins via `external`

## Goal
Stop hardcoding `print`, `gc_compact`, `gc_stats` in the compiler prelude; force each
program to declare them via a new `external` form. **Always on, no flag.**

## Scope
- **Become user-declared externals:** `print : int -> unit`, `gc_compact : unit -> unit`,
  `gc_stats : unit -> unit`
- **Stay hardcoded, untouched:** all operators, arrays, strings, formatting
  (`printf`/`fprintf`/`sprintf` + `format3`), channels (`stdin`/`stdout`/`stderr`),
  file I/O, `exit`, `char_code`, `closure_count`, `trace_rukaml_val`
- **Deferred:** `output_string` (+ the channel round), first-class-value externals,
  the `CPSConv` list, and the Phase-2 backend rewrite

## The `external` declaration
`external name : ty = "c_symbol"` — top-level only, type mandatory, stands alone
(no `and`-mixing with `let`), single symbol, no `[primitive]` list. Introduces `name`
into the env with the declared type, bound to C symbol `c_symbol`.

## Phasing
- **Phase 1 (this task):** add the mechanism; **backend stays as-is** (external flows into
  the existing `APrimitive(name, arity)` + name-keyed cases).
- **Phase 2 (later, design approved):** dedicated `AExternal(sym, arity)` node, generic
  backend `call <symbol>` (symbol authoritative), first-class values, delete old
  name-keyed cases. Known wrinkle: C symbols are backend-specific (RV64 `_sysv` vs
  AMD64 names).

## Prelude content
```ocaml
external print      : int    -> unit = "rukaml_print_int"
external gc_compact : unit   -> unit = "rukaml_gc_compact"
external gc_stats   : unit   -> unit = "rukaml_gc_stats"
```
(Phase 1: symbols recorded but not yet load-bearing — backend still uses its own mapping.)

## Boundary decisions (confirmed)
- `closure_count` / `trace_rukaml_val` stay hardcoded (debug utilities).
- Prelude inclusion = harness prepends (`cat prelude.ml prog.ml`), no compiler-side
  injection; minicompiler dune rule gets the matching tweak.
- Existing programs using `print`/`gc_*` (testsuite + minicompiler) get the prelude
  prepended.

## Implementation checklist

### 1. Parser + Parsetree
- [x] `front/parsetree.ml` / `.mli`: add `Pstr_external of string * core_type * string`
      (name, type, c_symbol) to `structure_item`; add smart constructor `pstr_external`.
- [x] `front/parsing.ml`: parse `external name : ty = "sym"` as a structure item; wire into
      the structure-item parser; add `external` to the keyword list; add `string_literal` helper.
- [x] `front/Pprint.ml`: pretty-print `Pstr_external`.

### 2. Typechecker
- [x] `front/typedtree.ml` / `.mli`: add `External of string * int` (c_symbol, arity) to
      `def_kind`; add `Tstr_external of string * ty * string` to `structure_item`.
- [x] `front/inferencer.ml`:
      - delete `print`, `gc_compact`, `gc_stats` rows from `start_env`.
      - handle the external structure item: infer the declared `core_type`, compute arity
        via `arity_of`, add `name` to the env with `def_kind = External (sym, arity)`.
- [x] `front/Pprinttyped.ml`: pretty-print the external node.

### 3. CConv
- [x] `middle/CConv.ml`: drop `print`/`gc_compact`/`gc_stats` from `standart_globals`;
      add `Pstr_external` cases to the structure-item match sites.
- [x] `driver/driver.ml`: `collect_external_names` (top-level in `Compiler` module) pre-scans
      the structure for external names and seeds CConv's global set. NOTE: must live at the
      top level (not inside `cconv`) or a GADT type-inference error occurs.

### 4. ANF
- [x] `middle/ANF.ml`: `TVar(name, _, External (_sym, arity), _)` -> `APrimitive(name, arity)`
      (ML name, since the backend keys off it in Phase 1). `Tstr_external` skipped in `anf_stru`.

### 5. Prelude + build integration
- [x] Add checked-in `prelude.ml` with the 3 external declarations.
- [x] Driver gains a `--prelude FILE` flag that prepends the file's contents to the input.
- [x] `testsuite/build.ml`: compile rule passes `--prelude %%{project_root}/prelude.ml`.
- [x] Minicompiler: `compiler.ml` is self-contained (defines its own `gc_stats`, uses no
      `print`/`gc_compact`), so its dune rules are left unchanged.
- [x] `driver/driver.ml` `cps` merge: added `Pstr_external` passthrough case.

### 6. Tests
- [x] Existing testsuite programs using `print`/`gc_*` now get the prelude and pass.
- [x] Updated expect-tests: `middle/mangling.ml`, `middle/CPSConv.ml` (id shifts),
      `tests/typing/bool.t` (external in input), `tests/parsing/stype.t` (error msg).
- [x] Regression: `RUKAML_OMIT_RV32=1 dune test` + `make testsuite` green
      (only pre-existing failures remain: minicompiler parse error, `front/test_parsing.ml`).

## Build/test commands
- `RUKAML_OMIT_RV32=1 dune build`
- `RUKAML_OMIT_RV32=1 dune test`
- `RUKAML_OMIT_RV32=1 make testsuite`
- Format before commit: `dune b @fmt --auto-promote`
