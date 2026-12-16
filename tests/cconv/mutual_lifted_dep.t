  $ run () { ../../driver/driver.exe $1 --target cconv -o a.ml && cat a.ml; }

# A lifted lambda that depends on another lifted lambda in the group
# must also stay in the group (transitive dependency).
# Without the fix, __lifted_lam_1 would be extracted to a separate 'let'
# before the group, but it references __lifted_lam_2 which is inside the group.

  $ run << EOF
  > let rec f x =
  >   (fun a -> (fun b -> g (a + b + x)) a) 1
  > and g x = x
  > EOF
  let rec __lifted_lam_2 x a b = g ((a + b) + x)
  and __lifted_lam_1 x a = __lifted_lam_2 x a a
  and f x = __lifted_lam_1 x 1
  and g x = x
