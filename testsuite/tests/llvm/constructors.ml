(*
test
  (targets llvm)
  (run (exit 7))
*)

type option = None | Some of int

let main =
  match Some 7 with
  | Some x -> x
  | None -> 0
