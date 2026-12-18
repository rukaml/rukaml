#include <stdlib.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdarg.h>
#include <assert.h>
#include <stdbool.h>

#include "rukaml.h"

/* #define clean_errno() (errno == 0 ? "None" : strerror(errno))
#define log_error(M, ...) fprintf(stderr, "[ERROR] (%s:%d: errno: %s) " M "\n", __FILE__, __LINE__, clean_errno(), ##__VA_ARGS__)
#define assertf(A, M, ...)       \
  if (!(A))                      \
  {                              \
    log_error(M, ##__VA_ARGS__); \
    fflush(stderr);              \
    assert(A);                   \
  } */

// #define DEBUG

#define HEADER(size, tag) ((uint64_t)((size << 10u) + (tag % 256u)))
#define SIZE(ptr) (*((uint64_t *)ptr - 1) >> 10)
#define TAG(ptr) (*((uint64_t *)ptr - 1) & 0xFF)
/* Immediate values are tagged as [(n << 1) | 1]; block pointers stay even. */
#define UNTAG(v) (((int64_t)(v)) >> 1)
#define TAG_INT(n) ((((int64_t)(n)) << 1) | 1)

const uint8_t Tuple_tag = 0;
const uint8_t Array_tag = 1;
const uint8_t String_tag = 252;

/* Registry of heap blocks (payload pointers), used by rukaml_equal to
   distinguish blocks from immediates in the untagged ABI. */
static uintptr_t *g_block_set;
static size_t g_block_cap = 1024;
static size_t g_block_count;

static uint64_t block_hash(uintptr_t v)
{
  v ^= v >> 33;
  v *= UINT64_C(0xff51afd7ed558ccd);
  v ^= v >> 33;
  return (uint64_t)v;
}

static void block_set_grow(void)
{
  size_t new_cap = g_block_cap * 2;
  uintptr_t *new_set = calloc(new_cap, sizeof(uintptr_t));
  if (!new_set) abort();
  for (size_t i = 0; i < g_block_cap; i++) {
    uintptr_t v = g_block_set[i];
    if (v == 0) continue;
    size_t at = (size_t)block_hash(v) & (new_cap - 1);
    while (new_set[at] != 0) at = (at + 1) & (new_cap - 1);
    new_set[at] = v;
  }
  free(g_block_set);
  g_block_set = new_set;
  g_block_cap = new_cap;
}

static void register_block(void *p)
{
  if (g_block_set == NULL) {
    g_block_set = calloc(g_block_cap, sizeof(uintptr_t));
    if (!g_block_set) abort();
  }
  if ((g_block_count + 1) * 10 >= g_block_cap * 7) block_set_grow();
  uintptr_t v = (uintptr_t)p;
  size_t at = (size_t)block_hash(v) & (g_block_cap - 1);
  while (g_block_set[at] != 0 && g_block_set[at] != v) at = (at + 1) & (g_block_cap - 1);
  if (g_block_set[at] == 0) {
    g_block_set[at] = v;
    g_block_count++;
  }
}

static int is_block(void *p)
{
  if (p == NULL || g_block_set == NULL) return 0;
  uintptr_t v = (uintptr_t)p;
  size_t at = (size_t)block_hash(v) & (g_block_cap - 1);
  while (g_block_set[at] != 0) {
    if (g_block_set[at] == v) return 1;
    at = (at + 1) & (g_block_cap - 1);
  }
  return 0;
}

void rukaml_print_int(uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                      uint64_t a4 , uint64_t a5, uint64_t a6, uint64_t a7, 
                      int64_t x)
{
  printf("%s %lld\n", __func__, (long long)UNTAG(x));
  fflush(stdout);
}

uint64_t rukaml_print_int_1(uint64_t x)
{
  printf("rukaml_print_int %lld\n", (long long)UNTAG(x));
  fflush(stdout);
  return TAG_INT(0);
}

void myputc(int x)
{
  printf("%d", x);
  fflush(stdout);
}

typedef void *(*fun0)(void);
typedef void *(*fun1)(void *);
typedef void *(*fun2)(void *, void *);
typedef void *(*fun3)(void *, void *, void *);
typedef void *(*fun4)(void *, void *, void *, void *);
typedef void *(*fun5)(void *, void *, void *, void *, void *);
typedef void *(*fun6)(void *, void *, void *, void *, void *, void *);
typedef void *(*fun7)(void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun8)(void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun9)(void *, void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun10)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun11)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun12)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun13)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun14)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun15)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);
typedef void *(*fun16)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *);

void *rukaml_apply0(void *f)
{
  fun0 foo = (fun0)f;
  return foo();
}

void *rukaml_apply1(void *f, void *arg1)
{
  fun1 foo = (fun1)f;
  return foo(arg1);
}

void *rukaml_apply2(void *f, void *arg1, void *arg2)
{
  fun2 foo = (fun2)f;
  return foo(arg1, arg2);
}

void *rukaml_apply3(void *f, void *arg1, void *arg2, void *arg3)
{
  fun3 foo = (fun3)f;
  return foo(arg1, arg2, arg3);
}

void *rukaml_apply4(void *f, void *arg1, void *arg2, void *arg3, void *arg4)
{
  fun4 foo = (fun4)f;
  return foo(arg1, arg2, arg3, arg4);
}

typedef struct
{
  void *code;
  int32_t argsc; // TODO(Kakadu): uint32_t or byte ???
  int32_t args_received;
  void *args[0];
} rukaml_closure;

rukaml_closure *copy_closure(rukaml_closure *src)
{
  size_t size = sizeof(rukaml_closure) + sizeof(void *) * src->argsc;
  rukaml_closure *dst = (rukaml_closure *)malloc(size);
#ifdef DEBUG
  printf("%s    %p    ~~>     %p\n", __func__, src, dst);
  fflush(stdout);
#endif
  return memcpy(dst, src, size);
}

static void *alloc_block_words(uint64_t len, uint64_t tag)
{
  size_t *rez = calloc(len + 1, sizeof(void *));
  if (!rez) abort();
  rez[0] = HEADER(len, tag);
  register_block(rez + 1);
  return rez + 1;
}

void *rukaml_alloc_block(uint64_t len, uint64_t tag)
{
  return alloc_block_words(len, tag);
}

void *rukaml_alloc_block_from_array(size_t *arr, uint64_t len, uint64_t tag)
{
  void *block = alloc_block_words(len, tag);
  if (len > 0) memcpy(block, arr, len * sizeof(void *));
  return block;
}

void *rukaml_alloc_pair(void *l, void *r)
{
  void **block = alloc_block_words(2, Tuple_tag);
  block[0] = l;
  block[1] = r;
  return block;
}

void *rukaml_alloc_array(size_t *arr, uint64_t len)
{
  return rukaml_alloc_block_from_array(arr, len, Array_tag);
}

uint64_t rukaml_block_tag(void *obj)
{
  if (!is_block(obj)) return (uint64_t)TAG_INT(UNTAG(obj));
  return (uint64_t)TAG_INT(TAG(obj));
}

uint64_t rukaml_block_size(void *obj)
{
  if (!is_block(obj)) return (uint64_t)TAG_INT(0);
  return (uint64_t)TAG_INT(SIZE(obj));
}

uint64_t rukaml_array_length(void **arr)
{
  return (uint64_t)TAG_INT(SIZE(arr));
}

void *rukaml_array_get(void **arr, uint64_t n)
{
  assert(TAG(arr) == Array_tag);
  n = (uint64_t)UNTAG(n);
  if (n >= SIZE(arr))
  {
    fprintf(stderr, "Index out of bounds\n");
    exit(1);
  }
  return arr[n];
}

void rukaml_array_set(void **arr, uint64_t n, void *a)
{
  assert(TAG(arr) == Array_tag);
  n = (uint64_t)UNTAG(n);
  if (n >= SIZE(arr))
  {
    fprintf(stderr, "Index out of bounds\n");
    exit(1);
  }
  arr[n] = a;
}

void *rukaml_array_make(uint64_t len, void *elem)
{
  len = (uint64_t)UNTAG(len);
  void **block = alloc_block_words(len, Array_tag);
  for (uint64_t i = 0; i < len; i++) block[i] = elem;
  return block;
}

static uint64_t string_len_imm(void **str)
{
  return ((uint64_t *)str)[SIZE(str) - 1];
}

uint64_t rukaml_string_len(void *str)
{
  assert(is_block(str) && TAG(str) == String_tag);
  return (uint64_t)TAG_INT(string_len_imm((void **)str));
}

uint64_t rukaml_string_nth(void *str, uint64_t n)
{
  assert(is_block(str) && TAG(str) == String_tag);
  n = (uint64_t)UNTAG(n);
  if (n >= string_len_imm((void **)str))
  {
    fprintf(stderr, "String index out of bounds\n");
    exit(1);
  }
  return (uint64_t)TAG_INT(((unsigned char *)str)[n]);
}

uint64_t rukaml_string_equal(void *left, void *right)
{
  assert(is_block(left) && TAG(left) == String_tag);
  assert(is_block(right) && TAG(right) == String_tag);
  uint64_t len = string_len_imm((void **)left);
  if (len != string_len_imm((void **)right)) return (uint64_t)TAG_INT(0);
  return (uint64_t)TAG_INT(memcmp(left, right, len) == 0);
}

void *rukaml_string_of_char_list(void *chs)
{
  /* List cells are blocks; nil (and any immediate) ends the list. */
  uint64_t n = 0;
  for (void **ls = chs; ls != NULL && ((uintptr_t)ls & 1) == 0; ls = ls[1]) n++;
  uint64_t payload_words = (n + 7) / 8;
  unsigned char *block = alloc_block_words(payload_words + 1, String_tag);
  ((uint64_t *)block)[payload_words] = n;
  void **ls = chs;
  for (uint64_t i = 0; i < n; i++) {
    block[i] = (unsigned char)UNTAG((int64_t)(uintptr_t)ls[0]);
    ls = ls[1];
  }
  return block;
}

static uint64_t eval_fmt_arity(void *fmt)
{
  assert(is_block(fmt) && TAG(fmt) == String_tag);
  uint64_t fmt_len = string_len_imm((void **)fmt);
  uint64_t arity = 0;
  for (uint64_t pos = 0; pos < fmt_len; pos++) {
    if (((unsigned char *)fmt)[pos] != '%') continue;
    if (++pos >= fmt_len) {
      fprintf(stderr, "invalid format string\n");
      exit(1);
    }
    switch (((unsigned char *)fmt)[pos]) {
    case 'a': arity += 2; break;
    case 'b': case 'c': case 'd': case 's': case 'x': arity += 1; break;
    case '%': break;
    default:
      fprintf(stderr, "invalid format string\n");
      exit(1);
    }
  }
  return arity;
}

static void fprintf_impl(FILE *dest, void *fmt, va_list args)
{
  assert(dest != NULL);
  assert(is_block(fmt) && TAG(fmt) == String_tag);
  uint64_t fmt_len = string_len_imm((void **)fmt);
  for (uint64_t pos = 0; pos < fmt_len; pos++) {
    unsigned char ch = ((unsigned char *)fmt)[pos];
    if (ch != '%') {
      fputc(ch, dest);
      continue;
    }
    if (++pos >= fmt_len) {
      fprintf(stderr, "invalid format string\n");
      exit(1);
    }
    switch (((unsigned char *)fmt)[pos]) {
    case 'a': {
      void *pp_item = va_arg(args, void *);
      void *item = va_arg(args, void *);
      rukaml_applyN(pp_item, 2, dest, item);
      break;
    }
    case 'b': {
      uint64_t v = va_arg(args, uint64_t);
      fputs(UNTAG(v) ? "true" : "false", dest);
      break;
    }
    case 'c': {
      uint64_t v = va_arg(args, uint64_t);
      fputc((int)UNTAG(v), dest);
      break;
    }
    case 'd': {
      int64_t v = UNTAG(va_arg(args, uint64_t));
      fprintf(dest, "%lld", (long long)v);
      break;
    }
    case 's': {
      void *str = va_arg(args, void *);
      assert(is_block(str) && TAG(str) == String_tag);
      fwrite(str, 1, string_len_imm((void **)str), dest);
      break;
    }
    case 'x': {
      uint64_t v = va_arg(args, uint64_t);
      fprintf(dest, "%llx", (unsigned long long)UNTAG(v));
      break;
    }
    case '%':
      fputc('%', dest);
      break;
    default:
      fprintf(stderr, "invalid format string\n");
      exit(1);
    }
  }
}

void *rukaml_fprintf_wrap(void *out_channel, void *fmt, ...)
{
  va_list args;
  va_start(args, fmt);
  fprintf_impl((FILE *)out_channel, fmt, args);
  va_end(args);
  return NULL;
}

void *rukaml_sprintf_wrap(void *fmt, ...)
{
  assert(is_block(fmt) && TAG(fmt) == String_tag);
  FILE *tmp = tmpfile();
  if (tmp == NULL) abort();
  va_list args;
  va_start(args, fmt);
  fprintf_impl(tmp, fmt, args);
  va_end(args);
  long bytes_n_long = ftell(tmp);
  if (bytes_n_long < 0) abort();
  uint64_t bytes_n = (uint64_t)bytes_n_long;
  rewind(tmp);
  uint64_t payload_words = (bytes_n + 7) / 8;
  void *obj = alloc_block_words(payload_words + 1, String_tag);
  ((uint64_t *)obj)[payload_words] = bytes_n;
  if (bytes_n > 0 && fread(obj, 1, bytes_n, tmp) != bytes_n) abort();
  fclose(tmp);
  return obj;
}

void *rukaml_alloc_fprintf_closure(void *out_channel, void *fmt)
{
  uint64_t arity = eval_fmt_arity(fmt);
  if (arity == 0) return rukaml_fprintf_wrap(out_channel, fmt);
  void *closure = rukaml_alloc_closure((void *)rukaml_fprintf_wrap, 2 + arity);
  return rukaml_applyN(closure, 2, out_channel, fmt);
}

void *rukaml_alloc_printf_closure(void *fmt)
{
  return rukaml_alloc_fprintf_closure(stdout, fmt);
}

void *rukaml_alloc_sprintf_closure(void *fmt)
{
  uint64_t arity = eval_fmt_arity(fmt);
  if (arity == 0) return rukaml_sprintf_wrap(fmt);
  void *closure = rukaml_alloc_closure((void *)rukaml_sprintf_wrap, 1 + arity);
  return rukaml_applyN(closure, 1, fmt);
}

void *rukaml_stdin(void) { return stdin; }
void *rukaml_stdout(void) { return stdout; }
void *rukaml_stderr(void) { return stderr; }

static uint64_t equal_raw(void *left, void *right)
{
  if (left == right) return 1;
  int lblock = is_block(left), rblock = is_block(right);
  if (lblock != rblock) return 0;
  if (!lblock) return 0;
  if (TAG(left) != TAG(right) || SIZE(left) != SIZE(right)) return 0;
  if (TAG(left) == String_tag)
    return memcmp(left, right, string_len_imm((void **)left)) == 0;
  for (uint64_t i = 0; i < SIZE(left); i++) {
    void **l = left, **r = right;
    if (!equal_raw(l[i], r[i])) return 0;
  }
  return 1;
}

uint64_t rukaml_equal(void *left, void *right)
{
  return (uint64_t)TAG_INT(equal_raw(left, right));
}

void rukaml_match_failure(uint64_t code)
{
  (void)code;
  puts("Match failure");
  fflush(stdout);
  exit(1);
}

void rukaml_exit(uint64_t code)
{
  exit((int)UNTAG(code));
}


void *rukaml_field(int64_t n, void **r)
{
  n = UNTAG(n);
  return r[n];
}

static uint64_t allocated_closures = 0;

void rukaml_closure_count(void)
{
  printf("Total closure allocations: %lu\n", allocated_closures);
  fflush(stdout);
}

void *rukaml_alloc_closure(void *func, int32_t argsc)
{
  allocated_closures++;
  rukaml_closure *ans = (rukaml_closure *)malloc(sizeof(rukaml_closure) + sizeof(void *) * argsc);
  //  { .code = func, .argsc = argsc }
  ans->code = func;
  ans->argsc = argsc;
  ans->args_received = 0;
  memset(ans->args, 0, argsc * sizeof(void *));
#ifdef DEBUG
  printf("%s argc = %u,   %p\n", __func__, argsc, ans);
  fflush(stdout);
#endif
  return ans;
}

__attribute__((constructor)) static void rukaml_stdlib_init(void)
{
  setbuf(stdout, NULL);
}

void *rukaml_applyN(void *f, int32_t argc, ...)
{
#ifdef DEBUG
  printf("%s argc = %u, closure = %p\n", __func__, argc, f);
  fflush(stdout);
#endif
  rukaml_closure *orig = (rukaml_closure *)f;
  assert(orig->args_received + argc <= orig->argsc);

  va_list argp;
  va_start(argp, argc);

  /* Fast path: a fresh closure applied to all of its arguments. */
  if (orig->args_received == 0 && argc == orig->argsc && argc <= 4)
  {
    switch (argc)
    {
    case 0:
      va_end(argp);
      return rukaml_apply0(orig->code);
    case 1: {
      void *a0 = va_arg(argp, void *);
      va_end(argp);
      return rukaml_apply1(orig->code, a0);
    }
    case 2: {
      void *a0 = va_arg(argp, void *);
      void *a1 = va_arg(argp, void *);
      va_end(argp);
      return rukaml_apply2(orig->code, a0, a1);
    }
    case 3: {
      void *a0 = va_arg(argp, void *);
      void *a1 = va_arg(argp, void *);
      void *a2 = va_arg(argp, void *);
      va_end(argp);
      return rukaml_apply3(orig->code, a0, a1, a2);
    }
    default: {
      void *a0 = va_arg(argp, void *);
      void *a1 = va_arg(argp, void *);
      void *a2 = va_arg(argp, void *);
      void *a3 = va_arg(argp, void *);
      va_end(argp);
      return rukaml_apply4(orig->code, a0, a1, a2, a3);
    }
    }
  }

  if (orig->args_received + argc == orig->argsc)
  {
    void *args[16];
    int32_t received = orig->args_received;
    for (int32_t i = 0; i < received; i++)
    {
      args[i] = orig->args[i];
    }
    for (int32_t i = 0; i < argc; i++)
    {
      args[received + i] = va_arg(argp, void *);
    }
    va_end(argp);
    switch (orig->argsc)
    {
    case 0:
      return rukaml_apply0(orig->code);
    case 1:
      return rukaml_apply1(orig->code, args[0]);
    case 2:
      return rukaml_apply2(orig->code, args[0], args[1]);
    case 3:
      return rukaml_apply3(orig->code, args[0], args[1], args[2]);
    case 4:
      return rukaml_apply4(orig->code, args[0], args[1], args[2], args[3]);
    case 5:
      return ((fun5)orig->code)(args[0], args[1], args[2], args[3], args[4]);
    case 6:
      return ((fun6)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5]);
    case 7:
      return ((fun7)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6]);
    case 8:
      return ((fun8)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7]);
    case 9:
      return ((fun9)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8]);
    case 10:
      return ((fun10)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9]);
    case 11:
      return ((fun11)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9], args[10]);
    case 12:
      return ((fun12)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9], args[10], args[11]);
    case 13:
      return ((fun13)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9], args[10], args[11], args[12]);
    case 14:
      return ((fun14)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9], args[10], args[11], args[12], args[13]);
    case 15:
      return ((fun15)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9], args[10], args[11], args[12], args[13], args[14]);
    case 16:
      return ((fun16)orig->code)(args[0], args[1], args[2], args[3], args[4], args[5], args[6], args[7], args[8], args[9], args[10], args[11], args[12], args[13], args[14], args[15]);
    default:
      fprintf(stderr, "closure arity %d is unsupported\n", orig->argsc);
      abort();
    }
  }

  rukaml_closure *f_closure = copy_closure(orig);
  for (int32_t i = 0; i < argc; i++)
  {
    void *arg1 = va_arg(argp, void *);
    f_closure->args[f_closure->args_received++] = arg1;
  }
#ifdef DEBUG
  printf("\nf->arg_received = %u, f->argc = %u\n",
         f_closure->args_received,
         f_closure->argsc);
  fflush(stdout);
#endif
  va_end(argp);
  return f_closure;
}

#define RUKAML_PROF_MAX 256
static const char *rukaml_prof_names[RUKAML_PROF_MAX];
static long rukaml_prof_counts[RUKAML_PROF_MAX];
static int rukaml_prof_n = 0;

void rukaml_prof_tick(const char *name)
{
  int i;
  for (i = 0; i < rukaml_prof_n; ++i)
    if (rukaml_prof_names[i] == name ||
        strcmp(rukaml_prof_names[i], name) == 0)
    {
      ++rukaml_prof_counts[i];
      return;
    }
  if (rukaml_prof_n < RUKAML_PROF_MAX)
  {
    rukaml_prof_names[rukaml_prof_n] = name;
    rukaml_prof_counts[rukaml_prof_n] = 1;
    ++rukaml_prof_n;
  }
}

void rukaml_prof_dump(const char *path)
{
  int i;
  FILE *f = fopen(path, "w");
  if (!f)
  {
    fprintf(stderr, "rukaml: cannot write profile to %s\n", path);
    return;
  }
  for (i = 0; i < rukaml_prof_n; ++i)
    fprintf(f, "%ld\t%s\n", rukaml_prof_counts[i], rukaml_prof_names[i]);
  fclose(f);
}
