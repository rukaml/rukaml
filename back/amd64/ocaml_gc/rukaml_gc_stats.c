/* Expose the OCaml 4.14 GC's collection counters to the rukaml runtime.
   This file is compiled as part of the vendored GC (see build_ocaml_gc.sh),
   so it can include the OCaml headers and read Caml_state directly. The
   rukaml runtime (rukaml_stdlib.c) declares the entry point manually to
   avoid the `value` type clash with its own pointer-based `value`. */

#include "caml/mlvalues.h"
#include "caml/memory.h"
#include "caml/domain_state.h"

void rukaml_gc_get_stats(unsigned long *minor_collections,
                         unsigned long *major_collections)
{
  *minor_collections = (unsigned long)Caml_state->stat_minor_collections;
  *major_collections = (unsigned long)Caml_state->stat_major_collections;
}
