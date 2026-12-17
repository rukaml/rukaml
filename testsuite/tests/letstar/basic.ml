(*
test
  (targets amd64 rv64)
  (run (stdout "test passed"))
*)

let (let*) x f = f x

let main =
  let* x = 42 in
  let* y = x + 1 in
  if y = 43 then printf "test passed" else printf "test failed"
