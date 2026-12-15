  $ run () { ../../driver/driver.exe $1 --target typedtree -o a.ml && cat a.ml; }

  $ ../../driver/driver.exe --print-targets
  supported targets:
  amd64, anf, cconv, cps, jit, llvm, parsetree, rv32, rv64, typedtree
  $ run < mutual2.ml
  let failwith: string -> '_9 =
    fun msg -> let () : unit = ((fprintf stderr) "[compiler] error: %s 
  ") msg in
    exit 1
  let rec __lifted_let_1_aux: '_3 list -> '_3 list -> '_3 list =
    fun ls acc -> match ls with
                    | [] -> acc
                    | x :: xs -> (__lifted_let_1_aux xs) (x :: acc)
  let list_rev: '_4 list -> '_4 list =
    fun ls -> (__lifted_let_1_aux ls) []
  let rec list_fold: ('_3 -> '_4 -> '_3) -> '_4 list -> '_3 -> '_3 =
    fun f ls init -> match ls with
                       | [] -> init
                       | x :: xs -> ((list_fold f) xs) ((f init) x)
  let rec list_fold_right: ('_4 -> '_3 -> '_3) -> '_4 list -> '_3 -> '_3 =
    fun f ls init -> match ls with
                       | [] -> init
                       | x :: xs -> (f x) (((list_fold_right f) xs) init)
  let rec list_map: ('_3 -> '_4) -> '_3 list -> '_4 list =
    fun f ls -> match ls with
                  | [] -> []
                  | x :: xs -> (f x) :: ((list_map f) xs)
  let rec list_iter: ('_3 -> '_7) -> '_3 list -> unit =
    fun f ls -> match ls with
                  | [] -> ()
                  | x :: xs -> let () : '_7 = f x in
                  (list_iter f) xs
  let rec list_length: '_2 list -> int =
    fun ls -> match ls with
                | [] -> 0
                | _ :: xs -> 1 + (list_length xs)
  let is_lparen: char -> bool =
    fun ch -> ch = '('
  let is_rparen: char -> bool =
    fun ch -> ch = ')'
  let is_comma: char -> bool =
    fun ch -> ch = ','
  let is_lowercase: char -> bool =
    fun ch -> let c : int = char_code ch in
    ((char_code 'a') <= c) && (c <= (char_code 'z'))
  let is_uppercase: char -> bool =
    fun ch -> let c : int = char_code ch in
    ((char_code 'A') <= c) && (c <= (char_code 'Z'))
  let is_digit: char -> bool =
    fun ch -> let c : int = char_code ch in
    ((char_code '0') <= c) && (c <= (char_code '9'))
  let is_alphanum: char -> bool =
    fun ch -> (((is_lowercase ch) || (is_uppercase ch)) || (is_digit ch)) || (ch = '_')
  let int_of_digit: char -> int =
    fun ch -> (char_code ch) - (char_code '0')
  let rec __lifted_let_2_aux: int -> char list -> int =
    fun acc xs -> match xs with
                    | [] -> acc
                    | h :: tl -> (__lifted_let_2_aux ((acc * 10) + (int_of_digit h))) tl
  let int_of_digits: char list -> int =
    fun chs -> match chs with
                 | [] -> 0
                 | h :: tl -> (__lifted_let_2_aux (int_of_digit h)) tl
  type '_0 option =
    | Some of '_0
    | None
  type ptype =
    | Ptype_int
    | Ptype_void
  type pbinop =
    | Pbinop_add
    | Pbinop_sub
    | Pbinop_mul
    | Pbinop_div
    | Pbinop_eq
    | Pbinop_ne
    | Pbinop_lt
    | Pbinop_gt
    | Pbinop_le
    | Pbinop_ge
    | Pbinop_and
    | Pbinop_or
  type pexpression =
    | Pexpr_int of int
    | Pexpr_var of string
    | Pexpr_call of string * pexpression list
    | Pexpr_binop of pbinop * pexpression * pexpression
    | Pexpr_tern of pexpression * pexpression * pexpression
    | Pexpr_assign of string * pexpression
  type pdecl =
    | Pdecl_var of ptype * (string * pexpression option) list
  type pstatement =
    | Pstmt_return of pexpression option
    | Pstmt_expr of pexpression
    | Pstmt_block of pstatement list
    | Pstmt_decl of pdecl
    | Pstmt_ite of pexpression * pstatement * pstatement option
    | Pstmt_for of pdecl option * pexpression option * pexpression option * pstatement option
  type pprogram_item =
    | Pitem_function of string * ptype * (ptype * string) list * pstatement list
  type pprogram = pprogram_item list
    
  let is_cpp_keyword: string -> bool =
    fun s -> match s with
               | "int" -> true
               | "void" -> true
               | "if" -> true
               | "else" -> true
               | "for" -> true
               | "while" -> true
               | _ -> false
  type parser_state = int
    
  type parsing_error =
    | Perr_message of string
    | Perr_expected of string
    | Perr_unexpected_eof
  let sarr: string array =
    [|""|]
  type '_0 parsing_result =
    | Prez_success of '_0 * int
    | Prez_error of parsing_error
  type '_0 parser = int -> '_0 parsing_result
    
  let return: '_1 -> int -> '_1 parsing_result =
    fun x state -> Prez_success (x, state)
  let fail: parsing_error -> '_2 -> '_3 parsing_result =
    fun err _state -> Prez_error err
  let bind: ('_3 -> '_5 parsing_result) -> ('_5 -> int -> '_7 parsing_result) -> '_3 -> '_7 parsing_result =
    fun p f state -> match p state with
                       | Prez_error err -> Prez_error err
                       | Prez_success (x, state2) -> (f x) state2
  let map: ('_3 -> '_5 parsing_result) -> ('_5 -> '_7) -> '_3 -> '_7 parsing_result =
    fun p f state -> match p state with
                       | Prez_error err -> Prez_error err
                       | Prez_success (rez, state) -> (return (f rez)) state
  let rec __lifted_let_3_aux: (int -> '_6 parsing_result) -> '_6 list -> int -> '_6 list parsing_result =
    fun p acc state -> match p state with
                         | Prez_success (rez, state2) -> ((__lifted_let_3_aux p) (rez :: acc)) state2
                         | Prez_error _ -> let ans : '_6 list = list_rev acc in
                         Prez_success (ans, state)
  let many: (int -> '_5 parsing_result) -> int -> '_5 list parsing_result =
    fun p state -> ((__lifted_let_3_aux p) []) state
  let many1: (int -> '_4 parsing_result) -> int -> '_4 list parsing_result =
    fun p state -> match p state with
                     | Prez_error err -> Prez_error err
                     | Prez_success (x, state2) -> match (many p) state2 with
                                                     | Prez_error err -> Prez_error err
                                                     | Prez_success (xs, state3) -> (return (x :: xs)) state3
  let choice2: ('_3 -> '_5 parsing_result) -> ('_3 -> '_5 parsing_result) -> '_3 -> '_5 parsing_result =
    fun p1 p2 state -> match p1 state with
                         | Prez_error _ -> p2 state
                         | success -> success
  let choice_err: parsing_error =
    Perr_message "choice"
  let rec choice: ('_2 -> '_4 parsing_result) list -> '_2 -> '_4 parsing_result =
    fun ps state -> match ps with
                      | [] -> Prez_error choice_err
                      | p :: ps -> let ans : '_4 parsing_result = p state in
                      match ans with
                        | Prez_success (rez, state2) -> ans
                        | Prez_error _ -> (choice ps) state
  let rec __lifted_let_4_aux: (char -> bool) -> int -> char list -> char list parsing_result =
    fun pred pos acc -> (if pos >= (string_len ((array_get sarr) 0)) then (return (list_rev acc)) pos else 
    let ch : char = (string_nth ((array_get sarr) 0)) pos in
    (if pred ch then ((__lifted_let_4_aux pred) (pos + 1)) (ch :: acc) else (return (list_rev acc)) pos))
  let take_while: (char -> bool) -> int -> char list parsing_result =
    fun pred state -> ((__lifted_let_4_aux pred) state) []
  let rec __lifted_let_5_aux: (char -> bool) -> int -> unit parsing_result =
    fun pred pos -> (if pos >= (string_len ((array_get sarr) 0)) then (return ()) pos else 
    let ch : char = (string_nth ((array_get sarr) 0)) pos in
    (if pred ch then (__lifted_let_5_aux pred) (pos + 1) else (return ()) pos))
  let skip_while: (char -> bool) -> int -> unit parsing_result =
    fun pred pos -> (__lifted_let_5_aux pred) pos
  let __lifted_lam_6: '_1 -> '_1 list -> '_1 list =
    fun ch1 chs -> ch1 :: chs
  let take_while1: (char -> bool) -> int -> char list parsing_result =
    fun pred pos -> (if pos >= (string_len ((array_get sarr) 0)) then Prez_error Perr_unexpected_eof else 
    let ch1 : char = (string_nth ((array_get sarr) 0)) pos in
    (if pred ch1 then ((map (take_while pred)) (__lifted_lam_6 ch1)) (pos + 1) else Prez_error (Perr_message "take_while1")))
  let rec take_while1_string_aux: (char -> bool) -> int -> int =
    fun pred curpos -> let s : string = (array_get sarr) 0 in
    (if pred ((string_nth s) curpos) then (take_while1_string_aux pred) (1 + curpos) else curpos)
  let take_while1_string_err: parsing_error =
    Perr_message "take_while1_string"
  let take_while1_string: (char -> bool) -> int -> string parsing_result =
    fun pred pos -> let rpos : int = (take_while1_string_aux pred) pos in
    (if rpos > pos then let ans : string = ((substring ((array_get sarr) 0)) pos) (rpos - pos) in
    Prez_success (ans, rpos) else Prez_error take_while1_string_err)
  let drop_left: ('_3 -> '_5 parsing_result) -> (int -> '_7 parsing_result) -> '_3 -> '_7 parsing_result =
    fun p1 p2 state -> match p1 state with
                         | Prez_error err -> Prez_error err
                         | Prez_success (_, state2) -> p2 state2
  let drop_right: ('_3 -> '_5 parsing_result) -> (int -> '_11 parsing_result) -> '_3 -> '_5 parsing_result =
    fun p1 p2 state -> let ans : '_5 parsing_result = p1 state in
    match ans with
      | Prez_error err -> ans
      | Prez_success (rez, state2) -> match p2 state2 with
                                        | Prez_error err -> Prez_error err
                                        | Prez_success (_, state3) -> (return rez) state3
  let char: char -> int -> char parsing_result =
    fun ch pos -> (if pos >= (string_len ((array_get sarr) 0)) then Prez_error Perr_unexpected_eof else 
    let ch0 : char = (string_nth ((array_get sarr) 0)) pos in
    (if ch0 = ch then (return ch) (pos + 1) else Prez_error (Perr_message "unexpected char")))
  let lparen: int -> char parsing_result =
    fun pos -> (char '(') pos
  let rparen: int -> char parsing_result =
    fun pos -> (char ')') pos
  let comma: int -> char parsing_result =
    fun pos -> (char ',') pos
  let string_err: parsing_error =
    Perr_message "unexpected string"
  let rec __lifted_let_7_aux: int -> string -> int -> int -> int -> string parsing_result =
    fun pos expected explen len i -> (if i >= explen then (return expected) (pos + i) else (if (pos + i) >= len then Prez_error Perr_unexpected_eof else 
    let c1 : char = (string_nth ((array_get sarr) 0)) (pos + i) in
    let c2 : char = (string_nth expected) i in
    (if c1 = c2 then ((((__lifted_let_7_aux pos) expected) explen) len) (i + 1) else Prez_error string_err)))
  let string: string -> int -> string parsing_result =
    fun expected pos -> ((((__lifted_let_7_aux pos) expected) (string_len expected)) (string_len ((array_get sarr) 0))) 0
  let rec drop_many: (int -> '_10 parsing_result) list -> (int -> '_12 parsing_result) -> int -> '_12 parsing_result =
    fun ps p state -> match ps with
                        | [] -> p state
                        | p1 :: ps -> match p1 state with
                                        | Prez_error err -> Prez_error err
                                        | Prez_success (_, state2) -> ((drop_many ps) p) state2
  let rec __lifted_let_8_helper: int -> int -> unit parsing_result =
    fun len pos -> (if pos >= len then Prez_success ((), pos) else let ch : char = (string_nth ((array_get sarr) 0)) pos in
    let cond : bool = (ch = ' ') || (ch = '\n') in
    (if cond then (__lifted_let_8_helper len) (pos + 1) else Prez_success ((), pos)))
  let ws: int -> unit parsing_result =
    fun pos -> (__lifted_let_8_helper (string_len ((array_get sarr) 0))) pos
  let skip_ws: (int -> '_7) -> int -> '_7 =
    fun p state -> match ws state with
                     | Prez_success (_, st0) -> p st0
                     | Prez_error _ -> exit 2
  let ws_exn: int -> int =
    fun st -> match ws st with
                | Prez_success (_, st0) -> st0
                | _ -> exit 44
  let trim: (int -> '_5 parsing_result) -> int -> '_5 parsing_result =
    fun p st -> let st : int = ws_exn st in
    let ans : '_5 parsing_result = p st in
    match ans with
      | Prez_error e -> ans
      | Prez_success (x, st0) -> let st1 : int = ws_exn st0 in
      Prez_success (x, st1)
  let parens: (int -> '_9 parsing_result) -> int -> '_9 parsing_result =
    fun p st -> let st : int = ws_exn st in
    let ans1 : char parsing_result = (trim lparen) st in
    match ans1 with
      | Prez_error e -> Prez_error e
      | Prez_success (_, st1) -> let st1 : int = ws_exn st1 in
      let ans2 : '_9 parsing_result = p st1 in
      match ans2 with
        | Prez_error e -> Prez_error e
        | Prez_success (x, st2) -> let st3 : int = ws_exn st2 in
        let ans3 : char parsing_result = (trim rparen) st3 in
        match ans3 with
          | Prez_error e -> Prez_error e
          | Prez_success (_, st3) -> let st3 : int = ws_exn st3 in
          Prez_success (x, st3)
  let braces: (int -> '_10 parsing_result) -> int -> '_10 parsing_result =
    fun p st -> let st : int = ws_exn st in
    let ans1 : char parsing_result = (trim (char '{')) st in
    match ans1 with
      | Prez_error e -> Prez_error e
      | Prez_success (_, st1) -> let st1 : int = ws_exn st1 in
      let ans2 : '_10 parsing_result = p st1 in
      match ans2 with
        | Prez_error e -> Prez_error e
        | Prez_success (x, st2) -> let st3 : int = ws_exn st2 in
        let ans3 : char parsing_result = (trim (char '}')) st3 in
        match ans3 with
          | Prez_error e -> Prez_error e
          | Prez_success (_, st3) -> let st3 : int = ws_exn st3 in
          Prez_success (x, st3)
  let parse_identifier: int -> string parsing_result =
    fun eta -> let ans : string parsing_result = (take_while1_string is_alphanum) eta in
    match ans with
      | Prez_error e -> Prez_error e
      | Prez_success (name, pos1) -> (if is_cpp_keyword name then Prez_error (Perr_message "keyword as identifier") else (if is_digit ((string_nth name) 0) then Prez_error (Perr_expected "identifier") else 
      Prez_success (name, pos1)))
  let __lifted_lam_9: '_1 -> int -> ptype parsing_result =
    fun _ -> return Ptype_int
  let __lifted_lam_10: '_1 -> int -> ptype parsing_result =
    fun _ -> return Ptype_void
  let parse_type: int -> ptype parsing_result =
    fun eta -> (choice [ (bind (skip_ws (string "int"))) __lifted_lam_9; (bind (skip_ws (string "void"))) __lifted_lam_10 ]) eta
  let __lifted_lam_11: pbinop -> pexpression -> pexpression -> pexpression =
    fun op_ctor right left -> Pexpr_binop (op_ctor, left, right)
  let __lifted_lam_14: '_1 -> ('_1 -> '_3) -> '_3 =
    fun acc f -> f acc
  let __lifted_lam_13: '_11 -> ('_11 -> '_11) list -> '_11 =
    fun init fs -> ((list_fold __lifted_lam_14) fs) init
  let __lifted_lam_12: (int -> ('_2 -> '_2) parsing_result) -> '_2 -> int -> '_2 parsing_result =
    fun level init -> (map (many level)) (__lifted_lam_13 init)
  let __lifted_let_15_make_parser: (int -> pexpression parsing_result) -> 
                                   string * pbinop -> int -> (pexpression -> pexpression) parsing_result =
    fun expr_parser (op_str, op_ctor) -> (drop_left (trim (string op_str))) ((map expr_parser) (__lifted_lam_11 op_ctor))
  let make_binop_level: (int -> pexpression parsing_result) -> (string * pbinop) list -> int -> pexpression parsing_result =
    fun expr_parser ops -> let level : int -> (pexpression -> pexpression) parsing_result = choice ((list_map (__lifted_let_15_make_parser expr_parser)) ops) in
    (bind expr_parser) (__lifted_lam_12 level)
  let __lifted_lam_18: string -> pexpression -> pexpression list -> int -> pexpression parsing_result =
    fun fname e1 es -> return (Pexpr_call (fname, e1 :: es))
  let __lifted_lam_17: (int -> pexpression parsing_result) -> string -> pexpression -> int -> pexpression parsing_result =
    fun parse_expr fname e1 -> (bind (many (skip_ws ((drop_left (char ',')) parse_expr)))) ((__lifted_lam_18 fname) e1)
  let __lifted_lam_16: (int -> pexpression parsing_result) -> string -> int -> pexpression parsing_result =
    fun parse_expr fname -> parens ((choice2 ((bind parse_expr) ((__lifted_lam_17 parse_expr) fname))) (return 
    (Pexpr_call (fname, []))))
  let parse_expr_call: (int -> pexpression parsing_result) -> int -> pexpression parsing_result =
    fun parse_expr -> (bind (skip_ws parse_identifier)) (__lifted_lam_16 parse_expr)
  let rec __lifted_let_19_loop: string -> int -> int -> int -> int =
    fun s pos len acc -> (if pos < len then let d : int = (char_code ((string_nth s) pos)) - (char_code '0') in
    (((__lifted_let_19_loop s) (1 + pos)) len) ((acc * 10) + d) else acc)
  let num_of_string_exn: string -> int =
    fun s -> (((__lifted_let_19_loop s) 0) (string_len s)) 0
  let lookahead: (char -> bool) -> int -> bool =
    fun pred pos -> let s : string = (array_get sarr) 0 in
    let len : int = string_len s in
    (if pos < len then pred ((string_nth s) pos) else false)
  let __lifted_lam_20: '_1 -> ('_1 -> int -> '_15 list -> '_15 list parsing_result) -> '_15 -> int -> '_15 list parsing_result =
    fun p helper h pos -> let pos : int = ws_exn pos in
    (if (lookahead is_comma) pos then ((helper p) pos) [ h ] else (return [
     h ]) pos)
  let rec __lifted_let_21_helper: (int -> '_9 parsing_result) -> int -> '_9 list -> '_9 list parsing_result =
    fun p pos acc -> let pos : int = ws_exn pos in
    match ((drop_left (char ',')) p) pos with
      | Prez_error e -> Prez_success (list_rev acc, pos)
      | Prez_success (next, pos) -> ((__lifted_let_21_helper p) pos) (next :: acc)
  let comma_separated: (int -> '_13 parsing_result) -> int -> '_13 list parsing_result =
    fun p pos -> ((bind p) ((__lifted_lam_20 p) __lifted_let_21_helper)) pos
  let mul_div_spec: (string * pbinop) list =
    [ ("*", Pbinop_mul); ("/", Pbinop_div) ]
  let add_sub_spec: (string * pbinop) list =
    [ ("+", Pbinop_add); ("-", Pbinop_sub) ]
  let comp_spec: (string * pbinop) list =
    [ ("==", Pbinop_eq); ("!=", Pbinop_ne); ("<", Pbinop_lt); (">", Pbinop_gt); 
     ("<=", Pbinop_le); (">=", Pbinop_ge) ]
  let logical_spec: (string * pbinop) list =
    [ ("&&", Pbinop_and); ("||", Pbinop_or) ]
  let is_open_paren: char -> bool =
    fun c -> c = '('
  let is_qm: char -> bool =
    fun c -> c = '?'
  let __lifted_lam_23: string -> pexpression =
    fun chs -> Pexpr_int (num_of_string_exn chs)
  let __lifted_lam_25: string -> pexpression list -> int -> pexpression parsing_result =
    fun fname es -> return (Pexpr_call (fname, es))
  let __lifted_lam_24: (int -> pexpression parsing_result) -> string -> int -> pexpression parsing_result =
    fun parse_expr fname pos -> let pos : int = ws_exn pos in
    (if (lookahead is_rparen) pos then ((drop_left rparen) (return (Pexpr_call (fname, [])))) pos else ((bind ((drop_right (comma_separated parse_expr)) (skip_ws rparen))) (__lifted_lam_25 fname)) pos)
  let __lifted_lam_22: (int -> pexpression parsing_result) -> string -> int -> pexpression parsing_result =
    fun parse_expr fname pos -> let pos : int = ws_exn pos in
    (if (lookahead is_lparen) pos then ((drop_left lparen) ((__lifted_lam_24 parse_expr) fname)) pos else (return (Pexpr_var fname)) pos)
  let __lifted_lam_28: pexpression -> pexpression -> pexpression -> int -> pexpression parsing_result =
    fun t c e -> return (Pexpr_tern (c, t, e))
  let __lifted_lam_27: (int -> pexpression parsing_result) -> pexpression -> pexpression -> int -> pexpression parsing_result =
    fun parse_expr c t -> (drop_left (skip_ws (char ':'))) ((bind parse_expr) ((__lifted_lam_28 t) c))
  let __lifted_lam_26: (int -> pexpression parsing_result) -> pexpression -> int -> pexpression parsing_result =
    fun parse_expr c pos -> let pos : int = ws_exn pos in
    (if (lookahead is_qm) pos then ((drop_left (char '?')) ((bind parse_expr) ((__lifted_lam_27 parse_expr) c))) pos else (return c) pos)
  let __lifted_lam_30: string -> pexpression -> int -> pexpression parsing_result =
    fun v rhs -> return (Pexpr_assign (v, rhs))
  let rec __lifted_lam_29: string -> int -> pexpression parsing_result =
    fun v -> (drop_left (skip_ws (char '='))) ((bind parse_expression) (__lifted_lam_30 v))
  and parse_expr_atom: (int -> pexpression parsing_result) -> int -> pexpression parsing_result =
    fun parse_expr pos -> let pos : int = ws_exn pos in
    (if (lookahead is_open_paren) pos then (parens parse_expr) pos else (if (lookahead is_digit) pos then ((map (take_while1_string is_digit)) __lifted_lam_23) pos else ((bind parse_identifier) (__lifted_lam_22 parse_expr)) pos))
  and parse_expr_binop: (int -> pexpression parsing_result) -> int -> pexpression parsing_result =
    fun parse_expr -> let parse_mul_div : int -> pexpression parsing_result = (make_binop_level (parse_expr_atom parse_expr)) mul_div_spec in
    let parse_add_sub : int -> pexpression parsing_result = (make_binop_level parse_mul_div) add_sub_spec in
    let parse_comp : int -> pexpression parsing_result = (make_binop_level parse_add_sub) comp_spec in
    let parse_logical : int -> pexpression parsing_result = (make_binop_level parse_comp) logical_spec in
    parse_logical
  and parse_expr_tern: (int -> pexpression parsing_result) -> int -> pexpression parsing_result =
    fun parse_expr pos -> let pos : int = ws_exn pos in
    ((bind (parse_expr_binop parse_expr)) (__lifted_lam_26 parse_expr)) pos
  and parse_expr_assign: int -> pexpression parsing_result =
    fun pos -> let pos : int = ws_exn pos in
    ((choice2 ((bind (skip_ws parse_identifier)) __lifted_lam_29)) (parse_expr_tern parse_expression)) pos
  and parse_expression: int -> pexpression parsing_result =
    fun state -> parse_expr_assign state
  
  let main: int =
    1
