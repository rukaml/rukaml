  $ run () { ../../driver/driver.exe $1 --target cconv -o a.ml && cat a.ml; }

# Top-level recursive 'function' must stay in place (not be lifted),
# otherwise the binding body has no lambda and codegen misclassifies it.

  $ run << EOF
  > let rec f = function
  > | [] -> 0
  > | x :: xs -> 1 + f xs
  > let main = f [1;2;3]
  > EOF
  let rec f = (function
                 | [] -> 0
                 | x :: xs -> 1 + f xs)
  let main = f [ 1; 2; 3 ]

# Top-level non-recursive 'function' also stays in place.

  $ run << EOF
  > let f = function
  > | 1 -> "one"
  > | _ -> "other"
  > let main = f 1
  > EOF
  let f = (function
             | 1 -> "one"
             | _ -> "other")
  let main = f 1

# Nested 'function' (inside a function body) is still lifted.

  $ run << EOF
  > let main =
  >   let f = function
  >   | 1 -> 2
  >   | _ -> 0
  >   in
  >   f 1
  > EOF
  let __lifted_lam_1 = (function
                          | 1 -> 2
                          | _ -> 0)
  let main = let f = __lifted_lam_1 in f 1
