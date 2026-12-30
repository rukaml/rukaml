open Compile_lib
open ANF
open Frontend

let failwiths fmt = Format.kasprintf failwith fmt

type config = { mutable verbose : bool }

let cfg = { verbose = false }

let log fmt =
  if cfg.verbose
  then Format.kasprintf (Format.printf "%s\n%!") fmt
  else Format.ifprintf Format.std_formatter fmt
;;

let set_verbose b = cfg.verbose <- b

type state =
  { ll : (module LL.S)
  ; context : Llvm.llcontext
  ; module_ : Llvm.llmodule
  ; types : (string, Llvm.lltype) Hashtbl.t
  ; slots : (string, Llvm.llvalue) Hashtbl.t
  ; global_names : (Ident.t, string) Hashtbl.t
  ; symbols : (string, bool) Hashtbl.t
  ; inits : string list ref
  ; pending_inits : string list ref
  ; init_counter : int ref
  ; any_pending : (string * string * int) list ref
  }

(* Must match back/llvm/rukaml.h; LLVM 19 bindings have no opaque-pointer
   alternative for these signatures yet. *)
let runtime_decls context =
  let i64 = Llvm.i64_type context in
  let fn = Llvm.function_type i64 in
  let void_fn = Llvm.function_type (Llvm.void_type context) in
  [ "myputc", Llvm.function_type (Llvm.void_type context) [| i64 |]
  ; ( "rukaml_print_int"
    , Llvm.function_type
        (Llvm.void_type context)
        (Array.make 8 i64 |> Array.append [| i64 |]) )
  ; "rukaml_print_int_1", fn [| i64 |]
  ; "rukaml_applyN", fn [| i64; i64; i64; i64; i64; i64; i64; i64 |]
  ; "rukaml_alloc_closure", fn [| i64; i64 |]
  ; "rukaml_alloc_pair", fn [| i64; i64 |]
  ; "rukaml_alloc_array", fn [| i64; i64 |]
  ; "rukaml_alloc_block", fn [| i64; i64 |]
  ; "rukaml_alloc_block_from_array", fn [| i64; i64; i64 |]
  ; "rukaml_field", fn [| i64; i64 |]
  ; "rukaml_closure_count", void_fn [||]
  ; "rukaml_block_tag", fn [| i64 |]
  ; "rukaml_block_size", fn [| i64 |]
  ; "rukaml_equal", fn [| i64; i64 |]
  ; "rukaml_match_failure", void_fn [| i64 |]
  ; "rukaml_exit", void_fn [| i64 |]
  ; "rukaml_array_length", fn [| i64 |]
  ; "rukaml_array_get", fn [| i64; i64 |]
  ; "rukaml_array_set", void_fn [| i64; i64; i64 |]
  ; "rukaml_array_make", fn [| i64; i64 |]
  ; "rukaml_string_len", fn [| i64 |]
  ; "rukaml_string_nth", fn [| i64; i64 |]
  ; "rukaml_string_equal", fn [| i64; i64 |]
  ; "rukaml_string_of_char_list", fn [| i64 |]
  ; "rukaml_alloc_printf_closure", fn [| i64 |]
  ; "rukaml_alloc_fprintf_closure", fn [| i64; i64 |]
  ; "rukaml_alloc_sprintf_closure", fn [| i64 |]
  ; "rukaml_stdin", fn [||]
  ; "rukaml_stdout", fn [||]
  ; "rukaml_stderr", fn [||]
  ]
;;

let runtime_symbol_names context = List.map fst (runtime_decls context)

let declare st name typ =
  Hashtbl.replace st.types name typ;
  (Llvm.declare_function name typ st.module_ : Llvm.llvalue)
;;

let func_exn st name =
  match Llvm.lookup_function name st.module_ with
  | Some f -> f
  | None -> failwiths "llvm: unknown function %S" name
;;

let typ_exn st name =
  match Hashtbl.find_opt st.types name with
  | Some t -> t
  | None -> failwiths "llvm: unknown signature for %S" name
;;

let top_exn st name = func_exn st name, typ_exn st name
let is_declared st name = Hashtbl.mem st.types name

let declare_or_existing st name typ =
  if Hashtbl.mem st.types name then func_exn st name else declare st name typ
;;

(* Uniform entry [f$any(cl, a0..a4, extra)] for a direct function [f]. *)
let any_entry st f arity =
  let name = Llvm.value_name f in
  let any = name ^ "$any" in
  match Hashtbl.find_opt st.types any with
  | Some _ -> func_exn st any
  | None ->
    let i64_typ = Llvm.i64_type st.context in
    let any_typ = Llvm.function_type i64_typ (Array.make 7 i64_typ) in
    let fn = declare st any any_typ in
    st.any_pending := (any, name, arity) :: !(st.any_pending);
    fn
;;

let slot_opt st name = Hashtbl.find_opt st.slots name

let global_symbol st (id : Ident.t) =
  match Hashtbl.find_opt st.global_names id with
  | Some symbol -> symbol
  | None -> id.hum_name
;;

let assign_global_symbol st (id : Ident.t) =
  match Hashtbl.find_opt st.global_names id with
  | Some symbol -> symbol
  | None ->
    let symbol =
      if Hashtbl.mem st.types id.hum_name || Hashtbl.mem st.symbols id.hum_name
      then Printf.sprintf "%s_id%d" id.hum_name id.id
      else id.hum_name
    in
    Hashtbl.replace st.global_names id symbol;
    Hashtbl.replace st.symbols symbol true;
    symbol
;;

let fresh_init st prefix =
  incr st.init_counter;
  Printf.sprintf "__rukaml_init_%s_%d" prefix !(st.init_counter)
;;

let queue_init st name =
  st.inits := !(st.inits) @ [ name ];
  st.pending_inits := !(st.pending_inits) @ [ name ]
;;

let pop_init st =
  match !(st.pending_inits) with
  | [] -> failwiths "llvm: initializer queue underflow"
  | name :: rest ->
    st.pending_inits := rest;
    name
;;

let block_terminated builder =
  match Llvm.block_terminator (Llvm.insertion_block builder) with
  | Some _ -> true
  | None -> false
;;

let unit_const i64 = Llvm.const_of_int64 i64 (LLVM_repr.tag_int 0L) true

let declare_toplevels st anf =
  let i64 = Llvm.i64_type st.context in
  let fn_type arity = Llvm.function_type i64 (Array.make arity i64) in
  List.iter
    (function
      | _, Apat_var name, body ->
        let symbol = assign_global_symbol st name in
        let args, _ = ANF.group_abstractions body in
        if String.equal symbol "main" || List.length args > 0
        then ignore (declare st symbol (fn_type (List.length args)) : Llvm.llvalue)
        else (
          let slot = Llvm.declare_global i64 symbol st.module_ in
          Llvm.set_initializer (unit_const i64) slot;
          Hashtbl.replace st.slots symbol slot;
          queue_init st (fresh_init st symbol))
      | _, (Apat_unit | Apat_any), _ -> queue_init st (fresh_init st "eval")
      | _, Apat_const _, _ -> queue_init st (fresh_init st "match"))
    anf;
  if !(st.inits) <> []
  then ignore (declare st "rukaml_init_globals" (fn_type 0) : Llvm.llvalue)
;;

(* Local names are scoped by [with_local]: a shadowing [let] pushes a binding
   and pops it on the way out. *)
let with_local locals key value f =
  Hashtbl.add locals key value;
  let result = f () in
  Hashtbl.remove locals key;
  result
;;

(* [generate_body] emits statements into the insertion point set up by
   [emit_function]; the value of the final expression is returned so the caller
   can build the return instruction. *)
let generate_body st ~locals body =
  let module LL = (val st.ll) in
  let i64_typ = Llvm.i64_type st.context in
  let i64 const = LL.const_int i64_typ const in
  let unit_v = unit_const i64_typ in
  let tag_int n = LL.const_tagged_int n in
  let untag v = LL.build_untag v in
  let tag v = LL.build_tag v in
  let tagged_bool b = tag_int (if b then 1 else 0) in
  let local_exn (id : Ident.t) =
    match Hashtbl.find_opt locals id with
    | Some v -> v
    | None -> failwiths "llvm: unbound value %S" id.hum_name
  in
  let handlers : (int, Llvm.llbasicblock) Hashtbl.t = Hashtbl.create 8 in
  let partials : (Ident.t, Ident.t * imm_expr list) Hashtbl.t = Hashtbl.create 23 in
  let with_partial id value f =
    Hashtbl.add partials id value;
    let result = f () in
    Hashtbl.remove partials id;
    result
  in
  let partial_exn id =
    match Hashtbl.find_opt partials id with
    | Some v -> v
    | None -> failwiths "llvm: unbound partial application %S" id.hum_name
  in
  let top_arity (id : Ident.t) =
    Array.length (LL.params (func_exn st (global_symbol st id)))
  in
  let resolve_partial f args =
    match Hashtbl.find_opt partials f with
    | Some (root, pending) -> Some (root, pending @ args)
    | None ->
      if
        (not (Hashtbl.mem locals f))
        && slot_opt st (global_symbol st f) = None
        && is_declared st (global_symbol st f)
      then Some (f, args)
      else None
  in
  let call_maybe_tail ~tail typ f args =
    let result = LL.build_call typ f args in
    if tail then Llvm.set_tail_call true result;
    result
  in
  let call_runtime name args =
    let f, typ = top_exn st name in
    LL.build_call typ f args
  in
  let load_slot name =
    match slot_opt st name with
    | Some slot -> LL.build_load i64_typ slot
    | None -> failwiths "llvm: unbound global slot %S" name
  in
  let primitive_value_runtime = function
    | "print" -> Some "rukaml_print_int_1"
    | "array_len" -> Some "rukaml_array_length"
    | "array_get" -> Some "rukaml_array_get"
    | "array_make" -> Some "rukaml_array_make"
    | "block_tag" -> Some "rukaml_block_tag"
    | "block_size" -> Some "rukaml_block_size"
    | "string_len" -> Some "rukaml_string_len"
    | "string_nth" -> Some "rukaml_string_nth"
    | "string_equal" -> Some "rukaml_string_equal"
    | "string_of_char_list" -> Some "rukaml_string_of_char_list"
    | "printf" -> Some "rukaml_alloc_printf_closure"
    | "fprintf" -> Some "rukaml_alloc_fprintf_closure"
    | "sprintf" -> Some "rukaml_alloc_sprintf_closure"
    | _ -> None
  in
  let primitive_call_runtime name =
    match primitive_value_runtime name with
    | Some _ as runtime -> runtime
    | None ->
      (match name with
       | "field" -> Some "rukaml_field"
       | "array_set" -> Some "rukaml_array_set"
       | "exit" -> Some "rukaml_exit"
       | "match_failure" -> Some "rukaml_match_failure"
       | _ -> None)
  in
  let is_void_runtime = function
    | "rukaml_array_set" | "rukaml_exit" | "rukaml_match_failure" -> true
    | _ -> false
  in
  let alloc_block_values values tag =
    let n = List.length values in
    let array_typ = Llvm.array_type i64_typ n in
    let alloca = LL.build_alloca array_typ in
    List.iteri
      (fun i value ->
         let elem =
           LL.build_gep
             array_typ
             alloca
             [ LL.const_int i64_typ 0; LL.const_int i64_typ i ]
         in
         let (_ : Llvm.llvalue) = LL.build_store value elem in
         ())
      values;
    call_runtime
      "rukaml_alloc_block_from_array"
      [ LL.build_pointercast alloca i64_typ; i64 n; i64 tag ]
  in
  let alloc_string s =
    let n = String.length s in
    let payload_words = (n + 7) / 8 in
    let words = Array.make (payload_words + 1) Int64.zero in
    for i = 0 to n - 1 do
      let code = Int64.of_int (Char.code s.[i]) in
      let shifted = Int64.shift_left code (8 * (i mod 8)) in
      words.(i / 8) <- Int64.logor words.(i / 8) shifted
    done;
    words.(payload_words) <- Int64.of_int n;
    alloc_block_values
      (List.map (LL.const_int64 i64_typ) (Array.to_list words))
      LLVM_repr.string_tag
  in
  let rec helper_a ~tail = function
    | AUnit -> unit_v
    | AConst (Parsetree.PConst_int n) -> tag_int n
    | AConst (Parsetree.PConst_bool true) -> tagged_bool true
    | AConst (Parsetree.PConst_bool false) -> tagged_bool false
    | AConst (Parsetree.PConst_char c) -> tag_int (Char.code c)
    | AConst (Parsetree.PConst_string s) -> alloc_string s
    | AVar id when Hashtbl.mem partials id ->
      let root, pending = partial_exn id in
      materialize_partial root pending
    | AVar id when Hashtbl.mem locals id -> local_exn id
    | AVar id when slot_opt st (global_symbol st id) <> None ->
      load_slot (global_symbol st id)
    | AVar id ->
      let f, fty = top_exn st (global_symbol st id) in
      let arity = Array.length (LL.params f) in
      if arity = 0 then call_maybe_tail ~tail fty f [] else alloc_closure f arity
    | AArray [] -> call_runtime "rukaml_alloc_block" [ i64 0; i64 LLVM_repr.array_tag ]
    | AArray items -> alloc_array items
    | APrimitive ("match_failure", _) ->
      let (_ : Llvm.llvalue) = call_runtime "rukaml_match_failure" [ unit_v ] in
      unit_v
    | APrimitive ("stdin", _) -> call_runtime "rukaml_stdin" []
    | APrimitive ("stdout", _) -> call_runtime "rukaml_stdout" []
    | APrimitive ("stderr", _) -> call_runtime "rukaml_stderr" []
    | APrimitive (name, arity) ->
      (match primitive_value_runtime name with
       | Some runtime ->
         let f, _ = top_exn st runtime in
         alloc_closure f arity
       | None -> failwiths "llvm: unsupported primitive %S/%d as a value" name arity)
    | a ->
      Format.eprintf "ANF: %a\n%!" ANF.pp_a a;
      failwiths "llvm: unsupported atomic expression"
  and alloc_closure f arity =
    let entry = any_entry st f arity in
    let alloc, typ = top_exn st "rukaml_alloc_closure" in
    LL.build_call typ alloc [ LL.build_pointercast entry i64_typ; i64 arity ]
  and alloc_array items =
    let values = List.map (helper_a ~tail:false) items in
    let n = List.length values in
    let array_typ = Llvm.array_type i64_typ n in
    let alloca = LL.build_alloca array_typ in
    List.iteri
      (fun i value ->
         let elem =
           LL.build_gep
             array_typ
             alloca
             [ LL.const_int i64_typ 0; LL.const_int i64_typ i ]
         in
         let (_ : Llvm.llvalue) = LL.build_store value elem in
         ())
      values;
    let alloc, typ = top_exn st "rukaml_alloc_array" in
    LL.build_call typ alloc [ LL.build_pointercast alloca i64_typ; i64 n ]
  and alloc_block items tag =
    let values = List.map (helper_a ~tail:false) items in
    alloc_block_values values tag
  and helper_c ~tail = function
    | CAtom a -> helper_a ~tail a
    | CApp (APrimitive ("field", _), AConst (PConst_int n), [ what ])
    | CApp (APrimitive ("block_nth", _), what, [ AConst (PConst_int n) ]) ->
      let source = helper_a ~tail:false what in
      let field, typ = top_exn st "rukaml_field" in
      LL.build_call typ field [ tag_int n; source ]
    | CApp (APrimitive ("block_nth", _), what, [ index ]) ->
      let source = helper_a ~tail:false what in
      let index = helper_a ~tail:false index in
      let field, typ = top_exn st "rukaml_field" in
      LL.build_call typ field [ index; source ]
    | CApp (AVar f, arg1, args) when Hashtbl.mem partials f ->
      let root, pending = partial_exn f in
      let all_args = pending @ (arg1 :: args) in
      let arity = top_arity root in
      if List.length all_args < arity
      then materialize_partial root all_args
      else if List.length all_args = arity
      then (
        let fn, typ = top_exn st (global_symbol st root) in
        let arguments = List.map (helper_a ~tail:false) all_args in
        call_maybe_tail ~tail typ fn arguments)
      else failwiths "llvm: over-application of %S" root.hum_name
    | CApp (AVar f, arg1, args) when Hashtbl.mem locals f ->
      let callee = local_exn f in
      let arguments = List.map (helper_a ~tail:false) (arg1 :: args) in
      apply_n ~tail callee arguments
    | CApp (AVar f, arg1, args) when slot_opt st (global_symbol st f) <> None ->
      let callee = load_slot (global_symbol st f) in
      let arguments = List.map (helper_a ~tail:false) (arg1 :: args) in
      apply_n ~tail callee arguments
    | CApp (AVar f, arg1, args)
      when is_declared st (global_symbol st f) && is_fully_applied f (arg1 :: args) ->
      let fn, typ = top_exn st (global_symbol st f) in
      let arguments = List.map (helper_a ~tail:false) (arg1 :: args) in
      call_maybe_tail ~tail typ fn arguments
    | CApp (AVar f, arg1, args) when is_declared st (global_symbol st f) ->
      let fn = func_exn st (global_symbol st f) in
      let arguments = List.map (helper_a ~tail:false) (arg1 :: args) in
      let closure = alloc_closure fn (Array.length (LL.params fn)) in
      apply_n ~tail closure arguments
    | CApp (APrimitive ((("+" | "-" | "*" | "/") as op), _), arg1, [ arg2 ]) ->
      let arg1 = untag (helper_a ~tail:false arg1) in
      let arg2 = untag (helper_a ~tail:false arg2) in
      (match op with
       | "+" -> tag (LL.build_add arg1 arg2)
       | "-" -> tag (LL.build_sub arg1 arg2)
       | "*" -> tag (LL.build_mul arg1 arg2)
       | "/" -> tag (LL.build_sdiv arg1 arg2)
       | _ -> assert false)
    | CApp (APrimitive ((("=" | "<" | "<=" | ">" | ">=") as op), _), arg1, [ arg2 ]) ->
      let arg1 = helper_a ~tail:false arg1 in
      let arg2 = helper_a ~tail:false arg2 in
      if String.equal op "="
      then call_runtime "rukaml_equal" [ arg1; arg2 ]
      else (
        let pred =
          match op with
          | "<" -> Llvm.Icmp.Slt
          | "<=" -> Llvm.Icmp.Sle
          | ">" -> Llvm.Icmp.Sgt
          | ">=" -> Llvm.Icmp.Sge
          | _ -> assert false
        in
        tag
          (LL.build_zext
             ~name:"cmp_result"
             (LL.build_icmp pred (untag arg1) (untag arg2))
             i64_typ))
    | CApp (APrimitive ((("&&" | "||") as op), _), arg1, [ arg2 ]) ->
      let arg1 = untag (helper_a ~tail:false arg1) in
      let arg2 = untag (helper_a ~tail:false arg2) in
      tag (if String.equal op "&&" then LL.build_and arg1 arg2 else LL.build_or arg1 arg2)
    | CApp (APrimitive ("char_code", _), arg, []) -> helper_a ~tail:false arg
    | CApp (APrimitive ("closure_count", _), _, []) ->
      let (_ : Llvm.llvalue) = call_runtime "rukaml_closure_count" [] in
      unit_v
    | CApp (APrimitive ("print", _), arg, []) ->
      let print, typ = top_exn st "rukaml_print_int" in
      let value = helper_a ~tail:false arg in
      let (_ : Llvm.llvalue) =
        LL.build_call typ print (List.init 8 (fun _ -> i64 0) @ [ value ])
      in
      unit_v
    | CApp (APrimitive ("match_failure", _), arg, []) ->
      let value = helper_a ~tail:false arg in
      let (_ : Llvm.llvalue) = call_runtime "rukaml_match_failure" [ value ] in
      unit_v
    | CApp (APrimitive ("printf", _), arg, args) ->
      let fmt = helper_a ~tail:false arg in
      let closure = call_runtime "rukaml_alloc_printf_closure" [ fmt ] in
      if args = []
      then closure
      else apply_n ~tail:false closure (List.map (helper_a ~tail:false) args)
    | CApp (APrimitive ("fprintf", _), arg1, [ arg2 ]) ->
      let out_channel = helper_a ~tail:false arg1 in
      let fmt = helper_a ~tail:false arg2 in
      call_runtime "rukaml_alloc_fprintf_closure" [ out_channel; fmt ]
    | CApp (APrimitive ("fprintf", _), arg1, arg2 :: args) ->
      let out_channel = helper_a ~tail:false arg1 in
      let fmt = helper_a ~tail:false arg2 in
      let closure = call_runtime "rukaml_alloc_fprintf_closure" [ out_channel; fmt ] in
      apply_n ~tail:false closure (List.map (helper_a ~tail:false) args)
    | CApp (APrimitive ("sprintf", _), arg, args) ->
      let fmt = helper_a ~tail:false arg in
      let result = call_runtime "rukaml_alloc_sprintf_closure" [ fmt ] in
      if args = []
      then result
      else apply_n ~tail:false result (List.map (helper_a ~tail:false) args)
    | CApp (APrimitive (name, arity), arg1, args) ->
      let supplied = 1 + List.length args in
      let arguments = List.map (helper_a ~tail:false) (arg1 :: args) in
      (match primitive_call_runtime name with
       | Some runtime when supplied = arity ->
         let result = call_runtime runtime arguments in
         if is_void_runtime runtime then unit_v else result
       | Some runtime when supplied < arity && not (is_void_runtime runtime) ->
         let fn, _ = top_exn st runtime in
         let closure = alloc_closure fn arity in
         apply_n ~tail:false closure arguments
       | _ ->
         Format.eprintf
           "ANF: %a\n%!"
           ANF.pp_c
           (CApp (APrimitive (name, arity), arg1, args));
         failwiths "llvm: unsupported primitive call %S/%d" name arity)
    | CIte (cond, then_, else_) -> if_then_else ~tail (helper_cond cond) then_ else_
    | CTuple (a, b, rest) ->
      let fields = a :: b :: rest in
      let values = List.map (helper_a ~tail:false) fields in
      (match values with
       | [ x; y ] ->
         let alloc, typ = top_exn st "rukaml_alloc_pair" in
         LL.build_call typ alloc [ x; y ]
       | _ -> alloc_block_values values LLVM_repr.tuple_tag)
    | CConstruct (tag, []) -> tag_int tag
    | CConstruct (tag, fields) -> alloc_block fields tag
    | CExit (label, []) ->
      let handler =
        match Hashtbl.find_opt handlers label with
        | Some bb -> bb
        | None -> failwiths "llvm: unknown exit label %d" label
      in
      let (_ : Llvm.llvalue) = Llvm.build_br handler LL.builder in
      unit_v
    | CExit (label, _args) ->
      failwiths "llvm: CExit with arguments is not supported (label %d)" label
    | CCatch (body, label, handler) ->
      let func = Llvm.block_parent (Llvm.insertion_block LL.builder) in
      let handler_bb = Llvm.append_block st.context "catch_handler" func in
      let merge_bb = Llvm.append_block st.context "catch_end" func in
      let previous_handler = Hashtbl.find_opt handlers label in
      Hashtbl.replace handlers label handler_bb;
      let body_value = helper ~tail:false body in
      let body_end = Llvm.insertion_block LL.builder in
      let body_terminated = block_terminated LL.builder in
      (match previous_handler with
       | Some bb -> Hashtbl.replace handlers label bb
       | None -> Hashtbl.remove handlers label);
      if not body_terminated
      then (
        let (_ : Llvm.llvalue) = Llvm.build_br merge_bb LL.builder in
        ());
      Llvm.position_at_end handler_bb LL.builder;
      let handler_value = helper ~tail:false handler in
      let handler_end = Llvm.insertion_block LL.builder in
      let handler_terminated = block_terminated LL.builder in
      if not handler_terminated
      then (
        let (_ : Llvm.llvalue) = Llvm.build_br merge_bb LL.builder in
        ());
      let incoming =
        (if not body_terminated then [ body_value, body_end ] else [])
        @ if not handler_terminated then [ handler_value, handler_end ] else []
      in
      Llvm.position_at_end merge_bb LL.builder;
      (match incoming with
       | [] ->
         let (_ : Llvm.llvalue) = Llvm.build_unreachable LL.builder in
         unit_v
       | incoming -> Llvm.build_phi incoming "catch_result" LL.builder)
    | c ->
      Format.eprintf "ANF: %a\n%!" ANF.pp_c c;
      failwiths "llvm: unsupported expression"
  and is_fully_applied f args =
    Array.length (LL.params (func_exn st (global_symbol st f))) = List.length args
  and apply_n ~tail callee args =
    let apply, typ = top_exn st "rukaml_applyN" in
    let n = List.length args in
    let arg_at i = if i < n then List.nth args i else i64 0 in
    let extra =
      if n <= 5
      then i64 0
      else (
        let rest = Array.of_list (List.filteri (fun i _ -> i >= 5) args) in
        let array_typ = Llvm.array_type i64_typ (Array.length rest) in
        let alloca = LL.build_alloca array_typ in
        Array.iteri
          (fun i value ->
             let elem =
               LL.build_gep
                 array_typ
                 alloca
                 [ LL.const_int i64_typ 0; LL.const_int i64_typ i ]
             in
             let (_ : Llvm.llvalue) = LL.build_store value elem in
             ())
          rest;
        LL.build_pointercast alloca i64_typ)
    in
    call_maybe_tail
      ~tail
      typ
      apply
      [ callee; i64 n; arg_at 0; arg_at 1; arg_at 2; arg_at 3; arg_at 4; extra ]
  and materialize_partial root pending =
    let fn = func_exn st (global_symbol st root) in
    let closure = alloc_closure fn (top_arity root) in
    let arguments = List.map (helper_a ~tail:false) pending in
    apply_n ~tail:false closure arguments
  and helper_cond = function
    | CApp (APrimitive ("=", _), l, [ r ]) ->
      let l = helper_a ~tail:false l in
      let r = helper_a ~tail:false r in
      let eq = call_runtime "rukaml_equal" [ l; r ] in
      LL.build_icmp Llvm.Icmp.Ne ~name:"ifcond" eq unit_v
    | CApp (APrimitive ((("<" | "<=" | ">" | ">=") as op), _), l, [ r ]) ->
      let l = untag (helper_a ~tail:false l) in
      let r = untag (helper_a ~tail:false r) in
      let pred =
        match op with
        | "<" -> Llvm.Icmp.Slt
        | "<=" -> Llvm.Icmp.Sle
        | ">" -> Llvm.Icmp.Sgt
        | ">=" -> Llvm.Icmp.Sge
        | _ -> assert false
      in
      LL.build_icmp pred ~name:"ifcond" l r
    | CAtom cond ->
      let value = helper_a ~tail:false cond in
      LL.build_icmp Llvm.Icmp.Ne ~name:"ifcond" value unit_v
    | cond ->
      let value = helper_c ~tail:false cond in
      if block_terminated LL.builder
      then Llvm.const_int (Llvm.i1_type st.context) 0 (* Fictive value returning *)
      else LL.build_icmp Llvm.Icmp.Ne ~name:"ifcond" value unit_v
  and if_then_else ~tail cond then_ else_ =
    if block_terminated LL.builder
    then unit_v
    else (
      let func = Llvm.block_parent (Llvm.insertion_block LL.builder) in
      let fresh suffix =
        Llvm.append_block st.context (Llvm.value_name func ^ suffix) func
      in
      let then_bb, else_bb, merge_bb = fresh "_then", fresh "_else", fresh "_cont" in
      let (_ : Llvm.llvalue) = Llvm.build_cond_br cond then_bb else_bb LL.builder in
      Llvm.position_at_end then_bb LL.builder;
      let t = helper ~tail then_ in
      let then_incoming =
        if block_terminated LL.builder
        then None
        else (
          let then_bb = Llvm.insertion_block LL.builder in
          let (_ : Llvm.llvalue) = Llvm.build_br merge_bb LL.builder in
          Some (t, then_bb))
      in
      Llvm.position_at_end else_bb LL.builder;
      let e = helper ~tail else_ in
      let else_incoming =
        if block_terminated LL.builder
        then None
        else (
          let else_bb = Llvm.insertion_block LL.builder in
          let (_ : Llvm.llvalue) = Llvm.build_br merge_bb LL.builder in
          Some (e, else_bb))
      in
      Llvm.position_at_end merge_bb LL.builder;
      let incoming =
        (match then_incoming with
         | Some x -> [ x ]
         | None -> [])
        @
        match else_incoming with
        | Some x -> [ x ]
        | None -> []
      in
      match incoming with
      | [] ->
        let (_ : Llvm.llvalue) = Llvm.build_unreachable LL.builder in
        unit_v
      | incoming -> Llvm.build_phi incoming "phi_result" LL.builder)
  and helper ~tail = function
    | EComplex c -> helper_c ~tail c
    | ELet (_, Apat_var id, rhs, where_) ->
      let partial =
        match rhs with
        | CApp (AVar f, arg1, args) ->
          (match resolve_partial f (arg1 :: args) with
           | Some (root, all_args) when List.length all_args < top_arity root ->
             Some (root, all_args)
           | _ -> None)
        | _ -> None
      in
      (match partial with
       | Some (root, all_args) ->
         with_partial id (root, all_args) (fun () ->
           with_local locals id (i64 0) (fun () -> helper ~tail where_))
       | None ->
         let value = helper_c ~tail:false rhs in
         if block_terminated LL.builder
         then value
         else with_local locals id value (fun () -> helper ~tail where_))
    | ELet (_, (Apat_unit | Apat_any), rhs, where_) ->
      let value = helper_c ~tail:false rhs in
      if block_terminated LL.builder then value else helper ~tail where_
    | ELet (_, Apat_const const, rhs, where_) ->
      let actual = helper_c ~tail:false rhs in
      if block_terminated LL.builder
      then actual
      else (
        let expected = helper_a ~tail:false (AConst const) in
        let eq = call_runtime "rukaml_equal" [ expected; actual ] in
        let cond = LL.build_icmp Llvm.Icmp.Ne ~name:"patcond" eq unit_v in
        if_then_else
          ~tail
          cond
          where_
          (EComplex (CAtom (APrimitive ("match_failure", 0)))))
  in
  helper ~tail:true body
;;

let emit_function ?store_to st ~symbol ~locals body =
  let module LL = (val st.ll) in
  let i64_typ = Llvm.i64_type st.context in
  let args, body = ANF.group_abstractions body in
  let typ = Llvm.function_type i64_typ (Array.make (List.length args) i64_typ) in
  let fn = declare_or_existing st symbol typ in
  List.iteri
    (fun n -> function
       | Apat_var id ->
         let param = Llvm.param fn n in
         log "  formal parameter %d: %s" n (Llvm.string_of_llvalue param);
         Hashtbl.replace locals id param
       | ANF.Apat_unit | ANF.Apat_any -> ()
       | Apat_const _ -> failwiths "llvm: constant parameter in %S" symbol)
    args;
  let bb = Llvm.append_block st.context "entry" fn in
  Llvm.position_at_end bb LL.builder;
  if String.equal symbol "main" && !(st.inits) <> []
  then (
    let init, typ = top_exn st "rukaml_init_globals" in
    let (_ : Llvm.llvalue) = LL.build_call typ init [] in
    ());
  let result = generate_body st ~locals body in
  if not (block_terminated LL.builder)
  then (
    (match store_to with
     | Some slot -> ignore (LL.build_store result slot)
     | None -> ());
    let return_value =
      match store_to with
      | Some _ -> unit_const i64_typ
      | None ->
        (* The C runtime expects a raw exit code from [main]; the wrapper added in
         the entry-point step will untag instead. *)
        if String.equal symbol "main" then LL.build_untag result else result
    in
    let (_ : Llvm.llvalue) = Llvm.build_ret return_value LL.builder in
    ());
  match Llvm_analysis.verify_function fn with
  | true -> ()
  | false ->
    let reason =
      match Llvm_analysis.verify_module st.module_ with
      | Some reason -> reason
      | None -> "unknown verifier error"
    in
    failwiths
      "llvm: invalid function generated for %S\n%s\n%s"
      symbol
      reason
      (Llvm.string_of_llvalue fn)
;;

let emit_global_match st ~symbol ~locals const body =
  let module LL = (val st.ll) in
  let i64_typ = Llvm.i64_type st.context in
  let typ = Llvm.function_type i64_typ [||] in
  let fn = declare_or_existing st symbol typ in
  let bb = Llvm.append_block st.context "entry" fn in
  Llvm.position_at_end bb LL.builder;
  let expected = generate_body st ~locals (EComplex (CAtom (AConst const))) in
  if not (block_terminated LL.builder)
  then (
    let actual = generate_body st ~locals body in
    if not (block_terminated LL.builder)
    then (
      let equal, equal_typ = top_exn st "rukaml_equal" in
      let eq = LL.build_call equal_typ equal [ expected; actual ] in
      let cond = LL.build_icmp ~name:"matchcond" Llvm.Icmp.Ne eq (unit_const i64_typ) in
      let ok_bb = Llvm.append_block st.context (Llvm.value_name fn ^ "_ok") fn in
      let fail_bb = Llvm.append_block st.context (Llvm.value_name fn ^ "_fail") fn in
      let (_ : Llvm.llvalue) = Llvm.build_cond_br cond ok_bb fail_bb LL.builder in
      Llvm.position_at_end fail_bb LL.builder;
      let fail, fail_typ = top_exn st "rukaml_match_failure" in
      let (_ : Llvm.llvalue) = LL.build_call fail_typ fail [ unit_const i64_typ ] in
      let (_ : Llvm.llvalue) = Llvm.build_unreachable LL.builder in
      Llvm.position_at_end ok_bb LL.builder;
      let (_ : Llvm.llvalue) = Llvm.build_ret (unit_const i64_typ) LL.builder in
      ()));
  match Llvm_analysis.verify_function fn with
  | true -> ()
  | false ->
    failwiths
      "llvm: invalid function generated for %S\n%s"
      symbol
      (Llvm.string_of_llvalue fn)
;;

let emit_init_globals st =
  if !(st.inits) = []
  then ()
  else
    let module LL = (val st.ll) in
    let i64_typ = Llvm.i64_type st.context in
    let fn, _typ = top_exn st "rukaml_init_globals" in
    let bb = Llvm.append_block st.context "entry" fn in
    Llvm.position_at_end bb LL.builder;
    List.iter
      (fun name ->
         let init, init_typ = top_exn st name in
         let (_ : Llvm.llvalue) = LL.build_call init_typ init [] in
         ())
      !(st.inits);
    let (_ : Llvm.llvalue) = Llvm.build_ret (unit_const i64_typ) LL.builder in
    match Llvm_analysis.verify_function fn with
    | true -> ()
    | false ->
      failwiths
        "llvm: invalid function generated for %S\n%s"
        "rukaml_init_globals"
        (Llvm.string_of_llvalue fn)
;;

let emit_any_wrappers st =
  let module LL = (val st.ll) in
  let i64_typ = Llvm.i64_type st.context in
  let ptr_typ = Llvm.pointer_type st.context in
  List.iter
    (fun (name, direct_name, arity) ->
       let fn = func_exn st name in
       let bb = Llvm.append_block st.context "entry" fn in
       Llvm.position_at_end bb LL.builder;
       let params = LL.params fn in
       let extra = params.(6) in
       let arg i =
         if i < 5
         then params.(1 + i)
         else (
           let base = LL.build_inttoptr extra ptr_typ in
           let elem = LL.build_gep i64_typ base [ LL.const_int i64_typ (i - 5) ] in
           LL.build_load i64_typ elem)
       in
       let arguments = List.init arity arg in
       let direct = func_exn st direct_name in
       let direct_typ = typ_exn st direct_name in
       let call = LL.build_call direct_typ direct arguments in
       Llvm.set_tail_call true call;
       let (_ : Llvm.llvalue) = Llvm.build_ret call LL.builder in
       ())
    (List.rev !(st.any_pending))
;;

let emit_toplevel st = function
  | _, Apat_var name, body ->
    let symbol = global_symbol st name in
    (match slot_opt st symbol with
     | Some slot ->
       emit_function
         ~store_to:slot
         st
         ~symbol:(pop_init st)
         ~locals:(Hashtbl.create 23)
         body
     | None -> emit_function st ~symbol ~locals:(Hashtbl.create 23) body)
  | _, (Apat_unit | Apat_any), body ->
    emit_function st ~symbol:(pop_init st) ~locals:(Hashtbl.create 23) body
  | _, Apat_const const, body ->
    emit_global_match st ~symbol:(pop_init st) ~locals:(Hashtbl.create 23) const body
;;

let build_module (anf : ANF.vb list) : state =
  let context = Llvm.create_context () in
  let builder = Llvm.builder context in
  let module_ = Llvm.create_module context "main" in
  let st =
    { ll = LL.make context builder module_
    ; context
    ; module_
    ; types = Hashtbl.create 23
    ; slots = Hashtbl.create 23
    ; global_names = Hashtbl.create 23
    ; symbols = Hashtbl.create 23
    ; inits = ref []
    ; pending_inits = ref []
    ; init_counter = ref 0
    ; any_pending = ref []
    }
  in
  List.iter
    (fun (name, typ) -> ignore (declare st name typ : Llvm.llvalue))
    (runtime_decls context);
  declare_toplevels st anf;
  List.iter (emit_toplevel st) anf;
  emit_init_globals st;
  emit_any_wrappers st;
  st
;;

let dispose st =
  Llvm.dispose_module st.module_;
  Llvm.dispose_context st.context
;;

(** Serialize the module into the [IR.t] payload consumed by the JIT. *)
let to_ir (st : state) : IR.t = IR.make IR.TextLL (Llvm.string_of_llmodule st.module_)

(** [ANF.vb list -> IR.t]: build a module, serialize it and dispose it. *)
let anf_to_ir (anf : ANF.vb list) : IR.t =
  let st = build_module anf in
  let ir = to_ir st in
  dispose st;
  ir
;;

(** [--target llvm]: print the textual IR of [anf] to [out_file]. *)
let codegen : ANF.vb list -> _ =
  fun anf out_file ->
  let st = build_module anf in
  Llvm.print_module out_file st.module_;
  dispose st;
  Result.ok ()
;;

(* IR boundary used by the JIT: [to_ir] -> text -> parse -> verify. *)
let%test "IR round-trip" =
  let context = Llvm.create_context () in
  let the_module = Llvm.create_module context "ir_round_trip" in
  let i64 = Llvm.i64_type context in
  let the_function =
    Llvm.declare_function "identity" (Llvm.function_type i64 [| i64 |]) the_module
  in
  let bb = Llvm.append_block context "entry" the_function in
  let builder = Llvm.builder context in
  Llvm.position_at_end bb builder;
  let (_ : Llvm.llvalue) = Llvm.build_ret (Llvm.param the_function 0) builder in
  let ir = IR.make IR.TextLL (Llvm.string_of_llmodule the_module) in
  Llvm.dispose_module the_module;
  let parsed =
    Llvm_irreader.parse_ir context (Llvm.MemoryBuffer.of_string (IR.payload ir))
  in
  let result =
    match Llvm_analysis.verify_module parsed with
    | None -> IR.format ir = IR.TextLL
    | Some _ -> false
  in
  Llvm.dispose_module parsed;
  Llvm.dispose_context context;
  result
;;
