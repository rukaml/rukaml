(*
test
  (targets llvm)
  (run (exit 46))
*)

let main =
  let r = [|1; 4; 3; 3|] in
  let u = array_set r 1 42 in
  array_get r 1 + array_len r
