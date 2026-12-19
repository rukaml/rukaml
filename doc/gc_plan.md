# OCaml GC Integration Plan (AMD64)

Drive the **OCaml 4.14.2** generational GC from rukaml's AMD64 runtime, replacing
the current two-bank copying collector. Task statement: `AGENTS.md`.

Companion doc: [`doc/ocaml_gc_integration.md`](ocaml_gc_integration.md) — a
source-level map of the 4.14 GC (file inventory, root-discovery contract, init
sequence, quirks). This file is the *execution* plan.

## Settled decisions

| Area | Decision |
|------|----------|
| Scope | Copy OCaml 4.14.2 GC sources into the AMD64 runtime; replace the current allocator + collector; keep the minor+major generational design |
| Backends | AMD64 only; rv64/rv32/llvm runtimes untouched |
| `gc_compact` / `gc_stats` | Keep the C symbols. `gc_compact` → `caml_minor_collection` (a real minor collection); `gc_stats` → OCaml collection counters + a rukaml-side allocated-words counter. Update the tests that assert the old format |
| Representation | Migrate AMD64 to OCaml's value model **first** (tagged immediates, header color bits, `whsize`, low-bit `IS_BLOCK`) — a hard prerequisite for the GC |
| Root discovery | **Stock frame descriptors** (mandatory in 4.14 — there is no pluggable stack scanner). **Coarse** `live_ofs`: every local slot, **no register roots** (the allocation points are C calls entered via `caml_c_call`, which does not populate `gc_regs`; a register root would dereference NULL). Sound because (a) every live value sits in an `rbp`-relative stack slot at each allocation point, and (b) local slots are **zero-initialized** in the prologue, so scanned garbage is `Val_unit`, not a fake young block (see quirks doc §7.3–7.4) |
| C calls | Route every rukaml→C call through **`caml_c_call`** so C functions (incl. `rukaml_applyN`) may allocate; the C frame is excluded from the walk. C functions use `CAMLlocal` for values held across an allocation |
| Write barrier | Emit `call caml_modify` at major-heap field stores |
| Phasing | Multiple green commits (see below); representation migration before the GC swap |
| Deliverable | Quirks doc (root discovery, why frame-embedded roots are mandatory, pitfalls) |

## How the GC is driven (architecture)

- **Values** — OCaml's model: immediates odd (`int=(n<<1)|1`, `true=2`,
  `false=0`, `unit=0`, `char=(c<<1)|1`); blocks even, header word
  `whsize<<10 | color | tag` (color in bits 8–9, `whsize` includes the header).
- **Allocation** — `caml_alloc1/2/3/N` (minor, asm) and `caml_alloc_shr`
  (major). Replaces `rukaml_alloc_block` / `rukaml_alloc_closure` /
  `rukaml_alloc_extra_args`.
- **Stack roots** — a `frame_descr` per call return address: `retaddr` = the
  label immediately after the `call`; `frame_size` = the exact frame size
  (a multiple of 8) incl. the return address; `live_ofs` = all local slots
  (even, sp-relative), **no register roots** (`caml_c_call` does not populate
  `gc_regs`). Local slots are zero-initialized in the prologue so the coarse
  scan never sees uninitialized garbage. Collected into a per-module frametable,
  registered in `caml_frametable[]` alongside the runtime's own
  `caml_system__frametable` (the `0xFFFF` sentinel that terminates the walk).
- **Global roots** — globals that hold OCaml values registered directly via
  `caml_register_global_root` (the legacy `add_gc_static_root` registry was
  retired in C5).
- **C calls** — `lea <fn>,%rax; call caml_c_call` (args still in `%rdi`–`%r9`).
  `caml_c_call` sets `bottom_of_stack`/`last_return_address` so the walk resumes
  at the rukaml frame; the C frame is never walked.
- **Write barrier** — `call caml_modify` on stores into major-heap fields.
- **Entry** — `caml_start_program` (sets `r14=Caml_state`, `r15=young_ptr`,
  pushes the callback link whose `frame_size==0xFFFF` sentinel terminates the
  walk before it reaches libc's C frames).
- **Init sequence** — `caml_init_domain` → `caml_parse_ocamlrunparam` →
  `caml_init_frame_descriptors` → set `top_of_stack` → `caml_init_gc` →
  `caml_init_signals`.

## Phases & commits

Each commit is independently green:
`RUKAML_OMIT_RV32=1 dune test` and `RUKAML_OMIT_RV32=1 make testsuite`.

### C1 — Vendor OCaml 4.14.2 GC
Copy the native GC sources + `amd64.S` + required `caml/` headers into
`back/amd64/ocaml_gc/`; add the configure-generated `m.h`/`s.h`/`version.h`
(and `config.h`); add dune rules to compile the objects. No behavior change.
*Gate: objects compile.*

### C2 — Tagged immediates
Codegen: tagged int/bool/unit/char constants; untag/retag around integer
arithmetic and comparisons. Stdlib: untag where values are consumed
(`rukaml_print_int*`, etc.). The old GC's bank-range block test still works
(heaps pointers are even + in-bank; immediates are odd or small-even + out-of-bank).
*Gate: green.*

### C3 — OCaml header format + combined block test
Add header color bits (8–9) and adopt `whsize` (includes the header word).
Change the block test to `IS_BLOCK(v) = ((v & 1) == 0) && in_bank(v)` so even
small immediates (`false`/`true`/`unit`) are not mistaken for blocks. Adapt the
old GC's header reads (`SIZE`/`TAG`) and the codegen's block emission.
*Gate: green.*

### C4 — Codegen prep: `caml_c_call` + frame descriptors
Route rukaml→C calls through `caml_c_call`. Emit the coarse `frame_descr` per
allocation site and register the frametable in `caml_frametable[]`. With the old
GC still active these are inert (dead data / unused stack view), so behavior is
unchanged. *Gate: green.*

### C5 — Swap in the OCaml GC
Codegen: `rukaml_alloc_*` → `caml_alloc*`; `call caml_modify` on major-heap
stores. C runtime: init sequence, enter via `caml_start_program`, `gc_compact`
no-op + `gc_stats` OCaml fields, `CAMLlocal` in allocating C functions,
`caml_register_global_root` for globals. Retire the two-bank allocator/collector.
Update test expectations (stats format, exact word counts in `tuple_gc.ml` and
`tests/gc/*`). *Gate: green.*

### C6 — Quirks doc
Refine `doc/ocaml_gc_integration.md` with the corrected 4.14 mechanics: frame
descriptors are mandatory (hang on a missing one), `caml_c_call` is required for
C-side allocation, coarse roots are sound via the page table, the write barrier,
the init sequence, and the entry/termination contract.

## Risks

1. **Exact `retaddr` keying + `frame_size` arithmetic** — resolve against
   `asmcomp/amd64/emit.mlp` and a linked 4.14 reference binary during C4/C5.
2. **`caml_start_program` entry** compatibility with a rukaml entry stub
   (`r14`/`r15` setup, callback link).
3. **Configure headers** (`m.h`/`s.h`) correctness for a non-OCaml-build compile.
4. **Test-expectation churn** — stats format and exact word counts.
5. **Link surface** — the GC pulls in supporting runtime files
   (`codefrag`, `callback`, `printexc`, `sys`, `unix`, `parsing`, `floats`,
   `str`, `array`); add as the linker demands.

## Test gates

- `RUKAML_OMIT_RV32=1 dune test`
- `RUKAML_OMIT_RV32=1 make testsuite`

(RV32 omitted: cross-toolchain absent in this environment.)
