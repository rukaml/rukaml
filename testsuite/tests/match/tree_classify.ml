(*
test
  (targets rv64)
  (run (stdout "6144"))
*)

type tree = Leaf | Node of tree * tree

let classify x =
  match x with
  | Leaf -> 0
  | Node (_, Leaf) -> 1
  | Node (Node (Node (Leaf, _), _), _) -> 2
  | _ -> 3

let input_first = Leaf
let input_middle = Node (Leaf, Leaf)
let input_last = Node (Node (Node (Leaf, Leaf), Leaf), Node (Leaf, Leaf))
let input_miss = Node (Leaf, Node (Leaf, Leaf))

let rec run_first n =
  if n = 0 then classify input_first
  else run_first (n - 1) + run_first (n - 1)

let rec run_middle n =
  if n = 0 then classify input_middle
  else run_middle (n - 1) + run_middle (n - 1)

let rec run_last n =
  if n = 0 then classify input_last
  else run_last (n - 1) + run_last (n - 1)

let rec run_miss n =
  if n = 0 then classify input_miss
  else run_miss (n - 1) + run_miss (n - 1)

let main =
  let r0 = run_first 10 in
  let r1 = run_middle 10 in
  let r2 = run_last 10 in
  let r3 = run_miss 10 in
  let checksum = r0 + r1 + r2 + r3 in
  let () = printf "%d\n" checksum in
  0
