(*
test
  (targets llvm)
  (run (exit 80))
*)

let rec sum n acc = if n = 0 then acc else sum (n - 1) (acc + n)

let main = sum 100000 0
