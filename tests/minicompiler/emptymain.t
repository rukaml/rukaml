
  $ export FLAGS='-L /usr/riscv64-linux-gnu -cpu max'

  $ echo -n "" > emptymain.c
  $ qemu-riscv64 $FLAGS ./compiler.exe -dc emptymain.c -o file.out --target rv64
  
  
  GC statistics
  Total allocations: 1102(words)
  Currently allocated: 1102(words)
  Current bank: 0
  GC statistics
  Total allocations: 1126(words)
  Currently allocated: 1126(words)
  Current bank: 0
