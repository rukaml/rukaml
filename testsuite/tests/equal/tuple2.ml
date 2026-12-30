(*
test
  (targets llvm)
  (run (exit 5))
*)

let main = if (1, 2, 3) = (1, 2, 3) then 5 else 6
