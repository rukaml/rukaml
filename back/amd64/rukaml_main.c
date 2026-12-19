/* The C entry point for rukaml AMD64 programs.
   Kept in a separate translation unit from rukaml_stdlib.c so that the C
   unit test (stdlib_cunit) can link rukaml_stdlib.o without pulling in a
   second `main` that would clash with CUnit's own. */
#include <stdint.h>

#include "rukaml_stdlib.h"

#if __amd64__
#define Int_val(n) (((int64_t)(n)) >> 1)
#endif

struct caml_domain_state;
extern struct caml_domain_state *Caml_state;
extern value caml_start_program(struct caml_domain_state *);

/* Initialize the OCaml runtime and hand control to the compiled program
   (caml_program) via caml_start_program. The program's (tagged) result
   becomes the process exit code. */
int main(int argc, char **argv) {
  rukaml_caml_init(argc, argv);
  value res = caml_start_program(Caml_state);
  return (int)Int_val(res);
}
