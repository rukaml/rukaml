(*
test
  (targets (anf promote) (rv64 promote))
  (run
    (stdout
      "even 10: true"
      "even 11: false"))
*)

let rec odd n  =
  if n=1 then true else if n=0 then false else even (n-1)
and even n =
  if n = 0 then true else if n=1 then false else odd (n-1)


let main =
  let t44 = even 10 in
  let t45 = even 11 in
  let()  = printf "even 10: %b\neven 11: %b\n" t44 t45 in
  0
