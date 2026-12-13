(*
test
  (targets llvm)
  (run (exit 3)
    (stdout "rukaml_print_int 102"))
*)

let main =
  let n = string_len "abcd" in
  let c = char_code (string_nth "abcd" 1) in
  let u = print (n + c) in
  if string_of_char_list ['a'; 'b'] = "ab" then 3 else 4
