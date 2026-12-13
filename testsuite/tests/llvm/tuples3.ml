(*
test
  (targets llvm)
  (run (exit 6))
*)

let main =
  let (a, b, c) = (1, 2, 3) in
  a + b + c
