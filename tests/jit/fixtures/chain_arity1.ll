declare i64 @rukaml_alloc_closure(i64, i64)
declare i64 @rukaml_applyN(i64, i64, i64, i64, i64, i64, i64, i64)

define i64 @inc(i64 %0) {
  %r = add i64 %0, 5
  ret i64 %r
}

define i64 @inc$any(i64 %cl, i64 %a0, i64 %a1, i64 %a2, i64 %a3, i64 %a4, i64 %extra) {
  %r = call i64 @inc(i64 %a0)
  ret i64 %r
}

define i64 @main() {
  %c = call i64 @rukaml_alloc_closure(i64 ptrtoint (ptr @inc$any to i64), i64 1)
  %r = call i64 @rukaml_applyN(i64 %c, i64 1, i64 37, i64 0, i64 0, i64 0, i64 0, i64 0)
  ret i64 %r
}
