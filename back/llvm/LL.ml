open Llvm
open Printf

module type S = sig
  val context : Llvm.llcontext
  val module_ : Llvm.llmodule
  val builder : Llvm.llbuilder
  val build_store : Llvm.llvalue -> Llvm.llvalue -> Llvm.llvalue
  val build_load : ?name:string -> lltype -> llvalue -> llvalue
  val build_call : ?name:string -> lltype -> llvalue -> llvalue list -> llvalue
  val lookup_func_exn : string -> llvalue
  val has_toplevel_func : string -> bool
  val build_add : ?name:string -> llvalue -> llvalue -> llvalue
  val build_sub : ?name:string -> llvalue -> llvalue -> llvalue
  val build_mul : ?name:string -> llvalue -> llvalue -> llvalue
  val build_sdiv : ?name:string -> llvalue -> llvalue -> llvalue
  val build_icmp : ?name:string -> Icmp.t -> llvalue -> llvalue -> llvalue

  (** [set_metadata v kind fmt] sets metadata to value [v] of kind [k].
      Returns this value [v]. Useful for attaching debugging *)
  val set_metadata
    :  llvalue
    -> string
    -> ('a, Format.formatter, unit, llvalue) format4
    -> 'a

  (* ?? *)

  val build_gep : ?name:string -> lltype -> llvalue -> llvalue list -> llvalue
  val build_ptrtoint : ?name:string -> llvalue -> lltype -> llvalue
  val build_inttoptr : ?name:string -> llvalue -> lltype -> llvalue
  val build_pointercast : ?name:string -> llvalue -> lltype -> llvalue
  val build_alloca : ?name:string -> lltype -> llvalue
  val build_shl : ?name:string -> llvalue -> llvalue -> llvalue
  val build_ashr : ?name:string -> llvalue -> llvalue -> llvalue
  val build_and : ?name:string -> llvalue -> llvalue -> llvalue
  val build_or : ?name:string -> llvalue -> llvalue -> llvalue
  val build_zext : ?name:string -> llvalue -> lltype -> llvalue

  (* Representation helpers, see LLVM_repr. *)
  val build_untag : ?name:string -> llvalue -> llvalue
  val build_tag : ?name:string -> llvalue -> llvalue
  val const_int64 : lltype -> int64 -> llvalue
  val const_tagged_int : int -> llvalue

  (** Just aliases *)
  val stack_array : Llvm.lltype -> Llvm.llvalue array -> Llvm.llvalue

  val const_int : Llvm.lltype -> int -> Llvm.llvalue
  val const_ptr : Llvm.llvalue -> Llvm.lltype -> Llvm.llvalue
  val params : Llvm.llvalue -> Llvm.llvalue array
  val pp_value : Format.formatter -> llvalue -> unit
  val pp_type : Format.formatter -> lltype -> unit
end

let make context builder module_ =
  let module L : S = struct
    let context = context
    let builder = builder
    let module_ = module_
    let build_store a b = Llvm.build_store a b builder
    let build_load ?(name = "") typ v = Llvm.build_load typ v name builder

    let build_call ?(name = "") fntyp f args =
      build_call fntyp f (Array.of_list args) name builder
    ;;

    let has_toplevel_func fname =
      match lookup_function fname module_ with
      | Some _ -> true
      | None -> false
    ;;

    let lookup_func_exn fname =
      match lookup_function fname module_ with
      | Some f -> f
      | None -> failwith (sprintf "Function '%s' not found" fname)
    ;;

    let build_add ?(name = "") l r = build_add l r name builder
    let build_sub ?(name = "") l r = build_sub l r name builder
    let build_mul ?(name = "") l r = build_mul l r name builder
    let build_sdiv ?(name = "") l r = build_sdiv l r name builder
    let build_icmp ?(name = "") op l r = build_icmp op l r name builder

    let build_gep ?(name = "") typ base indices =
      Llvm.build_gep typ base (Array.of_list indices) name builder
    ;;

    let build_ptrtoint ?(name = "") e typ = Llvm.build_ptrtoint e typ name builder
    let build_inttoptr ?(name = "") e typ = Llvm.build_inttoptr e typ name builder
    let build_pointercast ?(name = "") f typ = Llvm.build_pointercast f typ name builder
    let build_alloca ?(name = "") typ = Llvm.build_alloca typ name builder
    let build_shl ?(name = "") l r = Llvm.build_shl l r name builder
    let build_ashr ?(name = "") l r = Llvm.build_ashr l r name builder
    let build_and ?(name = "") l r = Llvm.build_and l r name builder
    let build_or ?(name = "") l r = Llvm.build_or l r name builder
    let build_zext ?(name = "") e typ = Llvm.build_zext e typ name builder
    let i64_ty = Llvm.i64_type context
    let shift_const = Llvm.const_int i64_ty LLVM_repr.tag_shift
    let build_untag ?(name = "") v = Llvm.build_ashr v shift_const name builder

    let build_tag ?(name = "") v =
      Llvm.build_or
        (Llvm.build_shl v shift_const "" builder)
        (Llvm.const_of_int64 i64_ty LLVM_repr.tag_bit true)
        name
        builder
    ;;

    let const_int64 typ n = Llvm.const_of_int64 typ n true
    let const_tagged_int n = const_int64 i64_ty (LLVM_repr.tag_int (Int64.of_int n))

    let set_metadata v kind fmt =
      Format.kasprintf
        (fun s ->
           Llvm.set_metadata v (Llvm.mdkind_id context kind) (Llvm.mdstring context s);
           v)
        fmt
    ;;

    (* Aliases *)
    let const_int = Llvm.const_int
    let const_ptr = Llvm.const_pointercast
    let stack_array = Llvm.const_array
    let params = Llvm.params
    let pp_value ppf x = Format.fprintf ppf "%s" (Llvm.string_of_llvalue x)
    let pp_type ppf x = Format.fprintf ppf "%s" (Llvm.string_of_lltype x)
  end
  in
  (module L : S)
;;
