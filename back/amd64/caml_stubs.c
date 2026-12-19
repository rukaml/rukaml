/* Stubs for OCaml runtime symbols that the vendored GC references but that
   are not part of the GC proper (they live in other parts of the OCaml
   runtime that we did not vendor). The current test suite does not exercise
   exceptions or C-to-OCaml callbacks, so these stubs are sufficient to link.
   They will need real implementations if those features are used. */

typedef unsigned long caml_value;

/* Exception constants (normally defined in runtime/fail_nat.c). */
caml_value caml_exn_Out_of_memory = 0;
caml_value caml_exn_Sys_error = 0;
caml_value caml_exn_Failure = 0;
caml_value caml_exn_Invalid_argument = 0;
caml_value caml_exn_End_of_file = 0;
caml_value caml_exn_Division_by_zero = 0;
caml_value caml_exn_Not_found = 0;
caml_value caml_exn_Match_failure = 0;
caml_value caml_exn_Sys_blocked_io = 0;
caml_value caml_exn_Stack_overflow = 0;
caml_value caml_exn_Assert_failure = 0;
caml_value caml_exn_Undefined_recursive_module = 0;

/* Apply functions (normally defined in the OCaml bytecode/native runtime).
   Used by caml_callback2/3_asm; not exercised by the current test suite. */
caml_value caml_apply2(caml_value f, caml_value a) { (void)f; (void)a; return 0; }
caml_value caml_apply3(caml_value f, caml_value a, caml_value b) { (void)f; (void)a; (void)b; return 0; }

/* Global-roots table (normally emitted by the OCaml code generator). The
   generated code registers global roots via caml_register_global_root, which
   populates this table at runtime. */
caml_value *caml_globals[] = {0};
char caml_globals_map[] = {0};
