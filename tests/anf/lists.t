# Stdlib.List pattern matching are conveted into if-then-else trees

  $ run () { ../../driver/driver.exe $1 --target anf -o a.ml && cat a.ml; }

  $ run << EOF
  > let is_empty ls =
  >   match ls with
  >   | [] -> 0
  >   | _ -> 1
  > EOF
  let is_empty ls =
    (catch
    (catch
    (if (ls = 0)
    then 0
    else let tag2 = block_tag ls  in
         (if (tag2 = 1)
         then exit 2
         else match_failure 666 ))
    with (2) 1)
    with (1) match_failure 666 )

  $ run << EOF
  > let rec len ls =
  >   match ls with
  >   | [] -> 0
  >   | _ :: xs -> 1 + len xs
  > EOF
  let rec len ls =
    (catch
    (if (ls = 0)
    then 0
    else let tag6 = block_tag ls  in
         (if (tag6 = 1)
         then let field2 = block_nth ls 0 in
              let field3 = block_nth ls 1 in
              let temp4 = len field3  in
              (1 + temp4)
         else match_failure 666 ))
    with (1) match_failure 666 )


  $ run << EOF
  > let rec map f ls =
  >   match ls with
  >   | [] -> []
  >   | hd :: tl -> f hd :: map f tl
  > EOF
  let rec map f ls =
    (if (ls = 0)
    then Constr_0
    else let hd = block_nth ls 0 in
         let tl = block_nth ls 1 in
         let temp2 = f hd  in
         let temp4 = map f tl in
         (Constr_1 (temp2, temp4)))

  $ run << EOF
  > let rec fold f acc ls =
  >   match ls with
  >   | [] -> acc
  >   | hd :: tl -> fold f (f acc hd) tl
  > EOF
  let rec fold f acc ls =
    (if (ls = 0)
    then acc
    else let hd = block_nth ls 0 in
         let tl = block_nth ls 1 in
         let temp3 = f acc  in
         let temp4 = temp3 hd  in
         fold f temp4 tl)


  $ run << EOF
  > let rec equal item_eq a b =
  >   match (a, b) with
  >   | [], [] -> true
  >   | x :: xs, y :: ys ->
  >     if item_eq x y then equal item_eq xs ys else false
  >   | _ -> false
  > EOF
  let rec equal item_eq a b =
    let temp1 = (a, b) in
      (catch
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (if (field3 = 0)
      then (if (field4 = 0)
           then 1
           else let tag18 = block_tag field4  in
                (if (tag18 = 1)
                then exit 2
                else match_failure 666 ))
      else let tag21 = block_tag field3  in
           (if (tag21 = 1)
           then let field5 = block_nth field3 0 in
                let field6 = block_nth field3 1 in
                (if (field4 = 0)
                then exit 2
                else let tag15 = block_tag field4  in
                     (if (tag15 = 1)
                     then let field7 = block_nth field4 0 in
                          let field8 = block_nth field4 1 in
                          let temp9 = item_eq field5  in
                          let temp10 = temp9 field7  in
                          (if temp10
                          then equal item_eq field6 field8
                          else 0)
                     else match_failure 666 ))
           else match_failure 666 ))
      with (2) 0)
      with (1) match_failure 666 )


  $ run << EOF
  > let rec exists pred ls =
  >   match ls with
  >   | [] -> false
  >   | hd :: tl -> if pred hd then true else exists pred tl
  > EOF
  let rec exists pred ls =
    (if (ls = 0)
    then 0
    else let hd = block_nth ls 0 in
         let tl = block_nth ls 1 in
         let temp2 = pred hd  in
         (if temp2
         then 1
         else exists pred tl))

  $ run << EOF
  > let rec forall pred ls =
  >   match ls with
  >   | [] -> true
  >   | hd :: tl -> if pred hd then forall pred tl else false
  > EOF
  let rec forall pred ls =
    (if (ls = 0)
    then 1
    else let hd = block_nth ls 0 in
         let tl = block_nth ls 1 in
         let temp2 = pred hd  in
         (if temp2
         then forall pred tl
         else 0))


  $ run << EOF
  > let rec join xs ys =
  >   match (xs, ys) with
  >   | [], _ -> []
  >   | _, [] -> []
  >   | xhd :: xtl, yhd :: ytl ->
  >     (xhd, yhd) :: join xtl ytl
  > EOF
  let rec join xs ys =
    let temp1 = (xs, ys) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field3 = 0)
      then Constr_0
      else let tag17 = block_tag field3  in
           (if (tag17 = 1)
           then let field5 = block_nth field3 0 in
                let field6 = block_nth field3 1 in
                (if (field4 = 0)
                then exit 2
                else let tag13 = block_tag field4  in
                     (if (tag13 = 1)
                     then let field7 = block_nth field4 0 in
                          let field8 = block_nth field4 1 in
                          let temp9 = (field5, field7) in
                            let temp11 = join field6 field8 in
                            (Constr_1 (temp9, temp11))
                     else match_failure 666 ))
           else match_failure 666 ))
      with (2) (if (field4 = 0)
               then Constr_0
               else match_failure 666 ))
      with (1) match_failure 666 )


  $ run << EOF
  > let rev ls =
  >   let rec aux ls acc =
  >     match ls with
  >     | [] -> acc
  >     | hd :: tl -> aux tl (hd :: acc)
  >   in
  >   aux ls []
  > let cat xs ys =
  >   let rec aux xs ys =
  >     match (xs, ys) with
  >     | [], acc -> acc
  >     | hd :: tl, acc -> aux tl (hd :: acc)
  >    in
  >  aux (rev xs) ys  
  > EOF
  let rec __lifted_let_1_aux ls acc =
    (if (ls = 0)
    then acc
    else let hd = block_nth ls 0 in
         let tl = block_nth ls 1 in
         let temp3 = (Constr_1 (hd, acc)) in
         __lifted_let_1_aux tl temp3)
  let rev ls =
    let temp6 = Constr_0 in
    __lifted_let_1_aux ls temp6
  let rec __lifted_let_2_aux xs ys =
    let temp8 = (xs, ys) in
      (catch
      let field10 = block_nth temp8 0 in
      let field11 = block_nth temp8 1 in
      (if (field10 = 0)
      then field11
      else let tag17 = block_tag field10  in
           (if (tag17 = 1)
           then let field12 = block_nth field10 0 in
                let field13 = block_nth field10 1 in
                let temp15 = (Constr_1 (field12, field11)) in
                __lifted_let_2_aux field13 temp15
           else match_failure 666 ))
      with (1) match_failure 666 )
  let cat xs ys =
    let temp20 = rev xs  in
    __lifted_let_2_aux temp20 ys

  $ run << EOF
  > let rec take n ls =
  >   match ls with
  >   | [] -> []
  >   | x :: xs ->
  >     if n = 0 then [] else x :: take (n - 1) xs
  > EOF
  let rec take n ls =
    (if (ls = 0)
    then Constr_0
    else let x = block_nth ls 0 in
         let xs = block_nth ls 1 in
         (if (n = 0)
         then Constr_0
         else let temp4 = (n - 1) in
              let temp6 = take temp4 xs in
              (Constr_1 (x, temp6))))


