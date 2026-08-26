#!/bin/bash
# Parser/front-end equivalence gate: run two pcc binaries over every
# preprocessed (.i) source we have and demand byte-identical .a output
# (and identical diagnostics).  Used to prove the recursive-descent
# parser (dopcc/cparse.c) reproduces the yacc parser (dopcc/cgram.c)
# exactly, and later that ANSI extensions leave K&R code untouched.
#
#   tests/corpus_gate.sh <ref-pcc> <new-pcc> [outdir]
#
# The corpus = the .i files of the native toolchain (rt2/build), the C
# runtime (crts/build), the gate programs (tests/build), plus the
# pristine cutil/ utilities, test/, mmbuild/ and the K&R probes in
# tests/corpus/.  Exit status 0 = all identical.
set -u
cd "$(dirname "$0")/.."
ROOT=$(pwd)
REF=$(readlink -f "$1"); NEW=$(readlink -f "$2")
OUT=${3:-$ROOT/tests/gate_out}
INC=$ROOT/include
PR=$ROOT/../../excelsior/src/users/misc/pcc
mkdir -p "$OUT"

# --- collect .i files ---------------------------------------------------
CORPUS=()
for f in rt2/build/*.i crts/build/*.i tests/build/*.i mmbuild/mmverify.i ccx/chello.i; do
  [ -f "$f" ] && CORPUS+=("$f")
done
# pristine utilities: preprocess fresh (CR-stripped)
mkdir -p "$OUT/cutil"
for c in $PR/cutil/*.c; do
  b=$(basename $c .c)
  tr -d '\r' < $c > "$OUT/cutil/$b.c"
  ( cd "$OUT/cutil" && $ROOT/bin/cpp -Dkronos -DexcII -I$INC $b.c > $b.i 2> $b.cpperr ) && CORPUS+=("$OUT/cutil/$b.i")
done
mkdir -p "$OUT/misc"
for c in test/*.c tests/corpus/*.c; do
  [ -f "$c" ] || continue
  b=$(basename $c .c)
  ( cd "$OUT/misc" && $ROOT/bin/cpp -Dkronos -DexcII -I$INC $ROOT/$c > $b.i 2> $b.cpperr ) && CORPUS+=("$OUT/misc/$b.i")
done

# --- run both compilers -------------------------------------------------
pass=0; fail=0; failed=()
for i in "${CORPUS[@]}"; do
  n=$(basename "$i" .i)
  d=$(dirname "$i")
  ( cd "$d" && "$REF" $n.i > "$OUT/$n.ref.a" 2> "$OUT/$n.ref.err" )
  ( cd "$d" && "$NEW" $n.i > "$OUT/$n.new.a" 2> "$OUT/$n.new.err" )
  # block-scope statics whose names clash are decorated `name$N' by the ANSI
  # compiler (the K&R assembler silently merged them -- cmath.c's two p[]
  # coefficient tables!); compare modulo that decoration
  # ... and `&c' of a scalar declared char now clears the word's upper
  # bytes first (llw/li 255/and/slw) -- the 1988 compiler let the callee's
  # byte store leave garbage there.  Both are semantic fixes: compare
  # modulo them (norm.py drops the decoration and that 4-line sequence).
  if cmp -s <(python3 "$ROOT/tests/gate_norm.py" "$OUT/$n.ref.a") <(python3 "$ROOT/tests/gate_norm.py" "$OUT/$n.new.a") && cmp -s "$OUT/$n.ref.err" "$OUT/$n.new.err"; then
    pass=$((pass+1))
  else
    fail=$((fail+1)); failed+=("$i")
  fi
done
echo "corpus gate: $pass identical, $fail differ (of ${#CORPUS[@]})"
for f in "${failed[@]}"; do echo "  DIFF: $f"; done
[ $fail -eq 0 ]
