declare i64 @rukaml_alloc_closure(i64, i64)
declare i64 @rukaml_applyN(i64, i64, i64, i64, i64, i64, i64, i64)

define i64 @f4(i64 %0, i64 %1, i64 %2, i64 %3) {
  %a = add i64 %0, %1
  %b = add i64 %a, %2
  %r = add i64 %b, %3
  ret i64 %r
}

define i64 @f4$any(i64 %cl, i64 %a0, i64 %a1, i64 %a2, i64 %a3, i64 %a4, i64 %extra) {
  %r = call i64 @f4(i64 %a0, i64 %a1, i64 %a2, i64 %a3)
  ret i64 %r
}

define i64 @main() {
  %c = call i64 @rukaml_alloc_closure(i64 ptrtoint (ptr @f4$any to i64), i64 4)
  %p1 = call i64 @rukaml_applyN(i64 %c, i64 1, i64 1, i64 0, i64 0, i64 0, i64 0, i64 0)
  %p2 = call i64 @rukaml_applyN(i64 %p1, i64 1, i64 2, i64 0, i64 0, i64 0, i64 0, i64 0)
  %p3 = call i64 @rukaml_applyN(i64 %p2, i64 1, i64 3, i64 0, i64 0, i64 0, i64 0, i64 0)
  %r = call i64 @rukaml_applyN(i64 %p3, i64 1, i64 36, i64 0, i64 0, i64 0, i64 0, i64 0)
  ret i64 %r
}
