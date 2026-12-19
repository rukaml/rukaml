# Driving the OCaml 4.14 Generational GC from a Foreign (Non-OCaml) Compiler

Target: copy the OCaml **4.14.2** C GC sources into rukaml's AMD64 runtime and drive
them from rukaml-generated code. Single-threaded, no finalizers, no custom blocks,
no weak refs/ephemerons, no backtraces.

Source tree analyzed: `/home/kakadu/asp/ocaml-4.14.2/` (verified `VERSION` = 4.14.2).
All paths below are relative to that tree unless stated otherwise.

---

## 0. Corrections to the starting assumptions

Several names in the task brief are from **other** OCaml versions and do **not**
exist in 4.14. Do not look for them:

| Assumption | Reality in 4.14 |
|---|---|
| GC lives in `runtime/gc/` | **Flattened.** There is no `runtime/gc/` directory. Every GC `.c` file sits directly in `runtime/`. (The `runtime/gc/` split was a 5.x reorganization.) |
| `caml_root_scan` | Does not exist. That is a 5.x API. The 4.14 hook is `caml_scan_roots_hook`, declared `runtime/roots_nat.c:36` and invoked at `roots_nat.c:346` (minor) and `roots_nat.c:450` (major). |
| `asmroots.c` | Does not exist. It was deleted in 4.12 when the frame-descriptor mechanism landed. Root discovery is now `runtime/roots_nat.c` + the `frame_descr` table in `runtime/caml/stack.h`. |
| `savelocalroot.c` | Does not exist. Local C roots are pure macros in `runtime/caml/memory.h:253-469` that push `struct caml__roots_block` onto `Caml_state->local_roots`. |

The authoritative list of what is compiled for native code is
`runtime/Makefile:31-38` (`NATIVE_C_SOURCES`).

---

## 1. File inventory (purpose of each GC source)

### Core GC engine (the actual collector)

| File | Purpose |
|---|---|
| `runtime/memory.c` | Major-heap bookkeeping, the **page table** (address classification), major allocation `caml_alloc_shr_aux` (`memory.c:463`), the **write barrier** `caml_modify` (`memory.c:617`) / `caml_initialize` (`memory.c:597`), and the `caml_stat_*` allocator. |
| `runtime/major_gc.c` | Incremental **mark-and-sweep** major GC. `caml_darken` (`major_gc.c:278`), `caml_major_collection_slice` (`major_gc.c:938`), `caml_init_major_heap` (`major_gc.c:1219`), mark stack, sweep, `caml_gc_phase`/`caml_gc_sweep_hp` globals. |
| `runtime/minor_gc.c` | **Copying generational** minor GC. `caml_oldify_one` (`minor_gc.c:189`), `caml_empty_minor_heap` (`minor_gc.c:354`), `caml_gc_dispatch` (`minor_gc.c:461`), `caml_set_minor_heap_size` (`minor_gc.c:139`), `caml_alloc_small_dispatch` (`minor_gc.c:508`), `caml_check_urgent_gc` (`minor_gc.c:571`). |
| `runtime/freelist.c` | Major-heap **free list** (coalescing + allocation policies: best-fit/worst-fit/fit-first). `caml_fl_allocate`, `caml_fl_add_blocks`, `caml_make_free_blocks`, `caml_fl_init_merge`, `caml_set_allocation_policy` (`freelist.c:1799`). |
| `runtime/compact.c` | Optional **heap compaction**. `caml_compact_heap` (`compact.c:381`), `caml_compact_heap_maybe` (`compact.c:466`). Only runs when the allocation policy requests it. |
| `runtime/gc_ctrl.c` | GC **control & tuning**. `caml_init_gc` (`gc_ctrl.c:678`), `caml_percent_free`, `caml_major_window`, statistics getters. |
| `runtime/alloc.c` | C-level allocation entry points: `caml_alloc` (`alloc.c:35`), `caml_alloc_small` (`alloc.c:61`), `caml_alloc_tuple`, strings, etc. |
| `runtime/domain.c` | The per-domain state struct instance. `Caml_state` global (`domain.c:22`), `caml_init_domain` (`domain.c:24`). |
| `runtime/misc.c` | Self-contained utilities: `caml_gc_message`, `caml_fatal_error`, timing hooks, `caml_umul_overflow`. |

### Root discovery (the part a foreign compiler must satisfy)

| File | Purpose |
|---|---|
| `runtime/roots_nat.c` | **Native root scanning.** Frame-descriptor hashtable (`roots_nat.c:102-176`), the stack-walking minor scan `caml_oldify_local_roots` (`roots_nat.c:249-347`), the major scan `caml_do_roots` (`roots_nat.c:405-452`) / `caml_do_local_roots_nat` (`roots_nat.c:454-518`), `caml_scan_roots_hook` (`roots_nat.c:36`). |
| `runtime/globroots.c` | **Global C roots** registered from C. Skiplist-backed. `caml_register_global_root` (`globroots.c:71`), `caml_scan_global_roots` (`globroots.c:167`), `caml_scan_global_young_roots` (`globroots.c:176`). |
| `runtime/skiplist.c` | Skip-list data structure used by `globroots.c` and `major_gc.c`. Self-contained. |

### Signals / GC trigger plumbing

| File | Purpose |
|---|---|
| `runtime/signals.c` | Pending-action machinery the GC calls into: `caml_process_pending_actions` (`signals.c:329`), `caml_do_pending_actions_exn` (`signals.c:260`), `caml_record_signal` (`signals.c:129`), `caml_update_young_limit` (`signals.c:230`), `caml_request_major_slice`/`caml_request_minor_gc` (`signals.c:248/254`), blocking sections. |
| `runtime/signals_nat.c` | Native signal handling. **`caml_garbage_collection`** (`signals_nat.c:61`) — the real C entry the asm jumps into; `segv_handler` (`signals_nat.c:198`); `caml_init_signals` (`signals_nat.c:261`). |
| `runtime/fail_nat.c` | Failure/exception raising: `caml_raise` (`fail_nat.c:63`), `caml_raise_out_of_memory` (`fail_nat.c:150`), `caml_invalid_argument` (`fail_nat.c:140`), `caml_raise_if_exception` (`fail_nat.c:188`), `caml_failwith`. |

### Startup / entry

| File | Purpose |
|---|---|
| `runtime/startup_nat.c` | `caml_startup_common` (`startup_nat.c:106`) — the ordered init sequence; `init_static` (`startup_nat.c:54`); `caml_main` (`startup_nat.c:177`). |
| `runtime/startup_aux.c` | `caml_startup_aux` (`startup_aux.c:149`), `caml_parse_ocamlrunparam` (`startup_aux.c:103`), `caml_init_atom_table` (`startup_aux.c:40`), and the `caml_init_*` GC parameter globals (`startup_aux.c:73-83`). |
| `runtime/main.c` | Thin `caml_main` wrapper. |
| `runtime/amd64.S` | **Assembly contract.** `caml_call_gc` (`amd64.S:315`), `caml_alloc1/2/3/N` (`amd64.S:413-446`), `caml_c_call` (`amd64.S:450`), `caml_start_program` (`amd64.S:474`), `caml_raise_exn`/`caml_raise_exception` (`amd64.S:524/557`), `caml_stack_overflow` (`amd64.S:602`), `caml_callback*_asm` (`amd64.S:613+`), and the runtime's own `caml_system__frametable` (`amd64.S:666`). |

### Feature modules (stubbable for this config)

| File | Feature | Stubbable? |
|---|---|---|
| `runtime/finalise.c` | Finalizers | Yes — but the GC core calls `caml_final_*` unconditionally, so you must ship the real file or stub ~7 symbols. |
| `runtime/weak.c` | Weak refs / ephemerons | Yes — same caveat; `caml_ephe_*` called unconditionally. |
| `runtime/custom.c` | Custom blocks | Yes — `caml_custom_*` + `caml_init_custom_operations` referenced. |
| `runtime/backtrace.c`, `runtime/backtrace_nat.c` | Backtraces | Mostly — `caml_stash_backtrace` is called from `amd64.S` **only when** `Caml_state->backtrace_active != 0`. Keep it 0 and you only need a link stub. |
| `runtime/memprof.c` | Memory profiler | **Tricky** — not compile-gated. `caml_memprof_young_trigger` (a global, `memprof.c:174`) is read by `signals.c:239`, and ~10 `caml_memprof_*` functions are called unconditionally. Ship the real file or stub all of them + the global. |
| `runtime/eventlog.c` | Event log | **Cleanly off** — every `CAML_EV_*` macro is a no-op unless `CAML_INSTR` is defined (`caml/eventlog.h:115-128`). Do not define `CAML_INSTR`; the file is not needed. |
| `runtime/instrtrace.c` | Instruction trace | `CAML_INSTR`-only; not needed. |

### Supporting (needed to link a runnable program, not GC logic)

`codefrag.c` (code-fragment registry, used by `init_static` and `segv_handler`),
`callback.c` (`caml_callback_exn`, used by `signals.c` signal dispatch),
`printexc.c` (`caml_fatal_uncaught_exception`), `sys.c` (`caml_sys_init`),
`unix.c` (`caml_executable_name`, `caml_search_exe_in_path`), `parsing.c`
(`caml_parser_trace`), `floats.c`/`str.c`/`array.c` (used by `gc_ctrl.c` getters).

### Headers you must copy (in `runtime/caml/`)

`mlvalues.h` (value/header/tags), `gc.h` (colors, `Make_header`), `memory.h`
(alloc macros, `caml__roots_block`, `CAMLparam`/`CAMLlocal`), `stack.h`
(`frame_descr`, `Hash_retaddr`, `Saved_return_address`, `Callback_link`,
`caml_globals`/`caml_frametable` externs), `domain_state.h` + `domain_state.tbl`
(the `Caml_state` struct), `config.h` (all size constants), `roots.h`
(`scanning_action`), `globroots.h`, `freelist.h`, `major_gc.h`, `minor_gc.h`,
`address_class.h` (`Is_young`/`Is_in_heap`/`Classify_addr`), `signals.h`,
`signals_machdep.h`, `fail.h`, `misc.h`, `osdeps.h`, `memprof.h`, `eventlog.h`,
plus the **configure-generated** `m.h`, `s.h`, `version.h`.

---

## 2. Minimal file set + per-file external dependencies

### 2a. Load-bearing set (copy verbatim)

```
memory.c  major_gc.c  minor_gc.c  freelist.c  compact.c  gc_ctrl.c
alloc.c   roots_nat.c globroots.c skiplist.c  domain.c   misc.c
signals.c signals_nat.c fail_nat.c startup_aux.c startup_nat.c
amd64.S
```

### 2b. Feature modules — ship real or stub

For a truly minimal build you can drop `finalise.c`, `weak.c`, `custom.c`,
`backtrace*.c`, `memprof.c` **only if** you also provide replacement symbols,
because the load-bearing files reference them unconditionally. The cheapest
correct option is to **ship the real files** (they are small and self-contained);
the cheapest *minimal* option is to stub the exact symbols listed below.

External symbols each load-bearing file needs **outside** the core set:

- **memory.c** → `freelist.c` (`caml_fl_allocate`, `caml_fl_add_blocks`);
  `major_gc.c` (`caml_percent_free`, `caml_request_major_slice`, `caml_gc_phase`,
  `caml_gc_sweep_hp`, `caml_heap_start`, `caml_allocated_words`,
  `caml_dependent_size/allocated`, `caml_extra_heap_resources`,
  `caml_clip_heap_chunk_wsz`, `caml_gc_message`, `caml_darken`);
  `minor_gc.c` (`add_to_ref_table`); `fail_nat.c` (`caml_raise_out_of_memory`);
  `misc.c` (`caml_fatal_error`, `caml_umul_overflow`);
  **`memprof.c` (`caml_memprof_track_alloc_shr`)**; `domain.c` (`Caml_state`).
  *Defines* `caml_stat_*`, `caml_page_table_*`, `caml_alloc_shr_*`, `caml_modify`.

- **major_gc.c** → `freelist.c` (`caml_fl_init_merge`, `caml_fl_merge_block`,
  `caml_fl_merge`, `caml_fl_cur_wsz`, `caml_make_free_blocks`);
  `compact.c` (`caml_compact_heap_maybe`);
  **`finalise.c` (`caml_final_update_mark_phase`, `caml_final_clean_phase`)**;
  **`weak.c` (`caml_ephe_clean`, `caml_ephe_list_head`)**;
  **`memprof.c` (`caml_memprof_update_clean_phase`)**;
  `roots_nat.c` (`caml_darken_all_roots_start/slice`, `caml_incremental_roots_count`);
  `gc_ctrl.c` (`caml_request_minor_gc`); `skiplist.c`; `misc.c`
  (`caml_prefetch`, `caml_gc_message`); `domain.c`.

- **minor_gc.c** → `roots_nat.c` (`caml_oldify_local_roots`);
  **`finalise.c` (`caml_final_update_minor_roots`, `caml_final_empty_young`)**;
  **`memprof.c` (`caml_memprof_minor_update`, `caml_memprof_renew_minor_sample`,
  `caml_memprof_track_young`, `caml_memprof_young_trigger`)**;
  `memory.c` (`caml_adjust_gc_speed`, `caml_page_table_*`);
  `major_gc.c` (`caml_major_collection_slice`, `caml_allocated_words`,
  `caml_gc_clock`); `signals.c` (`caml_do_pending_actions_exn`,
  `caml_raise_if_exception`); `fail_nat.c` (`caml_raise_out_of_memory`);
  **`weak.c` (`caml_ephe_none`)**; `domain.c`.

- **roots_nat.c** → `minor_gc.c` (`caml_oldify_one`); `major_gc.c`
  (`caml_darken`); `globroots.c` (`caml_scan_global_roots`,
  `caml_scan_global_young_roots`);
  **`finalise.c` (`caml_final_oldify_young_roots`, `caml_final_do_roots`)**;
  **`memprof.c` (`caml_memprof_oldify_young_roots`, `caml_memprof_do_roots`)**;
  `memory.c` (`caml_stat_*`); `domain.c`;
  **`amd64.S`/compiler data (`caml_globals`, `caml_frametable`)**.

- **gc_ctrl.c** → `compact.c` (`caml_compact_heap`); `freelist.c`
  (`caml_fl_cur_wsz`, `caml_set_allocation_policy`); `signals.c`
  (`caml_process_pending_actions`); `fail_nat.c` (`caml_invalid_argument`);
  `alloc.c`/`floats.c` (`caml_copy_double`, `caml_alloc_tuple`,
  `caml_alloc_sprintf`); **`custom.c` (`caml_custom_*`)**;
  `instrtrace.c` (`caml_trace_level` — defined in `startup_aux.c:85`);
  `parsing.c` (`caml_parser_trace`).

- **signals.c** → `minor_gc.c` (`caml_check_urgent_gc`);
  **`memprof.c` (`caml_memprof_handle_postponed_exn`,
  `caml_memprof_young_trigger`)**; **`finalise.c`
  (`caml_final_do_calls_exn`)**; `callback.c` (`caml_callback_exn`); `domain.c`.

- **signals_nat.c** → `signals.c` (`caml_process_pending_actions`,
  `caml_record_signal`); `minor_gc.c` (`caml_alloc_small_dispatch`);
  `codefrag.c` (`caml_find_code_fragment_by_pc`); `fail_nat.c`
  (`caml_raise_stack_overflow`).

- **fail_nat.c** → `amd64.S` (`caml_raise`, `caml_raise_exception`);
  `printexc.c` (`caml_fatal_uncaught_exception`); `domain.c`.

- **startup_nat.c** → `domain.c` (`caml_init_domain`); `startup_aux.c`
  (`caml_startup_aux`, `caml_parse_ocamlrunparam`); `roots_nat.c`
  (`caml_init_frame_descriptors`); `gc_ctrl.c` (`caml_init_gc`); `signals.c`
  (`caml_init_signals`); **`backtrace.c` (`caml_init_backtrace`)**;
  **`custom.c` (`caml_init_custom_operations`)**; `codefrag.c`
  (`caml_register_code_fragment`); `sys.c` (`caml_sys_init`); `unix.c`
  (`caml_executable_name`, `caml_search_exe_in_path`); `printexc.c`
  (`caml_fatal_uncaught_exception`); `amd64.S` (`caml_start_program`).

- **startup_aux.c** → `memory.c` (`caml_stat_alloc_aligned_noexc`,
  `caml_page_table_add`); **`backtrace.c` (`caml_record_backtraces`)**;
  `parsing.c` (`caml_parser_trace`).

- **alloc.c** → `memory.c` (`caml_alloc_shr`); `minor_gc.c` (via the
  `Alloc_small` macro → `caml_alloc_small_dispatch`); **`finalise.c`
  (`caml_alloc_final`)** only if you keep `caml_alloc_final`.

- **globroots.c** → `skiplist.c`. **freelist.c**, **compact.c**, **skiplist.c**,
  **misc.c**, **domain.c** → self-contained (domain.c needs
  `caml_stat_alloc_noexc` from memory.c and `caml_alloc_minor_tables` from
  minor_gc.c).

- **amd64.S** → `signals_nat.c` (`caml_garbage_collection`);
  **`backtrace_nat.c` (`caml_stash_backtrace`)**; includes
  `caml/domain_state.tbl` for field offsets. *Defines* all the asm entry points.

### 2c. Stub surface if you drop the feature modules

If you want the smallest possible object set, these are the exact symbols you
must then provide yourself (grouped by the file that would have defined them):

- from `finalise.c`: `caml_final_update_mark_phase`, `caml_final_clean_phase`,
  `caml_final_update_minor_roots`, `caml_final_empty_young`,
  `caml_final_oldify_young_roots`, `caml_final_do_roots`,
  `caml_final_do_calls_exn`, `caml_alloc_final`.
- from `weak.c`: `caml_ephe_clean`, `caml_ephe_list_head`, `caml_ephe_none`.
- from `custom.c`: `caml_init_custom_operations`, `caml_custom_finalize` (and
  whatever `gc_ctrl.c`/`minor_gc.c` reference).
- from `backtrace.c`/`backtrace_nat.c`: `caml_init_backtrace`,
  `caml_record_backtraces`, `caml_stash_backtrace`.
- from `memprof.c`: `caml_memprof_track_alloc_shr`,
  `caml_memprof_update_clean_phase`, `caml_memprof_minor_update`,
  `caml_memprof_renew_minor_sample`, `caml_memprof_track_young`,
  `caml_memprof_oldify_young_roots`, `caml_memprof_do_roots`,
  `caml_memprof_handle_postponed_exn`, **and the global
  `value *caml_memprof_young_trigger`** (must be initialized to
  `Caml_state->young_alloc_start` after the minor heap is set up, since
  `signals.c:239` compares against it).

> Recommendation: shipping the real `finalise.c`, `weak.c`, `custom.c`,
> `backtrace*.c`, `memprof.c` is less work than stubbing correctly, and they are
> inert when unused. Only `eventlog.c`/`instrtrace.c` are cleanly excluded by
> simply not defining `CAML_INSTR`.

---

## 3. Native root discovery — the exact mechanism and the foreign-compiler contract

This is the crux. OCaml 4.14 native root discovery is **fully static and
table-driven**: the GC never inspects registers or stack frames heuristically.
Everything it needs is (a) in `Caml_state`, (b) in per-function **frame
descriptors**, or (c) in the **global-root tables**. A foreign compiler must
produce all three.

### 3.1 The four classes of roots the GC scans

From `caml_oldify_local_roots` (`roots_nat.c:249-347`, minor) and
`caml_do_roots` (`roots_nat.c:405-452`, major), in order:

1. **Static global roots** — `caml_globals[]` (compiler-emitted, §3.4).
2. **Dynamic global roots** — `caml_dyn_globals` (from `caml_register_dyn_global`,
   used by dynlink; you can leave this empty).
3. **The OCaml stack + local C roots** — walked via frame descriptors (§3.2),
   plus the `Caml_state->local_roots` linked list (§3.3).
4. **Global C roots** — `caml_scan_global_roots` / `caml_scan_global_young_roots`
   (skiplists filled by `caml_register_global_root`, `globroots.c:71`).
5. Finalizer roots, memprof roots, and the `caml_scan_roots_hook`
   (`roots_nat.c:346/450`) — all no-ops in this config except the hook, which
   you may set to register extra roots.

### 3.2 Stack walking via frame descriptors (the part you must emit)

The GC walks the C/OCaml stack **upward** from `Caml_state->bottom_of_stack`,
one frame at a time, using a hashtable of `frame_descr`.

The walk (`roots_nat.c:289-329`, minor; identical logic in
`caml_do_local_roots_nat` at `roots_nat.c:471-508`):

```c
sp      = Caml_state->bottom_of_stack;
retaddr = Caml_state->last_return_address;
regs    = Caml_state->gc_regs;
while (1) {
  d = lookup(caml_frame_descriptors, retaddr);      // Hash_retaddr, linear probe
  if (d->frame_size != 0xFFFF) {
    for (p = d->live_ofs, n = d->num_live; n > 0; n--, p++) {
      ofs = *p;
      root = (ofs & 1) ? regs + (ofs >> 1)   // ODD  -> register root
                       : (value *)(sp + ofs); // EVEN -> stack root
      scan(root);
    }
    sp      += (d->frame_size & 0xFFFC);        // advance to caller frame
    retaddr = Saved_return_address(sp);          // = *(intnat*)(sp - 8) on amd64
  } else {
    // 0xFFFF == "top of an ML callback stack chunk": follow the callback link
    ctx = Callback_link(sp);                     // = (caml_context*)(sp + 16)
    sp = ctx->bottom_of_stack; retaddr = ctx->last_retaddr; regs = ctx->gc_regs;
    if (sp == NULL) break;
  }
}
```

Key definitions (`runtime/caml/stack.h`):

- `frame_descr` struct — `stack.h:88-103`:
  ```c
  typedef struct {
    uintnat retaddr;            // return address this descriptor applies to
    unsigned short frame_size;  // low 2 bits = flags; & 0xFFFC = byte size
    unsigned short num_live;
    unsigned short live_ofs[1]; // num_live entries, see encoding below
    /* optional, if frame_size & 2: unsigned char num_allocs; alloc_lengths[] */
    /* optional, if frame_size & 1: uint32_t debug_info_offset[] */
  } frame_descr;
  ```
- `Hash_retaddr(addr)` = `((uintnat)(addr) >> 3) & caml_frame_descriptors_mask`
  (`stack.h:119-120`). Lookup is open-addressing with linear probing
  (`roots_nat.c:292-297`).
- `Saved_return_address(sp)` = `*(intnat*)((sp) - 8)` on amd64 (`stack.h:64`).
- `Callback_link(sp)` = `(struct caml_context*)((sp) + 16)` on amd64
  (`stack.h:65`). `struct caml_context` is `{ char *bottom_of_stack;
  uintnat last_retaddr; value *gc_regs; }` (`stack.h:80-84`).
- `frame_size == 0xFFFF` is the sentinel marking the top of an ML-callback
  stack chunk; the GC then hops to the next chunk via the callback link.

**Live-offset encoding** (`roots_nat.c:300-308`): each `live_ofs[i]` is a
16-bit value.
- **Even** `ofs` → the root is a **stack slot** at `sp + ofs` (byte offset from
  the current frame's `sp`).
- **Odd** `ofs` → the root is a **register** `gc_regs[ofs >> 1]`.

**`gc_regs` register order** (amd64). `caml_call_gc` (`amd64.S:334-346`) pushes
registers so that `gc_regs[i]` equals the `i`-th entry of the backend's
`int_reg_name` array (`asmcomp/amd64/proc.ml:82-85`):

```
index:  0     1     2     3     4     5     6    7    8     9    10    11    12
reg:   rax   rbx   rdi   rsi   rdx   rcx   r8   r9   r12   r13   r10   r11   rbp
```

So a live root held in, say, `%r12` is recorded as `live_ofs = (8 << 1) | 1 = 17`.

**Frame-size semantics.** `frame_size & 0xFFFC` is the byte distance from the
current frame's `sp` (the address just below the saved return address of the
*caller*) up to the caller's `sp`. Concretely, if the return address for this
frame is at `sp - 8`, then after `sp += frame_size & 0xFFFC`, `sp` points just
below the *next* (caller's) saved return address, so `Saved_return_address(sp)`
recovers the caller's return address. The compiler computes this as
`frame_size env` in `asmcomp/amd64/emit.mlp:71-79` (includes the 8-byte return
address, 16-aligned).

**How the table is built.** Each compilation unit emits a `frametable` data
block: a leading `intnat` count followed by concatenated `frame_descr`s
(`asmcomp/amd64/emit.mlp:993-1025`, layout in `asmcomp/emitaux.ml:192-236`).
The master array `caml_frametable[]` (0-terminated array of pointers to each
unit's `frametable`) is emitted by `asmcomp/cmm_helpers.ml:2638`. At startup
`caml_init_frame_descriptors` (`roots_nat.c:165-171`) reads
`caml_frametable[i]` for all `i`, and `fill_hashtable` (`roots_nat.c:102-122`)
hashes every descriptor into `caml_frame_descriptors`.

> **What a fully-conformant foreign compiler must emit per function** that can
> allocate (i.e. every function that calls `caml_alloc*` / `caml_call_gc` / any
> allocating primitive). rukaml's actual implementation deviates from items 3
> and 4 (coarse stack-only descriptors + zero-initialized slots) — see §7.3
> and §7.4:
> 1. A `frame_descr` whose `retaddr` is the **return address into the caller**
>    that is pushed when this function is entered (the address the GC will see
>    in `last_return_address` / on the stack). In practice this is the address
>    of the `ret`-like return point / the call site's next instruction as
>    recorded by the OCaml backend (`record_frame_descr ~label:lbl` at
>    `asmcomp/amd64/emit.mlp:245`).
> 2. `frame_size` = 16-aligned distance to the caller frame (including the 8
>    return-address bytes).
> 3. `num_live` + `live_ofs[]` enumerating **every** live OCaml value at that
>    point: stack slots as even byte offsets from `sp`, live registers as
>    `(reg_index << 1) | 1`.
> 4. If the function performs a **combined allocation** (Comballoc), set
>    `frame_size |= 2` and append `num_allocs` + `alloc_lengths[]`
>    (`emitaux.ml:217-225`); `caml_garbage_collection` reads these
>    (`signals_nat.c:80-97`). For a simple one-allocation-per-site compiler you
>    can keep `frame_size & 2 == 0` and emit a single `caml_allocN`-style call.
> 5. Append all descriptors to a per-module `frametable` and register that
>    table's address in `caml_frametable[]`.

### 3.3 Local C roots (for C code that holds `value`s)

C functions that keep OCaml values across allocation points use the
`CAMLparam`/`CAMLlocal`/`CAMLreturn` macros (`caml/memory.h:294-469`). These
push a `struct caml__roots_block` (`memory.h:253-258`) onto the
`Caml_state->local_roots` singly-linked list; the GC scans that list at
`roots_nat.c:331-338` (minor) and `roots_nat.c:509-517` (major). If rukaml's
generated code is pure machine code (no C interop holding values), this list
stays empty and you can ignore it. If you do call into C stubs, those stubs
must use the macros (or `caml_register_global_root`).

### 3.4 Static global roots (`caml_globals`)

`caml_globals[]` is a 0-terminated array of pointers, one per compilation
unit, to that unit's `gc_roots` block (`asmcomp/cmm_helpers.ml:2617-2621`).
Each `gc_roots` block is itself a 0-terminated array of **addresses of
preallocated OCaml blocks** (`cmm_helpers.ml:2766-2773`); each such block's
fields are the roots. The scan (`roots_nat.c:265-274`) iterates
`caml_globals[i]` for `i <= caml_globals_inited`, then each block's fields.

`caml_globals_inited` (defined `roots_nat.c:239`) is incremented by the
compiler-generated `caml_program` entry point **after each unit's `entry`
function runs** (`cmm_helpers.ml:2580-2594`). This is how the GC learns how
many units' static roots are live.

> **What rukaml must emit:** a `caml_globals[]` array (0-terminated) pointing at
> per-module `gc_roots` arrays of preallocated-block addresses, a
> `caml_globals_map[]` marshaled blob (only needed by dynlink — can be a minimal
> valid marshal if you never dynlink), and a `caml_globals_inited` counter that
> your entry point bumps as modules initialize. If rukaml has no mutable global
> OCaml values, all of these can be trivially empty (`caml_globals = {0}`).

### 3.5 What the asm side stores in `Caml_state` (the GC's view of "now")

`caml_call_gc` (`amd64.S:315-411`) is the trampoline every allocation falls
into when `young_ptr` crosses `young_limit`. On entry it records:

- `Caml_state->last_return_address = *(intnat*)rsp` — the return address of the
  allocating frame (`amd64.S:319-320`).
- `Caml_state->bottom_of_stack = rsp + 8` (`amd64.S:321-322`).
- Builds the `gc_regs` array (13 int regs, §3.2) and sets
  `Caml_state->gc_regs = rsp` (`amd64.S:334-346`).
- Saves `young_ptr` (`%r15`) and all 16 xmm regs, calls
  `caml_garbage_collection` (`signals_nat.c:61`), restores everything, `ret`.

`caml_garbage_collection` (`signals_nat.c:61-99`) looks up the frame descriptor
for `last_return_address`, and either (a) does a **poll** —
`caml_process_pending_actions()` — if `num_allocs == 0`, or (b) performs the
allocation via `caml_alloc_small_dispatch` (`signals_nat.c:96-97`).

`caml_c_call` (`amd64.S:450-470`) is the OCaml→C trampoline: it pops the return
address into `last_return_address`, sets `bottom_of_stack = rsp`, saves
`young_ptr`, and `jmp *%rax`. This is how C code entered from OCaml keeps the
GC's stack view consistent.

---

## 4. Value / header representation assumptions

The GC makes hard assumptions about the in-memory representation
(`runtime/caml/mlvalues.h`, `runtime/caml/gc.h`):

### 4.1 Words and immediates

- A `value` is one machine word (`intnat`, 8 bytes on amd64).
- **Immediates are odd**: `Val_int(x) = (x << 1) | 1`; `Int_val(v) = v >> 1`
  (arithmetic shift). `Is_int(v) = (v & 1)`. Any even word is a **pointer** to a
  block (`Is_block`).
- Alignment: blocks are word-aligned; the GC relies on `Is_young`/`Is_in_heap`
  being decidable from the address alone via the page table (§4.4).

### 4.2 Block header layout (`mlvalues.h:91-114`)

A block begins with a `header_t` (one word). On amd64 (64-bit):

```
bits 63..10 : wosize  (number of payload words, excluding the header)
bits  9..8  : color   (see 4.3)
bits  7..0  : tag
```

`Make_header(wosize, tag, color)` (`gc.h:40-47`) packs these. `Hd_val(v)` reads
the header at `v - 8`. `Whsize_wosize(n) = n + 1` (header word included).

### 4.3 Colors (`gc.h:22-25`)

`Caml_white = 0`, `Caml_gray = 1`, `Caml_blue = 2`, `Caml_black = 3`, each
`<< 8` into the header. The major GC uses white→gray→black during marking
(`caml_darken`, `major_gc.c:278-313`); blue marks a block being evacuated by the
minor GC.

### 4.4 Tags (`mlvalues.h:198-365`)

The GC branches on the tag to decide whether to scan fields:

- `No_scan_tag = 251` — opaque, do not scan (also `Abstract_tag = 251`).
- `Forward_tag = 250`, `Infix_tag = 249` — special (infix pointers are adjusted
  in `caml_darken`, `major_gc.c:287-291`).
- `Object_tag = 248`, `Closure_tag = 247`, `Lazy_tag = 246` — scanned.
- `String_tag = 252`, `Double_tag = 253`, `Double_array_tag = 254`,
  `Custom_tag = 255` — not scanned as values.
- **Any tag `< No_scan_tag` (i.e. ≤ 250) is a "scannable" block** whose fields
  are OCaml values; the GC pushes it on the mark stack (`major_gc.c:303-305`) or
  oldifies its fields (`caml_oldify_one`, `minor_gc.c:189+`).

### 4.5 Closure layout (relevant if rukaml emits closures)

A closure block (`Closure_tag`) has `field 0 = code pointer`, `field 1 =
closinfo` (arity in the top 8 bits + environment offset), followed by the
environment. `caml_start_program`/`caml_callback*_asm` (`amd64.S:474-653`) read
`field 0` as the code pointer. If rukaml does not emit OCaml closures and calls
C directly, this is moot, but any value the GC sees with `Closure_tag` must obey
it.

### 4.6 Allocation & the write barrier

- Minor allocation is a bump pointer: `young_ptr -= whsize` in asm
  (`caml_alloc1/2/3/N`, `amd64.S:413-446`); when `young_ptr < young_limit` it
  jumps to `caml_call_gc`. `caml_alloc_small` (`alloc.c:61`) / the `Alloc_small`
  macro (`memory.h:220-243`) are the C-side equivalents.
- Major allocation: `caml_alloc_shr_aux` (`memory.c:463-510`) pulls from the
  free list (`caml_fl_allocate`), expands the heap if empty, and colors the new
  block black or white depending on `caml_gc_phase` (`memory.c:482-490`).
- **Write barrier** `caml_modify` (`memory.c:617-658`): when storing a value
  into a **major-heap** field, (1) if the new value is a young block, add the
  field pointer to the remembered set (`add_to_ref_table`); (2) if the phase is
  `Phase_mark` and the old value was a major block, `caml_darken` the old value.
  rukaml-generated stores into major-heap fields **must** go through
  `caml_modify` (or replicate this logic) or the GC will lose track of pointers.
  Stores into minor-heap fields need no barrier.

### 4.7 Size constants (`caml/config.h`)

`Page_log = 12`, `Page_size = 4096` (`config.h:189-190`);
`Max_young_wosize = 256` (`config.h:204`) — the largest block that fits in the
minor heap; `Minor_heap_min = 4096` words, `Minor_heap_def = 262144` words,
`Minor_heap_max = 1<<28` (`config.h:210-218`); `Heap_chunk_min = 15*Page_size`,
`Init_heap_def = 31*Page_size` (`config.h:223-232`); `Percent_free_def = 120`,
`Max_percent_free_def = 500`, `Major_window_def = 1` (`config.h:239-251`).
`Page_size` must stay a multiple of `sizeof(value)` and `Page_log` in [8,20].

---

## 5. Entry points & minimal init sequence for a bare C program

The canonical ordered sequence is `caml_startup_common`
(`startup_nat.c:106-163`). For a bare C host that drives the GC itself, the
minimal subset is:

```c
#include "caml/mlvalues.h"
#include "caml/memory.h"
#include "caml/stack.h"
#include "caml/gc_ctrl.h"
#include "caml/signals.h"
/* ... */

void rukaml_init_gc(void)
{
  /* 1. Allocate + zero the per-domain state (Caml_state). */
  caml_init_domain();                       /* domain.c:24 */

  /* 2. (Optional) honor OCAMLRUNPARAM. Sets caml_init_* globals. */
  caml_parse_ocamlrunparam();               /* startup_aux.c:103 */

  /* 3. Build the frame-descriptor hashtable from caml_frametable[].
         MUST run after rukaml has emitted/registered its frametables. */
  caml_init_frame_descriptors();            /* roots_nat.c:165 */

  /* 4. Set top_of_stack so stack-overflow detection has an upper bound. */
  char tos;
  Caml_state->top_of_stack = &tos;          /* startup_nat.c:134 */

  /* 5. Initialize the heaps: page table, minor heap, major heap. */
  caml_init_gc(caml_init_minor_heap_wsz, caml_init_heap_wsz,
               caml_init_heap_chunk_sz, caml_init_percent_free,
               caml_init_max_percent_free, caml_init_major_window,
               caml_init_custom_major_ratio, caml_init_custom_minor_ratio,
               caml_init_custom_minor_max_bsz, caml_init_policy);
                                          /* gc_ctrl.c:678 */

  /* 6. (Only if you have static data segments the GC must classify)
         register them as In_static_data in the page table, as init_static
         does (startup_nat.c:54-88). Skip if rukaml has no OCaml static data. */

  /* 7. Install signal handlers (SIGSEGV stack-overflow detection, etc.). */
  caml_init_signals();                      /* signals_nat.c:261 */
}
```

Notes on each step:

- **`caml_init_domain`** (`domain.c:24-94`) allocates `Caml_state` and zeroes
  every field, including `young_ptr = NULL`, `bottom_of_stack = NULL`,
  `last_return_address = 1`, `gc_regs = NULL`, `local_roots = NULL`,
  `backtrace_active = 0`. It calls `caml_alloc_minor_tables` (minor_gc.c:66) to
  set up the ref/ephe/custom tables.
- **`caml_init_gc`** (`gc_ctrl.c:678-725`) does, in order: clamp
  `major_size ≥ Heap_chunk_min` and round to a page;
  `caml_page_table_initialize(minor_bytes + major_bytes)`;
  `caml_set_minor_heap_size(...)` (allocates the minor arena, sets
  `young_start/end/alloc_*`, `young_trigger`, `young_ptr = young_alloc_end`,
  registers it `In_young` in the page table — `minor_gc.c:139-182`); sets
  `caml_percent_free`, `caml_percent_max`, allocation policy;
  `caml_init_major_heap(major_bsize)` (allocates the first major chunk,
  registers it `In_heap`, builds the initial free list, sets
  `caml_gc_phase = Phase_idle`, allocates the mark stack — `major_gc.c:1219-1263`);
  sets `caml_major_window` and the custom ratios.
- **`caml_init_frame_descriptors`** must come **after** rukaml's frametables are
  linked in and present in `caml_frametable[]`. If you register frametables
  lazily later, use `caml_register_frametable` (`roots_nat.c:173`) instead.
- **`caml_init_signals`** (`signals_nat.c:261-294`) sets up the SIGSEGV
  stack-overflow handler on an alternate stack (`SA_ONSTACK | SA_NODEFER`).
  You can skip it if you implement your own stack-limit check, but then deep
  recursion will segfault unrecoverably.
- The full `caml_startup_common` additionally calls `caml_init_atom_table`
  (bytecode-only, skippable for native), `caml_init_locale`,
  `caml_init_custom_operations`, `caml_init_backtrace`, `caml_debugger_init`,
  `caml_sys_init`, and finally `caml_start_program(Caml_state)`
  (`amd64.S:474`) which enters OCaml code. A foreign host replaces the last step
  with its own dispatch into rukaml-generated code.

**Entering rukaml-generated code.** Two options:

1. **Reuse `caml_start_program`** (`amd64.S:474`): it pushes callee-saves, loads
   `Caml_state` into `%r14`, builds the initial callback link + exception
   handler, sets `%r15 = young_ptr`, and calls the entry point in `%r12`. You
   would point it at a rukaml entry stub. This gives you the full
   callback-link/exception-pointer machinery for free.
2. **Write your own trampoline** that replicates `caml_start_program`'s
   prologue: save callee-saves, set `%r14 = Caml_state`, push a
   `caml_context`-shaped callback link (gc_regs, last_return_address,
   bottom_of_stack), set `%r15 = Caml_state->young_ptr`, establish
   `Caml_state->exception_pointer`, then jump to rukaml code. Option 1 is far
   less error-prone.

**Allocation from rukaml code.** Emit calls to `caml_alloc1/2/3/N`
(`amd64.S:413-446`) for minor allocation (they handle the GC trigger inline) and
`caml_alloc_shr` (`memory.c:535`) for major allocation. For C-side allocation use
`caml_alloc`/`caml_alloc_small` (`alloc.c:35/61`).

**Long-running C / rukaml code that must not miss GC triggers.** Poll with
`caml_process_pending_actions()` (`signals.c:329`) or
`caml_check_urgent_gc(Val_unit)` (`minor_gc.c:571`) at safe points. The
`caml_something_to_do` flag + `young_limit` manipulation
(`caml_set_action_pending`, `signals.c:109-118`) is what forces the next
allocation to hit the GC.

---

## 6. Quirks & pitfalls when driving the GC from foreign code

1. **`caml_garbage_collection` must only be called from the asm trampoline.**
   Its comment (`signals_nat.c:52-59`) is explicit: it may trigger OCaml
   callbacks / context switches, so it must run with the full register + stack
   context that `caml_call_gc` saves. Never call it from arbitrary C.

2. **Every allocation site needs a frame descriptor.** If rukaml emits an
   allocation (`caml_alloc*`/`caml_call_gc`) at a return address that has no
   `frame_descr` in `caml_frame_descriptors`, the GC's lookup loop
   (`roots_nat.c:293-297`, `signals_nat.c:69-73`) **loops forever** (it probes
   until `d->retaddr == last_return_address` with no failure case). This is the
   single most likely way to hang. Emit a descriptor for *every* such site, or
   route through a descriptor-bearing wrapper.

3. **`frame_size` must be 16-aligned and include the return address.** The walk
   does `sp += frame_size & 0xFFFC` then reads `*(sp-8)`. A mis-sized frame
   makes the GC read a garbage return address → infinite loop or wild scan.
   Match `asmcomp/amd64/emit.mlp:71-79` exactly.

4. **Register roots use the fixed `gc_regs` order** (§3.2). If rukaml's
   register allocator keeps a live value in a register at an allocation point,
   it must be listed as an odd `live_ofs`. Forgetting a register root is a
   classic source of "random" corruption: the GC collects a value that is still
   live in a register.

5. **The write barrier is mandatory for major-heap stores.** Plain `mov` of an
   OCaml value into a major-heap field bypasses `caml_modify`
   (`memory.c:617`) and breaks both the remembered set (major→minor) and
   mark-phase correctness (major→major overwrite). Either emit `caml_modify`
   calls or inline its two-condition logic.

6. **`caml_memprof_young_trigger` is a live global even with memprof "off".**
   `signals.c:239` (`caml_update_young_limit`) and `minor_gc.c:546`
   (`caml_alloc_small_dispatch`) read it unconditionally. If you drop
   `memprof.c`, you must define the global and keep it ≥ `young_alloc_start`
   (initialize to `young_alloc_start` after `caml_init_gc`), or those comparisons
   misbehave.

7. **`caml_globals_inited` gates the static-root scan.** The minor scan only
   covers `caml_globals[i]` for `i <= caml_globals_inited`
   (`roots_nat.c:265-267`). If your entry point doesn't bump
   `caml_globals_inited` as modules initialize, static roots from later modules
   are invisible to minor collections (major collections scan all of
   `caml_globals`, `roots_nat.c:414`, so the bug is subtle and generational).

8. **The page table is the address classifier.** `Is_young`/`Is_in_heap`
   (`caml/address_class.h`) consult `caml_page_table`. Anything the GC might
   dereference as a value (minor arena, major chunks, static data) **must** be
   registered via `caml_page_table_add` with the right class, or `caml_darken`
   / `caml_oldify_one` will misclassify pointers. `caml_init_gc` registers the
   minor + major arenas; you must register any static data yourself
   (`init_static`, `startup_nat.c:63-70`).

9. **A major cycle can only start on an empty minor heap.** `caml_gc_dispatch`
   (`minor_gc.c:475-485`) forces a minor collection before a major slice when
   `caml_gc_phase == Phase_idle`. Don't try to start a major cycle manually
   while the minor heap is dirty.

10. **`young_ptr` lives in `%r15` and is the allocation pointer.** rukaml code
    must treat `%r15` as the GC's bump pointer (callee-saved across OCaml calls
    by convention). C code that allocates must go through
    `caml_alloc_small`/`caml_alloc` so `young_ptr` and `young_limit` stay
    consistent; hand-rolling `subq $N, %r15` without the limit check skips GC
    triggers.

11. **Exception pointer / callback link are stack-embedded.**
    `Caml_state->exception_pointer` points into the current stack
    (`amd64.S:491-495`); raising an exception cuts the stack to it
    (`caml_raise_exn`, `amd64.S:524-553`). If rukaml implements its own
    exception model it must either integrate with this (push/pop the handler)
    or keep `exception_pointer` valid at all times or `caml_raise_*` will
    corrupt the stack.

12. **`caml_stash_backtrace` is referenced by `amd64.S` unconditionally at link
    time** (`amd64.S:547,586`) even though it is only *called* when
    `backtrace_active != 0`. If you drop `backtrace_nat.c`, provide a no-op
    `caml_stash_backtrace(value,uintnat,char*,char*)` or the link fails.

13. **Single-threading assumption is real, not just a config flag.** The 4.14
    runtime still carries domain/lock scaffolding, but the GC is not
    multi-threaded-safe without the `caml_domain_state` locking that systhreads
    provides. Keep it single-threaded; do not call into the GC from a second
    OS thread without the full domain machinery.

14. **`Caml_state` is a global pointer, not a thread-local, in this build.**
    All GC state hangs off `Caml_state` (`domain.c:22`). The asm accesses it via
    `%r14` (`amd64.S:122`), which `caml_start_program`/`caml_c_call`/callbacks
    load. Any rukaml code that calls the GC must have `%r14` set (or go through
    a trampoline that sets it).

15. **`caml_init_frame_descriptors` sizing.** The hashtable is sized to
    `2 * num_descr` (`roots_nat.c:146-147`). If you register a huge number of
    frametables incrementally via `caml_register_frametable`, the table
    re-hashes on growth (`roots_nat.c:136-155`) — correct but not free. Batch
    your descriptors into `caml_frametable[]` before the single
    `caml_init_frame_descriptors` call when possible.

16. **No-naked-pointers vs. page-table mode.** `caml_darken` compiles two ways
    (`major_gc.c:280-284`): with `NO_NAKED_POINTERS` it trusts that
    non-heap pointers look like black headers; otherwise it checks
    `Is_in_heap`. The default build uses the page table (`Is_in_heap`), which is
    why §6.8 matters. Don't mix the two modes.

---

## 7. What rukaml actually does (implementation notes)

This section records the decisions taken when the GC was actually integrated
(`back/amd64/`), including places where the implementation deliberately
deviates from the "full" OCaml contract described in §3, and the quirks that
bit us along the way.

### 7.1 Entry point

The compiled program's entry is named **`caml_program`** (not `main`). The C
entry point lives in **`back/amd64/rukaml_main.c`** (a separate translation
unit from `rukaml_stdlib.c`, so the C unit test can link the stdlib without a
clashing `main` — see §7.10):

```c
int main(int argc, char **argv) {
  rukaml_caml_init(argc, argv);          /* caml_init_domain, caml_parse_ocamlrunparam,
                                            caml_init_frame_descriptors, top_of_stack,
                                            caml_init_gc, caml_init_signals */
  value res = caml_start_program(Caml_state);
  return (int)Int_val(res);
}
```

`caml_start_program` (`amd64.S:474`) is reused verbatim: it saves callee-saves,
loads `Caml_state` into `%r14`, sets `%r15 = young_ptr`, pushes the initial
callback link + exception handler, and calls the entry point. The program's
(tagged) result becomes the process exit code.

### 7.2 Every rukaml→C call goes through `caml_c_call`

`Frame.emit_c_call` (`amd64_impl.ml`) replaces every bare `call` to a C symbol:

```asm
mov r15, [r14+8]      ; sync alloc ptr with Caml_state->young_ptr
lea rax, [rel target]
call caml_c_call
gc_ret_N:              ; return-address label -> frame descriptor
```

Two reasons:

1. **GC stack view.** If the C function (directly or transitively) triggers a
   GC, `bottom_of_stack` / `last_return_address` must describe the stack as
   seen from the OCaml side. `caml_c_call` sets `bottom_of_stack = rsp` and
   `last_return_address` to the return address *into the OCaml caller*, so the
   C frame itself sits **below** `bottom_of_stack` and is never walked; the
   walk proceeds up through the OCaml frames above it.
2. **`r15` synchronization.** rukaml allocates through C (`caml_alloc`), which
   advances `Caml_state->young_ptr` but not `%r15`. `caml_c_call` stores `%r15`
   back into `young_ptr` on entry, so we reload `r15` from `young_ptr` first;
   otherwise the next asm allocation would double-allocate the words the C
   allocation already consumed.

Calls to other rukaml (OCaml-side) functions use `Frame.emit_call`, which is a
plain `call` + return-address label (their frames are walked via descriptors).

### 7.3 Coarse frame descriptors (deliberate deviation from §3.2)

The "full" contract (§3.2) asks for *precise* `live_ofs`: only the slots/regs
that actually hold live values. rukaml instead emits a **coarse** descriptor:
**every even stack slot** of the frame is a root, and **no register roots**.

```ocaml
(* Frame.record, amd64_impl.ml *)
let fs = max 16 (d + 8) in                 (* exact frame size, a multiple of 8 *)
let nslots = max 0 (fs / 8 - 1) in
let stack_ofs = List.init nslots (fun i -> i * 8) in
descs := { retaddr_label; frame_size = fs; live_ofs = stack_ofs } :: !descs
```

Note the frame size must be **exact**, not rounded up: the walk advances `sp`
by `frame_size & 0xFFFC` and then reads the next return address at `sp - 8`.
An oversized frame makes the walk read a garbage return address (§6.3).

Why no register roots: a register root is scanned via
`Caml_state->gc_regs[ofs >> 1]`, but `gc_regs` is only populated by
`caml_call_gc` (the allocation trampoline). rukaml's allocation points are C
calls entered via `caml_c_call`, which **does not** populate `gc_regs` — a
register root would dereference `NULL`. Coarse stack roots are sound *provided
two invariants hold*:

- **I1.** Every live OCaml value is present in an `rbp`-relative stack slot at
  every allocation point (a value copied into a caller-saved register for a C
  call is still in its slot).
- **I2.** Every stack slot the GC may scan holds either a valid value or
  `Val_unit` (0) — **never uninitialized garbage**. See §7.4.

The cost is scanning dead slots (each is read and tested by
`caml_oldify_one` / `caml_darken`); the benefit is that codegen never has to
track liveness across allocation points.

### 7.4 The killer quirk: coarse scan + uninitialized slots = heap corruption

**Symptom.** `gc.run_gc_many_times` segfaulted in the major sweep
(`bf_remove` ← `bf_merge_block` ← `sweep_slice` ← `caml_major_collection_slice`
← `caml_gc_dispatch` ← `caml_minor_collection`). The major free list
contained ~30 blocks of `wosize=0 tag=27` (header `0x31b`) — impossible
allocation sizes, i.e. **garbage promoted as if it were a young block**.

**Root cause.** With a coarse `live_ofs`, `caml_oldify_one` reads *every* stack
slot as a candidate root. Slots that were never written hold stale stack
garbage. If that garbage is even, 8-aligned and inside the young arena, the GC
believes it is a young block and "promotes" it to the major heap — copying a
bogus header into a major block and corrupting the free list. In a
non-`DEBUG` build `CAMLassert_young_header` is a no-op, so the garbage is
promoted unchecked. (A huge minor heap does **not** help: the trigger is one
poisoned slot, not promotion volume.)

**Fix.** Zero-initialize every local slot in the function prologue
(`allocate_locals`, `amd64_impl.ml`), so any scanned garbage is `Val_unit` —
an immediate the GC ignores:

```asm
mov rax, N            ; N = number of local slots (incl. padding)
mov r8, rsp
xor edx, edx
zero_locals_K:
  mov [r8], rdx
  add r8, 8
  dec rax
  jnz zero_locals_K
```

This is invariant **I2** from §7.3. It is cheap (one store per slot, once per
call) and makes the coarse scan sound. If rukaml ever switches to *precise*
descriptors, this zeroing can be dropped.

**Lesson.** A coarse (conservative) root scan is only as sound as the
guarantee that "non-root" memory cannot masquerade as a heap pointer. OCaml's
own backend never needs this because its descriptors are precise; a foreign
compiler taking the coarse shortcut **must** initialize its stack slots.

### 7.5 `caml_frametable` must include the runtime's own frametable

`caml_frametable` is a 0-terminated array of frametable pointers. The walk
terminates when it hits the descriptor with `frame_size == 0xFFFF` (the
callback-link sentinel) — and that descriptor lives in
**`caml_system__frametable`**, emitted by the vendored `amd64.S`. It marks the
return address inside `caml_start_program` (the top of the program). If
`caml_frametable` lists only rukaml's own frametable, the walk reaches
`caml_start_program`'s return address, finds no descriptor, and **loops
forever** (the lookup has no failure case, §6.2). `Frame.emit_frametable`
therefore always emits:

```asm
caml_frametable:
  dq frametable                  ; rukaml's own (if any)
  dq caml_system__frametable     ; the 0xFFFF sentinel — REQUIRED
  dq 0
```

### 7.6 The `value` type clash (and the manual-declaration workaround)

OCaml's headers define `value` as an integer word (`typedef intnat value`);
rukaml's stdlib defines it as a pointer (`typedef uint64_t *value`). Including
the OCaml headers in `rukaml_stdlib.c` is therefore impossible. Instead the
runtime entry points are **declared manually** (ABI-compatible — both are
pointer-sized words):

```c
extern value caml_alloc(int wosize, int tag);
extern value caml_start_program(struct caml_domain_state *);
extern void caml_init_gc(uintnat, uintnat, uintnat, uintnat, uintnat,
                         uintnat, uintnat, uintnat, uintnat, uintnat);
/* ... */
```

Consequences:

- Struct-field access into `Caml_state` must use **hardcoded offsets**
  (e.g. `top_of_stack` at byte offset 200, verified against the 4.14.2
  `domain_state.tbl`). Fragile across OCaml versions — re-verify on upgrade.
- Code that *needs* the OCaml headers (e.g. reading `Caml_state->stat_*`) must
  live in a separate translation unit that is compiled **inside** the vendored
  GC (`ocaml_gc/`), where the headers are available. That is
  `ocaml_gc/rukaml_gc_stats.c` (§7.8).

### 7.7 Link stubs (`back/amd64/caml_stubs.c`)

The vendored GC references a handful of symbols that belong to the rest of the
OCaml runtime (not the GC). Since the test suite does not exercise exceptions
or C→OCaml callbacks, `caml_stubs.c` provides minimal definitions:

- `caml_exn_*` constants (12 of them, normally in `fail_nat.c`);
- `caml_apply2` / `caml_apply3` (used by `caml_callback2/3_asm`);
- `caml_globals[] = {0}` and `caml_globals_map[] = {0}` (the static-root
  tables; rukaml has no OCaml static data, so they stay empty — see §6.7).

These must be upgraded to real implementations before exceptions or
C→OCaml callbacks are used.

### 7.8 GC statistics

`ocaml_gc/rukaml_gc_stats.c` (compiled as part of the vendored GC, so it can
include the OCaml headers) exposes the collection counters:

```c
void rukaml_gc_get_stats(unsigned long *minor_collections,
                         unsigned long *major_collections);
```

`rukaml_gc_print_stats` (in `rukaml_stdlib.c`) prints:

```
GC statistics
Total allocations: N(words)
Minor collections: M
Major collections: K
```

`Total allocations` is a **rukaml-side counter** (`rukaml_total_allocated_words`),
incremented in `rukaml_alloc_block` / `rukaml_alloc_block_major`. The OCaml GC's
own `stat_minor_words` only counts words already swept by a minor collection
(it omits words still outstanding in the young arena), so it is not a stable
"total allocated" figure.

### 7.9 Retirement of the legacy two-bank compactor

The old collector (`dfs`, `is_old_bank`, `is_backup_bank`, the `main_bank` /
`backup_bank` fields, `HEAP_SIZE`, the color macros) is deleted from
`back/amd64/rukaml_stdlib.c`. The old static-root registry
(`add_gc_static_root` and friends) is deleted too: its call sites now use
`caml_register_global_root` directly (e.g. `rukaml_init_argv` registers
`rukaml_sys_argv` as a global C root). The rv64 backend keeps its own copy of
the old collector (untouched, out of scope).

### 7.10 The C unit test

`back/amd64/stdlib_cunit.{c,t}` is a CUnit test of `rukaml_print_int`. It was
disabled during the GC swap and then re-enabled. Three things had to change:

1. **`main` moved out of the stdlib.** The test links `rukaml_stdlib.o` and
   provides CUnit's own `main`, so the stdlib must not define `main`. The C
   entry point now lives in `back/amd64/rukaml_main.c` (§7.1); the compiled
   programs link `rukaml_main.o` alongside `rukaml_stdlib.o`.
2. **The test initializes the runtime.** It calls `rukaml_caml_init` before
   allocating, so `caml_alloc` (via `rukaml_alloc_closure`) has a live
   `Caml_state`. C-side `caml_alloc` works without the `%r15` allocation
   pointer (it drives `Caml_state->young_ptr` directly); `%r15` is only needed
   by the asm `caml_alloc1/2/3/N` path.
3. **The stubs were trimmed.** The test links the real `ocaml_gc.a` +
   `caml_stubs.o`, so the old `caml_exn_*` / `caml_apply2/3` / `caml_globals`
   stubs (which would now duplicate real symbols) were removed. It still
   provides `caml_program` (referenced by name from `caml_start_program`) and
   `caml_frametable`.

**Latent upstream bug found this way.** `caml_frametable` must be
**non-empty**: `caml_init_frame_descriptors` builds a linked list from it and
`init_frame_descriptors` (`roots_nat.c:159`) dereferences the list tail, which
is NULL for an empty table. Real programs never hit this (the runtime always
ships a frametable), but the test does, so it supplies a single
zero-descriptor frametable. The vendored GC is left unpatched.

### 7.11 Debug instrumentation

The vendored GC files are kept **byte-identical to upstream 4.14.2** (verified
by `diff` against `ocaml-4.14.2/runtime/`); the only addition is
`ocaml_gc/rukaml_gc_stats.c` (§7.8). During development, `RUKAML_DBG_*`-gated
prints were temporarily added to `roots_nat.c` (stack walk), `major_gc.c` /
`memory.c` (sweep + allocation log) and `freelist.c` to diagnose §7.4; they
were removed once the root cause was found, to keep the vendored tree
upgrade-friendly. The codegen-side `RUKAML_FRAME_DEBUG` (frame-descriptor
bookkeeping in `amd64_impl.ml`) and the `RUKAML_DBG_CCALL` print in
`rukaml_stdlib.c` remain as cheap, env-gated diagnostics.

---

## Quick reference: the symbols a foreign host actually touches

| Purpose | Symbol | Defined in |
|---|---|---|
| Init domain state | `caml_init_domain` | `domain.c:24` |
| Init frame descriptors | `caml_init_frame_descriptors` | `roots_nat.c:165` |
| Init heaps | `caml_init_gc` | `gc_ctrl.c:678` |
| Init signals | `caml_init_signals` | `signals_nat.c:261` |
| Enter OCaml/rukaml code | `caml_start_program` | `amd64.S:474` |
| Minor alloc (asm) | `caml_alloc1/2/3/N` | `amd64.S:413-446` |
| Major alloc (C) | `caml_alloc_shr` | `memory.c:535` |
| C alloc | `caml_alloc` / `caml_alloc_small` | `alloc.c:35/61` |
| Write barrier | `caml_modify` | `memory.c:617` |
| Register global C root | `caml_register_global_root` | `globroots.c:71` |
| Poll for pending GC | `caml_process_pending_actions` | `signals.c:329` |
| Urgent GC check | `caml_check_urgent_gc` | `minor_gc.c:571` |
| Extra root hook | `caml_scan_roots_hook` | `roots_nat.c:36` |
| Force minor collection | `caml_minor_collection` | `minor_gc.c:565` |
