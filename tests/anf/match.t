# TMatch expressions are converted into if-then-else tree in ANF.ml

  $ run () { ../../driver/driver.exe $1 --target anf -o a.ml && cat a.ml; }

  $ run << EOF
  > let main =
  >   match (1, 2) with
  >   | (x, y) -> x + y
  > EOF
  let main =
    let temp1 = (1, 2) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (field3 + field4)

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | (n, true) -> n = 1
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 2)
      else exit 2)
      with (2) (if (field4 = 1)
               then (field3 = 1)
               else exit 1))
      with (1) match_failure 666 )

# exhausive
  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | x -> false
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 2)
      else exit 2)
      with (2) 0)

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | _ -> false
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 2)
      else exit 2)
      with (2) 0)

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | (x, y) -> false
  > EOF
  let main =
    let temp1 = (1, true) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 2)
      else exit 2)
      with (2) 0)
#

# non exhausive
  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | (x, false) -> false
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 2)
      else exit 2)
      with (2) (if (field4 = 0)
               then 0
               else exit 1))
      with (1) match_failure 666 )

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | (0, x) -> false
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 1)
      else (if (field3 = 0)
           then 0
           else exit 1))
      with (1) match_failure 666 )

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | (0, false) -> false
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 1)
      else (if (field3 = 0)
           then (if (field4 = 0)
                then 0
                else exit 1)
           else exit 1))
      with (1) match_failure 666 )
#

# assert that some cases are unreachable
  $ run << EOF
  > let main =
  >   match 1 with
  >   | 1 -> 1
  >   | 2 -> 2
  >   | _ -> 3
  >   | _ -> 4
  > EOF
  let main =
    let temp1 = 1 in
    (catch (if (temp1 = 1)
           then 1
           else (if (temp1 = 2)
                then 2
                else exit 2))
    with (2) 3)

  $ run << EOF
  > let main =
  >   match (1, 2) with
  >   | (1, 2) -> 1
  >   | (x, y) -> 2
  >   | (x, _) -> 3
  >   | (_, y) -> 4
  >   | (_, _) -> 5
  >   | _ -> 6
  > EOF
  let main =
    let temp1 = (1, 2) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field3 = 1)
      then (if (field4 = 2)
           then 1
           else exit 3)
      else exit 3)
      with (3) 2)
#

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> 0
  >   | (n, true) -> 1
  >   | (1, b) -> 2
  >   | (n, b) -> 3
  > EOF
  let main =
    let temp1 = (1, true) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (catch
      (catch
      (if (field3 = 1)
      then (if (field4 = 1)
           then 0
           else exit 2)
      else exit 2)
      with (2) (if (field4 = 1)
               then 1
               else exit 3))
      with (3) (if (field3 = 1)
               then 2
               else exit 4))
      with (4) 3)

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (n, true) -> 0
  >   | (1, b) -> 1
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch (if (field4 = 1)
             then 0
             else exit 2)
      with (2) (if (field3 = 1)
               then 1
               else exit 1))
      with (1) match_failure 666 )

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> 0
  >   | (n, true) -> 1
  >   | (1, b) -> 2
  > EOF
  let main =
    let temp1 = (1, true) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (catch
      (if (field3 = 1)
      then (if (field4 = 1)
           then 0
           else exit 2)
      else exit 2)
      with (2) (if (field4 = 1)
               then 1
               else exit 3))
      with (3) (if (field3 = 1)
               then 2
               else exit 1))
      with (1) match_failure 666 )

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> 0
  >   | (n, true) -> 1
  >   | (1, b) -> 2
  >   | (n, b) -> 3
  > EOF
  let main =
    let temp1 = (1, true) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (catch
      (catch
      (if (field3 = 1)
      then (if (field4 = 1)
           then 0
           else exit 2)
      else exit 2)
      with (2) (if (field4 = 1)
               then 1
               else exit 3))
      with (3) (if (field3 = 1)
               then 2
               else exit 4))
      with (4) 3)

  $ run << EOF
  > let main =
  >   match (1, true) with
  >   | (1, true) -> true
  >   | (n1, true) -> n1 = 1
  >   | (n2, b) -> if b then n2 = 1 else false
  > EOF
  let main =
    let temp1 = (1, true) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field3 = 1)
      then (if (field4 = 1)
           then 1
           else exit 2)
      else exit 2)
      with (2)
      (catch (if (field4 = 1)
             then (field3 = 1)
             else exit 3)
      with (3) (if field4
               then (field3 = 1)
               else 0)))


  $ run << EOF
  > let main =
  >   match (1 :: [ 2 ]) with
  >   | [] -> 0
  >   | _ :: _ -> 1
  > EOF
  let main =
    let temp1 = Constr_0 in
    let temp2 = (Constr_1 (2, temp1)) in
    let temp3 = (Constr_1 (1, temp2)) in
    (if (temp3 = 0)
    then 0
    else let tag7 = block_tag temp3  in
         (if (tag7 = 1)
         then let field5 = block_nth temp3 0 in
              let field6 = block_nth temp3 1 in
              1
         else match_failure 666 ))

  $ run << EOF
  > let main =
  >   match (true, false) with
  >   | (true, false) -> 0
  >   | (true, true) -> 1
  >   | (false, true) -> 2
  > EOF
  let main =
    let temp1 = (true, false) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (if (field3 = 1)
      then (if (field4 = 0)
           then 0
           else (if (field4 = 1)
                then 1
                else exit 1))
      else (if (field3 = 0)
           then (if (field4 = 1)
                then 2
                else exit 1)
           else exit 1))
      with (1) match_failure 666 )

  $ run << EOF
  > let main =
  >   match (true, false) with
  >   | (x, false) -> 1
  >   | (true, x) -> 2
  >   | x -> 3
  > EOF
  let main =
    let temp1 = (true, false) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch (if (field4 = 0)
             then 1
             else exit 3)
      with (3) (if (field3 = 1)
               then 2
               else exit 2))
      with (2) 3)


  $ run << EOF
  > let main =
  >   match (true, false) with
  >   | (x, false) -> 1
  >   | (x, x) -> 2
  >   | _ -> 3
  > EOF
  let main =
    let temp1 = (true, false) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch (if (field4 = 0)
             then 1
             else exit 3)
      with (3) 2)


  $ run << EOF
  > let main =
  >   match (true, false) with
  >   | (x, false) -> 1
  >   | (false, x) -> 2
  >   | (true, x) -> 3
  >   | _ -> 4
  > EOF
  let main =
    let temp1 = (true, false) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch (if (field4 = 0)
             then 1
             else exit 3)
      with (3)
      (if (field3 = 0)
      then 2
      else (if (field3 = 1)
           then 3
           else exit 2)))
      with (2) 4)

  $ run << EOF
  > let main =
  >   match [ true; false ] with
  >   | [] -> 0
  >   | _ -> 1
  > EOF
  let main =
    let temp1 = Constr_0 in
    let temp2 = (Constr_1 (false, temp1)) in
    let temp3 = (Constr_1 (true, temp2)) in
    (catch
    (if (temp3 = 0)
    then 0
    else let tag5 = block_tag temp3  in
         (if (tag5 = 1)
         then exit 2
         else match_failure 666 ))
    with (2) 1)


  $ run << EOF
  > let main =
  >   match [ true; false ] with
  >   | [] -> 0
  >   | [ x ] -> 1
  >   | _ -> 2
  > EOF
  let main =
    let temp1 = Constr_0 in
    let temp2 = (Constr_1 (false, temp1)) in
    let temp3 = (Constr_1 (true, temp2)) in
    (catch
    (if (temp3 = 0)
    then 0
    else let tag10 = block_tag temp3  in
         (if (tag10 = 1)
         then let field5 = block_nth temp3 0 in
              let field6 = block_nth temp3 1 in
              (if (field6 = 0)
              then 1
              else let tag7 = block_tag field6  in
                   (if (tag7 = 1)
                   then exit 2
                   else match_failure 666 ))
         else match_failure 666 ))
    with (2) 2)



  $ run << EOF
  > let is_empty =
  >   match [ 1 ] with
  >   | [] -> true
  >   | _ -> false
  > EOF
  let is_empty =
    let temp1 = Constr_0 in
    let temp2 = (Constr_1 (1, temp1)) in
    (catch
    (if (temp2 = 0)
    then 1
    else let tag4 = block_tag temp2  in
         (if (tag4 = 1)
         then exit 2
         else match_failure 666 ))
    with (2) 0)

  $ run << EOF
  > let main =
  >   match 1 with
  >   | 1 -> 1
  >   | 2 -> 2
  > EOF
  let main =
    let temp1 = 1 in
    (catch (if (temp1 = 1)
           then 1
           else (if (temp1 = 2)
                then 2
                else exit 1))
    with (1) match_failure 666 )


  $ run << EOF
  > let main =
  >   match 1 with
  >   | 1 -> 1
  >   | 2 -> 2
  >   | _ -> 3
  > EOF
  let main =
    let temp1 = 1 in
    (catch (if (temp1 = 1)
           then 1
           else (if (temp1 = 2)
                then 2
                else exit 2))
    with (2) 3)


  $ run << EOF
  > let main =
  >   match (3, 4) with
  >   | 1, 2 -> 5
  >   | 1, y -> 6
  > EOF
  let main =
    let temp1 = (3, 4) in
      (catch
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (if (field3 = 1)
      then (catch (if (field4 = 2)
                  then 5
                  else exit 2)
           with (2) 6)
      else exit 1)
      with (1) match_failure 666 )


  $ run << EOF
  > type t =
  >   | A
  >   | B
  >   | C of int
  >   | D of int
  > 
  > let f x =
  >   match x with
  >   | C n -> n + 2
  >   | A -> 0
  >   | D n -> n + 3
  >   | B -> 1
  > EOF
  let f x =
    (if (x = 0)
    then 0
    else (if (x = 1)
         then 1
         else let tag6 = block_tag x  in
              (if (tag6 = 2)
              then let field4 = block_nth x 0 in
                   (field4 + 2)
              else (if (tag6 = 3)
                   then let field2 = block_nth x 0 in
                        (field2 + 3)
                   else match_failure 666 ))))


  $ run << EOF
  > type t = 
  >   | A
  >   | B of int
  >   | C
  > 
  > let f x =
  >   match x with
  >   | B n -> n
  > EOF
  let f x =
    (catch
    (if (x = 0)
    then exit 1
    else (if (x = 2)
         then exit 1
         else let tag3 = block_tag x  in
              (if (tag3 = 1)
              then let field2 = block_nth x 0 in
                   field2
              else match_failure 666 )))
    with (1) match_failure 666 )

  $ run << EOF
  > type t = 
  >   | A
  >   | B of int
  > 
  > let f x =
  >   match x with
  >   | A -> 1
  >   | _ -> 2
  >   | B n -> n
  > EOF
  let f x =
    (catch
    (if (x = 0)
    then 1
    else let tag2 = block_tag x  in
         (if (tag2 = 1)
         then exit 2
         else match_failure 666 ))
    with (2) 2)


  $ run << EOF
  > type t =
  >   | A of int
  >   | B
  > 
  > let f x =
  >   match x with
  >   | A 0 -> 1
  >   | A _ -> 2
  >   | A 1 -> 3
  >   | B -> 4
  > EOF
  let f x =
    (if (x = 1)
    then 4
    else let tag5 = block_tag x  in
         (if (tag5 = 0)
         then let field2 = block_nth x 0 in
              (catch (if (field2 = 0)
                     then 1
                     else exit 2)
              with (2) 2)
         else match_failure 666 ))


  $ run << EOF
  > type t =
  >   | A of int
  >   | B
  > 
  > let f x =
  >   match x with
  >   | A 0 -> 1
  >   | A 1 -> 2
  >   | A n -> n + 3
  >   | B -> 4
  > EOF
  let f x =
    (if (x = 1)
    then 4
    else let tag7 = block_tag x  in
         (if (tag7 = 0)
         then let field2 = block_nth x 0 in
              (catch
              (if (field2 = 0)
              then 1
              else (if (field2 = 1)
                   then 2
                   else exit 2))
              with (2) (field2 + 3))
         else match_failure 666 ))


  $ run << EOF
  > type t1 =
  >   | A
  >   | B
  > 
  > type t2 =
  >   | C
  >   | D
  > 
  > let f x y =
  >   match (x, y) with
  >   | (_, C) -> 1
  >   | (A, C) -> 2
  >   | (_, D) -> 3
  let f x y =
    let temp1 = (x, y) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field4 = 0)
      then 1
      else (if (field4 = 1)
           then exit 3
           else match_failure 666 ))
      with (3) 3)


  $ run << EOF
  > type t1 = 
  >   | A
  >   | B
  > 
  > type t2 = 
  >   | X of int
  >   | Y of int
  > 
  > let f x y =
  >   match (x, y) with
  >   | (A, X _) -> 1
  >   | (B, Y _) -> 2
  >   | (_, X _) -> 3
  >   | (A, Y _) -> 4
  let f x y =
    let temp1 = (x, y) in
      let field3 = block_nth temp1 0 in
      let field4 = block_nth temp1 1 in
      (catch
      (if (field3 = 1)
      then let tag11 = block_tag field4  in
           (if (tag11 = 1)
           then let field10 = block_nth field4 0 in
                2
           else (if (tag11 = 0)
                then exit 2
                else match_failure 666 ))
      else (if (field3 = 0)
           then let tag7 = block_tag field4  in
                (if (tag7 = 0)
                then let field6 = block_nth field4 0 in
                     1
                else (if (tag7 = 1)
                     then let field5 = block_nth field4 0 in
                          4
                     else match_failure 666 ))
           else match_failure 666 ))
      with (2) let field17 = block_nth field4 0 in
               3)
