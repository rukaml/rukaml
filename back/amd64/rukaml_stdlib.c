#include <assert.h>
#include <inttypes.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "rukaml_stdlib.h"

/* OCaml 4.14 runtime (vendored in ocaml_gc/). The GC owns all heap
   allocation; rukaml's legacy two-bank collector is retired.
   We declare the runtime entry points manually (rather than including the
   OCaml headers) because the OCaml headers define `value` as an integer
   word, which conflicts with rukaml's pointer-based `value`. The underlying
   representation is the same (a pointer-sized word), so the declarations are
   ABI-compatible. */
typedef unsigned long uintnat;

/* Allocation (minor and major heap). wosize is the payload word count
   (excluding the header word); tag is the block tag. */
extern value caml_alloc(int wosize, int tag);
extern value caml_alloc_shr(int wosize, int tag);
/* Write barrier for stores into (possibly major-heap) blocks. */
extern void caml_modify(value *ptr, value newval);
/* Register a global root (a pointer to a word that holds a value). */
extern void caml_register_global_root(value *root);
/* Runtime initialization. */
extern void caml_init_domain(void);
extern void caml_parse_ocamlrunparam(void);
extern void caml_init_frame_descriptors(void);
extern void caml_init_gc(uintnat minor_size, uintnat major_size,
                         uintnat major_incr, uintnat percent_fr,
                         uintnat percent_m, uintnat window, uintnat custom_maj,
                         uintnat custom_min, uintnat custom_bsz, uintnat policy);
extern void caml_init_signals(void);
extern void caml_minor_collection(void);
/* Collection counters, exposed by the vendored GC (ocaml_gc/rukaml_gc_stats.c). */
extern void rukaml_gc_get_stats(unsigned long *minor_collections,
                                unsigned long *major_collections);
/* GC tuning knobs (set by caml_parse_ocamlrunparam). */
extern uintnat caml_init_minor_heap_wsz;
extern uintnat caml_init_heap_wsz;
extern uintnat caml_init_heap_chunk_sz;
extern uintnat caml_init_percent_free;
extern uintnat caml_init_max_percent_free;
extern uintnat caml_init_major_window;
extern uintnat caml_init_custom_major_ratio;
extern uintnat caml_init_custom_minor_ratio;
extern uintnat caml_init_custom_minor_max_bsz;
extern uintnat caml_init_policy;
/* The current domain state (set by caml_init_domain). */
struct caml_domain_state;
extern struct caml_domain_state *Caml_state;
/* Defined in the vendored amd64.S; not declared in a public header. */
extern value caml_start_program(struct caml_domain_state *);

/* #define clean_errno() (errno == 0 ? "None" : strerror(errno))
#define log_error(M, ...) fprintf(stderr, "[ERROR] (%s:%d: errno: %s) " M "\n",
__FILE__, __LINE__, clean_errno(), ##__VA_ARGS__)
#define assertf(A, M, ...)       \
  if (!(A))                      \
  {                              \
    log_error(M, ##__VA_ARGS__); \
    fflush(stderr);              \
    assert(A);                   \
  } */

#define DEBUG
#undef DEBUG

static uint64_t log_level = 0;

#define logGC(...)                                                             \
  if (log_level & 0x800)                                                       \
  printf(__VA_ARGS__)

#if __amd64__
typedef int64_t rukaml_int_t;
typedef uint64_t rukaml_uint_t;
#define Int_val(n) (((int64_t)(n)) >> 1)
#define Val_int(n) ((value)((((int64_t)(n)) << 1) | 1))
#define Field(dest, idx) *((value *)dest + idx)
const size_t rukaml_word_size = 8;
#define PRIxVAL "lx"
#define PRIdVAL "ld"

// OCaml 4.14 block header: wosize << 10 | color (bits 8-9) | tag (bits 0-7).
// The size field is the WOSIZE (payload word count, excluding the header
// word), exactly as OCaml's Make_header stores it. Blocks are allocated by
// caml_alloc/caml_alloc_shr, which write this header.
// Payload word count (excludes the header word).
#define SIZE(ptr) (((* ((uint64_t *)ptr - 1)) >> 10))
#define TAG(ptr) (*((uint64_t *)ptr - 1) & 0xFF)

#define Set_field(dest, idx, newval) *((value *)dest + idx) = newval

#define Clo_code(ans) (Field(ans, 0))
#define Clo_arity(ans) (Field(ans, 1))
#define Clo_received(ans) (Field(ans, 2))
#define Clo_arg(ans, i) (Field(ans, 3 + i))

#define Set_clo_code(ans, code) (ans[0] = code)
#define Set_clo_arity(ans, v) Set_field(ans, 1, v)
#define Set_clo_received(ans, v) Set_field(ans, 2, v)
#define Set_clo_arg(ans, i, v) Set_field(ans, 3 + i, v)
#endif

#define ARGS_IN_REGISTERS 5

// These two macroses are needed if we have va_arg function, but we are passed arguments via real Calling Convention
#define INIT_EXTRA_ARGS(start_value) void** extra_args; size_t argc_counter = start_value  
#define VA_ARG(var, va_list, type) \
  if (argc_counter == ARGS_IN_REGISTERS) \
    extra_args = va_arg(va_list, void **); \
  type var = (argc_counter < ARGS_IN_REGISTERS) \
    ? va_arg(va_list, type) \
    : (type)(uintptr_t)extra_args[argc_counter - ARGS_IN_REGISTERS]; \
  argc_counter++

// For convenient addressing of arguments
#define CC_GET(reg_args, regs_amount, extra_args, i) \
((i < regs_amount) ? (reg_args[i]) : (extra_args[i - regs_amount]))

#define CC3_GET(reg_args, extra_args, i) CC_GET(reg_args, 3, extra_args, i)


#define MAX_STRING_FROM_STDIN (2 << 15)

const uint8_t Tuple_tag = 0;
const uint8_t Array_tag = 1;
const uint8_t String_tag = 252;
const uint8_t Closure_tag = 247;
const uint8_t Extra_args_tag = 243;

void __mk_err_fatal(const char *file, int line, const char *msg) {
  fprintf(stderr, "[fatal] file=%s line=%d msg=\"%s\"\n", file, line, msg);
  fflush(stderr);
  exit(1);
}

void __mk_err_warning(const char *file, int line, const char *msg) {
  fprintf(stderr, "[warning] file=%s line=%d msg=\"%s\"\n", file, line, msg);
}

#define mk_err_fatal(msg) __mk_err_fatal(__FILE__, __LINE__, msg)
#define mk_err_warning(msg) __mk_err_warning(__FILE__, __LINE__, msg)

uint64_t allocated_closures = 0;

/* Cumulative count of payload words handed out by rukaml_alloc_block /
   rukaml_alloc_block_major. The OCaml GC's own stat_minor_words only counts
   words that have already been swept by a minor collection (it omits the
   words still outstanding in the young arena), so we keep our own counter to
   report a stable "total allocated" figure. */
static uint64_t rukaml_total_allocated_words = 0;

static void *rukaml_sys_argv = NULL; // private field

void *rukaml_argv(void) // public getter
{
  return rukaml_sys_argv;
}

static void *rukaml_string_of_cstr(const char *cstr) {
  size_t len = strlen(cstr);
  size_t payload_words = (len + 7) / 8;
  void **str_block = rukaml_alloc_block(payload_words + 1, String_tag);
  memcpy(str_block, cstr, len);
  ((uint64_t *)str_block)[payload_words] = len;
  return str_block;
}

void rukaml_init_argv(int argc, char **argv) {
  if (argc < 1) {
    mk_err_fatal("argc < 1");
  }

#ifdef DEBUG
  printf("[debug] rukaml initialization: argc = %d\n", argc);
#endif

  void **arr = (void **)rukaml_alloc_block(argc, Array_tag);
  for (int n = 0; n < argc; n++) {
    char *nth = rukaml_string_of_cstr(argv[n]);
#ifdef DEBUG
    printf("[debug] rukaml initialization: argv[%d] = %s\n", n, nth);
#endif
    arr[n] = nth;
  }

  rukaml_sys_argv = arr;
  // sys_argv holds heap blocks, so it must be a GC root.
  caml_register_global_root((value *)&rukaml_sys_argv);
}

/* The C argv, stashed by rukaml_caml_init so that rukaml_init_argv (called
   later from the OCaml program, once the allocation pointer is live) can
   build the argv array. */
static int rukaml_c_argc = 0;
static char **rukaml_c_argv = NULL;

/* Build the argv array from the stashed C argv. Must be called from the
   OCaml program (via caml_c_call) so that the allocation pointer (r15) is
   set up. */
void rukaml_init_argv_from_globals(void) {
  rukaml_init_argv(rukaml_c_argc, rukaml_c_argv);
}

/* Initialize the OCaml 4.14 runtime (the GC). This must be called before
   caml_start_program. It does not allocate from the OCaml heap. */
void rukaml_caml_init(int argc, char **argv) {
  setbuf(stdout, NULL);
  {
    char *env = getenv("RUKAMLRUNPARAM");
    if (env) {
      char *temp;
      temp = strtok(env, ",");
      while (temp != NULL) {
        if (strlen(temp) <= 2 || temp[1] != '=')
          continue;

        switch (temp[0]) {
        case 'v': {
          uint64_t v = strtol(temp + 2, (char **)NULL, 10);
          log_level = v;
          break;
        }
        default:
          fprintf(stderr, "Unrecongnized env switch\n");
          break;
        }
        temp = strtok(NULL, ",");
      }
    }
  }

  rukaml_c_argc = argc;
  rukaml_c_argv = argv;

  /* Initialize the domain (sets up Caml_state). */
  caml_init_domain();
  /* Parse OCAMLRUNPARAM for the GC tuning knobs. */
  caml_parse_ocamlrunparam();
  /* Build the frame-descriptor hash table from caml_frametable. */
  caml_init_frame_descriptors();
  /* The top of the stack is the address of a local; the GC uses it as the
     upper bound of the stack. */
  char tos;
  /* top_of_stack sits at byte offset 200 in caml_domain_state (verified
     against the 4.14.2 layout); the domain-state header is not included
     here to avoid the `value` type clash. */
  *(char **)((char *)Caml_state + 200) = &tos;
  /* Initialize the GC (page table, minor/major heaps). */
  caml_init_gc(caml_init_minor_heap_wsz, caml_init_heap_wsz,
               caml_init_heap_chunk_sz, caml_init_percent_free,
               caml_init_max_percent_free, caml_init_major_window,
               caml_init_custom_major_ratio, caml_init_custom_minor_ratio,
               caml_init_custom_minor_max_bsz, caml_init_policy);
  /* Install the signal handlers (async-safe GC triggering). */
  caml_init_signals();
}

/* Legacy entry point, kept as a no-op for backward compatibility with the C
   unit tests (which call it directly). The real initialization is done by
   rukaml_caml_init (called from main). */
void rukaml_initialize(uint64_t ebp, int argc, char **argv) {
  (void)ebp;
  (void)argc;
  (void)argv;
}

/* The C entry point. Initializes the OCaml runtime and hands control to the
   compiled program (caml_program) via caml_start_program. The program's
   (tagged) result becomes the process exit code. */
int main(int argc, char **argv) {
  rukaml_caml_init(argc, argv);
  value res = caml_start_program(Caml_state);
  return (int)Int_val(res);
}

/* Force a minor collection. The OCaml GC is normally triggered
   automatically; this is kept for programs that explicitly request a
   collection. It must be entered via caml_c_call so that the stack roots
   are reachable. */
void rukaml_gc_compact(uint64_t rsp) {
  (void)rsp;
  caml_minor_collection();
}

void rukaml_gc_print_stats(void) {
  unsigned long minor_coll = 0, major_coll = 0;
  rukaml_gc_get_stats(&minor_coll, &major_coll);
  printf("GC statistics\n");
  printf("Total allocations: %llu(words)\n",
         (unsigned long long)rukaml_total_allocated_words);
  printf("Minor collections: %lu\n", minor_coll);
  printf("Major collections: %lu\n", major_coll);
  fflush(stdout);
}

void rukaml_print_alloc_closure_count(void) {
  printf("Total closure allocations: %ld\n", allocated_closures);
  fflush(stdout);
}

// Values are either tagged immediates (odd, or 0/1/2 for unit/false/true/[])
// or pointers to 8-byte-aligned heap blocks. A value is a block iff it is
// even, 8-aligned, and not one of the small immediates (0/2).
#define IS_BLOCK(v)                                                            \
  ((((uint64_t)(v)) & 1) == 0 && ((uint64_t)(v) & 7) == 0 && (uint64_t)(v) >= 8)
#define IS_IMM(v) (!IS_BLOCK(v))


void rukaml_print_int(int64_t x) {
  printf("%s %ld\n", __func__, Int_val(x));
  fflush(stdout);
}

void rukaml_print_int_kaml(int64_t x) {
  rukaml_print_int(x);
}

void **rukaml_array_stdin(void) {
  char buf[MAX_STRING_FROM_STDIN];
  int code = scanf("%s", buf);
  if (!code) {
    return rukaml_alloc_block(0, Array_tag);
  }
  size_t size = strlen(buf);
  void **arr = rukaml_alloc_block(size, Array_tag);

  for (int i = 0; i < size; i++) {
    arr[i] = (void *)Val_int((int64_t)(uint8_t)buf[i]);
  }
  return arr;
}

void **rukaml_array_read_in(void **str) {
  int len = 0;
  while (str[len++] != 0)
    ;
  char path[len];
  for (int i = 0; i < len; i++) {
    path[i] = (char)Int_val(str[i]);
  }

  FILE *fp = fopen(path, "r");
  if (!fp) {
    return rukaml_alloc_block(0, Array_tag);
  }

  fseek(fp, 0, SEEK_END);
  size_t size = ftell(fp);
  fseek(fp, 0, SEEK_SET);

  void **arr = rukaml_alloc_block(size, Array_tag);

  for (int i = 0; i < size; i++) {
    int c = fgetc(fp);
    arr[i] = (void *)Val_int((int64_t)(uint8_t)c);
  }
  fclose(fp);
  return arr;
}

void rukaml_array_set(void **arr, uint64_t n, void *a) {
  assert(IS_BLOCK(arr));

  n = Int_val(n);
  assert(TAG(arr) == Array_tag);
  if (n >= SIZE(arr)) {
    fprintf(stderr, "Index out of bounds");
    exit(1);
  }
  /* Write barrier: the array may have been promoted to the major heap by a
     minor collection, in which case the store must be seen by the major GC. */
  caml_modify((value *)arr + n, (value)a);
  return;
}

void rukaml_match_failure() {
  fprintf(stderr, "Match failure\n");
  exit(1);
}

value rukaml_alloc_string(value len) {
  size_t payload_words_n = (Int_val(len) + rukaml_word_size) / rukaml_word_size;
  assert(payload_words_n * rukaml_word_size > Int_val(len));
  void *block = rukaml_alloc_block(payload_words_n, String_tag);
  assert(TAG(block) == String_tag);
  assert(SIZE(block) == payload_words_n);
  memset(block, '\0', payload_words_n * rukaml_word_size);
  // log("payload_words_n = %u\n", payload_words_n);
  // printf("String created at addr = 0x%lX\n", block);

  return block;
}


typedef struct {
  void *code;
  int64_t argsc; // TODO(Kakadu): uint32_t or byte ???
  int64_t args_received;
  void *args[];
} rukaml_closure;

value copy_closure(value src) {
  assert(IS_BLOCK(src));
  value dst = rukaml_alloc_closure(Clo_code(src), Int_val(Clo_arity(src)));
  assert(TAG(dst) == Closure_tag);
  assert(Clo_arity(dst) == Clo_arity(src));
  Set_clo_received(dst, Clo_received(src));
  assert(Clo_received(dst) == Clo_received(src));
  for (size_t i = 0; i < Int_val(Clo_received(src)); i++) {
    Set_clo_arg(dst, i, Clo_arg(src, i));
  }
  return dst;
}

/* Allocate a block of [size] words with the given [tag] in the OCaml minor
   heap. Must be called with the OCaml allocation pointer (r15) set up, i.e.
   from OCaml code or from C code entered via caml_c_call. */
void *rukaml_alloc_block(uint64_t size, uint64_t tag) {
  if (getenv("RUKAML_DBG_CCALL") != NULL) {
    /* last_return_address at offset 424, bottom_of_stack at 416 in
       caml_domain_state (computed from domain_state.tbl). */
    uint64_t *ds = (uint64_t *)Caml_state;
    fprintf(stderr, "[CCALL] alloc_block size=%llu tag=%llu last_ret=0x%llx "
            "bot_stack=0x%llx\n",
            (unsigned long long)size, (unsigned long long)tag,
            (unsigned long long)ds[27], (unsigned long long)ds[26]);
  }
  value block = caml_alloc((int)size, (int)tag);
  rukaml_total_allocated_words += size;
  logGC("A block %lX is created.\n", (uint64_t)block);
  return (void *)block;
}

/* Allocate a block in the OCaml major heap. Does not require the allocation
   pointer (r15) to be set up, so it can be called from any C code. */
void *rukaml_alloc_block_major(uint64_t size, uint64_t tag) {
  value block = caml_alloc_shr((int)size, (int)tag);
  rukaml_total_allocated_words += size;
  return (void *)block;
}

uint64_t rukaml_block_tag(void **obj) {
  // nullary constructors are lowered to tagged ints, so an immediate already
  // carries its (tagged) tag; blocks expose their header tag, re-tagged.
  if (IS_IMM(obj)) {
    return (uint64_t)(obj);
  }

  return (uint64_t)Val_int((int64_t)TAG(obj));
}

uint64_t rukaml_block_size(void **obj) {
  return (uint64_t)Val_int((int64_t)SIZE(obj));
}

void *rukaml_block_nth(void **obj, uint64_t n) {
  n = Int_val(n);
  return obj[n];
}

void *rukaml_field(void **obj, uint64_t n) {
  n = Int_val(n);
  return obj[n];
}

void *rukaml_alloc_closure(void *func, int32_t argsc) {
  assert(func != NULL);
  assert(argsc > 0);

  size_t size = 3 + argsc;
  value *ans = (value *)rukaml_alloc_block(size, Closure_tag);
  assert(TAG(ans) == Closure_tag);
  assert(SIZE(ans) == size);
  allocated_closures += 1;

  Set_clo_code(ans, func);
  Set_clo_arity(ans, Val_int((rukaml_int_t)argsc));
  Set_clo_received(ans, Val_int(0));
#if RUKAML_DEBUG == 1
  // printf("\nstore code ptr = 0x%" PRIxPTR "\n", (Clo_code(ans)));
#endif
  memset(ans + 3, 0, argsc * sizeof(void *));
#if RUKAML_DEBUG == 1
  printf("%s argc = %" PRIdVAL ", ans = 0x%" PRIxPTR "\n\n", __func__,
         (int)Clo_arity(ans), (uintptr_t)ans);
  fflush(stdout);
#endif
  assert(Clo_arity(ans) == Val_int((rukaml_int_t)argsc));
  assert(Clo_received(ans) == Val_int(0));
  return ans;
}

#pragma GCC push_options 
#pragma GCC optimize ("O2") // For tail calls from apply1..applyN

void* rukaml_applyN(value f, int64_t argc, value arg1, value arg2, value arg3, value *in_extra_args) {
  // TODO: return support of this check
  // if (!IS_ON_HEAP(f)) {
  //   printf("%s, 0x%" PRIxVAL "\n", __func__,  (uintptr_t)f);
  //   printf("main bank:     0x%" PRIxPTR "...0x%" PRIxPTR "\n", GC.main_bank,
  //          GC.main_bank_fin);
  //   mk_err_fatal("closure is not on heap");
    // assert(IS_ON_HEAP(f));
  // }

  assert(TAG(f) == Closure_tag);
#if (RUKAML_DEBUG == 1)
  rukaml_trace_val(f, 2);
  log("%s argc = %" PRIx32 ", clo_val = 0x%" PRIxVAL "\n\n", __func__, argc,  (uintptr_t)f);
  fflush(stdout);

  log("%s Clo_code = 0x%" PRIxVAL "\n", __func__, (uintptr_t)(Clo_code(f)));
  log("%s Clo_arity = %" PRIdVAL ", Clo_received = %" PRIdVAL "\n\n", __func__,
      Int_val(Clo_arity(f)), Int_val(Clo_received(f)));

  for (size_t i = 0; i < Int_val(Clo_received(f)); ++i) {
    value arg = Clo_arg(f, i);
    if (IS_ON_HEAP(arg)) {
      rukaml_trace_val(arg, 7);
    } else
      log("    Arg %zu is not on heap: 0x%" PRIxVAL "\n", i,  (uintptr_t)arg);
  }
  fflush(stdout);
#endif
  // printf("f->arg_received = %u\n", f_closure->args_received);
  //  printf("%d\n", __LINE__);
  assert(Int_val(Clo_arity(f)) < 100);
  assert(Clo_received(f) < Clo_arity(f));
  value *in_regs = (value[]){arg1, arg2, arg3};
  if (Int_val(Clo_received(f)) + argc == Int_val(Clo_arity(f))) {
    // for full application we can omit copying closure
    size_t i = 0;
    fun6 callable = (fun6)(uintptr_t)(Clo_code(f));
    size_t received = Int_val(Clo_received(f));
    size_t arity = Int_val(Clo_arity(f));

    value *args_temp_space = malloc(rukaml_word_size * arity);
    // TODO: Add check if NULL

    for (i = 0; i < received; i++){
      args_temp_space[i] = Clo_arg(f, i);
    }
    
    for (i = 0; i < argc; i++){
      args_temp_space[received + i] = CC3_GET(in_regs, in_extra_args, i);
    }

    value out_regs[ARGS_IN_REGISTERS];
    value *out_extra_args = NULL;

    if (arity <= ARGS_IN_REGISTERS){
      for (i = 0; i < arity; i++){
        out_regs[i] = args_temp_space[i];
      }
    }
    else{
      for (i = 0; i < ARGS_IN_REGISTERS; i++){
        out_regs[i] = args_temp_space[i];
      }
      size_t extra_amount = arity - ARGS_IN_REGISTERS;
      out_extra_args = (value*)rukaml_alloc_extra_args(extra_amount);
      for (i = 0; i < extra_amount; i++){
        out_extra_args[i] = args_temp_space[ARGS_IN_REGISTERS + i];
      }
    }
    free(args_temp_space);
    return callable(out_regs[0], out_regs[1], out_regs[2], out_regs[3], out_regs[4], out_extra_args);
  } else {
    // There we have under application
    value ans_closure = copy_closure(f);

    for (size_t i = 0; i < argc; i++) {
      value arg = CC3_GET(in_regs, in_extra_args, i);
      size_t received = Int_val(Clo_received(ans_closure));
      Set_clo_arg(ans_closure, received, arg);
      received++;
      Set_clo_received(ans_closure, Val_int(received));
    }
#ifdef DEBUG
    printf("\nf->arg_received = %lu, f->argc = %lu\n",
           ans_closure->args_received, ans_closure->argsc);
    fflush(stdout);
#endif

    return ans_closure;
  }
  __builtin_unreachable();
}
void* rukaml_apply1(value f, value arg) {
  return rukaml_applyN(f, 1, arg, 0, 0, NULL);
}
void* rukaml_apply2(value f, value arg1, value arg2) {
  return rukaml_applyN(f, 2, arg1, arg2, 0, NULL);
}
void* rukaml_apply3(value f, value arg1, value arg2, value arg3) {
  return rukaml_applyN(f, 3, arg1, arg2, arg3, NULL);
}

#pragma GCC pop_options

uint64_t rukaml_string_len_imm(void *str) {
  if (str == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (TAG(str) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  return (uint64_t)(((uint64_t *)str)[SIZE(str) - 1]);
}

char rukaml_string_nth_imm(void *str, uint64_t n) {
  if (str == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (TAG(str) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  uint64_t str_len = rukaml_string_len_imm(str);

  if (n >= str_len) {
    mk_err_fatal("index out of bounds");
  }

  return ((char *)str)[n];
}

uint64_t rukaml_string_nth(void **str, uint64_t n) {
  return (uint64_t)Val_int((int64_t)(uint8_t)rukaml_string_nth_imm((value)str,
                                                                    Int_val(n)));
}

uint64_t rukaml_string_len(void **str) {
  return (uint64_t)Val_int((int64_t)rukaml_string_len_imm((value)str));
}

uint64_t rukaml_list_length(void **ls) {
  for (uint64_t size = 0;; ++size) {
    if (ls == Val_int(0)) // [] is the nullary ctor of tag 0, i.e. tagged int 1
    {
      return size;
    } else if (IS_BLOCK(ls) && (TAG(ls) == 1) &&
               (SIZE(ls) == 2)) // ( :: ) of 'a * 'a list
    {
      ls = (void **)(ls[1]);
    } else {
      mk_err_fatal("tag mismatch");
    }
  }
}

void **rukaml_string_of_char_list(void **chs) {
  uint64_t chars_n = rukaml_list_length(chs);
  uint64_t payload_words_n = (chars_n + 7) / 8;
  uint64_t *block =
      (uint64_t *)rukaml_alloc_block(payload_words_n + 1, String_tag);

  block[payload_words_n] = chars_n;
  assert(rukaml_string_len_imm((void *)block) == chars_n);

  for (size_t n = 0; n < chars_n; ++n) {
    assert(TAG(chs) == 1);                       // tag of ( :: )
    ((char *)(block))[n] = (char)Int_val(chs[0]); // get head (untag char)
    chs = (void **)(chs[1]);                     // get next list node
  }

  return (void **)block;
}

uint64_t rukaml_string_equal(void **left, void **right) {
  if (left == NULL) {
    mk_err_fatal("unexpected null");
  }

  if (right == NULL) {
    mk_err_fatal("unexpected null");
  }

  if (TAG(left) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  if (TAG(right) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  if (rukaml_string_len_imm((void *)left) != rukaml_string_len_imm((void *)right)) {
    return 0;
  }

  return memcmp(left, right, rukaml_string_len_imm((void *)left)) == 0 ? 2 : 0;
}
void *rukaml_stdin(void) { return (void *)stdin; }

void *rukaml_stderr(void) { return (void *)stderr; }

void *rukaml_stdout(void) { return (void *)stdout; }

void *rukaml_open_impl(void **path, const char *mode) {
  if (path == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (TAG(path) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  if (mode == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  uint64_t len = rukaml_string_len_imm((void *)path);

  char *path_cstr = malloc(len + 1);

  if (path_cstr == NULL) {
    mk_err_fatal("memory allocation failed");
  }

  memcpy(path_cstr, (const void *)path, len);

  path_cstr[len] = '\0';

  FILE *file = fopen(path_cstr, mode);

  if (file == NULL) {
    mk_err_fatal("fopen failed");
  }

  free(path_cstr);

  return (void *)file;
}

void *rukaml_open_in(void **path) {
  return rukaml_open_impl(path, "r");
}

void *rukaml_open_out(void **path) {
  return rukaml_open_impl(path, "w");
}

void rukaml_close_channel(void *channel) {
  if (channel == NULL) {
    mk_err_warning("unexpected null");
  } else {
    fclose((FILE *)channel);
  }
}

int64_t rukaml_input_char(void *channel) {
  return (int64_t)Val_int((int64_t)(uint8_t)fgetc((FILE *)channel));
}

int64_t rukaml_end_of_input(void *channel) {
  int ch = fgetc((FILE *)channel);

  if (ch == EOF) {
    return 2; // tagged true
  }

  ungetc(ch, (FILE *)channel);

  return 0; // tagged false
}

void rukaml_fwrite_string(FILE *dest, value str) {
  if (dest == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (str == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (TAG(str) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  uint64_t str_len = rukaml_string_len_imm(str);

  uint64_t n = fwrite((void *)(str), sizeof(char), str_len, dest);

  if (n != str_len) {
    mk_err_warning("fwrite failed");
  }
}

static size_t extra_args_start = 0; 
void rukaml_fprintf_impl(FILE *dest, void *fmt, va_list args) {
  if (dest == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (fmt == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (TAG(fmt) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  uint64_t fmt_len = rukaml_string_len_imm(fmt);
  assert(extra_args_start == 1 || extra_args_start == 2); // 1 is sprintf, 2 is fprintf
  INIT_EXTRA_ARGS(extra_args_start);
  
  for (size_t pos = 0; pos < fmt_len; ++pos) {
    char ch = rukaml_string_nth_imm(fmt, pos);

    if (ch != '%') {
      fputc(ch, dest);
      continue;
    }

    pos++;

    if (pos >= fmt_len) {
      mk_err_fatal("invalid fmt");
    }

    ch = rukaml_string_nth_imm(fmt, pos);

    switch (ch) {
    case 'a': {
      VA_ARG(pp_item_closure, args, void *);
      VA_ARG(item, args, void *);
      rukaml_apply2(pp_item_closure, (value)dest, item);
      break;
    }
    case 'b': {
      VA_ARG(v, args, value);
      fprintf(dest, "%s", Int_val(v) ? "true" : "false");
      break;
    }
    case 'c': {
      VA_ARG(v, args, value);
      fprintf(dest, "%c", (char)Int_val(v));
      break;
    }
    case 'd': {
      VA_ARG(v, args, value);
      fprintf(dest, "%" PRIdVAL, Int_val(v));
      break;
    }
    case 's': {
      VA_ARG(str, args, value);
      rukaml_fwrite_string(dest, str);
      break;
    }

    case '%': {
      fputc('%', dest);
      break;
    }

    default: {
      mk_err_fatal("invalid fmt");
      break;
    }
    }
  }
}

void *rukaml_fprintf_wrap(void *out_channel, void **fmt, ...) {
  if (out_channel == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (fmt == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (TAG(fmt) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  va_list args;
  va_start(args, fmt);
  extra_args_start = 2;
  rukaml_fprintf_impl((FILE *)out_channel, (void *)fmt, args);
  va_end(args);
  return NULL;
}

// arity stands for amount of arguments which fprintf (or other format printer)
// expects after a format string for example, arity for "123" is equal to 0, for
// "%a" is equal to 2, for "%a %s" is equal to 3
uint64_t eval_fmt_arity(void **fmt) {
  if (fmt == NULL) {
    mk_err_fatal("unexpected null");
  }

  if (TAG(fmt) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  uint64_t fmt_len = rukaml_string_len_imm(fmt);

  uint64_t arity_acc = 0;

  for (size_t pos = 0; pos < fmt_len; ++pos) {
    char ch = rukaml_string_nth_imm(fmt, pos);

    if (ch != '%') {
      continue;
    }

    pos++;

    if (pos >= fmt_len) {
      mk_err_fatal("invalid fmt");
    }

    ch = rukaml_string_nth_imm(fmt, pos);

    switch (ch) {
    case 'a':
      arity_acc += 2;
      break;
    case 'b':
    case 'c':
    case 'd':
    case 's':
    case 'x':
      arity_acc++;
      break;
    case '%':
      break;

    default:
      mk_err_fatal("invalid fmt");
    }
  }

  return arity_acc;
}

void *rukaml_alloc_fprintf_closure(void *out_channel, void **fmt) {
  if (out_channel == NULL) {
    mk_err_fatal("unexpected null");
  }

  if (fmt == NULL) {
    mk_err_fatal("unexpected null");
  }

  if (TAG(fmt) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  uint64_t arity = eval_fmt_arity(fmt);

  if (arity == 0) {
    return rukaml_fprintf_wrap(out_channel, fmt);
  }

  void *closure = rukaml_alloc_closure((void *)(uintptr_t)rukaml_fprintf_wrap, 2 + arity);

  return rukaml_apply2(closure, out_channel, (value)fmt);
}

void *rukaml_alloc_printf_closure(void **fmt) {
  return rukaml_alloc_fprintf_closure(stdout, fmt);
}

value rukaml_alloc_extra_args(uint64_t args){
  assert(0 < args && args < 65536);
  return rukaml_alloc_block(args, Extra_args_tag);
}

void *rukaml_sprintf_wrap(void **fmt, ...) {
  if (fmt == NULL) {
    mk_err_fatal("unexpected null ptr");
  }

  if (TAG(fmt) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  FILE *tmp = tmpfile();

  if (tmp == NULL) {
    mk_err_fatal("can not create temp file");
  }

  va_list args;
  va_start(args, fmt);
  extra_args_start = 1;
  rukaml_fprintf_impl(tmp, (void *)fmt, args);
  va_end(args);

  uint64_t bytes_n =
      ftell(tmp); // amount of bytes which fprintf_impl have stored to temp file
  rewind(tmp);

  uint64_t payload_words_n =
      (bytes_n + 7) / 8; // amount of (64-bits) words required to store bytes of
                         // string and pading
  void **obj = rukaml_alloc_block(
      payload_words_n + 1, String_tag); // +1 stands for additional word at the
                                        // end to store String.length
  obj[payload_words_n] = (void *)bytes_n; // stores String.length

  uint64_t n = fread((void *)obj, sizeof(char), bytes_n, tmp);

  if (n != bytes_n) {
    mk_err_fatal("fread failed");
  }

  return obj;
}

void *rukaml_alloc_sprintf_closure(void **fmt) {
  if (fmt == NULL) {
    mk_err_fatal("unexpected null");
  }

  if (TAG(fmt) != String_tag) {
    mk_err_fatal("tag mismatch");
  }

  uint64_t arity = eval_fmt_arity(fmt);

  if (arity == 0) {
    return rukaml_sprintf_wrap(fmt);
  }

  void *closure = rukaml_alloc_closure((void *)(uintptr_t)rukaml_sprintf_wrap, 1 + arity);

  return rukaml_apply1(closure, (value)fmt);
}

uint64_t rukaml_equal_struct(void **left, void **right) {
  if (IS_IMM(left) && IS_IMM(right)) {
    return left == right ? 2 : 0;
  }

  if (IS_IMM(left) || IS_IMM(right)) {
    return 0;
  }

  if ((TAG(left) != TAG(right)) || (SIZE(left) != SIZE(right))) {
    return 0;
  }

  for (size_t n = 0; n < SIZE(left); n++) {
    if (!rukaml_equal_struct((void **)(left[n]), (void **)(right[n]))) {
      return 0;
    }
  }

  return 2;
}

uint64_t rukaml_trace_val(void *v) {
  (void)v;
  printf("%s not implemented\n", __func__);
  fflush(stdout);
  return 0;
}

value rukaml_substring_sysv(value _str, value _from, value _len) {
  assert(IS_BLOCK(_str));
  assert(TAG(_str) == String_tag);
  char *s = (char *)_str;
  size_t slen = strlen(s);
  assert(Int_val(_from) + Int_val(_len) <= slen);
  value _ans = rukaml_alloc_string(_len);
  memcpy((char *)_ans, s + Int_val(_from), Int_val(_len));
  return _ans;
}
