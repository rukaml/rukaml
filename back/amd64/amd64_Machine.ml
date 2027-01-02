type reg =
  | ROffset of reg * int
  | Temp_reg of int
  | RU of string

let pp_num ppf n =
  let open Format in
  if n > 0 then fprintf ppf "+%d" n else fprintf ppf "%d" n
;;

let rec pp_reg ppf =
  let open Format in
  function
  | RU s -> fprintf ppf "%s" s
  | Temp_reg n -> fprintf ppf "t%d" n
  | ROffset (r, 0) -> fprintf ppf "[%a]" pp_reg r
  | ROffset (r, n) -> fprintf ppf "[%a%a]" pp_reg r pp_num n
;;

let amount_args_in_regs = 5 (* first 5 args in registers and other on heap *)
let amount_args_to_save = amount_args_in_regs + 1
let is_arg_in_reg index = index < amount_args_to_save

(** System-V ABI, arguments passing registers *)
(*
   Arguments:     rdi, rsi, rdx, rcx, r8, r9 (then stack)
   Return:        rax (and rdx for 128-bit)
   Caller-saved:  rax, rcx, rdx, rsi, rdi, r8-r11
   Callee-saved:  rbx, rbp, r12-r15
   Stack:         16-byte aligned before call
*)

(** used to pass 1st argument to functions *)
let rdi = RU "rdi"

(** used to pass 2nd argument to functions *)
let rsi = RU "rsi"

(** used to pass 3rd argument to functions / 2nd return register *)
let rdx = RU "rdx"

(** used to pass 4th argument to functions *)
let rcx = RU "rcx"

(** used to pass 5th argument to functions *)
let r8 = RU "r8"

(** used to pass 6th argument to functions *)
let r9 = RU "r9"

(** 1st return register *)
let rax = RU "rax"

let rsp = RU "rsp"
let rbp = RU "rbp"
let al = RU "al"
let r11 = RU "r11"
let r11b = RU "r11b"
let r12 = RU "r12"
let r13 = RU "r13"
let r14 = RU "r14"
let regs_to_save = [ rdi; rsi; rdx; rcx; r8 ]

let get_regs_to_save argc =
  List.take argc regs_to_save @ if argc > amount_args_in_regs then [ r9 ] else []
;;

(** An operand of an instruction, already resolved to a register, a memory
    location, an immediate, or a [rel] label. Resolution (locals, toplevel
    names) happens at [emit] time, while the corresponding state is still
    available; [flush_queue] only prints. *)
type operand =
  | Reg of reg
  | Imm of int
  | Words of int (** [8*n] / [-8*n], for word-count stack adjustments *)
  | Rel of string
  | Addr of string (** bare label: [mov rdi, foo] loads the address of [foo] *)

let pp_operand ppf =
  let open Format in
  function
  | Reg r -> fprintf ppf "%a" pp_reg r
  | Imm n -> fprintf ppf "%d" n
  | Words n when n >= 0 -> fprintf ppf "8*%d" n
  | Words n -> fprintf ppf "-8*%d" (-n)
  | Rel s -> fprintf ppf "[rel %s]" s
  | Addr s -> fprintf ppf "%s" s
;;

type instr =
  | Mov of operand * operand
  | MovQ of operand * operand (** [mov qword dst, src] *)
  | Add of operand * operand
  | Sub of operand * operand
  | Imul of operand * operand
  | Inc of operand
  | Dec of operand
  | And_ of operand * operand
  | Or_ of operand * operand
  | Cmp of operand * operand
  | Setcc of string * operand (** [setl|setg|setle|setge dst] *)
  | Push of operand
  | Pop of operand
  | Call of string
  | Jmp of string
  | Je of string
  | Jne of string
  | Syscall
  | Ret
  | Lea of operand * operand
  | Label of string
  | Comment of string

let pp_instr ppf =
  let open Format in
  function
  | Mov (dst, src) -> fprintf ppf "mov %a, %a" pp_operand dst pp_operand src
  | MovQ (dst, src) -> fprintf ppf "mov qword %a, %a" pp_operand dst pp_operand src
  | Add (dst, src) -> fprintf ppf "add %a, %a" pp_operand dst pp_operand src
  | Sub (dst, src) -> fprintf ppf "sub %a, %a" pp_operand dst pp_operand src
  | Imul (dst, src) -> fprintf ppf "imul %a, %a" pp_operand dst pp_operand src
  | Inc dst -> fprintf ppf "inc %a" pp_operand dst
  | Dec dst -> fprintf ppf "dec %a" pp_operand dst
  | And_ (dst, src) -> fprintf ppf "and %a, %a" pp_operand dst pp_operand src
  | Or_ (dst, src) -> fprintf ppf "or %a, %a" pp_operand dst pp_operand src
  | Cmp (dst, src) -> fprintf ppf "cmp %a, %a" pp_operand dst pp_operand src
  | Setcc (cc, dst) -> fprintf ppf "set%s %a" cc pp_operand dst
  | Push src -> fprintf ppf "push %a" pp_operand src
  | Pop dst -> fprintf ppf "pop %a" pp_operand dst
  | Call f -> fprintf ppf "call %s" f
  | Jmp f -> fprintf ppf "jmp %s" f
  | Je f -> fprintf ppf "je %s" f
  | Jne f -> fprintf ppf "jne %s" f
  | Syscall -> fprintf ppf "syscall"
  | Ret -> fprintf ppf "ret"
  | Lea (dst, src) -> fprintf ppf "lea %a, %a" pp_operand dst pp_operand src
  | Label s -> fprintf ppf "%s:" s
  | Comment s -> fprintf ppf "; %s" s
;;

let mov k dst src = k (Mov (dst, src))
let movq k dst src = k (MovQ (dst, src))
let add k dst src = k (Add (dst, src))
let sub k dst src = k (Sub (dst, src))
let imul k dst src = k (Imul (dst, src))
let inc k dst = k (Inc dst)
let dec k dst = k (Dec dst)
let and_ k dst src = k (And_ (dst, src))
let or_ k dst src = k (Or_ (dst, src))
let cmp k dst src = k (Cmp (dst, src))
let setcc k cc dst = k (Setcc (cc, dst))
let push k src = k (Push src)
let pop k dst = k (Pop dst)
let call k f = k (Call f)
let jmp k f = k (Jmp f)
let je k f = k (Je f)
let jne k f = k (Jne f)
let syscall k = k Syscall
let ret k = k Ret
let lea k dst src = k (Lea (dst, src))
let label k s = k (Label s)
let comment k s = k (Comment s)

(** Emission and storage. Instructions are queued and printed by
    [flush_queue]; callers must flush before printing any assembler
    directive ([section], [GLOBAL], [.bss] data, ...) directly, so that
    queued instructions keep their order relative to directives.
    [~col] aligns the [;] of a trailing comment at the given column
    (counted from the start of the line, including the two-space indent). *)
let code : (instr * string * int option) Queue.t = Queue.create ()

let rec flush_queue ppf =
  if Queue.is_empty code
  then ()
  else
    let open Format in
    let i, comm, col = Queue.pop code in
    (match i with
     | Comment "" -> ()
     | Label _ ->
       fprintf ppf "%a" pp_instr i;
       if comm <> "" then fprintf ppf " ; %s" comm;
       fprintf ppf "\n"
     | _ ->
       let text = Format.asprintf "%a" pp_instr i in
       fprintf ppf "  %s" text;
       if comm <> ""
       then (
         match col with
         | Some col when col > 2 + String.length text ->
           fprintf ppf "%s; %s" (String.make (col - (2 + String.length text)) ' ') comm
         | _ -> fprintf ppf " ; %s" comm);
       fprintf ppf "\n");
    flush_queue ppf
;;

let emit ?(comm = "") ?col instr = instr (fun i -> Queue.add (i, comm, col) code)

let%expect_test "pp_instr" =
  let show i = Format.printf "%a\n" pp_instr i in
  show (Mov (Reg rdi, Imm 42));
  show (MovQ (Reg (ROffset (rsp, 0)), Reg rax));
  show (Mov (Reg rax, Rel "main"));
  show (Add (Reg rsp, Imm (-16)));
  show (Sub (Reg rsp, Words 3));
  show (Add (Reg rsp, Words (-2)));
  show (Setcc ("le", Reg r11b));
  show (Call "rukaml_alloc_block");
  show (Label "lab_3");
  [%expect
    {|
    mov rdi, 42
    mov qword [rsp], rax
    mov rax, [rel main]
    add rsp, -16
    sub rsp, 8*3
    add rsp, -8*2
    setle r11b
    call rukaml_alloc_block
    lab_3: |}]
;;
