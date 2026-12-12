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
  }

(* Must match back/llvm/rukaml.h; LLVM 19 bindings have no opaque-pointer
   alternative for these signatures yet. *)
let runtime_decls context =
  let i64 = Llvm.i64_type context in
  let fn = Llvm.function_type i64 in
  [ "myputc", Llvm.function_type (Llvm.void_type context) [| i64 |]
  ; "rukaml_applyN", Llvm.var_arg_function_type i64 [| i64; i64 |]
  ; "rukaml_alloc_closure", fn [| i64; i64 |]
  ; "rukaml_alloc_pair", fn [| i64; i64 |]
  ; "rukaml_alloc_array", fn [| i64; i64 |]
  ; "rukaml_field", fn [| i64; i64 |]
  ]
;;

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
  let local_exn (id : Ident.t) =
    match Hashtbl.find_opt locals id with
    | Some v -> v
    | None -> failwiths "llvm: unbound value %S" id.hum_name
  in
  let rec helper_a = function
    | AConst (Parsetree.PConst_int n) -> i64 n
    | AVar id when Hashtbl.mem locals id -> local_exn id
    | AVar id ->
      let f, fty = top_exn st id.hum_name in
      let arity = Array.length (LL.params f) in
      if arity = 0 then LL.build_call fty f [] else alloc_closure f arity
    | AArray [] -> i64 0
    | AArray items -> alloc_array items
    | a ->
      Format.eprintf "ANF: %a\n%!" ANF.pp_a a;
      failwiths "llvm: unsupported atomic expression"
  and alloc_closure f arity =
    let alloc, typ = top_exn st "rukaml_alloc_closure" in
    LL.build_call typ alloc [ LL.build_pointercast f i64_typ; i64 arity ]
  and alloc_array items =
    let values = List.map helper_a items in
    let n = List.length values in
    let alloca = LL.build_alloca (Llvm.array_type i64_typ n) in
    let (_ : Llvm.llvalue) =
      LL.build_store (LL.stack_array i64_typ (Array.of_list values)) alloca
    in
    let alloc, typ = top_exn st "rukaml_alloc_array" in
    LL.build_call typ alloc [ LL.build_pointercast alloca i64_typ; i64 n ]
  and helper_c = function
    | CAtom a -> helper_a a
    | CApp (APrimitive ("field", _), AConst (PConst_int n), [ what ])
    | CApp (APrimitive ("block_nth", _), what, [ AConst (PConst_int n) ]) ->
      let source = helper_a what in
      let field, typ = top_exn st "rukaml_field" in
      LL.build_call typ field [ i64 n; source ]
    | CApp (AVar f, arg1, args)
      when is_declared st f.hum_name && is_fully_applied f (arg1 :: args) ->
      let fn, typ = top_exn st f.hum_name in
      let arguments = List.map helper_a (arg1 :: args) in
      LL.build_call typ fn arguments
    | CApp (AVar f, arg1, args) when is_declared st f.hum_name ->
      let fn = func_exn st f.hum_name in
      let arguments = List.map helper_a (arg1 :: args) in
      let closure = alloc_closure fn (Array.length (LL.params fn)) in
      apply_n closure arguments
    | CApp (AVar f, arg1, args) when Hashtbl.mem locals f ->
      let callee = local_exn f in
      let arguments = List.map helper_a (arg1 :: args) in
      apply_n callee arguments
    | CApp (APrimitive ((("+" | "-" | "*" | "/") as op), _), arg1, [ arg2 ]) ->
      let arg1 = helper_a arg1 in
      let arg2 = helper_a arg2 in
      (match op with
       | "+" -> LL.build_add arg1 arg2
       | "-" -> LL.build_sub arg1 arg2
       | "*" -> LL.build_mul arg1 arg2
       | "/" -> LL.build_sdiv arg1 arg2
       | _ -> assert false)
    | CApp (APrimitive ("=", _), arg1, [ arg2 ]) ->
      let arg1 = helper_a arg1 in
      let arg2 = helper_a arg2 in
      LL.build_zext ~name:"name" (LL.build_icmp Llvm.Icmp.Eq arg1 arg2) i64_typ
    | CIte (cond, then_, else_) -> if_then_else (helper_cond cond) then_ else_
    | CTuple (a, b, []) ->
      let a = helper_a a in
      let b = helper_a b in
      let alloc, typ = top_exn st "rukaml_alloc_pair" in
      LL.build_call typ alloc [ a; b ]
    | c ->
      Format.eprintf "ANF: %a\n%!" ANF.pp_c c;
      failwiths "llvm: unsupported expression"
  and is_fully_applied f args =
    Array.length (LL.params (func_exn st f.hum_name)) = List.length args
  and apply_n callee args =
    let apply, typ = top_exn st "rukaml_applyN" in
    LL.build_call typ apply (callee :: i64 (List.length args) :: args)
  and helper_cond = function
    | CApp (APrimitive ("<", _), l, [ r ]) ->
      let l = helper_a l in
      let r = helper_a r in
      LL.build_icmp Llvm.Icmp.Ult ~name:"ifcond" l r
    | CApp (APrimitive ("=", _), l, [ r ]) ->
      let l = helper_a l in
      let r = helper_a r in
      LL.build_icmp Llvm.Icmp.Eq ~name:"ifcond" l r
    | CAtom cond ->
      let value = helper_a cond in
      LL.build_icmp Llvm.Icmp.Ne ~name:"ifcond" value (i64 0)
    | cond ->
      Format.eprintf "ANF: %a\n%!" ANF.pp_c cond;
      failwiths "llvm: unsupported condition"
  and if_then_else cond then_ else_ =
    let func = Llvm.block_parent (Llvm.insertion_block LL.builder) in
    let fresh suffix =
      Llvm.append_block st.context (Llvm.value_name func ^ suffix) func
    in
    let then_bb, else_bb, merge_bb = fresh "_then", fresh "_else", fresh "_cont" in
    let (_ : Llvm.llvalue) = Llvm.build_cond_br cond then_bb else_bb LL.builder in
    Llvm.position_at_end then_bb LL.builder;
    let t = helper then_ in
    let (_ : Llvm.llvalue) = Llvm.build_br merge_bb LL.builder in
    let then_bb = Llvm.insertion_block LL.builder in
    Llvm.position_at_end else_bb LL.builder;
    let e = helper else_ in
    let else_bb = Llvm.insertion_block LL.builder in
    let (_ : Llvm.llvalue) = Llvm.build_br merge_bb LL.builder in
    Llvm.position_at_end merge_bb LL.builder;
    Llvm.build_phi [ t, then_bb; e, else_bb ] "phi_result" LL.builder
  and helper = function
    | EComplex c -> helper_c c
    | ELet (_, Apat_var id, rhs, where_) ->
      let value = helper_c rhs in
      with_local locals id value (fun () -> helper where_)
    | ELet (_, _, _, _) -> failwiths "llvm: unsupported binding pattern"
  in
  helper body
;;

let emit_function st ~symbol ~locals body =
  let module LL = (val st.ll) in
  let i64_typ = Llvm.i64_type st.context in
  let args, body = ANF.group_abstractions body in
  let typ = Llvm.function_type i64_typ (Array.make (List.length args) i64_typ) in
  let fn = declare st symbol typ in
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
  let result = generate_body st ~locals body in
  let (_ : Llvm.llvalue) = Llvm.build_ret result LL.builder in
  match Llvm_analysis.verify_function fn with
  | true -> ()
  | false ->
    failwiths
      "llvm: invalid function generated for %S\n%s"
      symbol
      (Llvm.string_of_llvalue fn)
;;

(* The four shapes of a top-level binding. Value bindings are still nullary
   thunks on this branch; the other two are not implemented yet. *)
let emit_toplevel st = function
  | _, Apat_var name, body ->
    emit_function st ~symbol:name.hum_name ~locals:(Hashtbl.create 23) body
  | _, (Apat_unit | Apat_any), _ -> failwiths "llvm: let () = ... is not implemented yet"
  | _, Apat_const _, _ -> failwiths "llvm: let <const> = ... is not implemented yet"
;;

let build_module (anf : ANF.vb list) : state =
  let context = Llvm.create_context () in
  let builder = Llvm.builder context in
  let module_ = Llvm.create_module context "main" in
  let st =
    { ll = LL.make context builder module_; context; module_; types = Hashtbl.create 23 }
  in
  List.iter
    (fun (name, typ) -> ignore (declare st name typ : Llvm.llvalue))
    (runtime_decls context);
  List.iter (emit_toplevel st) anf;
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
