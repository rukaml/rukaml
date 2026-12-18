#include <CUnit/Basic.h>
#include <CUnit/CUnit.h>

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "rukaml.h"

static int64_t tagv(int64_t n) { return (n << 1) | 1; }
static int64_t untagv(int64_t v) { return v >> 1; }

static void *intval(int64_t n) { return (void *)(uintptr_t)tagv(n); }
static int64_t toint(void *p) { return untagv((int64_t)(uintptr_t)p); }

static int64_t add2_any(int64_t cl, int64_t a0, int64_t a1, int64_t a2,
                        int64_t a3, int64_t a4, int64_t *extra)
{
  (void)cl;
  (void)a2;
  (void)a3;
  (void)a4;
  (void)extra;
  return tagv(untagv(a0) + untagv(a1));
}

static int64_t inc_any(int64_t cl, int64_t a0, int64_t a1, int64_t a2,
                       int64_t a3, int64_t a4, int64_t *extra)
{
  (void)cl;
  (void)a1;
  (void)a2;
  (void)a3;
  (void)a4;
  (void)extra;
  return tagv(untagv(a0) + 1);
}

static int64_t sum10_any(int64_t cl, int64_t a0, int64_t a1, int64_t a2,
                         int64_t a3, int64_t a4, int64_t *extra)
{
  (void)cl;
  int64_t s = untagv(a0) + untagv(a1) + untagv(a2) + untagv(a3) + untagv(a4);
  for (int i = 0; i < 5; i++) s += untagv(extra[i]);
  return tagv(s);
}

static void *make_string(const char *s)
{
  size_t len = strlen(s);
  size_t payload_words = (len + 7) / 8;
  uint64_t *words = calloc(payload_words + 1, sizeof(uint64_t));
  for (size_t i = 0; i < len; i++)
    words[i / 8] |= (uint64_t)(unsigned char)s[i] << (8 * (i % 8));
  words[payload_words] = len;
  void *block = rukaml_alloc_block_from_array((size_t *)words, payload_words + 1, 252);
  free(words);
  return block;
}

static void *make_cons(void *head, void *tail)
{
  uint64_t words[2] = { (uint64_t)(uintptr_t)head, (uint64_t)(uintptr_t)tail };
  return rukaml_alloc_block_from_array((size_t *)words, 2, 1);
}

static void test_apply_saturated(void)
{
  void *clos = rukaml_alloc_closure((void *)add2_any, 2);
  CU_ASSERT_EQUAL(
    untagv(rukaml_applyN((int64_t)(uintptr_t)clos, 2, tagv(20), tagv(22), 0, 0, 0, NULL)),
    42);
  /* Saturated application does not mutate the closure. */
  CU_ASSERT_EQUAL(
    untagv(rukaml_applyN((int64_t)(uintptr_t)clos, 2, tagv(1), tagv(2), 0, 0, 0, NULL)),
    3);
  void *inc = rukaml_alloc_closure((void *)inc_any, 1);
  CU_ASSERT_EQUAL(
    untagv(rukaml_applyN((int64_t)(uintptr_t)inc, 1, tagv(41), 0, 0, 0, 0, NULL)),
    42);
}

static void test_apply_partial(void)
{
  int64_t clos = (int64_t)(uintptr_t)rukaml_alloc_closure((void *)add2_any, 2);
  int64_t partial = rukaml_applyN(clos, 1, tagv(40), 0, 0, 0, 0, NULL);
  CU_ASSERT(partial != clos);
  CU_ASSERT_EQUAL(rukaml_applyN(partial, 1, tagv(2), 0, 0, 0, 0, NULL), tagv(42));
  /* The original closure is unchanged by partial application. */
  CU_ASSERT_EQUAL(rukaml_applyN(clos, 2, tagv(1), tagv(1), 0, 0, 0, NULL), tagv(2));
}

static void test_apply_wide(void)
{
  int64_t clos = (int64_t)(uintptr_t)rukaml_alloc_closure((void *)sum10_any, 10);
  int64_t extra[5];
  for (int i = 0; i < 5; i++) extra[i] = tagv(6 + i);
  int64_t r =
    rukaml_applyN(clos, 10, tagv(1), tagv(2), tagv(3), tagv(4), tagv(5), extra);
  CU_ASSERT_EQUAL(untagv(r), 55);

  int64_t p =
    rukaml_applyN(clos, 3, tagv(1), tagv(2), tagv(3), 0, 0, NULL);
  int64_t extra2[2] = { tagv(9), tagv(10) };
  int64_t r2 =
    rukaml_applyN(p, 7, tagv(4), tagv(5), tagv(6), tagv(7), tagv(8), extra2);
  CU_ASSERT_EQUAL(untagv(r2), 55);
}

static void test_blocks_and_arrays(void)
{
  size_t elems[3] = { (size_t)(uintptr_t)intval(10), (size_t)(uintptr_t)intval(20),
                      (size_t)(uintptr_t)intval(30) };
  void *arr = rukaml_alloc_array(elems, 3);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_block_tag(arr)), 1);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_block_size(arr)), 3);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_array_length((void **)arr)), 3);
  CU_ASSERT_EQUAL(toint(rukaml_array_get((void **)arr, (uint64_t)(uintptr_t)intval(1))), 20);
  rukaml_array_set((void **)arr, (uint64_t)(uintptr_t)intval(1), intval(42));
  CU_ASSERT_EQUAL(toint(rukaml_array_get((void **)arr, (uint64_t)(uintptr_t)intval(1))), 42);

  void *pair = rukaml_alloc_pair(intval(11), intval(22));
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_block_tag(pair)), 0);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_block_size(pair)), 2);
  CU_ASSERT_EQUAL(toint(rukaml_field((int64_t)(uintptr_t)intval(0), pair)), 11);
  CU_ASSERT_EQUAL(toint(rukaml_field((int64_t)(uintptr_t)intval(1), pair)), 22);
}

static void test_equal(void)
{
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_equal(intval(5), intval(5))), 1);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_equal(intval(5), intval(6))), 0);

  void *p1 = rukaml_alloc_pair(intval(1), intval(2));
  void *p2 = rukaml_alloc_pair(intval(1), intval(2));
  void *p3 = rukaml_alloc_pair(intval(1), intval(3));
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_equal(p1, p2)), 1);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_equal(p1, p3)), 0);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_equal(p1, intval(0))), 0);

  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_equal(make_string("ab"), make_string("ab"))), 1);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_equal(make_string("ab"), make_string("ac"))), 0);
}

static void test_strings(void)
{
  void *s = make_string("abcd");
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_len(s)), 4);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_nth(s, (uint64_t)(uintptr_t)intval(1))), 'b');
  CU_ASSERT_EQUAL(
    toint((void *)(uintptr_t)rukaml_string_equal(s, make_string("abcd"))), 1);

  void *ls = make_cons(intval('a'), make_cons(intval('b'), intval(0)));
  void *built = rukaml_string_of_char_list(ls);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_len(built)), 2);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_nth(built, (uint64_t)(uintptr_t)intval(0))), 'a');
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_nth(built, (uint64_t)(uintptr_t)intval(1))), 'b');
}

static void test_sprintf(void)
{
  int64_t fmt = (int64_t)(uintptr_t)make_string("%d-%s");
  int64_t clos = rukaml_alloc_sprintf_closure(fmt);
  int64_t res = rukaml_applyN(
    clos, 2, tagv(42), (int64_t)(uintptr_t)make_string("ok"), 0, 0, 0, NULL);
  void *resp = (void *)(uintptr_t)res;
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_len(resp)), 5);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_nth(resp, (uint64_t)(uintptr_t)intval(2))), '-');
  CU_ASSERT_EQUAL(
    toint((void *)(uintptr_t)rukaml_string_equal(resp, make_string("42-ok"))), 1);

  int64_t printed = rukaml_alloc_printf_closure((int64_t)(uintptr_t)make_string("cunit-printf\n"));
  CU_ASSERT_EQUAL(printed, tagv(0));
}

int main(void)
{
  if (CU_initialize_registry() != CUE_SUCCESS) return 1;
  CU_pSuite suite = CU_add_suite("rukaml_llvm_runtime", NULL, NULL);
  CU_add_test(suite, "apply saturated", test_apply_saturated);
  CU_add_test(suite, "apply partial", test_apply_partial);
  CU_add_test(suite, "apply wide", test_apply_wide);
  CU_add_test(suite, "blocks and arrays", test_blocks_and_arrays);
  CU_add_test(suite, "equal", test_equal);
  CU_add_test(suite, "strings", test_strings);
  CU_add_test(suite, "sprintf/printf", test_sprintf);
  CU_basic_run_tests();
  unsigned failures = CU_get_number_of_failures();
  CU_cleanup_registry();
  return failures == 0 ? 0 : 1;
}
