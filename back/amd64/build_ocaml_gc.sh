#!/usr/bin/env bash
#
# Compile the vendored OCaml 4.14.2 runtime (back/amd64/ocaml_gc/) into a
# single static archive. Used by the dune rule that produces ocaml_gc.a.
#
# Usage: build_ocaml_gc.sh <cc-command> <output-archive>
#
#   <cc-command>      the C compiler invocation (e.g. "gcc-13 -g -fPIC ..."),
#                     read from the project's cc_amd64 file.
#   <output-archive>  path of the .a to produce.
#
# The OCaml runtime sources expect a configured build: they need the
# machine/system macros and the caml/ include directory. Those are supplied
# here so the sources compile verbatim, outside OCaml's own build system.

set -euo pipefail

CC="$1"
OUT="$2"

# OCaml runtime configuration for a native amd64/linux build.
DEFINES="-DCAML_NAME_SPACE=caml -DTARGET_amd64 -DSYS_linux -DNATIVE_CODE"
INCLUDES="-I ocaml_gc"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# C sources.
for f in ocaml_gc/*.c; do
  b="$(basename "$f" .c)"
  # shellcheck disable=SC2086
  $CC -c $DEFINES $INCLUDES "$f" -o "$TMP/$b.o"
done

# Assembly source (GAS, C-preprocessed).
# shellcheck disable=SC2086
$CC -c -x assembler-with-cpp $DEFINES $INCLUDES ocaml_gc/amd64.S -o "$TMP/amd64.o"

ar rcs "$OUT" "$TMP"/*.o
