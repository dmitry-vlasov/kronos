#!/bin/bash
# Build the durable gate suite + dry3 + kmm as host-cross .cod (DEFAULT ABI,
# full aopt pipeline).  Results land in tests/build/.
#
#   wptest and dry3 build with AOPT_WHOLEPROG=1 (R11 -- single programs);
#   everything else with default aopt flags.  NEVER wholeprog for libraries.
#
# These link against crts/build (the K&R clib), so they use the .knr tool set
# -- see the note in crts/build_host.sh.  Built with the promoted ANSI tools
# they get 32-byte name fields and every one of them dies at load.
set -e
cd "$(dirname "$0")"
B=$(readlink -f ../bin)
INC=$(readlink -f ../include)
mkdir -p build
cp -f ../crts/build/clib.lib build/

cc_one() {   # cc_one <name> <src> [wholeprog] [heapKB]
  local n=$1 src=$2 wp=$3 hk=$4
  local hopt=""
  [ -n "$hk" ] && hopt="-h $hk"
  $B/cpp.knr -Dkronos -DexcII -I$INC $src > build/$n.i 2> build/$n.cpperr
  $B/pcc.knr build/$n.i > build/$n.a 2> build/$n.pccerr
  if grep -qiE "error" build/$n.pccerr; then
    echo "PCC ERROR in $n:"; head -3 build/$n.pccerr; exit 1
  fi
  if [ -n "$wp" ]; then
    AOPT_WHOLEPROG=1 python3 $B/aopt.py < build/$n.a > build/$n.at
  else
    python3 $B/aopt.py < build/$n.a > build/$n.at
  fi
  mv build/$n.at build/$n.a
  $B/asm.knr build/$n.a $hopt -o build/$n.o 2> build/$n.asmerr
  if grep -qiE "error" build/$n.asmerr; then
    echo "ASM ERROR in $n:"; head -3 build/$n.asmerr; exit 1
  fi
  ( cd build && $B/clink.knr $n.o > /dev/null 2>&1 )
  [ -f build/$n.cod ] || { echo "LINK FAILED: $n"; exit 1; }
  echo "  $n.cod $(stat -c%s build/$n.cod)"
}

for t in strtest btest fltest umtest qtest littest fptest amtest; do
  cc_one $t $t.c
done
cc_one wptest wptest.c WP
cc_one dry3 ../../../tools/uart/dry_ext.c.example WP
# kmm = the OPTIMIZED slurp verifier, mmbuild/kmm.c (NOT mmbuild/mmverify.c,
# the older streaming one), with a 24MB heap: it holds the whole .mm file in
# the C heap (board only -- the 7.5MB VM can't run this build)
cc_one kmm ../../../apps/metamath/kmm.c "" 24000
echo "done: $(ls build/*.cod | wc -l) programs in tests/build/"
