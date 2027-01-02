(* https://flint.cs.yale.edu/cs421/papers/x86-asm/asm.html
   https://jvns.ca/blog/2021/05/17/how-to-look-at-the-stack-in-gdb
   https://en.wikipedia.org/wiki/X86_calling_conventions
   https://github.com/jhucompilers/fall2022/tree/gh-pages/lectures
*)

(* We are using Intel syntax !! *)

(* NOTE: Possible fuckups

   1) Exit code is not any possible int. See https://tldp.org/LDP/abs/html/exitcodes.html
   2) We have runtime that could call back rukaml function after full partiall application.
   This means that SYSV calling convention clashes with stdcall-ish. So, in runtime we call
   the rukaml function with 6 zero arguments and real ones, to make real ones to go to the
   stack explicitly
   3) It's easy to forget that after function prologue argments start from RSP+2*8
   (RBP and code ptr take two words)
   4) arguments go to the stack from right to the left (unexpected order)
   5) Variadic functions should AL:=0 to say that we don't have floating arguments.
*)
open Amd64_Machine

let failwiths fmt = Format.kasprintf failwith fmt

type config = { mutable verbose : bool }

let cfg = { verbose = false }

let log fmt =
  if cfg.verbose
  then Format.kasprintf (Format.printf "%s\n%!") fmt
  else Format.ifprintf Format.std_formatter fmt
;;

let set_verbose b =
  (* Printf.printf "verbosity in %s = %b\n%!" __FILE__ b; *)
  cfg.verbose <- b
;;

let fprintf = Format.fprintf
let printfn ppf fmt = Format.kfprintf (fun ppf -> fprintf ppf "\n") ppf fmt

let pp_space_list eta =
  Format.pp_print_list ~pp_sep:(fun ppf () -> Format.fprintf ppf " ") eta
;;

let print_epilogue name =
  emit pop (Reg rbp);
  emit ret ~comm:name
;;

module ANF = Compile_lib.ANF
module Ident = Frontend.Ident

let gensym =
  let open ANF in
  reset_gensym ();
  gensym
;;

let gen_name ?(prefix = "") () = Printf.sprintf "%s%d" prefix (gensym ())

let list_take_n n xs =
  let rec helper n forw xs =
    if n = 0
    then List.rev forw, xs
    else (
      match xs with
      | [] -> failwith "bad argument"
      | h :: tl -> helper (n - 1) (h :: forw) tl)
  in
  helper n [] xs
;;

let list_take n xs =
  (* TODO: it's not optimal *)
  fst (list_take_n n xs)
;;

let wordsize () = 8
let make_offset reg offset = ROffset (reg, offset * wordsize ())
let make_rbp_offset = make_offset rbp
let make_rsp_offset = make_offset rsp
let round_up_to_2 num = num + (num mod 2)

type dest =
  (* rukaml_discard is reserved word in .bss where result of vb with '_' pattern is discarded *)
  | DDiscard
  | DReg of string
  (* DStack_var's are allocated in stack and access to them is performed via offset of rbp *)
  | DStack_var of Frontend.Ident.t
    (* DStatic_var's are allocated in .bss and access to them is performed via labels *)
  | DStatic_var of Frontend.Ident.t

module Addr_of_local = struct
  let store : (Frontend.Ident.t, _) Hashtbl.t = Hashtbl.create 13
  let args : (Ident.t, reg) Hashtbl.t = Hashtbl.create 10
  let args_pos = ref 0
  let last_pos = ref 0
  let get_locals_count () = !last_pos

  let clear () =
    Hashtbl.clear store;
    last_pos := 0
  ;;

  let extend name =
    incr last_pos;
    (* log "extend %s with shift = %d" name !last_pos; *)
    Hashtbl.add store name !last_pos
  ;;

  let remove_local name =
    let pos = Hashtbl.find store name in
    if !last_pos = pos
    then (
      (* log "remove %s with shift = %d" name !last_pos; *)
      decr last_pos;
      Hashtbl.remove store name)
    else
      failwiths "Something bad %d. Can't remove local variable %a" __LINE__ Ident.pp name
  ;;

  let count () = Hashtbl.length store
  let size = count
  let contains name = Hashtbl.mem store name
  let has_key = contains

  let find_exn name =
    match Hashtbl.find store name with
    | v -> v
    | exception Not_found ->
      log "Can't find location of a variable %a" Ident.pp name;
      raise Not_found
  ;;

  let lookup_exn = find_exn

  let use_arg_by_index index =
    assert (index >= 0);
    assert (!args_pos >= 0);
    (* Counting from 0 *)
    if index < amount_args_in_regs
    then ROffset (rbp, -8 * (!args_pos + index))
    else ROffset (r14, 8 * (index - amount_args_in_regs))
  ;;

  let put_arg_by_index index =
    assert (index >= 0);
    assert (!args_pos >= 0);
    if index < amount_args_in_regs
    then List.nth regs_to_save index
    else ROffset (r9, 8 * (index - amount_args_in_regs))
  ;;

  let add_arg ~argc i name =
    assert (0 <= i && i < argc);
    if is_arg_in_reg i then incr last_pos;
    if i = 0 then args_pos := !last_pos;
    Hashtbl.add store name !last_pos;
    Hashtbl.add args name (use_arg_by_index i)
  ;;

  let remove_args xs =
    log "Removing info about args [ %a ]" (pp_space_list Ident.pp) xs;
    ListLabels.iteri
      ~f:(fun i arg ->
        Hashtbl.remove store arg;
        if is_arg_in_reg i then decr last_pos)
      xs;
    args_pos := 0;
    if !last_pos <> 0 then Printf.printf "Last pos = %d\n" !last_pos;
    assert (!last_pos = 0);
    Hashtbl.clear args
  ;;

  (* The [reg] a local lives in: an argument slot, or an [rbp]-relative
     stack slot. Resolved at [emit] time, while [store]/[args] still
     describe the current function. *)
  let local_reg (name : Ident.t) : reg =
    match Hashtbl.find_opt args name with
    | Some arg -> arg
    | None -> make_rbp_offset (-find_exn name)
  ;;

  let keys () =
    Hashtbl.to_seq_keys store
    |> Seq.fold_left (fun acc x -> Format.asprintf "%s %a" acc Ident.pp x) ""
  ;;
end

(* int stands for formal arity *)
let stdlib_externs =
  [ 1, "add_gc_static_root"
  ; 2, "rukaml_alloc_closure"
  ; 1, "rukaml_alloc_extra_args"
  ; 1, "rukaml_print_int"
  ; 1, "rukaml_print_int_kaml"
  ; 2, "rukaml_applyN"
  ; 2, "rukaml_field"
  ; 1, "rukaml_tag"
  ; 1, "rukaml_size"
  ; 2, "rukaml_alloc_pair"
  ; 2, "rukaml_alloc_block"
  ; 0, "rukaml_array_stdin"
  ; 2, "rukaml_array_set"
  ; 1, "rukaml_array_read_in"
  ; 1, "rukaml_block_size"
  ; 1, "rukaml_block_tag"
  ; 2, "rukaml_block_nth"
  ; 0, "rukaml_match_failure"
  ; 3, "rukaml_initialize"
  ; 1, "rukaml_gc_compact"
  ; 1, "rukaml_gc_print_stats"
  ; 1, "rukaml_print_alloc_closure_count"
  ; 1, "rukaml_alloc_printf_closure"
  ; 2, "rukaml_alloc_fprintf_closure"
  ; 1, "rukaml_alloc_sprintf_closure"
  ; 0, "rukaml_stdout"
  ; 2, "rukaml_equal_struct"
  ; 1, "rukaml_string_of_char_list"
  ; 2, "rukaml_string_equal"
  ; 2, "rukaml_string_nth"
  ; 1, "rukaml_string_len"
  ; 2, "rukaml_apply1"
  ; 3, "rukaml_apply2"
  ; 0, "rukaml_stdin"
  ; 0, "rukaml_stdout"
  ; 0, "rukaml_stderr"
  ; 3, "rukaml_substring_sysv"
  ; 1, "rukaml_open_in"
  ; 1, "rukaml_open_out"
  ; 1, "rukaml_close_channel"
  ; 1, "rukaml_end_of_input"
  ; 1, "rukaml_input_char"
  ; 0, "rukaml_argv"
  ; 1, "rukaml_trace_val"
  ]
;;

let stdlib_aliases =
  [ "print", "rukaml_print_int_kaml"
  ; "printf", "rukaml_alloc_printf_closure"
  ; "fprintf", "rukaml_alloc_fprintf_closure"
  ; "sprintf", "rukaml_alloc_sprintf_closure"
  ; "string_len", "rukaml_string_len"
  ; "string_nth", "rukaml_string_nth"
  ; "string_equal", "rukaml_string_equal"
  ; "string_of_char_list", "rukaml_string_of_char_list"
  ; "array_len", "rukaml_block_size"
  ; "array_get", "rukaml_block_nth"
  ; "array_set", "rukaml_array_set"
  ; "block_nth", "rukaml_block_nth"
  ; "block_size", "rukaml_block_size"
  ; "block_tag", "rukaml_block_tag"
  ; "stdin", "rukaml_stdin"
  ; "stdout", "rukaml_stdout"
  ; "stderr", "rukaml_stderr"
  ; "end_of_input", "rukaml_end_of_input"
  ; "input_char", "rukaml_input_char"
  ; "gc_stats", "rukaml_gc_print_stats"
  ; "gc_compact", "rukaml_gc_compact"
  ; "closure_count", "rukaml_print_alloc_closure_count"
  ; "open_in", "rukaml_open_in"
  ; "open_out", "rukaml_open_out"
  ; "close_in", "rukaml_close_channel"
  ; "close_out", "rukaml_close_channel"
  ; "sys_argv", "rukaml_argv"
  ; "trace_rukaml_val", "rukaml_trace_val"
  ]
;;

module Toplevel = struct
  (* immediate is anything that needs to be evaluated before control flow enters main *)
  type immediate =
    | Constant (* let x = <expr which is not a lambda> *)
    | Match (* let 42 = <expr> *)
    | Eval (* let () = <expr> or let _ = <expr> *)

  type kind =
    | Main (* main: *)
    | Alias of { aliasee : Ident.t }
    | Function of { argc : int }
    | Immediate of immediate

  type t =
    { ident : Ident.t
    ; kind : kind
    }

  type toplevel = t

  let store : (Ident.t, toplevel) Hashtbl.t = Hashtbl.create 100
  let contains (ident : Ident.t) = Hashtbl.mem store ident
  let has_key = contains
  let is_toplevel = contains

  (* TODO: rename to 'find' *)
  let rec find_opt (ident : Ident.t) =
    match Hashtbl.find_opt store ident with
    | Some { kind = Alias { aliasee }; _ } -> find_opt aliasee
    | x -> x
  ;;

  let rec find_exn (ident : Ident.t) =
    match Hashtbl.find_opt store ident with
    | Some { kind = Alias { aliasee }; _ } -> find_exn aliasee
    | Some x -> x
    | None ->
      Format.eprintf "Can't find toplevel %a\n" Ident.pp ident;
      raise Not_found
  ;;

  (* __immediates is used to make toplevel evaluation in the order of declaration *)
  let __immediates : toplevel Queue.t = Queue.create ()
  let iter_immediates f = Queue.iter f __immediates

  let extend (ident : Ident.t) ~kind =
    let toplevel = { ident; kind } in
    Hashtbl.add store ident toplevel;
    match kind with
    | Immediate _ -> Queue.add toplevel __immediates
    | _ -> ()
  ;;

  (* Encode [ident] as an assembler label.
     Names made only of letters, digits and underscores are used as-is,
     so existing output does not change.
     Any other character is encoded as [_code%u] and the unique id is
     appended, mirroring [Mangling.mangle_single_name].
     This makes e.g. the let* operator (hum_name "let*") a valid label
     that cannot collide with a user-written name. *)
  let encode_label (ident : Ident.t) : string =
    let is_label_char c =
      ('A' <= c && c <= 'Z')
      || ('a' <= c && c <= 'z')
      || ('0' <= c && c <= '9')
      || c = '_'
    in
    if String.for_all is_label_char ident.hum_name
    then ident.hum_name
    else (
      let buf = Buffer.create (String.length ident.hum_name + 8) in
      String.iter
        (fun c ->
           if is_label_char c
           then Buffer.add_char buf c
           else Printf.bprintf buf "_code%u" (Char.code c))
        ident.hum_name;
      Buffer.add_string buf (Printf.sprintf "_id%d" ident.id);
      Buffer.contents buf)
  ;;

  let%expect_test "encode_label" =
    let show s = Format.printf "%s\n" (encode_label (Ident.ident s 42)) in
    show "let*";
    show "let_star";
    show "let*>";
    [%expect
      {|
      let_code42_id42
      let_star
      let_code42_code62_id42 |}]
  ;;

  let rec pp_toplevel_ident ppf { ident; kind } =
    match kind with
    | Main -> Format.fprintf ppf "main"
    | Alias { aliasee } -> pp_toplevel_ident ppf (find_exn aliasee)
    | _ -> Format.fprintf ppf "%s" (encode_label ident)
  ;;

  let pp_label_exn ppf (ident : Ident.t) =
    let toplevel = find_exn ident in
    pp_toplevel_ident ppf toplevel
  ;;

  let pp_toplevel_exn ppf (ident : Ident.t) =
    let toplevel = find_exn ident in
    Format.fprintf ppf "[rel %a]" pp_toplevel_ident toplevel
  ;;

  let is_toplevel_function (ident : Ident.t) =
    match find_opt ident with
    | Some { kind = Function _; _ } -> true
    | _ -> false
  ;;

  let is_toplevel_constant (ident : Ident.t) =
    match find_opt ident with
    | Some { kind = Immediate Constant; _ } -> true
    | _ -> false
  ;;

  let is_main (ident : Ident.t) =
    match find_opt ident with
    | Some { kind = Main; _ } -> true
    | _ -> false
  ;;

  (* TODO: it is not the best way to resolve aliases *)
  let rec resolve_alias fident =
    match find_exn fident with
    | { kind = Alias { aliasee }; _ } -> resolve_alias aliasee
    | { ident; _ } -> ident
  ;;
end

module Mangling = struct
  let bounded =
    (* main, stdlib_externs and aliases for them are initially bounded identifiers *)
    [ Ident.ident "main" 0 ]
    @ List.map (fun (_argc, ident) -> Ident.ident ident 0) stdlib_externs
    @ List.map (fun (alias, _aliasee) -> Ident.ident alias 0) stdlib_aliases
  ;;

  let mangle_names_stru = Compile_lib.Mangling.mangle_names_stru ~bounded
end

module Addr_of_var = struct
  (* Resolve a variable to an [operand] at [emit] time: a local/argument
     [reg], or a [rel] toplevel label. *)
  let operand_exn ident =
    match Addr_of_local.local_reg ident with
    | r -> Reg r
    | exception Not_found ->
      (match Toplevel.find_opt ident with
       | Some _ -> Rel (Format.asprintf "%a" Toplevel.pp_label_exn ident)
       | None -> failwiths "Can't find location of a variable %s" ident.hum_name)
  ;;

  let is_defined (ident : Ident.t) = Addr_of_local.has_key ident || Toplevel.has_key ident
end

let toplevel_label ident = Format.asprintf "%a" Toplevel.pp_label_exn ident

let dest_operand = function
  | DDiscard -> Rel "rukaml_discard"
  | DReg s -> Reg (RU s)
  | DStack_var name -> Reg (Addr_of_local.local_reg name)
  | DStatic_var name -> Rel (toplevel_label name)
;;

let is_tailcall = function
  | DReg "rax" -> true
  | _ -> false
;;

let deallocate_frame_for_tailcall busy_by_locals =
  let maybe_load_callee_saved_args () =
    if Hashtbl.length Addr_of_local.args > amount_args_in_regs
    then emit mov (Reg r14) (Reg (ROffset (rbp, -8 * amount_args_to_save)))
  in
  let stack_for_my_args =
    min amount_args_to_save (round_up_to_2 (Hashtbl.length Addr_of_local.args))
  in
  emit
    ~comm:"Deallocate function frame for tail call"
    add
    (Reg rsp)
    (Words busy_by_locals);
  maybe_load_callee_saved_args ();
  emit ~comm:"Remove saved on stack args" add (Reg rsp) (Words stack_for_my_args)
;;

let emit_alloc_closure ~fname ~argc =
  emit mov (Reg rdi) (Addr (toplevel_label fname));
  emit mov (Reg rsi) (Imm argc);
  emit call "rukaml_alloc_closure"
;;

let allocate_locals input_anf : (now:unit -> unit) * int =
  let names = ref [] in
  let rec helper = function
    | ANF.EComplex c -> helper_c c
    | ELet (_flg, Apat_var name, rhs, where_) ->
      Addr_of_local.extend name;
      names := name :: !names;
      helper_c rhs;
      helper where_
    | ELet (_flg, (Apat_any | Apat_unit | Apat_const _), rhs, where_) ->
      helper_c rhs;
      helper where_
  and helper_c = function
    | CIte (_, th, el) ->
      helper th;
      helper el
    | CConstruct _ | CTuple _ | CApp _ | CAtom _ -> ()
  in
  helper input_anf;
  let count = List.length !names in
  let is_has_padding = ref false in
  (* assert (count = Addr_of_local.get_locals_count ()); *)
  (* If assertion fails it's like a number of locals with the same names *)
  let args_repr = Ident.concat_str !names in
  if count > 0
  then
    emit
      ~comm:(Printf.sprintf "allocate for local variables %s" args_repr)
      sub
      (Reg rsp)
      (Words count);
  let deallocate_padding =
    if count mod 2 = 1
    then (
      is_has_padding := true;
      let pad_name = Ident.of_string @@ Printf.sprintf "__pad%d" (gensym ()) in
      emit ~comm:"allocate padding for locals" sub (Reg rsp) (Imm 8);
      Addr_of_local.extend pad_name;
      fun () ->
        Addr_of_local.remove_local pad_name;
        emit ~comm:"deallocate padding for locals" add (Reg rsp) (Imm 8))
    else fun () -> ()
  in
  let deallocate =
    if count > 0
    then (
      fun ~now ->
        let () = now in
        deallocate_padding ();
        emit
          ~comm:(Printf.sprintf "deallocate local variables %s" args_repr)
          add
          (Reg rsp)
          (Words count);
        !names |> List.iter Addr_of_local.remove_local)
    else
      fun ~now ->
        let () = now in
        ()
  in
  let real_count = count + if !is_has_padding then 1 else 0 in
  deallocate, real_count
;;

let list_iter_revindex ~f xs =
  let l = List.length xs in
  List.iteri (fun n x -> f (l - n - 1) x) xs
;;

let rec generate_body ppf body =
  let is_toplevel = Toplevel.is_toplevel in
  let open Frontend.Parsetree in
  let open Compile_lib in
  let dealloc_locals, locals_stack = allocate_locals body in
  let compute_args_for_call ?f ?(put_from = 0) args =
    let count = List.length args in
    let args_temp_storage : (reg * int) list ref = ref [] in
    let save_in_temp reg i =
      let temp_place = ROffset (rsp, 8 * List.length !args_temp_storage) in
      args_temp_storage := (temp_place, i + put_from) :: !args_temp_storage;
      emit mov (Reg temp_place) (Reg reg)
    in
    let maybe_alloc_extra_args_space args =
      if args <= amount_args_in_regs
      then ()
      else (
        let extra = args - amount_args_in_regs in
        emit ~comm:"Allocate space for extra args" mov (Reg rdi) (Imm extra);
        emit call "rukaml_alloc_extra_args";
        emit mov (Reg r9) (Reg rax))
    in
    let pp_access ?(doc = "") v i =
      emit ~comm:doc mov (Reg r12) (Imm v);
      save_in_temp r12 i
    in
    let on_arg i arg =
      match arg with
      | Compile_lib.ANF.AUnit | AConst (PConst_bool false) -> pp_access 0 i
      | AConst (PConst_bool true) -> pp_access 1 i
      | AConst (PConst_int n) -> pp_access ~doc:"constant" n i
      | AConst (PConst_char c) -> pp_access ~doc:"constant" (Char.code c) i
      | AConst (PConst_string s) ->
        (* notice: strings representation differs from adt/array/tuple, so rukaml_emit_alloc_block is not used here *)
        let payload_words_n = (String.length s + 7) / 8 in
        (* +1 to store String.length s in the last word *)
        emit ~comm:"size of block for string" mov (Reg rdi) (Imm (payload_words_n + 1));
        emit ~comm:"string tag" mov (Reg rsi) (Imm 252);
        emit call "rukaml_alloc_block";
        List.iteri
          (fun i ch -> emit movq (Reg (ROffset (rax, i))) (Imm (Char.code ch)))
          (Base.String.to_list s);
        emit movq (Reg (ROffset (rax, 8 * payload_words_n))) (Imm (String.length s));
        save_in_temp rax i
      | AVar vname when is_toplevel vname ->
        (match Toplevel.find_exn vname with
         | { kind = Function { argc = 0 }; ident } ->
           emit call ident.hum_name;
           save_in_temp rax i
         | { kind = Function { argc }; ident = fname } ->
           assert (argc > 0);
           emit_alloc_closure ~fname ~argc;
           save_in_temp rax i
         | { kind = Immediate Constant; ident } ->
           emit mov (Reg rax) (Rel (toplevel_label ident));
           save_in_temp rax i
         | { kind = Main; _ } -> assert false
         | { kind = Alias _; _ } -> assert false
         | { kind = Immediate Eval; _ } -> assert false
         | { kind = Immediate Match; _ } -> assert false)
      | APrimitive ("stdin", 0) ->
        emit call "rukaml_stdin";
        save_in_temp rax i
      | APrimitive ("stdout", 0) ->
        emit call "rukaml_stdout";
        save_in_temp rax i
      | APrimitive ("stderr", 0) ->
        emit call "rukaml_stderr";
        save_in_temp rax i
      | APrimitive ("sys_argv", 0) ->
        emit call "rukaml_argv";
        save_in_temp rax i
      | AVar vname ->
        emit
          ~comm:(Format.asprintf "arg \"%a\"" Ident.pp vname)
          movq
          (Reg r8)
          (Addr_of_var.operand_exn vname);
        save_in_temp r8 i
      | ALam _ -> failwith "Should it be representable in ANF?"
      | APrimitive ("print", (1 as argc)) ->
        emit_alloc_closure ~fname:(Ident.ident "rukaml_print_int_kaml" 0) ~argc;
        save_in_temp rax i
      | APrimitive _ -> assert false
      | AArray _ -> assert false
    in
    let move_arg arg =
      let temp_place, i = arg in
      let to_place = Addr_of_local.put_arg_by_index i in
      if i >= amount_args_in_regs
      then (
        emit mov (Reg r11) (Reg temp_place);
        emit mov (Reg to_place) (Reg r11))
      else emit mov (Reg to_place) (Reg temp_place)
    in
    let fun_name = (Option.get f).Ident.hum_name in
    emit
      ~comm:(Printf.sprintf "Computing args to call %s" fun_name)
      sub
      (Reg rsp)
      (Words count);
    maybe_alloc_extra_args_space (put_from + count);
    ListLabels.iteri args ~f:on_arg;
    List.iter move_arg !args_temp_storage;
    emit ~comm:"End of computing fun args" add (Reg rsp) (Words count)
  in
  let rec helper dest = function
    | Compile_lib.ANF.EComplex c -> helper_c dest c
    | ELet (_, Apat_var name, rhs, wher) ->
      assert (Addr_of_local.contains name);
      let rhs_dest = DStack_var name in
      helper_c rhs_dest rhs;
      helper dest wher
    | ELet (_, (Apat_any | Apat_unit), rhs, wher) ->
      helper_c DDiscard rhs;
      helper dest wher
    | ELet (_, Apat_const lhs, rhs, wher) ->
      let pad = Ident.of_string (gen_name ~prefix:"pad" ()) in
      let scrut = Ident.of_string (gen_name ~prefix:"scrut" ()) in
      Addr_of_local.extend pad;
      Addr_of_local.extend scrut;
      emit sub (Reg rsp) (Imm 16);
      helper_c (DStack_var scrut) rhs;
      helper_a (DReg "rdi") (ANF.AConst lhs);
      emit movq (Reg rsi) (Reg (Addr_of_local.local_reg scrut));
      Addr_of_local.remove_local scrut;
      Addr_of_local.remove_local pad;
      emit add (Reg rsp) (Imm 16);
      emit call "rukaml_equal_struct";
      emit cmp (Reg rax) (Imm 1);
      let fail_lab = Printf.sprintf "lab_fail_%d" (gensym ()) in
      let cont_lab = Printf.sprintf "lab_cont_%d" (gensym ()) in
      emit jne fail_lab;
      emit jmp cont_lab;
      emit label fail_lab;
      emit call "rukaml_match_failure";
      emit label cont_lab;
      helper dest wher
  and helper_c (dest : dest) = function
    | CIte (CAtom (AConst (Frontend.Parsetree.PConst_bool true)), bth, _bel) ->
      helper dest bth
    | CIte (CAtom (AConst (Frontend.Parsetree.PConst_bool false)), _bth, bel) ->
      helper dest bel
    | CIte
        ( CApp
            ( APrimitive ("=", 2)
            , AConst (Frontend.Parsetree.PConst_int l)
            , [ AConst (Frontend.Parsetree.PConst_int r) ] )
        , bth
        , bel ) ->
      (* This is not entirely correct, because OCaml number and target could be different *)
      helper dest (if l = r then bth else bel)
    | CIte
        ( CApp (APrimitive ("=", 2), AVar v, [ AConst (Frontend.Parsetree.PConst_int l) ])
        , bth
        , bel ) ->
      emit movq (Reg r11) (Imm l);
      emit movq (Reg r12) (Addr_of_var.operand_exn v);
      emit cmp (Reg r11) (Reg r12);
      let eq_lab = Printf.sprintf "lab_%d" (gensym ()) in
      let exit_lab = Printf.sprintf "lab_%d" (gensym ()) in
      emit jne eq_lab;
      helper dest bth;
      emit jmp exit_lab;
      emit label eq_lab;
      helper dest bel;
      emit jmp exit_lab;
      emit label exit_lab
    | CIte (CAtom (AVar econd), bth, bel) when Addr_of_var.is_defined econd ->
      emit movq (Reg rdx) (Addr_of_var.operand_exn econd);
      emit cmp (Reg rdx) (Imm 0);
      let el_lab = Printf.sprintf "lab_then_%d" (gensym ()) in
      let fin_lab = Printf.sprintf "lab_endif_%d" (gensym ()) in
      emit je el_lab;
      helper dest bth;
      emit jmp fin_lab;
      emit label el_lab;
      helper dest bel;
      emit label fin_lab
    | CApp (APrimitive ("exit", 1), AVar arg, []) ->
      emit mov (Reg rdi) (Addr_of_var.operand_exn arg);
      emit ~comm:"syscall exit" mov (Reg rax) (Imm 60);
      emit syscall
    | CApp (APrimitive ("exit", 1), AConst (PConst_int n), []) ->
      emit mov (Reg rdi) (Imm n);
      emit ~comm:"syscall exit" mov (Reg rax) (Imm 60);
      emit syscall
    | CApp (APrimitive ("print", 1), AVar arg, []) ->
      emit mov (Reg rdi) (Addr_of_var.operand_exn arg);
      emit call "rukaml_print_int";
      emit mov (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("block_tag", 1), obj, []) ->
      helper_a (DReg "rdi") obj;
      emit call "rukaml_block_tag";
      emit mov (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("block_size", 1), obj, []) ->
      helper_a (DReg "rdi") obj;
      emit call "rukaml_block_size";
      emit mov (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("field", 2), AConst (PConst_int n), [ obj ])
    | CApp (APrimitive ("block_nth", 2), obj, [ AConst (PConst_int n) ]) ->
      helper_a (DReg "rdi") obj;
      emit mov (Reg rsi) (Imm n);
      emit call "rukaml_block_nth";
      emit mov (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("field", 2), AVar v, [ obj ])
    | CApp (APrimitive ("block_nth", 2), obj, [ AVar v ])
      when Addr_of_var.is_defined v ->
      helper_a (DReg "di") obj;
      emit mov (Reg rsi) (Addr_of_var.operand_exn v);
      emit call "rukaml_block_nth";
      emit mov (dest_operand dest) (Reg rax)
    (* >>> TODO: get rid of it *)
    | CApp (APrimitive (("fprintf" as fname), (2 as argc)), arg1, []) ->
      emit_rukaml_applyN dest ~fname ~arg1 ~argc
    | CApp (APrimitive (("block_nth" as fname), (2 as argc)), arg1, []) ->
      emit_rukaml_applyN dest ~fname ~arg1 ~argc
    | CApp (APrimitive (("string_nth" as fname), (2 as argc)), arg1, []) ->
      emit_rukaml_applyN dest ~fname ~arg1 ~argc
    | CApp (APrimitive (("string_equal" as fname), (2 as argc)), arg1, []) ->
      emit_rukaml_applyN dest ~fname ~arg1 ~argc
    | CApp (APrimitive (("array_get" as fname), (2 as argc)), arg1, []) ->
      emit_rukaml_applyN dest ~fname ~arg1 ~argc
    (* <<< *)
    | CApp (APrimitive (("printf" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~fname ~arg
    | CApp (APrimitive (("sprintf" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~fname ~arg
    | CApp (APrimitive (("fprintf" as fname), 2), arg1, [ arg2 ]) ->
      emit_rukaml_apply2 dest ~fname ~arg1 ~arg2
    | CApp (APrimitive (("string_len" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~fname ~arg
    | CApp (APrimitive (("block_nth" as fname), 2), arg1, [ arg2 ]) ->
      emit_rukaml_apply2 dest ~fname ~arg1 ~arg2
    | CApp (APrimitive (("string_nth" as fname), 2), arg1, [ arg2 ]) ->
      emit_rukaml_apply2 dest ~fname ~arg1 ~arg2
    | CApp (APrimitive (("string_equal" as fname), 2), arg1, [ arg2 ]) ->
      emit_rukaml_apply2 dest ~fname ~arg1 ~arg2
    | CApp (APrimitive (("string_of_char_list" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~arg ~fname
    | CApp (APrimitive (("open_in" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~arg ~fname
    | CApp (APrimitive (("open_out" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~arg ~fname
    | CApp (APrimitive (("input_char" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~arg ~fname
    | CApp (APrimitive (("end_of_input" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~arg ~fname
    | CApp (APrimitive ((("close_in" | "close_out") as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~fname ~arg
    | CApp (APrimitive (("array_set" as fname), (3 as argc)), arg1, []) ->
      emit_rukaml_applyN dest ~fname ~argc ~arg1
    | CApp (APrimitive ("substring", 3), arg1, [ arg2; arg3 ]) ->
      helper_a (DReg "rdi") arg1;
      helper_a (DReg "rsi") arg2;
      helper_a (DReg "rdx") arg3;
      emit call "rukaml_substring_sysv";
      emit mov (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("array_set", 3), arg1, [ arg2; arg3 ]) ->
      emit add (Reg rsp) (Words (-4));
      let pad1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
      let name1 = Ident.of_string @@ gen_name ~prefix:"arg1" () in
      let name2 = Ident.of_string @@ gen_name ~prefix:"arg2" () in
      let name3 = Ident.of_string @@ gen_name ~prefix:"arg2" () in
      Addr_of_local.extend pad1;
      Addr_of_local.extend name1;
      Addr_of_local.extend name2;
      Addr_of_local.extend name3;
      (* TODO: Understand again calling convention here *)
      helper_a (DReg "rdi") arg1;
      helper_a (DReg "rsi") arg2;
      helper_a (DReg "rdx") arg3;
      emit call "rukaml_array_set";
      Addr_of_local.remove_local name3;
      Addr_of_local.remove_local name2;
      Addr_of_local.remove_local name1;
      Addr_of_local.remove_local pad1;
      emit add (Reg rsp) (Words 4);
      emit mov (dest_operand dest) (Reg rax)
    | CApp (APrimitive (("array_get" as fname), 2), arg1, [ arg2 ]) ->
      emit_rukaml_apply2 dest ~fname ~arg1 ~arg2
    | CApp (APrimitive (("array_len" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~fname ~arg
    | CApp (APrimitive ("char_code", 1), arg1, []) ->
      (match arg1 with
       | AVar v when Addr_of_var.is_defined v ->
         emit mov (Reg r11) (Addr_of_var.operand_exn v);
         emit mov (dest_operand dest) (Reg r11)
       | AConst (PConst_char c) -> emit movq (dest_operand dest) (Imm (Char.code c))
       | _ -> failwith "Should not happen")
    | CApp (APrimitive ("=", 2), AConst (PConst_int l), [ AConst (PConst_int r) ]) ->
      if l = r
      then emit movq (dest_operand dest) (Imm 1)
      else emit movq (dest_operand dest) (Imm 0)
    | CApp (APrimitive ("=", 2), AConst (PConst_int n), [ AVar vname ])
    | CApp (APrimitive ("=", 2), AVar vname, [ AConst (PConst_int n) ]) ->
      emit movq (Reg r11) (Addr_of_var.operand_exn vname);
      emit movq (Reg r12) (Imm n);
      emit cmp (Reg r11) (Reg r12);
      let eq_lab = Printf.sprintf "lab_%d" (gensym ()) in
      let exit_lab = Printf.sprintf "lab_%d" (gensym ()) in
      emit je eq_lab;
      emit movq (dest_operand dest) (Imm 0);
      emit jmp exit_lab;
      emit label eq_lab;
      emit movq (dest_operand dest) (Imm 1);
      emit jmp exit_lab;
      emit label exit_lab
    | CApp (APrimitive ("=", 2), AVar v1, [ AVar v2 ])
      when Addr_of_var.(is_defined v1 && is_defined v2) ->
      emit movq (Reg rdi) (Addr_of_var.operand_exn v1);
      emit movq (Reg rsi) (Addr_of_var.operand_exn v2);
      emit call "rukaml_equal_struct";
      emit movq (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("=", 2), AVar var, [ obj ]) when Addr_of_var.is_defined var ->
      helper_a (DReg "rdi") obj;
      emit movq (Reg rsi) (Addr_of_var.operand_exn var);
      emit call "rukaml_equal_struct";
      emit movq (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("=", 2), obj, [ AVar var ]) when Addr_of_var.is_defined var ->
      helper_a (DReg "rdi") obj;
      emit movq (Reg rsi) (Addr_of_var.operand_exn var);
      emit call "rukaml_equal_struct";
      emit movq (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("=", 2), a1, [ a2 ]) ->
      helper_a (DReg "rdi") a1;
      let name1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
      let name2 = Ident.of_string @@ gen_name ~prefix:"arg1" () in
      Addr_of_local.extend name1;
      Addr_of_local.extend name2;
      emit add (Reg rsp) (Words (-2));
      emit movq (Reg (ROffset (rsp, 0))) (Reg rdi);
      helper_a (DReg "rsi") a2;
      emit movq (Reg rdi) (Reg (ROffset (rsp, 0)));
      emit add (Reg rsp) (Words 2);
      Addr_of_local.remove_local name2;
      Addr_of_local.remove_local name1;
      emit call "rukaml_equal_struct";
      emit movq (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("+", 2), AVar vname, [ AConst (PConst_int n) ])
    | CApp (APrimitive ("+", 2), AConst (PConst_int n), [ AVar vname ]) ->
      emit movq (Reg r11) (Addr_of_var.operand_exn vname);
      if n = 1 then emit inc (Reg r11) else emit add (Reg r11) (Imm n);
      emit movq (dest_operand dest) (Reg r11)
    | CApp (APrimitive ("*", 2), AVar vname, [ AConst (PConst_int n) ])
    | CApp (APrimitive ("*", 2), AConst (PConst_int n), [ AVar vname ]) ->
      emit movq (Reg r11) (Addr_of_var.operand_exn vname);
      emit imul (Reg r11) (Imm n);
      emit movq (dest_operand dest) (Reg r11)
    | CApp (APrimitive ("-", 2), AVar vname, [ AConst (PConst_int n) ]) ->
      emit movq (Reg r11) (Addr_of_var.operand_exn vname);
      if n = 1 then emit dec (Reg r11) else emit sub (Reg r11) (Imm n);
      emit movq (dest_operand dest) (Reg r11)
    | CApp (APrimitive ("-", 2), AConst (PConst_int n), [ AVar vname ]) ->
      emit movq (Reg r11) (Imm n);
      emit movq (Reg r12) (Addr_of_var.operand_exn vname);
      emit sub (Reg r11) (Reg r12);
      emit movq (dest_operand dest) (Reg r11)
    (* TODO?: make folding optional here *)
    | CApp
        ( APrimitive ((("+" | "*" | "-") as op), 2)
        , AConst (PConst_int n1)
        , [ AConst (PConst_int n2) ] ) ->
      let n =
        match op with
        | "+" -> n1 + n2
        | "*" -> n1 * n2
        | "-" -> n1 - n2
        | _ -> assert false
      in
      emit movq (dest_operand dest) (Imm n)
    (* TODO?: make folding optional here *)
    | CApp
        ( APrimitive ((("&&" | "||") as op), 2)
        , AConst (PConst_bool b1)
        , [ AConst (PConst_bool b2) ] ) ->
      let n =
        match op with
        | "&&" -> Bool.to_int (b1 && b2)
        | "||" -> Bool.to_int (b1 || b2)
        | _ -> assert false
      in
      emit movq (dest_operand dest) (Imm n)
    | CApp (APrimitive ((("+" | "*" | "-" | "&&" | "||") as op), 2), AVar vl, [ AVar vr ])
      ->
      emit movq (Reg r11) (Addr_of_var.operand_exn vl);
      emit movq (Reg r12) (Addr_of_var.operand_exn vr);
      (match op with
       | "+" -> emit add (Reg r11) (Reg r12)
       | "*" -> emit imul (Reg r11) (Reg r12)
       | "-" -> emit sub (Reg r11) (Reg r12)
       | "&&" -> emit and_ (Reg r11) (Reg r12)
       | "||" -> emit or_ (Reg r11) (Reg r12)
       | _ -> assert false);
      emit mov (dest_operand dest) (Reg r11)
    | CApp (APrimitive ((("<" | ">" | "<=" | ">=") as op), 2), l, [ r ]) ->
      (match l, r with
       | AConst (PConst_int n), AVar v ->
         emit movq (Reg r11) (Imm n);
         emit movq (Reg r12) (Addr_of_var.operand_exn v)
       | AVar v, AConst (PConst_int n) ->
         emit movq (Reg r11) (Addr_of_var.operand_exn v);
         emit movq (Reg r12) (Imm n)
       | AConst (PConst_char ch), AVar v ->
         emit movq (Reg r11) (Imm (Char.code ch));
         emit movq (Reg r12) (Addr_of_var.operand_exn v)
       | AVar v, AConst (PConst_char ch) ->
         emit movq (Reg r11) (Addr_of_var.operand_exn v);
         emit movq (Reg r12) (Imm (Char.code ch))
       | AVar vl, AVar vr ->
         emit movq (Reg r11) (Addr_of_var.operand_exn vl);
         emit movq (Reg r12) (Addr_of_var.operand_exn vr)
       (* TODO: it can be folded *)
       | AConst (PConst_int n1), AConst (PConst_int n2) ->
         emit movq (Reg r11) (Imm n1);
         emit movq (Reg r12) (Imm n2)
       | AConst (PConst_char ch1), AConst (PConst_char ch2) ->
         emit movq (Reg r11) (Imm (Char.code ch1));
         emit movq (Reg r12) (Imm (Char.code ch2))
       | _ -> assert false);
      emit cmp (Reg r11) (Reg r12);
      (match op with
       | "<" -> emit setcc "l" (Reg r11b)
       | ">" -> emit setcc "g" (Reg r11b)
       | "<=" -> emit setcc "le" (Reg r11b)
       | ">=" -> emit setcc "ge" (Reg r11b)
       | _ -> assert false);
      emit and_ (Reg r11) (Imm 1);
      emit movq (dest_operand dest) (Reg r11)
    | CApp (APrimitive ("&&", 2), AVar v, [ AConst (PConst_bool true) ])
    | CApp (APrimitive ("&&", 2), AConst (PConst_bool true), [ AVar v ])
    | CApp (APrimitive ("||", 2), AVar v, [ AConst (PConst_bool false) ])
    | CApp (APrimitive ("||", 2), AConst (PConst_bool false), [ AVar v ]) ->
      emit movq (Reg r11) (Addr_of_var.operand_exn v);
      emit mov (dest_operand dest) (Reg r11)
    | CApp (APrimitive ("||", 2), AConst (PConst_bool true), [ _ ])
    | CApp (APrimitive ("||", 2), _, [ AConst (PConst_bool true) ]) ->
      emit mov (dest_operand dest) (Imm 1)
    | CApp (APrimitive ("&&", 2), AConst (PConst_bool false), [ _ ])
    | CApp (APrimitive ("&&", 2), _, [ AConst (PConst_bool false) ]) ->
      emit mov (dest_operand dest) (Imm 0)
    | CApp (AVar f, arg1, []) when Toplevel.is_toplevel_constant f ->
      (* f is closure *)
      helper_a (DReg "rdx") arg1;
      emit ~comm:"no float arguments" mov (Reg rax) (Imm 0);
      emit mov (Reg rdi) (Rel (toplevel_label f));
      emit ~comm:"argc" mov (Reg rsi) (Imm 1);
      emit call "rukaml_applyN";
      emit mov (dest_operand dest) (Reg rax)
    (* TODO: | CApp (AVar f, (AUnit as arg), []) *)
    | CApp (AVar f, (AConst _ as arg), [])
    | CApp (AVar f, (APrimitive _ as arg), [])
    | CApp (AVar f, (AVar _ as arg), [])
      when Addr_of_local.has_key f ->
      helper_a (DReg "rsi") arg;
      emit ~comm:"no float arguments" mov (Reg rax) (Imm 0);
      emit mov (Reg rdi) (Reg (Addr_of_local.local_reg f));
      if Opts.is_permitted TailCall && is_tailcall dest
      then (
        deallocate_frame_for_tailcall locals_stack;
        emit pop (Reg rbp);
        emit jmp "rukaml_apply1")
      else (
        emit call "rukaml_apply1";
        emit mov (dest_operand dest) (Reg rax))
    | CApp (APrimitive ("print", 1), AConst (PConst_int n), []) ->
      emit mov (Reg rdi) (Imm n);
      emit call "rukaml_print_int";
      emit movq (dest_operand dest) (Imm 0)
    | CApp (APrimitive ("rukaml_input_all", 1), arg1, []) ->
      helper_a (DReg "rdi") arg1;
      emit call "rukaml_print_int";
      emit movq (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("trace_rukaml_val", 1), arg1, []) ->
      helper_a (DReg "rdi") arg1;
      emit call "rukaml_trace_val";
      emit movq (dest_operand dest) (Reg rax)
    | CApp (APrimitive ("gc_compact", 1), _, []) ->
      emit mov (Reg rdi) (Reg rsp);
      emit mov (Reg rsi) (Imm 0);
      emit call "rukaml_gc_compact"
    | CApp (APrimitive ("gc_stats", 1), _, []) ->
      emit mov (Reg rdi) (Imm 0);
      emit mov (Reg rsi) (Imm 0);
      emit call "rukaml_gc_print_stats"
    | CApp (APrimitive ("closure_count", 1), _, []) ->
      emit mov (Reg rdi) (Imm 0);
      emit mov (Reg rsi) (Imm 0);
      emit call "rukaml_print_alloc_closure_count"
    | CApp (APrimitive ("match_failure", _), _, []) -> emit call "rukaml_match_failure"
    | CApp (AVar f, arg1, args) as _cexpr when Toplevel.is_toplevel_function f ->
      (* Callig a rukaml function uses custom calling convention.
           CDECL convention: all arguments on stack, LTR *)
      let expected_arity =
        match Toplevel.find_exn f with
        | { kind = Function { argc }; _ } -> argc
        | _ -> assert false
      in
      let formal_arity = 1 + List.length args in
      if expected_arity = formal_arity
      then
        if Opts.is_permitted TailCall && is_tailcall dest
        then (
          compute_args_for_call ~f (arg1 :: args);
          deallocate_frame_for_tailcall locals_stack;
          emit pop (Reg rbp);
          emit ~comm:"making tail call" jmp (toplevel_label f))
        else (
          compute_args_for_call ~f (arg1 :: args);
          emit call (toplevel_label f);
          emit mov (dest_operand dest) (Reg rax))
      else if formal_arity < expected_arity
      then (
        emit mov (Reg rdi) (Addr (toplevel_label f));
        emit mov (Reg rsi) (Imm expected_arity);
        emit
          ~comm:
            (Printf.sprintf "unfull application (%d < %d)" formal_arity expected_arity)
          call
          "rukaml_alloc_closure";
        emit ~comm:"for save closure" sub (Reg rsp) (Imm 16);
        emit mov (Reg (ROffset (rsp, 0))) (Reg rax);
        compute_args_for_call ~f ~put_from:2 (arg1 :: args);
        emit ~comm:"get closure back" mov (Reg rdi) (Reg (ROffset (rsp, 0)));
        emit add (Reg rsp) (Imm 16);
        emit mov (Reg rsi) (Imm formal_arity);
        emit mov (Reg al) (Imm 0);
        emit call "rukaml_applyN";
        emit mov (dest_operand dest) (Reg rax))
      else failwith "Arity mismatch: over application"
    | CAtom atom -> helper_a dest atom
    | CApp _ as anf ->
      Format.eprintf "Unsupported: @[`%a`@]\n%!" Compile_lib.ANF.pp_c anf;
      Format.eprintf "@[`%s`@]\n%!" (Compile_lib.ANF.show_c_expr anf);
      failwiths "Not implemented %d" __LINE__
    | CTuple (x1, x2, xs) ->
      emit_initialize_block dest ~fields:(x1 :: x2 :: xs) ~tag:0 ~name:"tuple"
    | CConstruct (tag, []) -> emit movq (dest_operand dest) (Imm tag)
    | CConstruct (tag, fields) -> emit_initialize_block dest ~fields ~tag ~name:"adt"
    | rest ->
      Format.eprintf "Unsupported: @[`%a`@]\n%!" ANF.pp_c rest;
      failwiths "Not implemented %d" __LINE__
  and helper_a (dest : dest) x =
    (* log "  %s: dest=`%a`, expr = %a" __FUNCTION__ pp_dest dest ANF.pp_a x; *)
    match x with
    | AConst (Frontend.Parsetree.PConst_bool true) ->
      emit movq (dest_operand dest) (Imm 1)
    | AConst (Frontend.Parsetree.PConst_bool false) | AUnit ->
      emit movq (dest_operand dest) (Imm 0)
    | AConst (Frontend.Parsetree.PConst_int n) -> emit movq (dest_operand dest) (Imm n)
    | AConst (Frontend.Parsetree.PConst_char c) ->
      emit movq (dest_operand dest) (Imm (Char.code c))
    | APrimitive ("print", 1) ->
      emit_alloc_closure ~fname:(Ident.ident "rukaml_print_int_kaml" 0) ~argc:1;
      emit mov (dest_operand dest) (Reg rax)
    | APrimitive ("stdin", 0) ->
      emit call "rukaml_stdin";
      emit mov (dest_operand dest) (Reg rax)
    | APrimitive ("stdout", 0) ->
      emit call "rukaml_stdout";
      emit mov (dest_operand dest) (Reg rax)
    | APrimitive ("stderr", 0) ->
      emit call "rukaml_stderr";
      emit mov (dest_operand dest) (Reg rax)
    | APrimitive ("sys_argv", 0) ->
      emit call "rukaml_argv";
      emit mov (dest_operand dest) (Reg rax)
    | AVar vname when Addr_of_local.has_key vname ->
      emit
        ~comm:(Format.asprintf "access local var \"%a\" [1/2]" Ident.pp vname)
        movq
        (Reg rdx)
        (Reg (Addr_of_local.local_reg vname));
      emit
        ~comm:(Format.asprintf "access local var \"%a\" [2/2]" Ident.pp vname)
        movq
        (dest_operand dest)
        (Reg rdx)
    | AVar vname when Toplevel.is_toplevel vname ->
      (match Toplevel.find_exn vname with
       | { kind = Function { argc = 0 }; ident } ->
         (* TODO: it's weird *)
         emit call ident.hum_name;
         emit mov (dest_operand dest) (Reg rax)
       | { kind = Function { argc }; ident = fname } ->
         assert (argc > 0);
         emit_alloc_closure ~fname ~argc;
         emit mov (dest_operand dest) (Reg rax)
       | { kind = Immediate Constant; ident } ->
         emit mov (Reg rax) (Rel (toplevel_label ident));
         emit movq (dest_operand dest) (Reg rax)
       | { kind = Main; _ } -> assert false
       | { kind = Alias _; _ } -> assert false
       | { kind = Immediate Eval; _ } -> assert false
       | { kind = Immediate Match; _ } -> assert false)
    | AArray fields -> emit_initialize_block dest ~fields ~tag:1 ~name:"array"
    | AConst (PConst_string s) ->
      (* notice: DO NOT use emit_initialize_block here. strings representation differs *)
      let payload_words_n = (String.length s + 7) / 8 in
      (* +1 to store String.length s in the last word *)
      emit ~comm:"size of block for string" mov (Reg rdi) (Imm (payload_words_n + 1));
      emit ~comm:"string tag" mov (Reg rsi) (Imm 252);
      emit call "rukaml_alloc_block";
      List.iteri
        (fun i ch -> emit movq (Reg (ROffset (rax, i))) (Imm (Char.code ch)))
        (Base.String.to_list s);
      emit movq (Reg (ROffset (rax, 8 * payload_words_n))) (Imm (String.length s));
      emit mov (dest_operand dest) (Reg rax)
    | ALam (pat, body) ->
      let pats, body = ANF.group_abstractions body in
      let pats = pat :: pats in
      let argc = List.length pats in
      let names =
        List.filter_map
          (function
            | ANF.Apat_var name -> Some name
            | _ -> None)
          pats
      in
      let lam_name = Ident.of_string (Printf.sprintf "__lam_%d" (gensym ())) in
      Toplevel.extend lam_name ~kind:(Function { argc });
      (* The lambda is a separate function definition: flush the enclosing
         body's queued instructions before printing its directives. *)
      flush_queue ppf;
      printfn ppf "section .text";
      printfn ppf "GLOBAL %a" Toplevel.pp_label_exn lam_name;
      printfn ppf "%a:" Toplevel.pp_label_exn lam_name;
      ListLabels.iteri names ~f:(fun i name -> Addr_of_local.add_arg ~argc i name);
      emit push (Reg rbp);
      emit mov (Reg rbp) (Reg rsp);
      generate_body ppf body;
      Addr_of_local.remove_args names;
      print_epilogue (toplevel_label lam_name);
      flush_queue ppf;
      emit_alloc_closure ~fname:lam_name ~argc;
      emit mov (dest_operand dest) (Reg rax)
    | APrimitive ("closure_count", (1 as argc)) ->
      emit_alloc_closure ~fname:(Ident.ident "rukaml_print_alloc_closure_count" 0) ~argc;
      emit mov (dest_operand dest) (Reg rax)
    | atom -> failwiths "Unsupported: %a" ANF.pp_a atom
  and emit_initialize_block dest ~tag ~fields ~name =
    emit ~comm:(Printf.sprintf "%s size" name) mov (Reg rdi) (Imm (List.length fields));
    emit ~comm:(Printf.sprintf "%s tag" name) mov (Reg rsi) (Imm tag);
    emit call "rukaml_alloc_block";
    let name1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
    let name2 = Ident.of_string @@ gen_name ~prefix:name () in
    Addr_of_local.extend name1;
    Addr_of_local.extend name2;
    emit ~comm:(Printf.sprintf "push %s" name) add (Reg rsp) (Words (-2));
    emit movq (Reg (ROffset (rsp, 0))) (Reg rax);
    List.iteri
      (fun i x ->
         helper_a (DReg "rsi") x;
         emit ~comm:(Printf.sprintf "get %s" name) movq (Reg rdi) (Reg (ROffset (rsp, 0)));
         emit
           ~comm:(Printf.sprintf "set field of %s" name)
           movq
           (Reg (ROffset (rdi, 8 * i)))
           (Reg rsi))
      fields;
    emit mov (Reg rax) (Reg (ROffset (rsp, 0)));
    emit ~comm:(Printf.sprintf "pop %s" name) add (Reg rsp) (Words 2);
    Addr_of_local.remove_local name2;
    Addr_of_local.remove_local name1;
    emit mov (dest_operand dest) (Reg rax)
  and emit_rukaml_apply1 dest ~fname ~arg =
    let fident = Ident.ident fname 0 in
    match arg with
    | ANF.AVar v when Addr_of_var.is_defined v ->
      emit mov (Reg rdi) (Addr_of_var.operand_exn v);
      emit call (toplevel_label fident);
      emit mov (dest_operand dest) (Reg rax)
    | _ ->
      helper_a (DReg "rdi") arg;
      emit call (toplevel_label fident);
      emit mov (dest_operand dest) (Reg rax)
  and emit_rukaml_apply2 dest ~fname ~arg1 ~arg2 =
    let fident = Ident.ident fname 0 in
    (match arg1, arg2 with
     | ANF.AVar v1, ANF.AVar v2 ->
       emit mov (Reg rdi) (Addr_of_var.operand_exn v1);
       emit mov (Reg rsi) (Addr_of_var.operand_exn v2)
     | ANF.AVar v1, _ ->
       helper_a (DReg "rsi") arg2;
       emit mov (Reg rdi) (Addr_of_var.operand_exn v1)
     | _, ANF.AVar v2 ->
       helper_a (DReg "rdi") arg1;
       emit mov (Reg rsi) (Addr_of_var.operand_exn v2)
     | _ ->
       helper_a (DReg "rdi") arg1;
       emit add (Reg rsp) (Words (-2));
       emit movq (Reg (ROffset (rsp, 0))) (Reg rdi);
       helper_a (DReg "rsi") arg2;
       emit movq (Reg rdi) (Reg (ROffset (rsp, 0)));
       emit add (Reg rsp) (Words 2));
    emit call (toplevel_label fident);
    emit mov (dest_operand dest) (Reg rax)
  and emit_rukaml_applyN dest ~fname ~argc ~arg1 =
    let fident = Ident.ident fname 0 in
    assert (argc > 1);
    match arg1 with
    | ANF.AVar v when Addr_of_var.is_defined v ->
      emit mov (Reg rdi) (Addr (toplevel_label fident));
      emit mov (Reg rsi) (Imm argc);
      emit call "rukaml_alloc_closure";
      emit mov (Reg rdi) (Reg rax);
      emit mov (Reg rsi) (Imm 1);
      emit mov (Reg rdx) (Addr_of_var.operand_exn v);
      emit mov (Reg rax) (Imm 0);
      emit call "rukaml_applyN";
      emit mov (dest_operand dest) (Reg rax)
    | _ ->
      emit mov (Reg rdi) (Addr (toplevel_label fident));
      emit mov (Reg rsi) (Imm argc);
      emit call "rukaml_alloc_closure";
      let name1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
      let name2 = Ident.of_string @@ gen_name ~prefix:"arg1" () in
      Addr_of_local.extend name1;
      Addr_of_local.extend name2;
      emit ~comm:"closure" add (Reg rsp) (Words (-2));
      emit mov (Reg (ROffset (rsp, 0))) (Reg rax);
      helper_a (DReg "rdx") arg1;
      emit mov (Reg rdi) (Reg (ROffset (rsp, 0)));
      emit ~comm:"closure" add (Reg rsp) (Words 2);
      Addr_of_local.remove_local name2;
      Addr_of_local.remove_local name1;
      emit mov (Reg rsi) (Imm 1);
      emit mov (Reg rax) (Imm 0);
      emit call "rukaml_applyN";
      emit mov (dest_operand dest) (Reg rax)
  in
  helper (DReg "rax") body;
  dealloc_locals ~now:()
;;

let put_print_newline ppf =
  printfn
    ppf
    {|
    section .text

    print_newline:
          mov rax, 1 ; 'write' syscall identifier
          mov rdi, 1 ; stdout file descriptor
          mov rsi, newline_char ; where do we take data from
          mov rdx, 1 ; the amount of bytes to write
          syscall
          ret |}
;;

let put_print_hex ppf =
  printfn
    ppf
    {|
section .text

print_hex:
  mov rax, rdi
  mov rdi, 1
  mov rdx, 1
  mov rcx, 64 ; how far are we shifting rax?
iterate:
  push rax ; Save the initial rax value
  sub rcx, 4
  sar rax, cl ; shift to 60, 56, 52, ... 4, 0
              ; the cl register is the smallest part of rcx
  and rax, 0xf ; clear all bits but the lowest four
  lea rsi, [codes + rax]; take a hexadecimal digit character code
  mov rax, 1
  push rcx  ; syscall will break rcx
  syscall   ; rax = 1 (31) -- the write identifier,
            ; rdi = 1 for stdout,
            ; rsi = the address of a character, see line 29
  pop rcx
  pop rax          ; see line 24
  test rcx, rcx    ; rcx = 0 when all digits are shown
  jnz iterate
  ret
|}
;;

let use_custom_main = false

let put_init_stdlib ppf =
  List.iter
    (fun (argc, name) ->
       Toplevel.extend (Ident.ident name 0) ~kind:(Function { argc });
       printfn ppf "extern %s" name)
    stdlib_externs;
  List.iter
    (fun (alias, _aliasee) ->
       Toplevel.extend
         (Ident.ident alias 0)
         ~kind:(Alias { aliasee = Ident.ident _aliasee 0 }))
    stdlib_aliases
;;

let put_init_global_immediates ppf =
  flush_queue ppf;
  printfn ppf "section .text";
  printfn ppf "rukaml_init_global_immediates:";
  emit push (Reg rbp);
  emit mov (Reg rbp) (Reg rsp);
  Toplevel.iter_immediates (fun { ident; _ } ->
    emit call (Printf.sprintf "init_%s" (toplevel_label ident)));
  emit pop (Reg rbp);
  emit ~comm:"rukaml_init_global_immediates" ret;
  flush_queue ppf
;;

(* TODO: may be it is useless and rax should be used for DDiscard *)
let put_discard ppf =
  printfn ppf "section .bss";
  printfn ppf "  rukaml_discard: resq 1"
;;

(* let <name> = ... *)
let emit_global_constant ppf ident expr =
  flush_queue ppf;
  printfn ppf "section .bss";
  printfn ppf "  global %a" Toplevel.pp_label_exn ident;
  printfn ppf "  %a:    resq 1" Toplevel.pp_label_exn ident;
  printfn ppf "section .text";
  printfn ppf "init_%a:" Toplevel.pp_label_exn ident;
  emit push (Reg rbp);
  emit mov (Reg rbp) (Reg rsp);
  generate_body ppf expr;
  emit movq (Rel (toplevel_label ident)) (Reg rax);
  emit lea (Reg rdi) (Rel (toplevel_label ident));
  emit call "add_gc_static_root";
  emit pop (Reg rbp);
  emit ~comm:(Printf.sprintf "init_%s" (toplevel_label ident)) ret;
  flush_queue ppf
;;

(* let () = ... or let _ = ... *)
let emit_global_eval ppf ident expr =
  flush_queue ppf;
  printfn ppf "section .text";
  printfn ppf "init_%a:" Toplevel.pp_label_exn ident;
  emit push (Reg rbp);
  emit mov (Reg rbp) (Reg rsp);
  generate_body ppf expr;
  emit movq (dest_operand DDiscard) (Reg rax);
  emit pop (Reg rbp);
  emit ~comm:(Printf.sprintf "init_%s" (toplevel_label ident)) ret;
  flush_queue ppf
;;

(* let <constant> = ... *)
let emit_global_match ppf ident const expr =
  flush_queue ppf;
  printfn ppf "section .text";
  printfn ppf "init_%a:" Toplevel.pp_label_exn ident;
  emit push (Reg rbp);
  emit mov (Reg rbp) (Reg rsp);
  emit comment "begin eval matching lhs";
  (* result in rax *)
  generate_body ppf ANF.(EComplex (CAtom (AConst const)));
  emit comment "end eval matching rhs";
  emit ~comm:"matching lhs" add (Reg rsp) (Words (-2));
  emit movq (Reg (ROffset (rsp, 0))) (Reg rax);
  emit comment "begin eval matching rhs";
  (* result in rax *)
  generate_body ppf expr;
  emit comment "end eval matching rhs";
  emit movq (Reg rdi) (Reg rax);
  emit movq (Reg rsi) (Reg (ROffset (rsp, 0)));
  emit ~comm:"matching result" call "rukaml_equal_struct";
  emit cmp (Reg rax) (Imm 0);
  emit je "rukaml_match_failure";
  emit ~comm:"matching lhs" add (Reg rsp) (Words 2);
  emit pop (Reg rbp);
  emit ~comm:(Printf.sprintf "init_%s" (toplevel_label ident)) ret;
  flush_queue ppf
;;

let emit_global_function ppf name body =
  if Addr_of_local.size () <> 0
  then
    failwiths
      "There are left over variables (before function %a): %s "
      Ident.pp
      name
      (Addr_of_local.keys ());
  (* printfn ppf "";
                fprintf ppf "\t; %a\n" Loc_of_ident.pp (); *)

  (* print_prologue ppf name; *)

  (* fprintf ppf "  ; There are %d known arguments in %s\n%!"
                (Loc_of_ident.size ()) name; *)

  (* printfn ppf "  sub rsp, %d" (8 * Loc_of_ident.size ()); *)
  if use_custom_main && name.Ident.hum_name = "main"
  then (
    printfn ppf "section .text";
    printfn
      ppf
      {|_start:
                    push    rbp
                    mov     rbp, rsp   ; prologue
                    push 5
                    call double
                    add rsp, 8 ; pop 5
                    mov rdi, rax
                    call print_hex
                    call print_newline

                    mov rdi, 0x1122334455667788
                    call print_hex
                    call print_newline
                    mov rax, 60
                    xor rdi, rdi
                    syscall|})
  else if Toplevel.is_toplevel_function name || Toplevel.is_main name
  then (
    if Toplevel.is_main name
    then (* TODO: maybe immediates should not be here *)
      put_init_global_immediates ppf;
    flush_queue ppf;
    printfn ppf "section .text";
    printfn ppf "GLOBAL %a" Toplevel.pp_label_exn name;
    printfn ppf "%a:" Toplevel.pp_label_exn name;
    let pats, body = ANF.group_abstractions body in
    let argc = List.length pats in
    let names =
      List.filter_map
        (function
          | ANF.Apat_var name -> Some name
          | _ -> None)
        pats
    in
    emit push (Reg rbp);
    emit mov (Reg rbp) (Reg rsp);
    ListLabels.iteri names ~f:(fun i name -> Addr_of_local.add_arg ~argc i name);
    (* There is case when "let () = .., let f () = .." *)
    (* TODO: rewrite for make working next code:
      let f () d () x = d + x
    *)
    let to_save = get_regs_to_save (List.length names) in
    let to_save_with_pad = round_up_to_2 (List.length to_save) in
    if to_save_with_pad <> 0 then emit sub (Reg rsp) (Imm (8 * to_save_with_pad));
    ListLabels.iteri to_save ~f:(fun i reg ->
      if reg <> r9 then emit mov (Reg (Addr_of_local.use_arg_by_index i)) (Reg reg));
    if List.mem r9 to_save
    then (
      emit mov (Reg (ROffset (rbp, -8 * amount_args_to_save))) (Reg r14);
      emit mov (Reg r14) (Reg r9));
    if Toplevel.is_main name
    then (
      (* >>> TODO : move it to _start *)
      emit ~comm:"save argc" ~col:20 push (Reg rdi);
      emit ~comm:"save argv" ~col:20 push (Reg rsi);
      emit ~comm:"ebp  (for gc initialization)" ~col:20 mov (Reg rdi) (Reg rbp);
      emit
        ~comm:"argc (for Sys.argv initialization)"
        ~col:20
        mov
        (Reg rsi)
        (Reg (ROffset (rsp, 8)));
      emit
        ~comm:"argv (for Sys.argv initialization)"
        ~col:20
        mov
        (Reg rdx)
        (Reg (ROffset (rsp, 0)));
      emit call "rukaml_initialize";
      emit call "rukaml_init_global_immediates";
      emit ~comm:"pass argv to main" ~col:20 pop (Reg rsi);
      emit ~comm:"pass argc to main" ~col:20 pop (Reg rdi) (* <<< *));
    generate_body ppf body;
    if List.mem r9 to_save
    then emit mov (Reg r14) (Reg (ROffset (rbp, -8 * amount_args_to_save)));
    if to_save_with_pad <> 0 then emit add (Reg rsp) (Imm (8 * to_save_with_pad));
    Addr_of_local.remove_args names;
    print_epilogue (toplevel_label name);
    flush_queue ppf)
  else assert false
;;

let codegen ?(wrap_main_into_start = true) anf file =
  let anf = Mangling.mangle_names_stru anf in
  (* log "Going to generate code here %s %d" __FUNCTION__ __LINE__; *)
  log "ANF: @[%a@]" Compile_lib.ANF.pp_stru anf;
  Stdio.Out_channel.with_file file ~f:(fun ch ->
    let ppf = Format.formatter_of_out_channel ch in
    printfn ppf "section .note.GNU-stack noalloc noexec nowrite progbits";
    if use_custom_main
    then
      printfn
        ppf
        {|section .data
            newline_char: db 10
            codes: db '0123456789abcdef' |};
    if use_custom_main
    then (
      put_print_newline ppf;
      put_print_hex ppf);
    printfn ppf "section .text";
    put_init_stdlib ppf;
    printfn ppf "";
    put_discard ppf;
    printfn ppf "";
    if use_custom_main
    then
      (* TODO: use exit_group syscall (231)
           https://filippo.io/linux-syscall-table/ *)
      printfn
        ppf
        {|
section .text
    _start:
          push    rbp
          mov     rbp, rsp   ; prologue
          push 5
          call sq
          add rsp, 8
          mov rdi, rax    ; rdi stores return code
          mov rax, 60     ; exit syscall
          syscall|}
    else if wrap_main_into_start
    then
      printfn
        ppf
        {|
        section .text
        _start:
              push    rbp
              mov     rbp, rsp   ; prologue
              call main
              mov rdi, rax    ; rdi stores return code
              mov rax, 60     ; exit syscall
              syscall|};
    let open Compile_lib in
    anf
    |> List.iter (function
      | ANF.ANF_vb (_flg, Apat_var { hum_name = "main"; _ }, body) ->
        let name = Ident.ident "main" 0 in
        Toplevel.extend name ~kind:Main;
        Opts.disable_locally TailCall (fun () -> emit_global_function ppf name body)
      | ANF.ANF_vb (_flg, Apat_var name, body) ->
        let pats, _ = Compile_lib.ANF.group_abstractions body in
        (match List.length pats with
         | 0 ->
           Toplevel.extend name ~kind:(Immediate Constant);
           Opts.disable_locally TailCall (fun () -> emit_global_constant ppf name body)
         | argc ->
           Toplevel.extend name ~kind:(Function { argc });
           emit_global_function ppf name body)
      | ANF.ANF_vb (_flg, (Apat_any | Apat_unit), body) ->
        let fresh = ANF.gensym_id ~prefix:"eval" () in
        Toplevel.extend fresh ~kind:(Immediate Eval);
        emit_global_eval ppf fresh body
      | ANF.ANF_vb (_flg, Apat_const const, cexpr) ->
        let fresh = ANF.gensym_id ~prefix:"match" () in
        Toplevel.extend fresh ~kind:(Immediate Match);
        emit_global_match ppf fresh const cexpr
      | ANF.ANF_vbs (_flg, h, tl) ->
        let members =
          List.filter_map
            (fun (p, body) ->
               match p with
               | ANF.Apat_var { hum_name = "main"; _ } ->
                 let name = Ident.ident "main" 0 in
                 Toplevel.extend name ~kind:Main;
                 Some (name, body)
               | ANF.Apat_var name ->
                 let pats, _ = Compile_lib.ANF.group_abstractions body in
                 (match List.length pats with
                  | 0 -> Toplevel.extend name ~kind:(Immediate Constant)
                  | argc -> Toplevel.extend name ~kind:(Function { argc }));
                 Some (name, body)
               | _ -> None)
            (h :: tl)
        in
        List.iter
          (fun (name, body) ->
             if String.equal name.Ident.hum_name "main"
             then
               Opts.disable_locally TailCall (fun () ->
                 emit_global_function ppf name body)
             else (
               let pats, _ = Compile_lib.ANF.group_abstractions body in
               if List.length pats = 0
               then
                 Opts.disable_locally TailCall (fun () ->
                   emit_global_constant ppf name body)
               else emit_global_function ppf name body))
          members);
    Format.pp_print_flush ppf ());
  Result.Ok ()
;;
