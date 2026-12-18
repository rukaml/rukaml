#include <CUnit/Basic.h>
#include <CUnit/CUnit.h>

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "rukaml.h"

static void *intval(int64_t n) { return (void *)(uintptr_t)(((uint64_t)n << 1) | 1u); }
static int64_t toint(void *p) { return ((int64_t)(uintptr_t)p) >> 1; }

static void *add2(void *a, void *b) { return intval(toint(a) + toint(b)); }
static void *inc(void *a) { return intval(toint(a) + 1); }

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
  void *clos = rukaml_alloc_closure((void *)add2, 2);
  CU_ASSERT_EQUAL(toint(rukaml_applyN(clos, 2, intval(20), intval(22))), 42);
  /* Saturated application does not mutate the closure. */
  CU_ASSERT_EQUAL(toint(rukaml_applyN(clos, 2, intval(1), intval(2))), 3);
  CU_ASSERT_EQUAL(toint(rukaml_applyN(rukaml_alloc_closure((void *)inc, 1), 1, intval(41))), 42);
}

static void test_apply_partial(void)
{
  void *clos = rukaml_alloc_closure((void *)add2, 2);
  void *partial = rukaml_applyN(clos, 1, intval(40));
  CU_ASSERT(partial != clos);
  CU_ASSERT_EQUAL(toint(rukaml_applyN(partial, 1, intval(2))), 42);
  /* The original closure is unchanged by partial application. */
  CU_ASSERT_EQUAL(toint(rukaml_applyN(clos, 2, intval(1), intval(1))), 2);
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
  void *fmt = make_string("%d-%s");
  void *clos = rukaml_alloc_sprintf_closure(fmt);
  void *res = rukaml_applyN(clos, 2, intval(42), make_string("ok"));
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_len(res)), 5);
  CU_ASSERT_EQUAL(toint((void *)(uintptr_t)rukaml_string_nth(res, (uint64_t)(uintptr_t)intval(2))), '-');
  CU_ASSERT_EQUAL(
    toint((void *)(uintptr_t)rukaml_string_equal(res, make_string("42-ok"))), 1);

  void *printed = rukaml_alloc_printf_closure(make_string("cunit-printf\n"));
  CU_ASSERT(printed == NULL);
}

int main(void)
{
  if (CU_initialize_registry() != CUE_SUCCESS) return 1;
  CU_pSuite suite = CU_add_suite("rukaml_llvm_runtime", NULL, NULL);
  CU_add_test(suite, "apply saturated", test_apply_saturated);
  CU_add_test(suite, "apply partial", test_apply_partial);
  CU_add_test(suite, "blocks and arrays", test_blocks_and_arrays);
  CU_add_test(suite, "equal", test_equal);
  CU_add_test(suite, "strings", test_strings);
  CU_add_test(suite, "sprintf/printf", test_sprintf);
  CU_basic_run_tests();
  unsigned failures = CU_get_number_of_failures();
  CU_cleanup_registry();
  return failures == 0 ? 0 : 1;
}
