  $ run () { ../../driver/driver.exe $1 --target typedtree -o a.ml && cat a.ml; }

Duplicate names in a group are rejected
  $ run << EOF
  > let rec f n = if n = 0 then 0 else f (n - 1)
  > and f n = n
  > let main = f 3
  > EOF
  cconv error: Variable f is bound several times in this matching
  [1]

Non-variable left-hand sides in a group are rejected
  $ run << EOF
  > let rec (a, b) = (1, 2)
  > and c = a
  > let main = c
  > EOF
  cconv error: Only variables are allowed as left-hand side of `let rec'
  [1]
