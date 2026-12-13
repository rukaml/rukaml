(*
test
  (targets llvm)
  (run (exit 15))
*)

let rec sum ls =
  match ls with
  | [] -> 0
  | x :: xs -> x + sum xs

let main = sum [1; 2; 3; 4; 5]
