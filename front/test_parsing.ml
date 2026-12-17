open Frontend
open Parsing
open Angstrom

let test_stru str =
  match Angstrom.parse_string ~consume:All (Angstrom.many value_binding) str with
  | Result.Error e -> Format.eprintf "Error: %s\n" e
  | Ok xs ->
    List.iter
      (fun (flg, pat, expr) ->
         Format.printf "%a\n%!" (Pprint.pp_value_binding flg) (pat, expr))
      xs
;;

let wrap_parse_exn parser printer str =
  match parse_string ~consume:All parser str with
  | Result.Error e ->
    Format.eprintf "Error: %s\n" e;
    failwith "Error during parsing"
  | Ok r -> Format.printf "@[%a@]\n%!" printer r
;;

let parse_expr_exn str =
  (* Stdlib.Format.printf "parsing a string '%s'\n%!" str; *)
  match parse_pack pack.prio str with
  | Result.Error e ->
    Format.eprintf "Error: %s\n" e;
    failwith "Error during parsing"
  | Ok r -> Format.printf "@[%a@]\n%!" Pprint.pp_expr r
;;

let print_end_parse_exn input =
  let flg, vbs = parse_vb_exn input in
  Format.printf "@[%a@]\n%!" (Pprint.value_bindings flg) vbs
;;

let%expect_test _ =
  test_stru
    {|
    let mul5 x = repeat 5 (fun acc -> x) 0
    let rec fac n = if n = 1 then n else n * (fac (n - 1))
    let main x = 32
     |};
  [%expect
    {|
    let mul5 x = repeat 5 (fun acc -> x) 0
    let rec fac n = if n = 1 then n else n * fac (n - 1)
    let main x = 32 |}]
;;

let%expect_test _ =
  print_end_parse_exn
    {|let mul5 x = repeat 5 (fun acc -> x) 0
     |};
  [%expect
    {|
    let mul5 x = repeat 5 (fun acc -> x) 0 |}]
;;

let%expect_test _ =
  wrap_parse_exn (pack.expr pack) Pprint.pp_expr {|5+1|};
  [%expect {| 5 + 1 |}]
;;

let%expect_test _ =
  print_end_parse_exn {|let mul5 = 5+1 |};
  [%expect {| let mul5 = 5 + 1 |}]
;;

let%expect_test _ =
  print_end_parse_exn
    {|
    let foo = if n>0 then 1 else (if n>0 then 1 else (if n>0 then 1 else (if n>0 then 1 else 2)))
     |};
  [%expect
    {|
    let foo = if n > 0 then 1 else if n > 0 then 1 else if n > 0 then 1 else
                                                                        if n > 0
                                                                        then 1
                                                                        else 2 |}]
;;

let%expect_test _ =
  print_end_parse_exn
    {|
    let foo = let x = 5 in  let x = 5 in  let x = 5 in  let x = 5 in  let x = 5 in  let x = 5 in  let x = 5 in  let x = 5 in 11
     |};
  [%expect
    {|
    let foo = let x = 5 in let x = 5 in let x = 5 in let x = 5 in let x = 5 in
                                                                  let x = 5 in
                                                                  let x = 5 in
                                                                  let x = 5 in
                                                                  11 |}]
;;

let%expect_test _ =
  print_end_parse_exn
    {|
    let a = reeee (fun acc -> x)
     |};
  [%expect {| let a = reeee (fun acc -> x) |}]
;;

let%expect_test _ =
  print_end_parse_exn {| let fresh_1 x acc = x |};
  print_end_parse_exn {| let mul5 x = repeat 5 (fresh_1 x) 0 |};
  [%expect
    {|
    let fresh_1 x acc = x
    let mul5 x = repeat 5 (fresh_1 x) 0 |}]
;;

let%expect_test _ =
  parse_expr_exn {| 1+1 |};
  [%expect
    {|
    1 + 1 |}]
;;

open Format

let%expect_test _ =
  let flg1, vb1 = parse_vb_exn {| let fresh_1 x acc = x |} in
  let flg2, vb2 = parse_vb_exn {| let mul5 x = repeat 5 (fresh_1 x) 0 |} in
  let pp_one ppf (flg, vbs) =
    match vbs with
    | [ (pat, expr) ] -> Pprint.pp_value_binding flg ppf (pat, expr)
    | _ -> failwith "expected single value binding"
  in
  printf
    "@[%a@]\n\t~~[%d value bindings]~~>\n@[<v>%a@]\n"
    pp_one
    (flg1, vb1)
    2
    (pp_print_list ~pp_sep:(fun ppf () -> fprintf ppf "@.") pp_one)
    [ flg1, vb1; flg2, vb2 ];
  [%expect
    {|
    let fresh_1 x acc = x
    	~~[2 value bindings]~~>
    let fresh_1 x acc = x
    let mul5 x = repeat 5 (fresh_1 x) 0
|}]
;;

let%expect_test _ =
  parse_expr_exn {| function | x -> x | y -> y + 1 |};
  [%expect
    {|
    function
      | x -> x
      | y -> y + 1
    |}]
;;

let%expect_test _ =
  parse_expr_exn {| function x -> x | y -> y |};
  [%expect
    {|
    function
      | x -> x
      | y -> y
    |}]
;;

let%expect_test _ =
  print_end_parse_exn {| let f = function | x -> x | y -> y + 1 |};
  [%expect
    {|
    let f = (function
               | x -> x
               | y -> y + 1)
    |}]
;;

let%expect_test _ =
  parse_expr_exn {| let* x = 42 in x |};
  [%expect
    {|
    let* x = 42 in x
    |}]
;;

let%expect_test _ =
  parse_expr_exn {| let* x = 1 in let* y = x + 1 in y |};
  [%expect
    {|
    let* x = 1 in let* y = (x + 1) in y
    |}]
;;

let%expect_test _ =
  test_stru {| let (let*) m f = m f |};
  [%expect
    {|
    let (let*) m f = m f
    |}]
;;
