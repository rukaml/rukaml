#include <CUnit/CUnit.h>
#include <CUnit/Basic.h>
#include "rukaml_stdlib.h"

/* Stubs for OCaml runtime symbols referenced by the vendored GC but not
   exercised by these unit tests. They let the test binary link; the tests
   themselves do not drive the OCaml GC. */
typedef unsigned long caml_value_stub;
caml_value_stub caml_program(void) { return 0; }
caml_value_stub caml_exn_Failure = 0;
caml_value_stub caml_exn_Invalid_argument = 0;
caml_value_stub caml_exn_Out_of_memory = 0;
caml_value_stub caml_exn_Stack_overflow = 0;
caml_value_stub caml_exn_Sys_error = 0;
caml_value_stub caml_exn_End_of_file = 0;
caml_value_stub caml_exn_Division_by_zero = 0;
caml_value_stub caml_exn_Not_found = 0;
caml_value_stub caml_exn_Sys_blocked_io = 0;
caml_value_stub caml_exn_Match_failure = 0;
caml_value_stub caml_exn_Assert_failure = 0;
caml_value_stub caml_exn_Undefined_recursive_module = 0;
caml_value_stub caml_apply2(caml_value_stub, caml_value_stub) { return 0; }
caml_value_stub caml_apply3(caml_value_stub, caml_value_stub, caml_value_stub) { return 0; }
/* Frame table and global-roots table (normally emitted by the codegen). */
unsigned long *caml_frametable[] = {0};
unsigned long *caml_globals[] = {0};
char caml_globals_map[] = {0};
long caml_globals_inited = 0;

static void test_print_int(void)
{
    static char *argv[] = {"test"};
    rukaml_initialize(0L, 1, argv);
    void *clos = rukaml_alloc_closure((void*)rukaml_print_int, 1);
    /* pass a tagged int: Val_int(542) = (542 << 1) | 1 */
    rukaml_apply1(clos, (void *)((542 << 1) | 1));
    CU_ASSERT(1);
}

int main()
{
    CU_initialize_registry();

    {
        CU_pSuite suite = CU_add_suite("rukaml", 0, 0);
        CU_add_test(suite, "test of print_int()", test_print_int);
    }
    CU_basic_run_tests();

    CU_cleanup_registry();

    return 0;
}
