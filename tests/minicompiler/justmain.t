
  $ export FLAGS='-L /usr/riscv64-linux-gnu -cpu max'

  $ echo -n "void main(){}" > main.c
  $ qemu-riscv64 $FLAGS ./compiler.exe -dc main.c -o file.out --target rv64
  void main(){}
  
  GC statistics
  Total allocations: 1338(words)
  Currently allocated: 1338(words)
  Current bank: 0
  parsing failed: can not parse many program items (failed at ~2 line)
  GC statistics
  Total allocations: 1355(words)
  Currently allocated: 1355(words)
  Current bank: 0


