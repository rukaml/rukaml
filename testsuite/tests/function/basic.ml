(*
test
  (targets amd64 rv32 rv64)
  (run (stdout "test passed"))
*)

type 'a option =
  | Some of 'a
  | None

let main =
  let f = function
    | Some x -> x
    | None -> 0
  in
  let g = function
    | 0 -> "zero"
    | _ -> "nonzero"
  in
  if f (Some 42) = 42 && g 0 = "zero" && g 5 = "nonzero"
  then printf "test passed"
  else printf "test failed"
