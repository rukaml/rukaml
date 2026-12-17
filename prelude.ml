(* Prelude: user-declared externals that used to be hardcoded builtins.
   Prepended to every program by the build/test harness (via --prelude). *)

external print : int -> unit = "rukaml_print_int"
external gc_compact : unit -> unit = "rukaml_gc_compact"
external gc_stats : unit -> unit = "rukaml_gc_stats"
