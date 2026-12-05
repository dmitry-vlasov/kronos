#!/bin/bash
# The GOLDEN MODEL: the same port sources (src/) built for Linux x86-64 with
# gcc, so a Kronos run can be compared with it line by line (-trace N prints
# the game state every N tics; -dump N writes frames).  Integer semantics match
# the Kronos build under pcc -q: 32-bit int with wrap-around (-fwrapv),
# arithmetic >>, truncating division, real unsigned compares.
#
#   ./hostbuild.sh && (cd wad && ../build-host/doom -timedemo demo1 -trace 35)
set -e
cd "$(dirname "$0")"
O=build-host; mkdir -p $O/inc
echo '#include "doomtype.h"' > $O/inc/values.h     # m_bbox.h includes <values.h>
gcc -std=gnu89 -O1 -g -fwrapv -fno-strict-aliasing -w -DNORMALUNIX -I$O/inc -Isrc \
    src/*.c -o $O/doom -lm
echo "built $O/doom"
