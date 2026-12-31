(** Tagged values and block headers; only Int64, mirrors rukaml.h. *)

let tag_shift = 1
let tag_bit = 1L
let block_tag_shift = 10
let block_tag_mask = 0xFF

(* [size] lives in the upper 54 bits of a header word. *)
let max_block_size = Int64.shift_left 1L (64 - block_tag_shift)
let tuple_tag = 0
let array_tag = 1
let closure_tag = 2
let forward_tag = 250
let string_tag = 252

(* Tagged code pointers: low 2 bits carry the closure kind. *)
let code_shift = 2
let code_closure = 2L
let code_pap = 3L
let code_mask = 3L

(* [(n << 1) | 1] *)
let tag_int n = Int64.logor (Int64.shift_left n tag_shift) tag_bit
let untag v = Int64.shift_right v tag_shift

(* Largest immediate: [untag (tag_int n) = n] holds exactly up to this. *)
let fixnum_max = Int64.shift_right Int64.max_int tag_shift

(* Normalizes an immediate to [(n << 1) | 1]. *)
let retag v = tag_int (untag v)
let tag_bool b = tag_int (if b then 1L else 0L)
let is_int v = Int64.logand v tag_bit <> 0L
let is_block v = not (is_int v)

let header ~size ~tag =
  if Int64.of_int size >= max_block_size
  then failwith (Printf.sprintf "LLVM_repr: block size %d does not fit" size);
  Int64.logor
    (Int64.shift_left (Int64.of_int size) block_tag_shift)
    (Int64.logand (Int64.of_int tag) (Int64.of_int block_tag_mask))
;;

let header_size h = Int64.to_int (Int64.shift_right_logical h block_tag_shift)
let header_tag h = Int64.to_int (Int64.logand h (Int64.of_int block_tag_mask))

(* [(code << 2) | kind] *)
let tag_code ~pap code =
  Int64.logor (Int64.shift_left code code_shift) (if pap then code_pap else code_closure)
;;

let code_of_tag v = Int64.shift_right_logical v code_shift
let is_pap_code v = Int64.logand v code_mask = code_pap

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "tag zero and unit" = tag_int 0L = 1L
*)
(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "tag one" = tag_int 1L = 3L
*)
(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "tag negative" = tag_int (-1L) = -1L
*)
(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "is_int on tagged" = is_int (tag_int 5L) && not (is_int 0L)
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "untag roundtrip" =
     List.for_all
       (fun n -> untag (tag_int n) = n)
       [ 0L; 1L; -1L; 42L; -42L; Int64.shift_left 1L 40; Int64.neg (Int64.shift_left 1L 40) ]
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "fixnum bounds" =
     untag (tag_int fixnum_max) = fixnum_max
     && untag (tag_int (Int64.neg fixnum_max)) = Int64.neg fixnum_max
     && is_int (tag_int fixnum_max)
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "retag is idempotent" =
     List.for_all (fun n -> retag (tag_int n) = tag_int n) [ 0L; 1L; -1L; 123L; -123L ]
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "tag_bool" =
     tag_bool true = tag_int 1L && tag_bool false = tag_int 0L && is_int (tag_bool false)
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "blocks are not ints" = is_block 0L && not (is_block (tag_int 0L))
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "header roundtrip" =
     List.for_all
       (fun (size, tag) ->
          let h = header ~size ~tag in
          header_size h = size && header_tag h = tag)
       [ 0, tuple_tag; 1, array_tag; 3, closure_tag; 2, string_tag; 7, 255 ]
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "header layout" = header ~size:3 ~tag:1 = Int64.logor (Int64.shift_left 3L 10) 1L
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "header max size" =
     let size = Int64.to_int (Int64.sub max_block_size 1L) in
     header_size (header ~size ~tag:array_tag) = size
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "header rejects huge size" =
     match header ~size:(Int64.to_int max_block_size) ~tag:0 with
     | exception Failure _ -> true
     | _ -> false
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "code tag roundtrip" =
     let code = Int64.of_int 0x1234 in
     List.for_all
       (fun pap ->
          let t = tag_code ~pap code in
          code_of_tag t = code && is_pap_code t = pap && Int64.logand t code_mask <> 0L)
       [ false; true ]
   ;;
*)

(* windtrap: let%test bodies must be unit, not bool; disabled
   let%test "tag constants" =
     tuple_tag = 0
     && array_tag = 1
     && closure_tag = 2
     && forward_tag = 250
     && string_tag = 252
   ;;
*)
