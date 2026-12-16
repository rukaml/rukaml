(*
test
  (targets llvm)
  (run (exit 7)
    (stdout
      "rukaml_print_int 1"
      "rukaml_print_int 2"
      "rukaml_print_int 5"))
*)

let () = print 1
let xval = print 2
let (a, b) = (3, 4)

let main =
  let u = print 5 in
  a + b
