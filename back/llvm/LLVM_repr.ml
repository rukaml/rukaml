(** Tagged values and block headers; only Int64, mirrors rukaml.h. *)

let tag_shift = 1
let block_tag_shift = 10
let block_tag_mask = 0xFF
let tuple_tag = 0
let array_tag = 1
let closure_tag = 2
let forward_tag = 250
let string_tag = 252

(* [(n << 1) | 1] *)
let tag_int n = Int64.logor (Int64.shift_left n tag_shift) 1L
let untag v = Int64.shift_right v tag_shift
let is_int v = Int64.logand v 1L <> 0L
let is_block v = not (is_int v)

let header ~size ~tag =
  Int64.logor
    (Int64.shift_left (Int64.of_int size) block_tag_shift)
    (Int64.logand (Int64.of_int tag) (Int64.of_int block_tag_mask))
;;

let header_size h = Int64.to_int (Int64.shift_right_logical h block_tag_shift)
let header_tag h = Int64.to_int (Int64.logand h (Int64.of_int block_tag_mask))
let%test "tag zero and unit" = tag_int 0L = 1L
let%test "tag one" = tag_int 1L = 3L
let%test "tag negative" = tag_int (-1L) = -1L
let%test "is_int on tagged" = is_int (tag_int 5L) && not (is_int 0L)

let%test "untag roundtrip" =
  List.for_all
    (fun n -> untag (tag_int n) = n)
    [ 0L; 1L; -1L; 42L; -42L; Int64.shift_left 1L 40; Int64.neg (Int64.shift_left 1L 40) ]
;;

let%test "blocks are not ints" = is_block 0L && not (is_block (tag_int 0L))

let%test "header roundtrip" =
  List.for_all
    (fun (size, tag) ->
       let h = header ~size ~tag in
       header_size h = size && header_tag h = tag)
    [ 0, tuple_tag; 1, array_tag; 3, closure_tag; 2, string_tag; 7, 255 ]
;;

let%test "header layout" = header ~size:3 ~tag:1 = Int64.logor (Int64.shift_left 3L 10) 1L

let%test "tag constants" =
  tuple_tag = 0
  && array_tag = 1
  && closure_tag = 2
  && forward_tag = 250
  && string_tag = 252
;;
