#include <CUnit/CUnit.h>
#include <CUnit/Basic.h>
#include "rukaml_stdlib.h"

/* Frame table (normally emitted by the codegen). The unit test links no
   generated code, so provide a table with a single zero-descriptor entry.
   It must be NON-empty: caml_init_frame_descriptors builds a linked list
   from caml_frametable and init_frame_descriptors dereferences the list
   tail, which is NULL for an empty table (a latent upstream assumption that
   real programs never violate, since the runtime always ships a frametable).
   Zero descriptors is fine: the test allocates only a handful of words and
   never triggers a collection, so the stack is never walked. */
static unsigned long minimal_frametable[] = {0};
unsigned long *caml_frametable[] = { minimal_frametable, 0 };

/* The compiled-program entry point (normally emitted by the codegen).
   caml_start_program references it by name, so a definition is required to
   link. The unit test never enters it (it calls rukaml_caml_init directly,
   not main), so the body is unreachable; it returns Val_int(0). */
unsigned long caml_program(void) { return 1; }

static void test_print_int(void)
{
    static char *argv[] = {"test"};
    /* Initialize the OCaml runtime (the GC) before allocating. The test
       drives real allocations through caml_alloc, so Caml_state must be set
       up. This is the same init sequence the compiled programs' main runs. */
    rukaml_caml_init(1, argv);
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
