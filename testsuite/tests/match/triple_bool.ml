(*
test
  (targets (anf promote) rv64)
  (run (stdout "1"))
*)

let foo x y z =
  match x,y,z with
  | _,false,true -> 1
  | false,true,_ -> 2
  | _,_,false -> 3
  | _,_,true -> 4

let main =
  let () = printf "%d\n" (foo true false true) in
  0
