#ifndef RUKAML_LLVM_H
#define RUKAML_LLVM_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

void myputc(int x);

void rukaml_print_int(uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                      uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7,
                      int64_t x);
uint64_t rukaml_print_int_1(uint64_t x);
void rukaml_closure_count(void);

void *rukaml_apply0(void *f);
void *rukaml_apply1(void *f, void *arg1);
void *rukaml_apply2(void *f, void *arg1, void *arg2);
void *rukaml_apply3(void *f, void *arg1, void *arg2, void *arg3);
void *rukaml_apply4(void *f, void *arg1, void *arg2, void *arg3, void *arg4);

void *rukaml_alloc_pair(void *l, void *r);
void *rukaml_alloc_array(size_t *arr, uint64_t len);
void *rukaml_field(int64_t n, void **r);
void *rukaml_alloc_closure(void *func, int32_t argsc);
void *rukaml_applyN(void *f, int32_t argc, ...);

void *rukaml_alloc_block(uint64_t len, uint64_t tag);
void *rukaml_alloc_block_from_array(size_t *arr, uint64_t len, uint64_t tag);
uint64_t rukaml_block_tag(void *obj);
uint64_t rukaml_block_size(void *obj);
uint64_t rukaml_equal(void *left, void *right);
void rukaml_match_failure(uint64_t code);
void rukaml_exit(uint64_t code);

uint64_t rukaml_array_length(void **arr);
void *rukaml_array_get(void **arr, uint64_t n);
void rukaml_array_set(void **arr, uint64_t n, void *a);
void *rukaml_array_make(uint64_t len, void *elem);

uint64_t rukaml_string_len(void *str);
uint64_t rukaml_string_nth(void *str, uint64_t n);
uint64_t rukaml_string_equal(void *left, void *right);
void *rukaml_string_of_char_list(void *chs);

void *rukaml_alloc_printf_closure(void *fmt);
void *rukaml_alloc_fprintf_closure(void *out_channel, void *fmt);
void *rukaml_alloc_sprintf_closure(void *fmt);
void *rukaml_stdin(void);
void *rukaml_stdout(void);
void *rukaml_stderr(void);

void rukaml_prof_tick(const char *name);
void rukaml_prof_dump(const char *path);

#ifdef __cplusplus
}
#endif

#endif /* RUKAML_LLVM_H */
