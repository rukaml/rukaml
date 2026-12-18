#include <stdlib.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdarg.h>
#include <assert.h>
#include <stdbool.h>

#include "rukaml.h"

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

typedef struct
{
  void *code;          /* f$any entry point */
  int32_t argsc;       /* total arity */
  int32_t args_received;
  void *args[0];
} rukaml_closure;

/* Uniform entry: closure, five register args, the rest in [extra]. */
typedef int64_t (*rukaml_any)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t,
                              int64_t *);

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

static void flatten_args(int64_t *dst, int64_t n, int64_t a0, int64_t a1,
                         int64_t a2, int64_t a3, int64_t a4, int64_t *extra);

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

static void fprintf_impl(FILE *dest, void *fmt, const int64_t *args)
{
  assert(dest != NULL);
  assert(is_block(fmt) && TAG(fmt) == String_tag);
  uint64_t fmt_len = string_len_imm((void **)fmt);
  uint64_t ai = 0;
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
      int64_t pp_item = args[ai++];
      int64_t item = args[ai++];
      rukaml_applyN(pp_item, 2, (int64_t)(uintptr_t)dest, item, 0, 0, 0, NULL);
      break;
    }
    case 'b': {
      int64_t v = args[ai++];
      fputs(UNTAG(v) ? "true" : "false", dest);
      break;
    }
    case 'c': {
      int64_t v = args[ai++];
      fputc((int)UNTAG(v), dest);
      break;
    }
    case 'd': {
      int64_t v = UNTAG(args[ai++]);
      fprintf(dest, "%lld", (long long)v);
      break;
    }
    case 's': {
      void *str = (void *)(uintptr_t)args[ai++];
      assert(is_block(str) && TAG(str) == String_tag);
      fwrite(str, 1, string_len_imm((void **)str), dest);
      break;
    }
    case 'x': {
      int64_t v = args[ai++];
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

static void *sprintf_impl(void *fmt, const int64_t *args)
{
  assert(is_block(fmt) && TAG(fmt) == String_tag);
  FILE *tmp = tmpfile();
  if (tmp == NULL) abort();
  fprintf_impl(tmp, fmt, args);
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

static int64_t fprintf_any(int64_t cl, int64_t a0, int64_t a1, int64_t a2,
                           int64_t a3, int64_t a4, int64_t *extra)
{
  rukaml_closure *c = (rukaml_closure *)(uintptr_t)cl;
  int64_t n = c->argsc;
  int64_t stack_args[16] = {0};
  int64_t *argv = n <= 16 ? stack_args : malloc(sizeof(int64_t) * (size_t)n);
  if (!argv) abort();
  flatten_args(argv, n, a0, a1, a2, a3, a4, extra);
  fprintf_impl((FILE *)(uintptr_t)argv[0], (void *)(uintptr_t)argv[1], argv + 2);
  if (argv != stack_args) free(argv);
  return TAG_INT(0);
}

static int64_t sprintf_any(int64_t cl, int64_t a0, int64_t a1, int64_t a2,
                           int64_t a3, int64_t a4, int64_t *extra)
{
  rukaml_closure *c = (rukaml_closure *)(uintptr_t)cl;
  int64_t n = c->argsc;
  int64_t stack_args[16] = {0};
  int64_t *argv = n <= 16 ? stack_args : malloc(sizeof(int64_t) * (size_t)n);
  if (!argv) abort();
  flatten_args(argv, n, a0, a1, a2, a3, a4, extra);
  void *obj = sprintf_impl((void *)(uintptr_t)argv[0], argv + 1);
  if (argv != stack_args) free(argv);
  return (int64_t)(uintptr_t)obj;
}

int64_t rukaml_alloc_fprintf_closure(int64_t out_channel, int64_t fmt)
{
  uint64_t arity = eval_fmt_arity((void *)(uintptr_t)fmt);
  if (arity == 0) {
    fprintf_impl((FILE *)(uintptr_t)out_channel, (void *)(uintptr_t)fmt, NULL);
    return TAG_INT(0);
  }
  void *closure = rukaml_alloc_closure((void *)fprintf_any, (int32_t)(2 + arity));
  return rukaml_applyN((int64_t)(uintptr_t)closure, 2, out_channel, fmt, 0, 0, 0, NULL);
}

int64_t rukaml_alloc_printf_closure(int64_t fmt)
{
  return rukaml_alloc_fprintf_closure((int64_t)(uintptr_t)stdout, fmt);
}

int64_t rukaml_alloc_sprintf_closure(int64_t fmt)
{
  uint64_t arity = eval_fmt_arity((void *)(uintptr_t)fmt);
  if (arity == 0)
    return (int64_t)(uintptr_t)sprintf_impl((void *)(uintptr_t)fmt, NULL);
  void *closure = rukaml_alloc_closure((void *)sprintf_any, (int32_t)(1 + arity));
  return rukaml_applyN((int64_t)(uintptr_t)closure, 1, fmt, 0, 0, 0, 0, NULL);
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

void *rukaml_alloc_closure(void *code, int32_t argsc)
{
  allocated_closures++;
  rukaml_closure *ans = (rukaml_closure *)malloc(sizeof(rukaml_closure) + sizeof(void *) * argsc);
  ans->code = code;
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

/* Copies [n] args from the register/extra layout into [dst]. */
static void flatten_args(int64_t *dst, int64_t n, int64_t a0, int64_t a1,
                         int64_t a2, int64_t a3, int64_t a4, int64_t *extra)
{
  const int64_t regs[5] = { a0, a1, a2, a3, a4 };
  for (int64_t i = 0; i < n; i++)
    dst[i] = i < 5 ? regs[i] : extra[i - 5];
}

int64_t rukaml_applyN(int64_t f, int64_t argc, int64_t a0, int64_t a1,
                      int64_t a2, int64_t a3, int64_t a4, int64_t *extra)
{
#ifdef DEBUG
  printf("%s argc = %ld, closure = %p\n", __func__, (long)argc, (void *)f);
  fflush(stdout);
#endif
  rukaml_closure *orig = (rukaml_closure *)(uintptr_t)f;
  int64_t arity = orig->argsc;
  int64_t received = orig->args_received;

  if (received + argc > arity)
  {
    fprintf(stderr, "over-application: arity %ld, received %ld, argc %ld\n",
            (long)arity, (long)received, (long)argc);
    abort();
  }

  if (received + argc == arity)
  {
    int64_t n = arity < 5 ? 5 : arity;
    int64_t stack_args[16];
    int64_t *all = n <= 16 ? stack_args : malloc(sizeof(int64_t) * (size_t)n);
    if (!all) abort();
    for (int64_t i = 0; i < received; i++)
      all[i] = (int64_t)(uintptr_t)orig->args[i];
    flatten_args(all + received, argc, a0, a1, a2, a3, a4, extra);
    /* [f$any] never reads the padding, but keep it defined. */
    for (int64_t i = arity; i < 5; i++) all[i] = 0;
    rukaml_any code = (rukaml_any)orig->code;
    int64_t rez = code(f, all[0], all[1], all[2], all[3], all[4], all + 5);
    if (all != stack_args) free(all);
    return rez;
  }

  rukaml_closure *ans = copy_closure(orig);
  int64_t stack_args[16];
  int64_t *incoming = argc <= 16 ? stack_args : malloc(sizeof(int64_t) * argc);
  if (!incoming) abort();
  flatten_args(incoming, argc, a0, a1, a2, a3, a4, extra);
  for (int64_t i = 0; i < argc; i++)
    ans->args[ans->args_received++] = (void *)(uintptr_t)incoming[i];
  if (incoming != stack_args) free(incoming);
#ifdef DEBUG
  printf("\nf->arg_received = %u, f->argc = %u\n", ans->args_received, ans->argsc);
  fflush(stdout);
#endif
  return (int64_t)(uintptr_t)ans;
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
