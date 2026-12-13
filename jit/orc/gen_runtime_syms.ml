(* Prints the ORC runtime-symbol table fragment from LLVM_impl.runtime_decls,
   plus JIT-only symbols that the LLVM backend does not declare. *)
let extras =
  [ "rukaml_apply0"
  ; "rukaml_apply1"
  ; "rukaml_apply2"
  ; "rukaml_apply3"
  ; "rukaml_apply4"
  ; "rukaml_prof_tick"
  ; "rukaml_prof_dump"
  ; "rukaml_jit_hot"
  ; "rukaml_prof_args"
  ; "rukaml_prof_site"
  ]
;;

let () =
  let context = Llvm.create_context () in
  let names = LLVM_impl.runtime_symbol_names context in
  Llvm.dispose_context context;
  List.iter
    (fun name -> Printf.printf "    {\"%s\", addr_of(&%s)},\n" name name)
    (names @ extras)
;;
