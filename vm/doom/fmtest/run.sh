#!/bin/bash
# The music path off the board: i_sound.c's sequencer + DMX logic (fmtest) ->
# the queue model -> the FM model (render.py) -> a WAV to listen to.
#   ./run.sh [SONG [SECONDS [VOLUME]]]   (SONG: D_E1M1 ...; out: $OUT/SONG.wav)
set -e
cd "$(dirname "$0")"
SONG=${1:-D_E1M1}; SEC=${2:-10}; VOL=${3:-8}; OUT=${OUT:-work}
mkdir -p $OUT
python3 - ../wad/doom1.wad $OUT $SONG <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
n, o = struct.unpack('<ii', d[4:12])
for i in range(n):
    p, s, nm = struct.unpack('<ii8s', d[o + 16 * i:o + 16 * i + 16])
    nm = nm.rstrip(b'\0').decode()
    if nm in ('GENMIDI', sys.argv[3]):
        open('%s/%s.lmp' % (sys.argv[2], nm), 'wb').write(d[p:p + s])
PY
gcc -std=gnu99 -O2 -w -I../src -DNORMALUNIX -o $OUT/fmtest fmtest.c
$OUT/fmtest $OUT/GENMIDI.lmp $OUT/$SONG.lmp $SEC $VOL > $OUT/$SONG.txt
python3 render.py $OUT/$SONG.txt $OUT/$SONG.wav
