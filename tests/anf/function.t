  $ run () { ../../driver/driver.exe $1 --target anf -o a.ml && cat a.ml; }

# 'function' is lowered to a lambda with a fresh parameter name (fn1)
# and an if-then-else chain.

  $ run << EOF
  > let f = function
  > | 1 -> "one"
  > | _ -> "other"
  > let main = f 1
  > EOF
  let f fn1 =
    (if (fn1 = 1)
    then "one"
    else "other")
  let main =
    f 1 

# Deconstructing a list pattern introduces fresh temporaries
# (temp8 for block_tag, temp6/temp7 for block_nth, temp3 for the call).

  $ run << EOF
  > let rec f = function
  > | [] -> 0
  > | x :: xs -> 1 + f xs
  > let main = f [1;2;3]
  > EOF
  let rec f fn1 =
    (if (fn1 = 0)
    then 0
    else let temp8 = block_tag fn1  in
         (if (temp8 = 1)
         then let temp6 = block_nth fn1 0 in
              let temp7 = block_nth fn1 1 in
              let temp3 = f temp7  in
              (1 + temp3)
         else match_failure 666 ))
  let main =
    let temp11 = Constr_0 in
    let temp12 = (Constr_1 (3, temp11)) in
    let temp13 = (Constr_1 (2, temp12)) in
    let temp14 = (Constr_1 (1, temp13)) in
    f temp14 
