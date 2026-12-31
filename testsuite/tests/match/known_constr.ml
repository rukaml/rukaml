(*
test
  (targets (anf promote) rv64)
  (run (stdout "1, 2, 3, 4"))
*)

type t1 = 
  | A
  | B

type t2 = 
  | X of int
  | Y of int

let foo x y =
  match (x, y) with
  | (A, X _) -> 1
  | (B, Y _) -> 2
  | (_, X _) -> 3
  | (A, Y _) -> 4

let main =
  let () = printf "%d, %d, %d, %d\n" (foo A (X 1)) (foo B (Y 1)) (foo B (X 1)) (foo A (Y 1)) in
  0