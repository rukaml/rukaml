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

(** Frame tracking for OCaml GC frame descriptors.

    The OCaml 4.14 native GC discovers stack roots by walking the stack with
    the help of per-call-site frame descriptors (there is no pluggable stack
    scanner). Each descriptor is keyed by the return address (the label
    immediately after a [call]) and records the frame size plus the live roots.

    We emit a COARSE descriptor per call site: every stack slot (even,
    sp-relative byte offsets) plus all 13 gc_regs (odd). This is sound because
    both scan paths filter candidates through the page table ([caml_darken]:
    [Is_block && Is_in_heap]; [caml_oldify_one]: [Is_block && Is_young]), so
    extra candidates that do not hold live heap blocks are ignored.

    [delta] tracks the net stack adjustment (bytes) from the function entry to
    the current emission point. The frame size at a call site is
    [(delta + 8)] (the +8 is the return address the [call] will push),
    rounded up to a multiple of 16. *)
module Frame = struct
  type descr = {
    retaddr_label : string; (** label placed immediately after the call *)
    frame_size : int;       (** 16-aligned, includes the return address *)
    live_ofs : int list;    (** sorted, unique offsets/regs *)
  }

  let delta = ref 0
  let descs = ref ([] : descr list)

  (** The base frame size (bytes) for the current function: the net stack
      adjustment right after the prologue ([push rbp] + [sub rsp] for locals).
      Tail calls deallocate the whole frame and jump away; the code that
      follows is reached via other branches where the frame is intact again, so
      the delta must be reset to this value after each tail call. *)
  let base_frame = ref 0

  let reset_all () =
    delta := 0;
    base_frame := 0;
    descs := []

  let reset_delta () = delta := 0

  (** Capture the current delta as the base frame size. Call this right after
      the prologue (once the locals have been allocated). *)
  let set_base_frame () = base_frame := !delta

  (** Reset the delta to the base frame size. Call this after a tail call,
      because the code that follows is reached with the frame intact. *)
  let reset_to_base () = delta := !base_frame

  (** Save/restore the delta and base frame. Nested function emission (e.g.
      lambdas emitted in the middle of an outer function's body) resets both;
      the outer function's values must be restored afterwards. *)
  let save () = (!delta, !base_frame)
  let restore (d, b) =
    delta := d;
    base_frame := b

  let inc n = delta := !delta + n
  let dec n = delta := !delta - n
  let get () = !delta

  (** Emit a stack-adjusting instruction and update [delta]. These wrappers are
      the ONLY way the codegen should adjust the stack, so that [delta] stays
      in sync with the emitted code. [bytes] > 0 grows the frame (sub rsp),
      [bytes] < 0 shrinks it (add rsp). *)
  let dbg msg =
    if Sys.getenv_opt "RUKAML_FRAME_DEBUG" <> None then
      Format.eprintf "Frame: %s (delta=%d)\n%!" msg (get ())

  let emit_push ppf reg =
    printfn ppf "  push %s" reg;
    inc 8;
    dbg ("push " ^ reg)

  let emit_pop ppf reg =
    printfn ppf "  pop %s" reg;
    dec 8;
    dbg ("pop " ^ reg)

  let emit_sub_rsp ppf bytes ?(comment = "") () =
    printfn ppf "  sub rsp, %d%s" bytes (if comment = "" then "" else " ; " ^ comment);
    inc bytes;
    dbg ("sub rsp, " ^ string_of_int bytes ^ (if comment = "" then "" else " ; " ^ comment))

  let emit_add_rsp ppf bytes ?(comment = "") () =
    printfn ppf "  add rsp, %d%s" bytes (if comment = "" then "" else " ; " ^ comment);
    dec bytes;
    dbg ("add rsp, " ^ string_of_int bytes ^ (if comment = "" then "" else " ; " ^ comment))

  let record ~retaddr_label () =
    let d = get () in
    if d < 0 then
      Format.eprintf "Frame.record: WARNING negative delta=%d at %s\n%!" d retaddr_label;
    (* The frame size must be EXACT (not rounded up): the GC walk advances
       [sp] by [frame_size] and then reads the next return address at
       [sp-8]. If [frame_size] overshoots the true distance to the caller's
       return address, the walk reads a garbage retaddr and the descriptor
       lookup fails. The exact distance from this frame's [rsp] (at the
       [caml_c_call] point) to the caller's [rsp] (at the [call] site) is
       [d + 8]: [d] is the net stack allocation (push rbp + sub rsp), and the
       extra 8 is the return address pushed by the [call] that entered this
       frame. [d] is always a multiple of 8, so [d+8] is too. *)
    let fs = max 16 (d + 8) in
    let nslots = max 0 (fs / 8 - 1) in
    let stack_ofs = List.init nslots (fun i -> i * 8) in
    (* Only stack roots are recorded (even byte offsets from the frame base).
       Register roots (odd offsets, scanned via Caml_state->gc_regs) are
       deliberately omitted: rukaml routes C calls through caml_c_call, which
       does NOT populate gc_regs (only caml_call_gc does), so a register root
       would dereference a NULL gc_regs and crash. This is sound because
       rukaml keeps every live OCaml value in an rbp-relative stack slot; a
       value copied into a caller-saved register for a C call is still present
       in its stack slot, which the coarse stack-root scan covers. *)
    descs :=
      { retaddr_label;
        frame_size = fs;
        live_ofs = stack_ofs }
      :: !descs

  let label_counter = ref 0

  (** Emit a return-address label and record a frame descriptor for it. Call
      this IMMEDIATELY after emitting a [call] instruction: the label becomes
      the return address the GC will use to look up this descriptor. *)
  let mark_retaddr ppf () =
    incr label_counter;
    let lbl = Printf.sprintf "gc_ret_%d" !label_counter in
    if Sys.getenv_opt "RUKAML_FRAME_DEBUG" <> None then
      Format.eprintf "Frame: %s delta=%d\n%!" lbl (get ());
    printfn ppf "  %s:" lbl;
    record ~retaddr_label:lbl ()

  (** Emit a [call] instruction and record a frame descriptor for its return
      address. Replaces the bare [printfn ppf "  call ..."] at rukaml call
      sites so the GC can find a descriptor for every return address. Used for
      calls to OCaml (codegen-emitted) functions, whose frames are walked by
      the GC via their frame descriptors. *)
  let emit_call ppf target =
    printfn ppf "  call %s" target;
    mark_retaddr ppf ()

  (** Emit a call to a C function, routed through the OCaml runtime's
      [caml_c_call] trampoline. This is required so that, if the C function
      (directly or transitively) triggers a GC, the GC's stack view
      ([bottom_of_stack], [last_return_address]) is set up correctly: the C
      frame itself sits below [bottom_of_stack] and is not walked, while the
      walk proceeds up through the OCaml frames above it. The allocation
      pointer (r15) is synced with [Caml_state->young_ptr] first, because
      [caml_c_call] stores r15 back into [young_ptr] and rukaml performs its
      allocations through C (which advances [young_ptr] but not r15). *)
  let emit_c_call ppf target =
    printfn ppf "  mov r15, [r14+8]  ; sync alloc ptr with Caml_state->young_ptr";
    printfn ppf "  lea rax, [rel %s]" target;
    printfn ppf "  call caml_c_call";
    mark_retaddr ppf ()

  let emit_frametable ppf =
    let ds = List.rev !descs in
    (* Always emit caml_frametable: it must contain the runtime's own
       frametable (caml_system__frametable, from the vendored amd64.S), whose
       single descriptor marks the top of the program with the 0xFFFF
       callback-link sentinel. Without it the GC stack walk loops forever when
       it reaches the return address inside caml_start_program. Our own
       frametable (if any) is listed first. *)
    printfn ppf "section .data";
    printfn ppf "extern caml_system__frametable";
    printfn ppf "GLOBAL caml_frametable";
    printfn ppf "caml_frametable:";
    if ds <> [] then printfn ppf "  dq frametable";
    printfn ppf "  dq caml_system__frametable";
    printfn ppf "  dq 0";
    if ds <> []
    then (
      printfn ppf "frametable:";
      printfn ppf "  dq %d" (List.length ds);
      List.iter
        (fun d ->
          printfn ppf "  dq %s" d.retaddr_label;
          printfn ppf "  dw %d" d.frame_size;
          printfn ppf "  dw %d" (List.length d.live_ofs);
          List.iter (fun ofs -> printfn ppf "  dw %d" ofs) d.live_ofs;
          printfn ppf "  align 8")
        ds)
end


let pp_space_list eta =
  Format.pp_print_list ~pp_sep:(fun ppf () -> Format.fprintf ppf " ") eta
;;

let print_prologue ppf name =
  printfn ppf "section .text";
  if name = "main"
  then (
    printfn ppf "global _start";
    printfn ppf "_start:")
  else printfn ppf "_%s:" name;
  (* printfn ppf "%s:" name; *)
  printfn ppf "  push rbp";
  printfn ppf "  mov  rbp, rsp";
  (* movq dst, src *)
  (* printfn ppf "  ;sub rsp, 24 ; given 24 is total size of local variables"; *)
  fprintf ppf "%!"
;;

let print_epilogue ppf name =
  Frame.emit_pop ppf "rbp";
  printfn ppf "  ret  ;;;; %s" name;
  fprintf ppf "%!"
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
    else ROffset (r13, 8 * (index - amount_args_in_regs))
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

  (* let pp_local_exn ppf name =
    let offset = find_exn name in
    (* 8 for 64 bit, 4 for 32bit *)
    if offset > 0
    then fprintf ppf "[rbp-%d*8]" offset
    else fprintf ppf "[rbp+%d*8]" (-offset)
  ;; *)

  (* let pp_to_mach ppf (name : Ident.t) = *)
  let pp_local_exn ppf (name : Ident.t) =
    (* It may be only on stack *)
    let reg =
      match Hashtbl.find_opt args name with
      | Some arg -> arg
      | None ->
        let offset = find_exn name in
        make_rbp_offset (-offset)
    in
    pp_reg ppf reg
  ;;

  let keys () =
    Hashtbl.to_seq_keys store
    |> Seq.fold_left (fun acc x -> Format.asprintf "%s %a" acc Ident.pp x) ""
  ;;
end

(* int stands for formal arity *)
let stdlib_externs =
  [ 1, "caml_register_global_root"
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
  ; 0, "rukaml_init_argv_from_globals"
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
    (* The compiled program is entered via the OCaml runtime's
       caml_start_program, which calls the symbol caml_program. *)
    | Main -> Format.fprintf ppf "caml_program"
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
  let pp_var_exn ppf ident =
    match Addr_of_local.pp_local_exn ppf ident with
    | () -> log "Found local variable %s" ident.hum_name
    | exception Not_found ->
      (match Toplevel.pp_toplevel_exn ppf ident with
       | () -> log "Found global variable %s" ident.hum_name
       | exception Not_found ->
         failwiths "Can't find location of a variable %s" ident.hum_name)
  ;;

  let is_defined (ident : Ident.t) = Addr_of_local.has_key ident || Toplevel.has_key ident
end

let pp_dest ppf = function
  | DDiscard -> fprintf ppf "[rel rukaml_discard]"
  | DReg s -> fprintf ppf "%s" s
  | DStack_var name -> Addr_of_local.pp_local_exn ppf name
  | DStatic_var name -> fprintf ppf "[rel %a]" Toplevel.pp_label_exn name
;;

let is_tailcall = function
  | DReg "rax" -> true
  | _ -> false
;;

let deallocate_frame_for_tailcall ppf busy_by_locals =
  let maybe_load_callee_saved_args () =
    if Hashtbl.length Addr_of_local.args > amount_args_in_regs
    then printfn ppf "  mov r13, [rbp-%d]" (8 * amount_args_to_save)
  in
  let stack_for_my_args =
    min amount_args_to_save (round_up_to_2 (Hashtbl.length Addr_of_local.args))
  in
  Frame.emit_add_rsp ppf (8 * busy_by_locals) ~comment:"Deallocate function frame for tail call" ();
  maybe_load_callee_saved_args ();
  Frame.emit_add_rsp ppf (8 * stack_for_my_args) ~comment:"Remove saved on stack args" ()
;;

let emit_alloc_closure ppf ~fname ~argc =
  printfn ppf "  mov rdi, %a" Toplevel.pp_label_exn fname;
  printfn ppf "  mov rsi, %d" argc;
  Frame.emit_c_call ppf "rukaml_alloc_closure";
;;

let allocate_locals ppf input_anf : (now:unit -> unit) * int =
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
  then Frame.emit_sub_rsp ppf (8 * count) ~comment:("allocate for local variables " ^ args_repr) ();
  let deallocate_padding =
    if count mod 2 = 1
    then (
      is_has_padding := true;
      let pad_name = Ident.of_string @@ Printf.sprintf "__pad%d" (gensym ()) in
      Frame.emit_sub_rsp ppf 8 ~comment:"allocate padding for locals" ();
      Addr_of_local.extend pad_name;
      fun () ->
        Addr_of_local.remove_local pad_name;
        Frame.emit_add_rsp ppf 8 ~comment:"deallocate padding for locals" ())
    else fun () -> ()
  in
  let deallocate =
    if count > 0
    then (
      fun ~now ->
        let () = now in
        deallocate_padding ();
        Frame.emit_add_rsp ppf (8 * count) ~comment:("deallocate local variables " ^ args_repr) ();
        !names |> List.iter Addr_of_local.remove_local)
    else
      fun ~now ->
        let () = now in
        ()
  in
  let real_count = count + if !is_has_padding then 1 else 0 in
  (* Zero-initialize the freshly allocated local slots (locals + padding).
     The GC's frame descriptors use a COARSE live_ofs (every stack slot is
     treated as a potential root), so the minor-collection promotion
     (caml_oldify_one) reads each slot as a candidate value. An uninitialized
     slot holds stale stack garbage; if that garbage is even, 8-aligned and
     inside the young arena it is mistaken for a young block and "promoted" to
     the major heap with a bogus header, corrupting the major free list.
     Writing Val_unit (0) into every slot makes any such candidate a harmless
     immediate. rax/r8/rdx are caller-saved and free in the function prologue. *)
  if real_count > 0
  then (
    let zero_lbl = Printf.sprintf "zero_locals_%d" (gensym ()) in
    printfn ppf "  mov rax, %d ; zero-init local slots (GC coarse roots)" real_count;
    printfn ppf "  mov r8, rsp";
    printfn ppf "  xor edx, edx";
    printfn ppf "  %s:" zero_lbl;
    printfn ppf "  mov [r8], rdx";
    printfn ppf "  add r8, 8";
    printfn ppf "  dec rax";
    printfn ppf "  jnz %s" zero_lbl)
  else ();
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
  let dealloc_locals, locals_stack = allocate_locals ppf body in
  (* The prologue (push rbp) plus the locals allocation above establish the
     base frame size; capture it so tail calls can restore the delta. *)
  Frame.set_base_frame ();
  let compute_args_for_call ?f ?(put_from = 0) args =
    (* log "XXX %s: [ %a ]" __FUNCTION__
       (Format.pp_print_list
          ~pp_sep:(fun ppf () -> fprintf ppf ", ")
          Compile_lib.ANF.pp_a)
       args; *)
    let count = List.length args in
    let args_temp_storage : (reg * int) list ref = ref [] in
    let save_in_temp reg i =
      let temp_place = ROffset (rsp, 8 * List.length !args_temp_storage) in
      args_temp_storage := (temp_place, i + put_from) :: !args_temp_storage;
      printfn ppf "  mov %a, %a" pp_reg temp_place pp_reg reg
    in
    let maybe_alloc_extra_args_space args =
      if args <= amount_args_in_regs
      then ()
      else (
        let extra = args - amount_args_in_regs in
        printfn ppf "  mov rdi, %d; Allocate space for extra args" extra;
        Frame.emit_c_call ppf "rukaml_alloc_extra_args";
        printfn ppf "  mov r9, rax")
    in
    let pp_access ?(doc = "") v i =
      printfn ppf "  mov %a, %d; %s" pp_reg r12 v doc;
      save_in_temp r12 i
    in
    let on_arg i arg =
      match arg with
      | Compile_lib.ANF.AUnit | AConst (PConst_bool false) -> pp_access 0 i
      | AConst (PConst_bool true) -> pp_access 2 i
      | AConst (PConst_int n) -> pp_access ~doc:"constant" ((n lsl 1) lor 1) i
      | AConst (PConst_char c) -> pp_access ~doc:"constant" ((Char.code c lsl 1) lor 1) i
      | AConst (PConst_string s) ->
        (* notice: strings representation differs from adt/array/tuple, so rukaml_emit_alloc_block is not used here *)
        let payload_words_n = (String.length s + 7) / 8 in
        (* +1 to store String.length s in the last word *)
        printfn ppf "  mov rdi, %d ; size of block for string" (payload_words_n + 1);
        printfn ppf "  mov rsi, 252 ; string tag";
        Frame.emit_c_call ppf "rukaml_alloc_block";
        List.iteri
          (fun i ch -> printfn ppf "  mov qword [rax+%d], %d" i (Char.code ch))
          (Base.String.to_list s);
        printfn ppf "  mov qword [rax+8*%d], %d" payload_words_n (String.length s);
        save_in_temp rax i
      | AVar vname when is_toplevel vname ->
        (match Toplevel.find_exn vname with
         | { kind = Function { argc = 0 }; ident } ->
           Frame.emit_call ppf (Format.asprintf "%a" Ident.pp ident);
           save_in_temp rax i
         | { kind = Function { argc }; ident = fname } ->
           assert (argc > 0);
           emit_alloc_closure ppf ~fname ~argc;
           save_in_temp rax i
         | { kind = Immediate Constant; ident } ->
           printfn ppf "  mov rax, [rel %a]" Toplevel.pp_label_exn ident;
           save_in_temp rax i
         | { kind = Main; _ } -> assert false
         | { kind = Alias _; _ } -> assert false
         | { kind = Immediate Eval; _ } -> assert false
         | { kind = Immediate Match; _ } -> assert false)
      | APrimitive ("stdin", 0) ->
        Frame.emit_c_call ppf "rukaml_stdin";
        save_in_temp rax i
      | APrimitive ("stdout", 0) ->
        Frame.emit_c_call ppf "rukaml_stdout";
        save_in_temp rax i
      | APrimitive ("stderr", 0) ->
        Frame.emit_c_call ppf "rukaml_stderr";
        save_in_temp rax i
      | APrimitive ("sys_argv", 0) ->
        Frame.emit_c_call ppf "rukaml_argv";
        save_in_temp rax i
      | AVar vname ->
        printfn
          ppf
          "  mov qword r8, %a  ; arg \"%a\""
          Addr_of_var.pp_var_exn
          vname
          Ident.pp
          vname;
        save_in_temp r8 i
      | ALam _ -> failwith "Should it be representable in ANF?"
      | APrimitive ("print", (1 as argc)) ->
        emit_alloc_closure ppf ~fname:(Ident.ident "rukaml_print_int_kaml" 0) ~argc;
        save_in_temp rax i
      | APrimitive _ -> assert false
      | AArray _ -> assert false
    in
    let move_arg arg =
      let temp_place, i = arg in
      let to_place = Addr_of_local.put_arg_by_index i in
      if i >= amount_args_in_regs
      then (
        printfn ppf "  mov %a, %a" pp_reg r11 pp_reg temp_place;
        printfn ppf "  mov %a, %a" pp_reg to_place pp_reg r11)
      else printfn ppf "  mov %a, %a" pp_reg to_place pp_reg temp_place
    in
    let fun_name = (Option.get f).Ident.hum_name in
    Frame.emit_sub_rsp ppf (8 * count) ~comment:("Computing args to call " ^ fun_name) ();
    maybe_alloc_extra_args_space (put_from + count);
    ListLabels.iteri args ~f:on_arg;
    List.iter move_arg !args_temp_storage;
    Frame.emit_add_rsp ppf (8 * count) ~comment:"End of computing fun args" ()
  in
  let rec helper dest = function
    | Compile_lib.ANF.EComplex c -> helper_c dest c
    | ELet (_, Apat_var name, rhs, wher) ->
      assert (Addr_of_local.contains name);
      let rhs_dest = DStack_var name in
      (* printfn ppf "    ;; calculate rhs and put into %a. offset = %d" pp_dest
           dest
           (Addr_of_local.find_exn name); *)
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
      Frame.emit_sub_rsp ppf 16 ();
      helper_c (DStack_var scrut) rhs;
      helper_a (DReg "rdi") (ANF.AConst lhs);
      printfn ppf "  mov qword rsi, %a" Addr_of_local.pp_local_exn scrut;
      Addr_of_local.remove_local scrut;
      Addr_of_local.remove_local pad;
      Frame.emit_add_rsp ppf 16 ();
      Frame.emit_c_call ppf "rukaml_equal_struct";
      printfn ppf "  cmp rax, 2";
      let fail_lab = Printf.sprintf "lab_fail_%d" (gensym ()) in
      let cont_lab = Printf.sprintf "lab_cont_%d" (gensym ()) in
      printfn ppf "  jne %s" fail_lab;
      printfn ppf "  jmp %s" cont_lab;
      printfn ppf "%s:" fail_lab;
      Frame.emit_c_call ppf "rukaml_match_failure";
      printfn ppf "%s:" cont_lab;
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
      printfn ppf "  mov qword r11, %d" ((l lsl 1) lor 1);
      printfn ppf "  mov qword r12, %a" Addr_of_var.pp_var_exn v;
      printfn ppf "  cmp r11, r12";
      let eq_lab = Printf.sprintf "lab_%d" (gensym ()) in
      let exit_lab = Printf.sprintf "lab_%d" (gensym ()) in
      printfn ppf "  jne %s" eq_lab;
      helper dest bth;
      printfn ppf "  jmp %s" exit_lab;
      printfn ppf "%s:" eq_lab;
      helper dest bel;
      printfn ppf "  jmp %s" exit_lab;
      printfn ppf "%s:" exit_lab
    | CIte (CAtom (AVar econd), bth, bel) when Addr_of_var.is_defined econd ->
      printfn ppf "  mov qword rdx, %a" Addr_of_var.pp_var_exn econd;
      printfn ppf "  cmp rdx, 0";
      let el_lab = Printf.sprintf "lab_then_%d" (gensym ()) in
      let fin_lab = Printf.sprintf "lab_endif_%d" (gensym ()) in
      printfn ppf "  je %s" el_lab;
      helper dest bth;
      printfn ppf "  jmp %s" fin_lab;
      printfn ppf "%s:" el_lab;
      helper dest bel;
      printfn ppf "%s:" fin_lab
    | CApp (APrimitive ("exit", 1), AVar arg, []) ->
      printfn ppf "  mov rdi, %a" Addr_of_var.pp_var_exn arg;
      printfn ppf "  shr rdi, 1 ; untag exit code";
      printfn ppf "  mov rax, 60 ; syscall exit";
      printfn ppf "  syscall"
    | CApp (APrimitive ("exit", 1), AConst (PConst_int n), []) ->
      printfn ppf "  mov rdi, %d" n;
      printfn ppf "  mov rax, 60 ; syscall exit";
      printfn ppf "  syscall"
    | CApp (APrimitive ("print", 1), AVar arg, []) ->
      printfn ppf "  mov rdi, %a" Addr_of_var.pp_var_exn arg;
      Frame.emit_c_call ppf "rukaml_print_int";
      printfn ppf "  mov %a, rax" pp_dest dest
    | CApp (APrimitive ("block_tag", 1), obj, []) ->
      helper_a (DReg "rdi") obj;
      Frame.emit_c_call ppf "rukaml_block_tag";
      printfn ppf "  mov %a, rax" pp_dest dest
    | CApp (APrimitive ("block_size", 1), obj, []) ->
      helper_a (DReg "rdi") obj;
      Frame.emit_c_call ppf "rukaml_block_size";
      printfn ppf "  mov %a, rax" pp_dest dest
    | CApp (APrimitive ("field", 2), AConst (PConst_int n), [ obj ])
    | CApp (APrimitive ("block_nth", 2), obj, [ AConst (PConst_int n) ]) ->
      helper_a (DReg "rdi") obj;
      printfn ppf "  mov rsi, %d" ((n lsl 1) lor 1);
      Frame.emit_c_call ppf "rukaml_block_nth";
      printfn ppf "  mov %a, rax" pp_dest dest
    | CApp (APrimitive ("field", 2), AVar v, [ obj ])
    | CApp (APrimitive ("block_nth", 2), obj, [ AVar v ])
      when Addr_of_var.is_defined v ->
      helper_a (DReg "di") obj;
      printfn ppf "  mov rsi, %a" Addr_of_var.pp_var_exn v;
      Frame.emit_c_call ppf "rukaml_block_nth";
      printfn ppf "  mov %a, rax" pp_dest dest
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
      Frame.emit_c_call ppf "rukaml_substring_sysv";
      printfn ppf "  mov %a, rax" pp_dest dest
    | CApp (APrimitive ("array_set", 3), arg1, [ arg2; arg3 ]) ->
      Frame.emit_sub_rsp ppf 32 ();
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
      Frame.emit_c_call ppf "rukaml_array_set";
      Addr_of_local.remove_local name3;
      Addr_of_local.remove_local name2;
      Addr_of_local.remove_local name1;
      Addr_of_local.remove_local pad1;
      Frame.emit_add_rsp ppf 32 ();
      printfn ppf "  mov %a, rax" pp_dest dest
    | CApp (APrimitive (("array_get" as fname), 2), arg1, [ arg2 ]) ->
      emit_rukaml_apply2 dest ~fname ~arg1 ~arg2
    | CApp (APrimitive (("array_len" as fname), 1), arg, []) ->
      emit_rukaml_apply1 dest ~fname ~arg
    | CApp (APrimitive ("char_code", 1), arg1, []) ->
      (match arg1 with
       | AVar v when Addr_of_var.is_defined v ->
         printfn ppf "  mov r11, %a" Addr_of_var.pp_var_exn v;
         printfn ppf "  mov %a, r11" pp_dest dest
       | AConst (PConst_char c) ->
         printfn ppf "  mov qword %a, %d" pp_dest dest ((Char.code c lsl 1) lor 1)
       | _ -> failwith "Should not happen")
    | CApp (APrimitive ("=", 2), AConst (PConst_int l), [ AConst (PConst_int r) ]) ->
      if l = r
      then printfn ppf "  mov qword %a, 2" pp_dest dest
      else printfn ppf "  mov qword %a, 0" pp_dest dest
    | CApp (APrimitive ("=", 2), AConst (PConst_int n), [ AVar vname ])
    | CApp (APrimitive ("=", 2), AVar vname, [ AConst (PConst_int n) ]) ->
      printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn vname;
      printfn ppf "  mov qword r12, %d" ((n lsl 1) lor 1);
      printfn ppf "  cmp r11, r12";
      let eq_lab = Printf.sprintf "lab_%d" (gensym ()) in
      let exit_lab = Printf.sprintf "lab_%d" (gensym ()) in
      printfn ppf "  je %s" eq_lab;
      (* TODO: user Addr_of_local.pp_local_exn *)
      printfn ppf "  mov qword %a, 0" pp_dest dest;
      printfn ppf "  jmp %s" exit_lab;
      printfn ppf "%s:" eq_lab;
      printfn ppf "  mov qword %a, 2" pp_dest dest;
      printfn ppf "  jmp %s" exit_lab;
      printfn ppf "%s:" exit_lab
    | CApp (APrimitive ("=", 2), AVar v1, [ AVar v2 ])
      when Addr_of_var.(is_defined v1 && is_defined v2) ->
      printfn ppf "  mov qword rdi, %a" Addr_of_var.pp_var_exn v1;
      printfn ppf "  mov qword rsi, %a" Addr_of_var.pp_var_exn v2;
      Frame.emit_c_call ppf "rukaml_equal_struct";
      printfn ppf "  mov qword %a, rax" pp_dest dest
    | CApp (APrimitive ("=", 2), AVar var, [ obj ]) when Addr_of_var.is_defined var ->
      helper_a (DReg "rdi") obj;
      printfn ppf "  mov qword rsi, %a" Addr_of_var.pp_var_exn var;
      Frame.emit_c_call ppf "rukaml_equal_struct";
      printfn ppf "  mov qword %a, rax" pp_dest dest
    | CApp (APrimitive ("=", 2), obj, [ AVar var ]) when Addr_of_var.is_defined var ->
      helper_a (DReg "rdi") obj;
      printfn ppf "  mov qword rsi, %a" Addr_of_var.pp_var_exn var;
      Frame.emit_c_call ppf "rukaml_equal_struct";
      printfn ppf "  mov qword %a, rax" pp_dest dest
    | CApp (APrimitive ("=", 2), a1, [ a2 ]) ->
      helper_a (DReg "rdi") a1;
      let name1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
      let name2 = Ident.of_string @@ gen_name ~prefix:"arg1" () in
      Addr_of_local.extend name1;
      Addr_of_local.extend name2;
      Frame.emit_sub_rsp ppf 16 ();
      printfn ppf "  mov qword [rsp], rdi";
      helper_a (DReg "rsi") a2;
      printfn ppf "  mov qword rdi, [rsp]";
      Frame.emit_add_rsp ppf 16 ();
      Addr_of_local.remove_local name2;
      Addr_of_local.remove_local name1;
      Frame.emit_c_call ppf "rukaml_equal_struct";
      printfn ppf "  mov qword %a, rax" pp_dest dest
    | CApp (APrimitive ("+", 2), AVar vname, [ AConst (PConst_int n) ])
    | CApp (APrimitive ("+", 2), AConst (PConst_int n), [ AVar vname ]) ->
      printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn vname;
      printfn ppf "  shr r11, 1 ; untag";
      if n = 1 then printfn ppf "  inc r11" else printfn ppf "  add r11, %d" n;
      printfn ppf "  shl r11, 1 ; retag";
      printfn ppf "  or r11, 1";
      printfn ppf "  mov qword %a, r11" pp_dest dest
    | CApp (APrimitive ("*", 2), AVar vname, [ AConst (PConst_int n) ])
    | CApp (APrimitive ("*", 2), AConst (PConst_int n), [ AVar vname ]) ->
      printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn vname;
      printfn ppf "  shr r11, 1 ; untag";
      printfn ppf "  imul r11, %d" n;
      printfn ppf "  shl r11, 1 ; retag";
      printfn ppf "  or r11, 1";
      printfn ppf "  mov qword %a, r11" pp_dest dest
    | CApp (APrimitive ("-", 2), AVar vname, [ AConst (PConst_int n) ]) ->
      printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn vname;
      printfn ppf "  shr r11, 1 ; untag";
      if n = 1 then printfn ppf "  dec r11" else printfn ppf "  sub r11, %d" n;
      printfn ppf "  shl r11, 1 ; retag";
      printfn ppf "  or r11, 1";
      printfn ppf "  mov qword %a, r11" pp_dest dest
    | CApp (APrimitive ("-", 2), AConst (PConst_int n), [ AVar vname ]) ->
      printfn ppf "  mov qword r11, %d" n;
      printfn ppf "  mov qword r12, %a" Addr_of_var.pp_var_exn vname;
      printfn ppf "  shr r12, 1 ; untag";
      printfn ppf "  sub r11, r12";
      printfn ppf "  shl r11, 1 ; retag";
      printfn ppf "  or r11, 1";
      printfn ppf "  mov qword %a, r11" pp_dest dest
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
      printfn ppf "  mov qword %a, %d" pp_dest dest ((n lsl 1) lor 1)
    (* TODO?: make folding optional here *)
    | CApp
        ( APrimitive ((("&&" | "||") as op), 2)
        , AConst (PConst_bool b1)
        , [ AConst (PConst_bool b2) ] ) ->
      let n =
        match op with
        | "&&" -> if b1 && b2 then 2 else 0
        | "||" -> if b1 || b2 then 2 else 0
        | _ -> assert false
      in
      printfn ppf "  mov qword %a, %d" pp_dest dest n
    | CApp (APrimitive ((("+" | "*" | "-" | "&&" | "||") as op), 2), AVar vl, [ AVar vr ])
      ->
      let is_arith = op = "+" || op = "*" || op = "-" in
      printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn vl;
      printfn ppf "  mov qword r12, %a" Addr_of_var.pp_var_exn vr;
      if is_arith
      then (
        printfn ppf "  shr r11, 1 ; untag";
        printfn ppf "  shr r12, 1 ; untag");
      printfn
        ppf
        "  %s r11, r12"
        (match op with
         | "+" -> "add"
         | "*" -> "imul"
         | "-" -> "sub"
         | "&&" -> "and"
         | "||" -> "or"
         | _ -> assert false);
      if is_arith
      then (
        printfn ppf "  shl r11, 1 ; retag";
        printfn ppf "  or r11, 1");
      printfn ppf "  mov %a, r11" pp_dest dest
    | CApp (APrimitive ((("<" | ">" | "<=" | ">=") as op), 2), l, [ r ]) ->
      (match l, r with
       | AConst (PConst_int n), AVar v ->
         printfn ppf "  mov qword r11, %d" ((n lsl 1) lor 1);
         printfn ppf "  mov qword r12, %a" Addr_of_var.pp_var_exn v
       | AVar v, AConst (PConst_int n) ->
         printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn v;
         printfn ppf "  mov qword r12, %d" ((n lsl 1) lor 1)
       | AConst (PConst_char ch), AVar v ->
         printfn ppf "  mov qword r11, %d" ((Char.code ch lsl 1) lor 1);
         printfn ppf "  mov qword r12, %a" Addr_of_var.pp_var_exn v
       | AVar v, AConst (PConst_char ch) ->
         printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn v;
         printfn ppf "  mov qword r12, %d" ((Char.code ch lsl 1) lor 1)
       | AVar vl, AVar vr ->
         printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn vl;
         printfn ppf "  mov qword r12, %a" Addr_of_var.pp_var_exn vr
       (* TODO: it can be folded *)
       | AConst (PConst_int n1), AConst (PConst_int n2) ->
         printfn ppf "  mov qword r11, %d" ((n1 lsl 1) lor 1);
         printfn ppf "  mov qword r12, %d" ((n2 lsl 1) lor 1)
       | AConst (PConst_char ch1), AConst (PConst_char ch2) ->
         printfn ppf "  mov qword r11, %d" ((Char.code ch1 lsl 1) lor 1);
         printfn ppf "  mov qword r12, %d" ((Char.code ch2 lsl 1) lor 1)
       | _ -> assert false);
      printfn ppf "  cmp qword r11, r12";
      printfn
        ppf
        (match op with
         | "<" -> "  setl r11b"
         | ">" -> "  setg r11b"
         | "<=" -> "  setle r11b"
         | ">=" -> "  setge r11b"
         | _ -> assert false);
      printfn ppf "  movzx r11, r11b ; zero-extend (setcc only writes low byte)";
      printfn ppf "  shl r11, 1 ; tagged bool (0 or 2)";
      printfn ppf "  mov qword %a, r11" pp_dest dest
    | CApp (APrimitive ("&&", 2), AVar v, [ AConst (PConst_bool true) ])
    | CApp (APrimitive ("&&", 2), AConst (PConst_bool true), [ AVar v ])
    | CApp (APrimitive ("||", 2), AVar v, [ AConst (PConst_bool false) ])
    | CApp (APrimitive ("||", 2), AConst (PConst_bool false), [ AVar v ]) ->
      printfn ppf "  mov qword r11, %a" Addr_of_var.pp_var_exn v;
      printfn ppf "  mov %a, r11" pp_dest dest
    | CApp (APrimitive ("||", 2), AConst (PConst_bool true), [ _ ])
    | CApp (APrimitive ("||", 2), _, [ AConst (PConst_bool true) ]) ->
      printfn ppf "  mov %a, 2" pp_dest dest
    | CApp (APrimitive ("&&", 2), AConst (PConst_bool false), [ _ ])
    | CApp (APrimitive ("&&", 2), _, [ AConst (PConst_bool false) ]) ->
      printfn ppf "  mov %a, 0" pp_dest dest
    | CApp (AVar f, arg1, []) when Toplevel.is_toplevel_constant f ->
      (* f is closure *)
      helper_a (DReg "rdx") arg1;
      printfn ppf "  mov rax, 0  ; no float arguments";
      printfn ppf "  mov rdi, [rel %a]" Toplevel.pp_label_exn f;
      printfn ppf "  mov rsi, 1 ; argc";
      Frame.emit_c_call ppf "rukaml_applyN";
      printfn ppf "  mov %a, rax" pp_dest dest
    (* TODO: | CApp (AVar f, (AUnit as arg), []) *)
    | CApp (AVar f, (AConst _ as arg), [])
    | CApp (AVar f, (APrimitive _ as arg), [])
    | CApp (AVar f, (AVar _ as arg), [])
      when Addr_of_local.has_key f ->
      helper_a (DReg "rsi") arg;
      printfn ppf "  mov rax, 0  ; no float arguments";
      printfn ppf "  mov rdi, %a" Addr_of_local.pp_local_exn f;
      if Opts.is_permitted TailCall && is_tailcall dest
      then (
        deallocate_frame_for_tailcall ppf locals_stack;
        Frame.emit_pop ppf "rbp";
        printfn ppf "  jmp rukaml_apply1";
        (* The tail call jumps away; the code that follows is reached via other
           branches with the frame intact, so restore the base frame delta. *)
        Frame.reset_to_base ())
      else (
        Frame.emit_c_call ppf "rukaml_apply1";
        printfn ppf "  mov %a, rax" pp_dest dest)
    | CApp (APrimitive ("print", 1), AConst (PConst_int n), []) ->
      printfn ppf "  mov rdi, %d" ((n lsl 1) lor 1);
      Frame.emit_c_call ppf "rukaml_print_int";
      printfn ppf "  mov qword %a, 0" pp_dest dest
    | CApp (APrimitive ("rukaml_input_all", 1), arg1, []) ->
      helper_a (DReg "rdi") arg1;
      Frame.emit_c_call ppf "rukaml_print_int";
      printfn ppf "  mov qword %a, rax" pp_dest dest
    | CApp (APrimitive ("trace_rukaml_val", 1), arg1, []) ->
      helper_a (DReg "rdi") arg1;
      Frame.emit_c_call ppf "rukaml_trace_val";
      printfn ppf "  mov qword %a, rax" pp_dest dest
    | CApp (APrimitive ("gc_compact", 1), _, []) ->
      printfn ppf "  mov rdi, rsp";
      printfn ppf "  mov rsi, 0";
      Frame.emit_c_call ppf "rukaml_gc_compact";
    | CApp (APrimitive ("gc_stats", 1), _, []) ->
      printfn ppf "  mov rdi, 0";
      printfn ppf "  mov rsi, 0";
      Frame.emit_c_call ppf "rukaml_gc_print_stats";
    | CApp (APrimitive ("closure_count", 1), _, []) ->
      printfn ppf "  mov rdi, 0";
      printfn ppf "  mov rsi, 0";
      Frame.emit_c_call ppf "rukaml_print_alloc_closure_count";
    | CApp (APrimitive ("match_failure", _), _, []) ->
      Frame.emit_c_call ppf "rukaml_match_failure";
    | CApp (AVar f, arg1, args) as _cexpr when Toplevel.is_toplevel_function f ->
      (* Callig a rukaml function uses custom calling convention.
           CDECL convention: all arguments on stack, LTR *)
      let expected_arity =
        match Toplevel.find_exn f with
        | { kind = Function { argc }; _ } -> argc
        | _ -> assert false
      in
      let formal_arity = 1 + List.length args in
      (* printfn
        ppf
        "\t; expected_arity = %d\n\t; formal_arity = %d"
        expected_arity
        formal_arity; *)
      (* printfn ppf "@[; calling @[%a@]@]" ANF.pp_c cexpr; *)
      if expected_arity = formal_arity
      then
        if Opts.is_permitted TailCall && is_tailcall dest
        then (
          compute_args_for_call ~f (arg1 :: args);
          deallocate_frame_for_tailcall ppf locals_stack;
          Frame.emit_pop ppf "rbp";
          printfn ppf "  jmp %a ; making tail call" Toplevel.pp_label_exn f;
          (* The tail call jumps away; the code that follows is reached via
             other branches with the frame intact, so restore the base frame
             delta. *)
          Frame.reset_to_base ())
        else (
          compute_args_for_call ~f (arg1 :: args);
          Frame.emit_call ppf (Format.asprintf "%a" Toplevel.pp_label_exn f);
          printfn ppf "  mov %a, rax" pp_dest dest)
      else if formal_arity < expected_arity
      then (
        printfn ppf "  mov rdi, %a" Toplevel.pp_label_exn f;
        printfn ppf "  mov rsi, %d" expected_arity;
        printfn
          ppf
          "  call rukaml_alloc_closure; unfull application (%d < %d)"
          formal_arity
          expected_arity;
        Frame.mark_retaddr ppf ();
        Frame.emit_sub_rsp ppf 16 ~comment:"for save closure" ();
        printfn ppf "  mov [rsp], rax";
        compute_args_for_call ~f ~put_from:2 (arg1 :: args);
        printfn ppf "  mov rdi, [rsp]; get closure back";
        Frame.emit_add_rsp ppf 16 ();
        printfn ppf "  mov rsi, %d" formal_arity;
        printfn ppf "  mov al, 0";
        Frame.emit_c_call ppf "rukaml_applyN";
        printfn ppf "  mov %a, rax" pp_dest dest
        (* printfn ppf "  sub rsp, 8*2 ; deallocate closure value and padding" *))
      else failwith "Arity mismatch: over application"
    | CAtom atom -> helper_a dest atom
    | CApp _ as anf ->
      Format.eprintf "Unsupported: @[`%a`@]\n%!" Compile_lib.ANF.pp_c anf;
      Format.eprintf "@[`%s`@]\n%!" (Compile_lib.ANF.show_c_expr anf);
      failwiths "Not implemented %d" __LINE__
    | CTuple (x1, x2, xs) ->
      emit_initialize_block dest ~fields:(x1 :: x2 :: xs) ~tag:0 ~name:"tuple"
    | CConstruct (tag, []) ->
      printfn ppf "  mov qword %a, %d" pp_dest dest ((tag lsl 1) lor 1)
    | CConstruct (tag, fields) -> emit_initialize_block dest ~fields ~tag ~name:"adt"
    | rest ->
      printfn ppf ";;; TODO %s %d" __FUNCTION__ __LINE__;
      printfn ppf "; @[<h>%a@]" Compile_lib.ANF.pp_c rest;
      Format.eprintf "Unsupported: @[`%a`@]\n%!" ANF.pp_c rest;
      failwiths "Not implemented %d" __LINE__
  and helper_a (dest : dest) x =
    (* log "  %s: dest=`%a`, expr = %a" __FUNCTION__ pp_dest dest ANF.pp_a x; *)
    match x with
    | AConst (Frontend.Parsetree.PConst_bool true) ->
      printfn ppf "  mov qword %a, 2" pp_dest dest
    | AConst (Frontend.Parsetree.PConst_bool false) | AUnit ->
      printfn ppf "  mov qword %a, 0" pp_dest dest
    | AConst (Frontend.Parsetree.PConst_int n) ->
      printfn ppf "  mov qword %a,  %d" pp_dest dest ((n lsl 1) lor 1)
    | AConst (Frontend.Parsetree.PConst_char c) ->
      printfn ppf "  mov qword %a,  %d" pp_dest dest ((Char.code c lsl 1) lor 1)
    | APrimitive ("print", 1) ->
      emit_alloc_closure ppf ~fname:(Ident.ident "rukaml_print_int_kaml" 0) ~argc:1;
      printfn ppf "  mov %a, rax" pp_dest dest
    | APrimitive ("stdin", 0) ->
      Frame.emit_c_call ppf "rukaml_stdin";
      printfn ppf "  mov %a, rax" pp_dest dest
    | APrimitive ("stdout", 0) ->
      Frame.emit_c_call ppf "rukaml_stdout";
      printfn ppf "  mov %a, rax" pp_dest dest
    | APrimitive ("stderr", 0) ->
      Frame.emit_c_call ppf "rukaml_stderr";
      printfn ppf "  mov %a, rax" pp_dest dest
    | APrimitive ("sys_argv", 0) ->
      Frame.emit_c_call ppf "rukaml_argv";
      printfn ppf "  mov %a, rax" pp_dest dest
    | AVar vname when Addr_of_local.has_key vname ->
      printfn
        ppf
        "  mov qword rdx, %a ; access local var \"%a\" [1/2]"
        Addr_of_local.pp_local_exn
        vname
        Ident.pp
        vname;
      printfn
        ppf
        "  mov qword %a, rdx  ; access local var \"%a\" [2/2]"
        pp_dest
        dest
        Ident.pp
        vname
    | AVar vname when Toplevel.is_toplevel vname ->
      (match Toplevel.find_exn vname with
       | { kind = Function { argc = 0 }; ident } ->
         (* TODO: it's weird *)
         Frame.emit_call ppf (Format.asprintf "%a" Ident.pp ident);
         printfn ppf "  mov %a, rax" pp_dest dest
       | { kind = Function { argc }; ident = fname } ->
         assert (argc > 0);
         emit_alloc_closure ppf ~fname ~argc;
         printfn ppf "  mov %a, rax" pp_dest dest
       | { kind = Immediate Constant; ident } ->
         printfn ppf "  mov rax, [rel %a]" Toplevel.pp_label_exn ident;
         printfn ppf "  mov qword %a, rax" pp_dest dest
       | { kind = Main; _ } -> assert false
       | { kind = Alias _; _ } -> assert false
       | { kind = Immediate Eval; _ } -> assert false
       | { kind = Immediate Match; _ } -> assert false)
    | AArray fields -> emit_initialize_block dest ~fields ~tag:1 ~name:"array"
    | AConst (PConst_string s) ->
      (* notice: DO NOT use emit_initialize_block here. strings representation differs *)
      let payload_words_n = (String.length s + 7) / 8 in
      (* +1 to store String.length s in the last word *)
      printfn ppf "  mov rdi, %d ; size of block for string" (payload_words_n + 1);
      printfn ppf "  mov rsi, 252 ; string tag";
      Frame.emit_c_call ppf "rukaml_alloc_block";
      List.iteri
        (fun i ch -> printfn ppf "  mov qword [rax+%d], %d" i (Char.code ch))
        (Base.String.to_list s);
      printfn ppf "  mov qword [rax+8*%d], %d" payload_words_n (String.length s);
      printfn ppf "  mov %a, rax" pp_dest dest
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
      printfn ppf "section .text";
      printfn ppf "GLOBAL %a" Toplevel.pp_label_exn lam_name;
      printfn ppf "@[<h>%a:@]" Toplevel.pp_label_exn lam_name;
      ListLabels.iteri names ~f:(fun i name -> Addr_of_local.add_arg ~argc i name);
      let outer_frame = Frame.save () in
      Frame.reset_delta ();
      Frame.emit_push ppf "rbp";
      printfn ppf "  mov  rbp, rsp";
      generate_body ppf body;
      Addr_of_local.remove_args names;
      print_epilogue ppf (Format.asprintf "%a" Toplevel.pp_label_exn lam_name);
      Frame.restore outer_frame;
      emit_alloc_closure ppf ~fname:lam_name ~argc;
      printfn ppf "  mov %a, rax" pp_dest dest
    | APrimitive ("closure_count", (1 as argc)) ->
      emit_alloc_closure
        ppf
        ~fname:(Ident.ident "rukaml_print_alloc_closure_count" 0)
        ~argc;
      printfn ppf "  mov %a, rax" pp_dest dest
    | atom ->
      printfn ppf ";;; TODO %s %d" __FUNCTION__ __LINE__;
      failwiths "Unsupported: %a" ANF.pp_a atom
  and emit_initialize_block dest ~tag ~fields ~name =
    printfn ppf "  mov rdi, %d ; %s size" (List.length fields) name;
    printfn ppf "  mov rsi, %d ; %s tag" tag name;
    Frame.emit_c_call ppf "rukaml_alloc_block";
    let name1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
    let name2 = Ident.of_string @@ gen_name ~prefix:name () in
    Addr_of_local.extend name1;
    Addr_of_local.extend name2;
    Frame.emit_sub_rsp ppf 16 ~comment:("push " ^ name) ();
    printfn ppf "  mov qword [rsp], rax";
    List.iteri
      (fun i x ->
         helper_a (DReg "rsi") x;
         printfn ppf "  mov qword rdi, [rsp] ; get %s" name;
         printfn ppf "  mov qword [rdi+8*%d], rsi ; set field of %s" i name)
      fields;
    printfn ppf "  mov rax, [rsp]";
    Frame.emit_add_rsp ppf 16 ~comment:("pop " ^ name) ();
    Addr_of_local.remove_local name2;
    Addr_of_local.remove_local name1;
    printfn ppf "  mov %a, rax" pp_dest dest
  and emit_rukaml_apply1 dest ~fname ~arg =
    let fident = Ident.ident fname 0 in
    match arg with
    | ANF.AVar v when Addr_of_var.is_defined v ->
      printfn ppf "  mov rdi, %a" Addr_of_var.pp_var_exn v;
      Frame.emit_call ppf (Format.asprintf "%a" Toplevel.pp_label_exn fident);
      printfn ppf "  mov %a, rax" pp_dest dest
    | _ ->
      helper_a (DReg "rdi") arg;
      Frame.emit_call ppf (Format.asprintf "%a" Toplevel.pp_label_exn fident);
      printfn ppf "  mov %a, rax" pp_dest dest
  and emit_rukaml_apply2 dest ~fname ~arg1 ~arg2 =
    let fident = Ident.ident fname 0 in
    (match arg1, arg2 with
     | ANF.AVar v1, ANF.AVar v2 ->
       printfn ppf "  mov rdi, %a" Addr_of_var.pp_var_exn v1;
       printfn ppf "  mov rsi, %a" Addr_of_var.pp_var_exn v2
     | ANF.AVar v1, _ ->
       helper_a (DReg "rsi") arg2;
       printfn ppf "  mov rdi, %a" Addr_of_var.pp_var_exn v1
     | _, ANF.AVar v2 ->
       helper_a (DReg "rdi") arg1;
       printfn ppf "  mov rsi, %a" Addr_of_var.pp_var_exn v2
     | _ ->
       helper_a (DReg "rdi") arg1;
       Frame.emit_sub_rsp ppf 16 ();
       printfn ppf "  mov qword [rsp], rdi";
       helper_a (DReg "rsi") arg2;
       printfn ppf "  mov qword rdi, [rsp]";
       Frame.emit_add_rsp ppf 16 ());
    Frame.emit_call ppf (Format.asprintf "%a" Toplevel.pp_label_exn fident);
    printfn ppf "  mov %a, rax" pp_dest dest
  and emit_rukaml_applyN dest ~fname ~argc ~arg1 =
    let fident = Ident.ident fname 0 in
    assert (argc > 1);
    match arg1 with
    | ANF.AVar v when Addr_of_var.is_defined v ->
      printfn ppf "  mov rdi, %a" Toplevel.pp_label_exn fident;
      printfn ppf "  mov rsi, %d" argc;
      Frame.emit_c_call ppf "rukaml_alloc_closure";
      printfn ppf "  mov rdi, rax";
      printfn ppf "  mov rsi, 1";
      printfn ppf "  mov rdx, %a" Addr_of_var.pp_var_exn v;
      printfn ppf "  mov rax, 0";
      Frame.emit_c_call ppf "rukaml_applyN";
      printfn ppf "  mov %a, rax" pp_dest dest
    | _ ->
      printfn ppf "  mov rdi, %a" Toplevel.pp_label_exn fident;
      printfn ppf "  mov rsi, %d" argc;
      Frame.emit_c_call ppf "rukaml_alloc_closure";
      let name1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
      let name2 = Ident.of_string @@ gen_name ~prefix:"arg1" () in
      Addr_of_local.extend name1;
      Addr_of_local.extend name2;
      Frame.emit_sub_rsp ppf 16 ~comment:"closure" ();
      printfn ppf "  mov [rsp], rax";
      helper_a (DReg "rdx") arg1;
      printfn ppf "  mov rdi, [rsp]";
      Frame.emit_add_rsp ppf 16 ~comment:"closure" ();
      Addr_of_local.remove_local name2;
      Addr_of_local.remove_local name1;
      printfn ppf "  mov rsi, 1";
      printfn ppf "  mov rax, 0";
      Frame.emit_c_call ppf "rukaml_applyN";
      printfn ppf "  mov %a, rax" pp_dest dest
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
  (* The OCaml runtime's OCaml->C trampoline, used to route C calls so that
     the GC's stack view is set up correctly (see Frame.emit_c_call). *)
  printfn ppf "extern caml_c_call";
  List.iter
    (fun (alias, _aliasee) ->
       Toplevel.extend
         (Ident.ident alias 0)
         ~kind:(Alias { aliasee = Ident.ident _aliasee 0 }))
    stdlib_aliases
;;

let put_init_global_immediates ppf =
  printfn ppf "section .text";
  printfn ppf "rukaml_init_global_immediates:";
  Frame.reset_delta ();
  Frame.emit_push ppf "rbp";
  printfn ppf "  mov rbp, rsp";
  Toplevel.iter_immediates (fun { ident; _ } ->
    Frame.emit_call ppf (Format.asprintf "init_%a" Toplevel.pp_label_exn ident));
  Frame.emit_pop ppf "rbp";
  printfn ppf "  ret ;;; rukaml_init_global_immediates"
;;

(* TODO: may be it is useless and rax should be used for DDiscard *)
let put_discard ppf =
  printfn ppf "section .bss";
  printfn ppf "  rukaml_discard: resq 1"
;;

(* let <name> = ... *)
let emit_global_constant ppf ident expr =
  printfn ppf "section .bss";
  printfn ppf "  global %a" Toplevel.pp_label_exn ident;
  printfn ppf "  %a:    resq 1" Toplevel.pp_label_exn ident;
  printfn ppf "section .text";
  printfn ppf "init_%a:" Toplevel.pp_label_exn ident;
  Frame.reset_delta ();
  Frame.emit_push ppf "rbp";
  printfn ppf "  mov rbp, rsp";
  generate_body ppf expr;
  printfn ppf "  mov qword [rel %a], rax" Toplevel.pp_label_exn ident;
  printfn ppf "  lea rdi, [rel %a]" Toplevel.pp_label_exn ident;
  Frame.emit_c_call ppf "caml_register_global_root";
  Frame.emit_pop ppf "rbp";
  printfn ppf "  ret ;;; init_%a" Toplevel.pp_label_exn ident
;;

(* let () = ... or let _ = ... *)
let emit_global_eval ppf ident expr =
  printfn ppf "section .text";
  printfn ppf "init_%a:" Toplevel.pp_label_exn ident;
  Frame.reset_delta ();
  Frame.emit_push ppf "rbp";
  printfn ppf "  mov rbp, rsp";
  generate_body ppf expr;
  printfn ppf "  mov qword %a, rax" pp_dest DDiscard;
  Frame.emit_pop ppf "rbp";
  printfn ppf "  ret ;;; init_%a" Toplevel.pp_label_exn ident
;;

(* let <constant> = ... *)
let emit_global_match ppf ident const expr =
  printfn ppf "section .text";
  printfn ppf "init_%a:" Toplevel.pp_label_exn ident;
  Frame.reset_delta ();
  Frame.emit_push ppf "rbp";
  printfn ppf "  mov rbp, rsp";
  printfn ppf "  ; begin eval matching lhs";
  (* result in rax *)
  generate_body ppf ANF.(EComplex (CAtom (AConst const)));
  printfn ppf "  ; end eval matching rhs";
  (*
     TODO: for now some assert fails with this one
  let name1 = Ident.of_string @@ gen_name ~prefix:"pad" () in
  let name2 = Ident.of_string @@ gen_name ~prefix:"lhs" () in
  Addr_of_local.extend name1;
  Addr_of_local.extend name2; *)
  Frame.emit_sub_rsp ppf 16 ~comment:"matching lhs" ();
  printfn ppf "  mov qword [rsp], rax";
  printfn ppf "  ; begin eval matching rhs";
  (* result in rax *)
  generate_body ppf expr;
  printfn ppf "  ; end eval matching rhs";
  printfn ppf "  mov qword rdi, rax";
  printfn ppf "  mov qword rsi, [rsp]";
  Frame.emit_c_call ppf "rukaml_equal_struct";
  printfn ppf "  cmp rax, 0";
  (* TODO? : make call here *)
  printfn ppf "  je rukaml_match_failure";
  Frame.emit_add_rsp ppf 16 ~comment:"matching lhs" ();
  (* Addr_of_local.remove_local name2;
  Addr_of_local.remove_local name1; *)
  Frame.emit_pop ppf "rbp";
  printfn ppf "  ret ;;; init_%a" Toplevel.pp_label_exn ident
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
    printfn ppf "section .text";
    printfn ppf "GLOBAL %a" Toplevel.pp_label_exn name;
    printfn ppf "@[<h>%a:@]" Toplevel.pp_label_exn name;
    let pats, body = ANF.group_abstractions body in
    let argc = List.length pats in
    let names =
      List.filter_map
        (function
          | ANF.Apat_var name -> Some name
          | _ -> None)
        pats
    in
    Frame.reset_delta ();
    Frame.emit_push ppf "rbp";
    printfn ppf "  mov  rbp, rsp";
    ListLabels.iteri names ~f:(fun i name -> Addr_of_local.add_arg ~argc i name);
    (* There is case when "let () = .., let f () = .." *)
    (* TODO: rewrite for make working next code:
      let f () d () x = d + x
    *)
    let to_save = get_regs_to_save (List.length names) in
    let to_save_with_pad = round_up_to_2 (List.length to_save) in
    if to_save_with_pad <> 0 then Frame.emit_sub_rsp ppf (8 * to_save_with_pad) ();
    ListLabels.iteri to_save ~f:(fun i reg ->
      if reg <> r9
      then printfn ppf "  mov %a, %a" pp_reg (Addr_of_local.use_arg_by_index i) pp_reg reg);
    if List.mem r9 to_save
    then (
      printfn ppf "  mov [rbp-%d], r13" (8 * amount_args_to_save);
      printfn ppf "  mov r13, r9");
    if Toplevel.is_main name
    then (
      (* The OCaml runtime is initialized by the C main before
         caml_start_program; here we only build the argv array (from the
         stashed C argv) and the global immediates. *)
      Frame.emit_c_call ppf "rukaml_init_argv_from_globals";
      Frame.mark_retaddr ppf ();
      Frame.emit_call ppf "rukaml_init_global_immediates";
      Frame.mark_retaddr ppf ());
    generate_body ppf body;
    if Toplevel.is_main name
    then
      (* main's return value becomes the process exit code via the C runtime's
         __libc_start_main, which expects an untagged C int. Untag it here. *)
      printfn ppf "  shr rax, 1 ; untag exit code";
    if List.mem r9 to_save then printfn ppf "  mov r13, [rbp-%d]" (8 * amount_args_to_save);
    if to_save_with_pad <> 0 then Frame.emit_add_rsp ppf (8 * to_save_with_pad) ();
    Addr_of_local.remove_args names;
    Frame.emit_pop ppf "rbp";
    printfn ppf "  ret  ;;;; %s" (Format.asprintf "%a" Toplevel.pp_label_exn name))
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
          shr rdi, 1      ; untag
          mov rax, 60     ; exit syscall
          syscall|};
    (* No _start is emitted: the C runtime's main (linked from
       rukaml_stdlib.o) is the OS entry point. It initializes the OCaml
       runtime and hands control to caml_program via caml_start_program. *)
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
    Frame.emit_frametable ppf;
    Format.pp_print_flush ppf ());
  Result.Ok ()
;;
