(* https://gist.github.com/jozefg/652f1d7407b7f0266ae9 *)
module Format = Stdlib.Format
open Frontend

let log_enabled = ref false
let set_logging b = log_enabled := b

let log fmt =
  if !log_enabled
  then Format.kasprintf (Format.printf "%s\n%!") fmt
  else Format.ifprintf Format.std_formatter fmt
;;

let failwiths fmt = Format.kasprintf failwith fmt

type error =
  [ `Binding_name_duplicates of string
  | `Only_varibles_on_the_left_of_letrec
  ]

let pp_error ppf : error -> _ = function
  | `Binding_name_duplicates name ->
    Format.fprintf ppf "Variable %s is bound several times in this matching" name
  | `Only_varibles_on_the_left_of_letrec ->
    Format.fprintf ppf "Only variables are allowed as left-hand side of `let rec'"
;;

module String_set = struct
  include Set.Make (String)

  let pp ppf set =
    let open Format in
    fprintf ppf "{set| ";
    iter (fprintf ppf "%s, ") set;
    fprintf ppf "|set}"
  ;;
end

module SS = String_set

let check_group_syntactically vbs : (unit, error) Result.t =
  let rec loop seen = function
    | [] -> Ok ()
    | (Parsetree.PVar name, _) :: rest ->
      if SS.mem name seen
      then Error (`Binding_name_duplicates name)
      else loop (SS.add name seen) rest
    | _ -> Error `Only_varibles_on_the_left_of_letrec
  in
  loop SS.empty vbs
;;

let simplify =
  let open Parsetree in
  let rec helper = function
    (* (fun x -> (fun a -> B) x) ~~> (fun a -> B) *)
    | ELam (PVar x, EApp ((ELam (_, _) as func), EVar y)) when x = y -> helper func
    | ELam (p, body) -> ELam (p, helper body)
    | (EVar _ as e) | (EConst _ as e) -> e
    | EIf (a, b, c) -> eite (helper a) (helper b) (helper c)
    | EArray l -> earray (List.map helper l)
    | EApp (l, r) -> eapp (helper l) [ helper r ]
    | ETuple (a, b, es) -> etuple (helper a) (helper b) (List.map helper es)
    | ELet (isrec, pat, rhs, wher) -> elet ~isrec pat (helper rhs) (helper wher)
    | EUnit -> EUnit
    | EConstruct (name, e) -> econstruct name (List.map helper e)
    | EMatch (e, ((p1, e1), pes)) ->
      ematch (helper e) (p1, helper e1) (List.map (fun (p, e) -> p, helper e) pes)
    | EFunction ((p1, e1), pes) ->
      efunction (p1, helper e1) (List.map (fun (p, e) -> p, helper e) pes)
  in
  helper
;;

let simplify_vb (pat, rhs) = pat, simplify rhs

let%expect_test " " =
  let _, p, e = Parsing.parse1_vb_exn "let ter loop = (fun n -> loop n 0) loop" in
  Format.printf "%a\n%!" (Pprint.pp_value_binding NonRecursive) (simplify_vb (p, e));
  [%expect {| let ter n = loop n 0 |}]
;;

let vars_from_pattern, vars_from_patterns =
  let open Parsetree in
  let rec helper acc = function
    | PAny | PUnit | PConst _ -> acc
    | PVar name -> SS.add name acc
    | PTuple (a, b, ps) ->
      ListLabels.fold_left ~f:helper ~init:(helper (helper acc a) b) ps
    | PConstruct (_, args) -> ListLabels.fold_left ~f:helper ~init:acc args
  in
  helper SS.empty, List.fold_left helper SS.empty
;;

let free_vars_of_expr =
  let open Parsetree in
  let rec helper acc = function
    | EUnit | EConst _ -> acc
    | EVar s -> String_set.add s acc
    | EIf (c, th, el) -> helper (helper (helper acc c) th) el
    | EApp (l, r) -> helper (helper acc l) r
    | EArray (h :: tl) -> List.fold_left helper (helper acc h) tl
    | EArray [] -> acc
    | ELet (_, pat, rhs, wher) ->
      String_set.diff (helper (helper acc rhs) wher) (vars_from_pattern pat)
    | ETuple (a, b, es) -> List.fold_left helper (helper (helper acc a) b) es
    | ELam (pat, rhs) -> SS.diff (helper acc rhs) (vars_from_pattern pat)
    | EConstruct (_, es) -> List.fold_left helper acc es
    | EMatch (expr, (pe1, pes)) ->
      let aux acc (p, e) = SS.diff (helper acc e) (vars_from_pattern p) in
      List.fold_left aux (helper acc expr) (pe1 :: pes)
    | EFunction (pe1, pes) ->
      let aux acc (p, e) = SS.diff (helper acc e) (vars_from_pattern p) in
      List.fold_left aux acc (pe1 :: pes)
  in
  helper String_set.empty
;;

let is_free_in x term = String_set.mem x (free_vars_of_expr term)
let rec next_name s ~old = if String_set.mem s old then next_name ("_" ^ s) ~old else s

let rec subst x ~by:v =
  let open Parsetree in
  let rec helper e =
    match e with
    | EVar y when String.equal y x -> v
    | EVar y -> evar y
    | EApp (l, r) -> eapp (helper l) [ helper r ]
    | EConst _ -> e
    | ETuple (a, b, es) -> etuple (helper a) (helper b) (List.map helper es)
    | EArray l -> earray (List.map helper l)
    | ELam (PVar y, b) when Stdlib.(y = x) -> elam (PVar y) b
    | ELam (PVar y, t) when is_free_in y v ->
      let frees = String_set.union (free_vars_of_expr v) (free_vars_of_expr t) in
      let w = next_name y ~old:frees in
      helper (elam (PVar w) (subst y ~by:(EVar w) t))
    | ELam (y, b) -> elam y (helper b)
    | EIf (a, b, c) -> EIf (helper a, helper b, helper c)
    | ELet (Recursive, PTuple _, _, _) ->
      failwith "Recursive tuples are not yet supported"
    | ELet ((NonRecursive as isrec), (PTuple _ as fpat), body, wher) ->
      let body = helper body in
      if SS.mem x (vars_from_pattern fpat)
      then elet ~isrec fpat body wher
      else elet ~isrec fpat body (helper wher)
    | ELet ((NonRecursive as isrec), (PVar fname as fpat), body, wher) ->
      let body = helper body in
      if fname = x
      then elet ~isrec fpat body wher
      else elet ~isrec fpat body (helper wher)
    | ELet ((Recursive as isrec), (PVar fname as fpat), body, wher) ->
      if fname = x
      then elet ~isrec fpat body wher
      else elet ~isrec fpat (helper body) (helper wher)
    | EUnit -> EUnit
    | EConstruct (name, arg) -> econstruct name (List.map helper arg)
    | EMatch (subject, (case, cases)) ->
      let aux (patt, expr) =
        if SS.mem x (vars_from_pattern patt) then patt, expr else patt, helper expr
      in
      ematch (helper subject) (aux case) (List.map aux cases)
    | EFunction (case, cases) ->
      let aux (patt, expr) =
        if SS.mem x (vars_from_pattern patt) then patt, expr else patt, helper expr
      in
      efunction (aux case) (List.map aux cases)
    | ELet (isrec, ((PUnit | PAny) as pat), rhs, wher) ->
      (* TODO : is it correct ? *)
      let rhs' = helper rhs in
      let wher' = helper wher in
      elet ~isrec pat rhs' wher'
    | ELet (_, PConstruct _, _, _) | ELet (_, PConst _, _, _) ->
      failwith "not implemented 7"
  in
  helper
;;

let without set ~other = String_set.diff set other

let%expect_test " " =
  let left = String_set.of_list [ "a"; "b"; "c" ] in
  let other = String_set.of_list [ "d"; "b"; "c" ] in
  let set = without ~other left in
  Format.printf "%a\n" String_set.pp set;
  [%expect {|{set| a, |set} |}]
;;

(** All variable names occurring in [expr], ignoring binders:
    a shadowed variable with a matching name still counts. *)
let used_var_names =
  let open Parsetree in
  let rec helper acc = function
    | EUnit | EConst _ -> acc
    | EVar s -> SS.add s acc
    | EIf (c, th, el) -> helper (helper (helper acc c) th) el
    | EApp (l, r) -> helper (helper acc l) r
    | EArray xs -> List.fold_left helper acc xs
    | ETuple (a, b, es) -> List.fold_left helper (helper (helper acc a) b) es
    | ELet (_, _, rhs, wher) -> helper (helper acc rhs) wher
    | ELam (_, body) -> helper acc body
    | EConstruct (_, es) -> List.fold_left helper acc es
    | EMatch (scrut, (first, rest)) ->
      let aux acc (_, e) = helper acc e in
      List.fold_left aux (helper acc scrut) (first :: rest)
  in
  fun expr -> helper SS.empty expr
;;

let gensym =
  let last = ref 0 in
  fun ?(prefix = "fresh") () ->
    incr last;
    Format.sprintf "%s_%d" prefix !last
;;

let standart_globals =
  [ "+"; "-"; "<"; "*"; "/" ]
  @ [ "&&"; "||" ]
  @ [ "="; "<>"; ">"; ">="; "<"; "<=" ]
  @ [ "print" ]
  @ [ "printf"; "fprintf"; "sprintf" ]
  @ [ "output_string" ]
  @ [ "stdin"; "stdout"; "open_in"; "open_out"; "close_in"; "close_out"; "end_of_input" ]
  @ [ "exit"; "sys_argv" ]
  @ [ "input_all"; "input_char" ]
  @ [ "field"; "block_nth"; "block_tag"; "block_size" ]
  @ [ "substring"; "string_nth"; "string_len"; "string_equal"; "string_of_char_list" ]
  @ [ "array_get"; "array_set"; "array_len"; "array_make" ]
  @ [ "char_code" ]
  @ [ "gc_compact"; "gc_stats" ]
  @ [ "closure_count" ]
  @ [ "trace_rukaml_val" ]
  |> String_set.of_list
;;

let elams = List.fold_right Parsetree.elam

(** Returns [Some names] when [expr] has non-empty closure. *)
let classify standart_globals patterns expr =
  let fvs = free_vars_of_expr expr in
  log "free vars inside `%a` are:\n%a\n%!" Pprint.pp_expr expr SS.pp fvs;
  let names_in_pats =
    List.fold_left (fun acc p -> SS.union acc (vars_from_pattern p)) SS.empty patterns
  in
  let vars = without fvs ~other:(SS.union names_in_pats standart_globals) in
  if SS.cardinal vars = 0 then None else Some vars
;;

let%test_module "classify" =
  (module struct
    let pp_classify ppf = function
      | None -> Format.fprintf ppf "None"
      | Some vars -> Format.fprintf ppf "Some %a" SS.pp vars
    ;;

    let%expect_test "only bound vars and standard globals" =
      let open Parsetree in
      (* x + 1, with x bound by the pattern and + a standard global *)
      let expr = EApp (EApp (EVar "+", EVar "x"), EConst (PConst_int 1)) in
      Format.printf "%a\n%!" pp_classify (classify standart_globals [ PVar "x" ] expr);
      [%expect {| None |}]
    ;;
  end)
;;

type rec_vb = Parsetree.rec_flag * Parsetree.value_binding

let helper_vb1 ?(standart_globals = standart_globals)
  :  Parsetree.rec_flag
  -> Parsetree.value_binding
  -> rec_vb * rec_vb list
  (* TODO: ideally we return target value binding and list of value bindings list,
  because nested function could be mutually-recursive.
  At the moment nested let rec is not parsed. *)
  =
  let open Parsetree in
  let is_abstraction = function
    | ELam _ -> true
    | EFunction _ -> true
    | _ -> false
  in
  (* TODO(Kakadu): don't know if monads are needed here *)
  let open Monads.Store in
  let save : rec_vb -> (rec_vb list, unit) t =
    fun x ->
    let* old = get in
    put (x :: old)
  in
  let rec rename_vars ~prefix (isrec, lhs, rhs, wher) =
    (* TODO: i'm not sure that it doesn't break anything *)
    let rename_many ~prefix (isrec, ps, rhs, wher) =
      Base.List.fold_right
        ~init:([], rhs, wher)
        ~f:(fun p (ps, rhs, wher) ->
          let p, rhs, wher = rename_vars ~prefix (isrec, p, rhs, wher) in
          p :: ps, rhs, wher)
        ps
    in
    match lhs with
    | PAny | PUnit | PConst _ -> lhs, rhs, wher
    | PVar name ->
      let fresh = gensym ~prefix () ^ "_" ^ name in
      let rename = subst name ~by:(EVar fresh) in
      let rhs = if isrec = Recursive then rename rhs else rhs in
      PVar fresh, rhs, rename wher
    | PTuple (p1, p2, ps) ->
      let p1, rhs, wher = rename_vars ~prefix (isrec, p1, rhs, wher) in
      let p2, rhs, wher = rename_vars ~prefix (isrec, p2, rhs, wher) in
      let ps, rhs, wher = rename_many ~prefix (isrec, ps, rhs, wher) in
      PTuple (p1, p2, ps), rhs, wher
    | PConstruct (constr, fields) ->
      let fields, rhs, wher = rename_many ~prefix (isrec, fields, rhs, wher) in
      PConstruct (constr, fields), rhs, wher
  in
  let rec helper globals : Parsetree.expr -> ((rec_flag * value_binding) list, expr) t =
    fun root_expr ->
    log "Calling helper on @[%a@] and @[%a@]" SS.pp globals Pprint.pp_expr root_expr;
    match root_expr with
    | (EVar _ | EUnit | EConst _) as e -> return e
    | EIf (e1, e2, e3) ->
      return eite <*> helper globals e1 <*> helper globals e2 <*> helper globals e3
    (* | EApp (ELam (PVar arg, (ELam (_, _) as body)), EVar y) when arg = y ->
       (* fusion with simplifier *)
       helper globals body *)
    | EApp (l, r) -> return eapp1 <*> helper globals l <*> helper globals r
    | EArray xs ->
      let* xs = helper_list globals xs in
      return (earray xs)
    | ETuple (e1, e2, es) ->
      let* e1 = helper globals e1 in
      let* e2 = helper globals e2 in
      let* es = helper_list globals es in
      return (etuple e1 e2 es)
    | EConstruct (name, es) ->
      let* es = helper_list globals es in
      return (econstruct name es)
    | ELet (isrec, (PVar name as pat), rhs, wher) when is_abstraction rhs ->
      log "ELet %a" Pprint.pp_expr root_expr;
      let args, rhs = Parsetree.group_lams rhs in
      let args_like =
        match isrec with
        | Recursive -> pat :: args
        | _ -> args
      in
      (match classify standart_globals args_like rhs with
       | None ->
         log "classify says None, pats = %a" (Format.pp_print_list Pprint.pp_pattern) args;
         let new_env = String_set.union (vars_from_pattern pat) globals in
         let* rhs = helper new_env rhs in
         let* body = helper new_env wher in
         (match args with
          | [] -> return (elet ~isrec pat (elams args rhs) body)
          | _ ->
            let rhs = elams args rhs in
            let pat, rhs, body =
              (* notice: fresh name is really required here *)
              rename_vars ~prefix:"__lifted_let" (isrec, pat, rhs, body)
            in
            let* () = save (isrec, (pat, rhs)) in
            return body)
        | Some extra ->
          log "classify says Some %a" String_set.pp extra;
          let* rhs = helper (String_set.union extra globals) rhs in
          let by, rhs =
            let new_args = String_set.to_seq extra |> List.of_seq in
            (* TODO(Kakadu): replace multiple arguments by flat closures somewhere here *)
            let by =
              List.fold_right (fun name acc -> eapp1 acc (evar name)) new_args (evar name)
            in
            let wrap rhs =
              List.fold_left (fun acc name -> elam (PVar name) acc) rhs new_args
            in
            match isrec with
            | Recursive ->
              let () =
                let open Pprint in
                log "Going to subst (inside a body) %a |~~> %a" pp_pattern pat pp_expr by
              in
              let rhs = subst name ~by rhs in
              let rhs = elams args rhs in
              by, wrap rhs
            | NonRecursive -> by, wrap (List.fold_right elam args_like rhs)
          in
         log "new rhs = %a" Pprint.pp_expr rhs;
         let () =
           let open Pprint in
           log "Going to subst (inside a wher) %a |~~> %a" pp_pattern pat pp_expr by
         in
         let wher = subst name ~by wher in
         log "next where = %a" Pprint.pp_expr wher;
         let* wher = helper (String_set.add name globals) wher in
         let prefix = "__lifted_let" in
         let pat, rhs, wher = rename_vars ~prefix (isrec, pat, rhs, wher) in
         let* () = save (isrec, (pat, rhs)) in
         return wher)
    | ELet (isrec, (PVar _name as pat), rhs, wher) ->
      assert (not (is_abstraction rhs));
      let new_env = String_set.union (vars_from_pattern pat) globals in
      let* rhs = helper new_env rhs in
      let* body = helper new_env wher in
      return (elet ~isrec pat rhs body)
    | ELet (Recursive, _, _, _) -> failwith "should not happen"
    | ELet (NonRecursive, ((PTuple _ | PConstruct (_, _ :: _)) as pat), rhs, wher) ->
      let new_env = String_set.union (vars_from_pattern pat) globals in
      let* rhs = helper new_env rhs in
      let* body = helper new_env wher in
      return (elet pat rhs body)
    | EMatch (scrut, (case, cases)) ->
      let conv_case (patt, expr) =
        let new_env = String_set.union globals (vars_from_pattern patt) in
        let* expr = helper new_env expr in
        return (patt, expr)
      in
      let f acc case =
        let* acc = acc in
        let* case = conv_case case in
        return (case :: acc)
      in
      let* scrut = helper globals scrut in
      let* case = conv_case case in
      let* cases = Base.List.fold ~f ~init:(return []) cases in
      return (ematch scrut case (List.rev cases))

    | ELam (_, _) ->
      log "Got ELam _: globals = %a" SS.pp globals;
      (match Parsetree.group_lams root_expr with
       | arg_pats, rhs ->
         (match classify standart_globals arg_pats rhs with
          | None ->
            (* TODO(Kakadu): Create a new lambda here too *)
            log "None : %d" __LINE__;
            let new_f =
              gensym
                ~prefix:
                  (* TODO: it is not the best way to provide fresh names *)
                  "__lifted_lam"
                ()
            in
            let* rhs = helper (SS.union (vars_from_patterns arg_pats) globals) rhs in
            let* () = save (NonRecursive, (PVar new_f, elams arg_pats rhs)) in
            return (EVar new_f)
          | Some extra ->
            log "Some %d, %a" __LINE__ SS.pp extra;
            let new_f =
              gensym
                ~prefix:
                  (* TODO: it is not the best way to provide fresh names *)
                  "__lifted_lam"
                ()
            in
            (* TODO: maybe call on e too? *)
            let es = SS.to_seq extra |> List.of_seq in
            let* rhs = helper (SS.union (vars_from_patterns arg_pats) globals) rhs in
            let new_rhs =
              List.fold_left (fun acc x -> elam (PVar x) acc) (elams arg_pats rhs) es
            in
            let* () = save (NonRecursive, (PVar new_f, new_rhs)) in
            let new_call = eapp (EVar new_f) (List.rev_map evar es) in
            return new_call)
         (* let* e = helper globals e in
            return (elam (PVar v) e) *)
         (* let subj = ELam (PVar v, e) in
            log "\tgot expr : %a" Pprint.pp_expr subj;
            log "\tglobals  : %a" String_set.pp globals;
            let fvs = free_vars_of_expr e in
            log "conv.helper. fvs of rhs = %a" String_set.pp fvs;
            let vars = without fvs ~other:(String_set.add v globals) in
            log "conv.helper. vars = %a" String_set.pp vars;
            let ans = String_set.fold (fun name acc -> ELam (PVar name, acc)) vars subj in
            let ans = String_set.fold (fun name acc -> EApp (acc, EVar name)) vars ans in
            log "conv.helper. ans = %a" Pprint.pp_expr ans;
            return ans *))

    | EFunction _ ->
      log "Got EFunction: globals = %a" SS.pp globals;
      (match classify standart_globals [] root_expr with
       | None ->
         let new_f = gensym ~prefix:"__lifted_lam" () in
         let conv_case (patt, expr) =
           let new_env = SS.union globals (vars_from_pattern patt) in
           let* expr = helper new_env expr in
           return (patt, expr)
         in
         let case, cases =
           match root_expr with
           | EFunction c -> c
           | _ -> assert false
         in
         let* case = conv_case case in
         let* cases =
           Base.List.fold
             ~f:(fun acc c ->
               let* acc = acc in
               let* c = conv_case c in
               return (c :: acc))
             ~init:(return [])
             cases
         in
         let converted = efunction case (List.rev cases) in
         let* () = save (NonRecursive, (PVar new_f, converted)) in
         return (EVar new_f)
       | Some extra ->
         let new_f = gensym ~prefix:"__lifted_lam" () in
         let es = SS.to_seq extra |> List.of_seq in
         let case, cases =
           match root_expr with
           | EFunction c -> c
           | _ -> assert false
         in
         let conv_case (patt, expr) =
           let new_env = SS.union (SS.union extra globals) (vars_from_pattern patt) in
           let* expr = helper new_env expr in
           return (patt, expr)
         in
         let* case = conv_case case in
         let* cases =
           Base.List.fold
             ~f:(fun acc c ->
               let* acc = acc in
               let* c = conv_case c in
               return (c :: acc))
             ~init:(return [])
             cases
         in
         let converted = efunction case (List.rev cases) in
         let new_rhs = List.fold_left (fun acc x -> elam (PVar x) acc) converted es in
         let* () = save (NonRecursive, (PVar new_f, new_rhs)) in
         let new_call = eapp (EVar new_f) (List.rev_map evar es) in
         return new_call)

    | ELet (isrec, ((PUnit | PAny | PConst _ | PConstruct (_, [])) as pat), rhs, wher) ->
      log "ELet with pattern %a" Pprint.pp_pattern pat;
      let* rhs = helper globals rhs in
      let* body = helper globals wher in
      return (elet ~isrec pat rhs body)
  and helper_list globals es =
    let* es =
      List.fold_left
        (fun acc e ->
           let* acc = acc in
           let* e = helper globals e in
           return (e :: acc))
        (return [])
        es
    in
    return (List.rev es)
  in
  let simplify_rec_vb (flg, x) = flg, simplify_vb x in
  fun flg vb ->
    match flg, vb with
    | is_rec, ((PVar v as pat), (EFunction _ as root)) ->
      log "%s %d, is_rec = %a, name = %S (EFunction)" __FUNCTION__ __LINE__ pp_rec_flag is_rec v;
      let enriched_globals = standart_globals |> String_set.add v in
      let conv_case (patt, expr) =
        let case_env = SS.union enriched_globals (vars_from_pattern patt) in
        let* expr = helper case_env expr in
        return (patt, expr)
      in
      let case, cases = match root with EFunction c -> c | _ -> assert false in
      let compute =
        let* case = conv_case case in
        let* cases =
          Base.List.fold
            ~f:(fun acc c ->
              let* acc = acc in
              let* c = conv_case c in
              return (c :: acc))
            ~init:(return [])
            cases
        in
        return (efunction case (List.rev cases))
      in
      let saved, converted = Monads.Store.run compute [] in
      (is_rec, (pat, converted)), saved
    | is_rec, ((PVar v as pat), root) ->
      log "%s %d, is_rec = %a, name = %S" __FUNCTION__ __LINE__ pp_rec_flag is_rec v;
      let args, rhs = group_lams root in
      let enriched_globals = standart_globals |> String_set.add v in
      let saved, last_rhs = Monads.Store.run (helper enriched_globals rhs) [] in
      (is_rec, (pat, elams args last_rhs)), saved
      (* |> List.map simplify_vb *)
    | is_rec, (((PTuple _ | PConstruct _) as pat), root) ->
      let saved, rhs =
        Monads.Store.run
          (helper (SS.union (vars_from_pattern pat) standart_globals) root)
          []
      in
      simplify_rec_vb (is_rec, (pat, rhs)), List.map simplify_rec_vb saved
    | is_rec, (((PUnit | PAny | PConst _) as pat), root) ->
      log "%s %d, is_rec = %a, discard pattern" __FUNCTION__ __LINE__ pp_rec_flag is_rec;
      let saved, rhs = Monads.Store.run (helper standart_globals root) [] in
      simplify_rec_vb (is_rec, (pat, rhs)), List.map simplify_rec_vb saved
;;

let value_binding ?(standart_globals = standart_globals) flg vb1 =
  let vb1, vbs = helper_vb1 ~standart_globals flg vb1 in
  List.rev vbs @ [ vb1 ]
;;

(** Split [candidates] into those that must stay in a recursive group
    together with [recursive], and those that can be emitted separately.

    Elements are opaque: [name_of] extracts a name from an element and
    [value_of] extracts the value whose used names [used_names] reports.

    A candidate stays iff it (transitively) uses a name from [recursive]
    or from another staying candidate. A self-reference alone does not
    keep a candidate in the group, and neither does using only a
    candidate that goes.

    Returns [(stay, go)], where [stay] is [recursive] in input order
    followed by the retained candidates in input order, and [go] holds
    the remaining candidates in input order.

    Raises [Invalid_argument] on duplicate names across both lists. *)
let partition_recursive ~recursive ~candidates ~name_of ~value_of ~used_names =
  let rec check_unique seen = function
    | [] -> ()
    | e :: rest ->
      let name = name_of e in
      if SS.mem name seen
      then invalid_arg ("partition_recursive: duplicate name " ^ name)
      else check_unique (SS.add name seen) rest
  in
  let seen = List.fold_left (fun acc e -> SS.add (name_of e) acc) SS.empty recursive in
  check_unique SS.empty recursive;
  check_unique seen candidates;
  let recursive_names = SS.of_list (List.map name_of recursive) in
  let used = List.map (fun e -> name_of e, used_names (value_of e)) candidates in
  let rec fixpoint stay_names =
    let newly =
      List.filter_map
        (fun (name, uses) ->
           if SS.mem name stay_names
           then None
           else if SS.is_empty (SS.inter uses (SS.union recursive_names stay_names))
           then None
           else Some name)
        used
    in
    match newly with
    | [] -> stay_names
    | _ -> fixpoint (SS.union stay_names (SS.of_list newly))
  in
  let stay_names = fixpoint SS.empty in
  let stay =
    recursive @ List.filter (fun e -> SS.mem (name_of e) stay_names) candidates
  in
  let go = List.filter (fun e -> not (SS.mem (name_of e) stay_names)) candidates in
  stay, go
;;

let%test_module "partition_recursive" =
  (module struct
    let pp_partition ppf (stay, go) =
      let pp_names ppf names = Format.fprintf ppf "[%s]" (String.concat "; " names) in
      Format.fprintf
        ppf
        "stay=%a go=%a"
        pp_names
        (List.map fst stay)
        pp_names
        (List.map fst go)
    ;;

    let%expect_test "direct use of a recursive name stays" =
      let stay, go =
        partition_recursive
          ~recursive:[ "f", [] ]
          ~candidates:[ "a", [ "f" ]; "b", [] ]
          ~name_of:fst
          ~value_of:snd
          ~used_names:String_set.of_list
      in
      Format.printf "%a\n%!" pp_partition (stay, go);
      [%expect {| stay=[f; a] go=[b] |}]
    ;;

    let%expect_test "chain through a staying candidate stays" =
      let stay, go =
        partition_recursive
          ~recursive:[ "f", [] ]
          ~candidates:[ "a", [ "f" ]; "b", [ "a" ] ]
          ~name_of:fst
          ~value_of:snd
          ~used_names:String_set.of_list
      in
      Format.printf "%a\n%!" pp_partition (stay, go);
      [%expect {| stay=[f; a; b] go=[] |}]
    ;;

    let%expect_test "use of only a going candidate goes" =
      let stay, go =
        partition_recursive
          ~recursive:[ "f", [] ]
          ~candidates:[ "a", []; "b", [ "a" ] ]
          ~name_of:fst
          ~value_of:snd
          ~used_names:String_set.of_list
      in
      Format.printf "%a\n%!" pp_partition (stay, go);
      [%expect {| stay=[f] go=[a; b] |}]
    ;;

    let%expect_test "self-reference alone goes" =
      let stay, go =
        partition_recursive
          ~recursive:[ "f", [] ]
          ~candidates:[ "a", [ "a" ] ]
          ~name_of:fst
          ~value_of:snd
          ~used_names:String_set.of_list
      in
      Format.printf "%a\n%!" pp_partition (stay, go);
      [%expect {| stay=[f] go=[a] |}]
    ;;

    let%expect_test "no uses goes" =
      let stay, go =
        partition_recursive
          ~recursive:[ "f", [] ]
          ~candidates:[ "a", [] ]
          ~name_of:fst
          ~value_of:snd
          ~used_names:String_set.of_list
      in
      Format.printf "%a\n%!" pp_partition (stay, go);
      [%expect {| stay=[f] go=[a] |}]
    ;;

    let%expect_test "cycle without a recursive link goes" =
      let stay, go =
        partition_recursive
          ~recursive:[ "f", [] ]
          ~candidates:[ "a", [ "b" ]; "b", [ "a" ] ]
          ~name_of:fst
          ~value_of:snd
          ~used_names:String_set.of_list
      in
      Format.printf "%a\n%!" pp_partition (stay, go);
      [%expect {| stay=[f] go=[a; b] |}]
    ;;

    let%expect_test "cycle with one recursive link stays" =
      let stay, go =
        partition_recursive
          ~recursive:[ "f", [] ]
          ~candidates:[ "a", [ "b" ]; "b", [ "f" ] ]
          ~name_of:fst
          ~value_of:snd
          ~used_names:String_set.of_list
      in
      Format.printf "%a\n%!" pp_partition (stay, go);
      [%expect {| stay=[f; a; b] go=[] |}]
    ;;

    let%expect_test "duplicate names raise" =
      try
        let _ =
          partition_recursive
            ~recursive:[ "f", [] ]
            ~candidates:[ "f", [] ]
            ~name_of:fst
            ~value_of:snd
            ~used_names:String_set.of_list
        in
        Format.printf "no exception\n"
      with
      | Invalid_argument msg ->
        Format.printf "Invalid_argument: %s\n" msg;
        [%expect {| Invalid_argument: partition_recursive: duplicate name f |}]
    ;;
  end)
;;

let value_bindings ?(standart_globals = standart_globals) flg vb1 vbs =
  let _ : Frontend.Parsetree.value_binding = vb1 in
  let all_vbs = vb1 :: vbs in
  match check_group_syntactically all_vbs with
  | Error _ as e -> e
  | Ok () ->
    if flg = Parsetree.Recursive
    then (
      let bad_names =
        List.fold_left
          (fun acc -> function
             | Parsetree.PVar name, _ -> SS.add name acc
             | _ -> acc)
          SS.empty
          all_vbs
      in
      (* let () = Format.printf "bad names: @[%a@]\n%!" SS.pp bad_names in *)
      (* Format.printf "All_vbs: @[%a@]\n" Pprint.value_bindings all_vbs; *)
      let globals = SS.union bad_names standart_globals in
      let rec_vbs, other_vbs =
        List.fold_left
          (fun (acc_vb, acc_other) vb ->
             let vb, vbs = helper_vb1 ~standart_globals:globals flg vb in
             vb :: acc_vb, vbs :: acc_other)
          ([], [])
          all_vbs
      in
      let all_lifted = List.concat other_vbs in
      (*  Compute the set of names that must stay in the recursive group.
          For example, nested function definition can call a function from this recursive group.
          This means, when this nested definition bubbles up, the size of recursive group increases.
          The same happens when nested function calls another nested function that calls something
          that belong to recursive group. *)
      let name_of = function
        | _, (Parsetree.PVar name, _) -> name
        | _ -> assert false
      in
      let value_of = function
        | _, (_, expr) -> expr
      in
      let recursive_vbs = List.rev rec_vbs in
      let stay, go =
        partition_recursive
          ~recursive:recursive_vbs
          ~candidates:all_lifted
          ~name_of
          ~value_of
          ~used_names:used_var_names
      in
      (* Preserve the previous emission order: retained lifted bindings
         (reversed) before the original group members. *)
      let rec_part, retained = Base.List.split_n stay (List.length recursive_vbs) in
      let rec_vbs = List.rev retained @ rec_part in
      let other_vbs = List.rev go in
      match check_group_syntactically (List.map snd rec_vbs) with
      | Error _ as e -> e
      | Ok () ->
        if Base.List.is_empty other_vbs
        then Ok [ Parsetree.pstr_value_of_vbs flg (List.map snd rec_vbs) ]
        else
          Ok
            (List.map (fun (flg, vb) -> Parsetree.Pstr_value (flg, vb, [])) other_vbs
             @ [ Parsetree.pstr_value_of_vbs flg (List.map snd rec_vbs) ]))
    (* failwiths "not implemented %s %d" __FUNCTION__ __LINE__ *)
    else failwiths "not implemented: non-recursive letrec.  %s %d" __FUNCTION__ __LINE__
;;

let mk_vb1 flg vb = Parsetree.Pstr_value (flg, vb, [])

let structure_item ?(standart_globals = standart_globals) = function
  | Parsetree.Pstr_value (flg, vb, []) ->
    let vb1, vb_other = helper_vb1 ~standart_globals flg vb in
    List.map (fun (flg, vb) -> mk_vb1 flg vb) (vb_other @ [ vb1 ])
    (* TODO: dynamic arrays *)
  | Parsetree.Pstr_value _ -> failwiths "not implemented %s %d" __FILE__ __LINE__
  | Parsetree.Pstr_type _ as td -> [ td ]
;;

let structure ?(standart_globals = standart_globals) stru =
  let rec loop glob ans = function
    | [] -> Ok ans
    | Parsetree.Pstr_value (flg, stru, []) :: rest ->
      let new_strus = value_binding ~standart_globals:glob flg stru in
      log "new strus length = %d" (List.length new_strus);
      let new_glob =
        ListLabels.fold_left ~init:glob new_strus ~f:(fun acc -> function
          | _, (Parsetree.PVar s, _) -> String_set.add s acc
          | _, (PTuple _, _) ->
            (* TODO(Kakadu): add other names too *)
            acc
          | _, (Parsetree.(PAny | PUnit), _) -> acc
          | _, vb ->
            Format.eprintf "@[%a@]\n%!" Parsetree.pp_value_binding vb;
            failwiths "not implemented %s %d" __FILE__ __LINE__)
      in
      loop
        new_glob
        (List.append ans (List.map (fun (_, vb) -> mk_vb1 flg vb) new_strus))
        rest
    | Parsetree.Pstr_value (flg, vb1, vbs) :: rest ->
      (match value_bindings ~standart_globals:glob flg vb1 vbs with
       | Error _ as e -> e
       | Ok new_strus ->
         let new_glob =
           ListLabels.fold_left ~init:glob new_strus ~f:(fun acc -> function
             | Parsetree.Pstr_value (_, (Parsetree.PVar s, _), []) -> String_set.add s acc
             | Parsetree.Pstr_value (_, (Parsetree.PVar s, _), _) -> String_set.add s acc
             | Parsetree.Pstr_value (_, _, _) -> acc
             | Parsetree.Pstr_type _ -> acc)
         in
         loop new_glob (List.append ans new_strus) rest)
    | (Parsetree.Pstr_type _ as td) :: rest -> loop glob (List.append ans [ td ]) rest
  in
  loop standart_globals [] stru
;;
