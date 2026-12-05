#!/bin/bash
# SD reader regression: the strict card (sd_model_strict = a card that uses the
# N_RC gap the spec gives it), the readers that failed on it, and the older SD
# benches. See src/sd_reader.vhdl's header for the story.
#
#   bash run_sd_checks.sh          everything (~3 min)
#   bash run_sd_checks.sh quick    strict-card checks only
#
# "MUTANT" lines are readers that MUST fail: the two historic ones, taken from
# git by commit hash, and the current one with one mechanism knocked out. A
# bench that still passes on a mutant is not testing that mechanism.
set -u
cd "$(dirname "$0")"
STD="--std=93 -fsynopsys -fexplicit -frelaxed"
TMP=$(mktemp -d /tmp/sdchk.XXXXXX); trap 'rm -rf "$TMP"' EXIT
RDR=../src/sd_reader.vhdl
PREFIX_COMMIT=5b778b1     # last reader without the inter-command gap
JULY_COMMIT=e07ed6b       # the reader that first met the 4 GB card
npass=0; nfail=0

# build <name> <reader.vhdl> <tb entity> <extra sources...>  -> $TMP/<name>
build() {
    local name=$1 rdr=$2 tb=$3; shift 3
    mkdir -p $TMP/$name
    if ! ghdl -a $STD --workdir=$TMP/$name $rdr "$@" $tb.vhdl 2>$TMP/$name/log ||
       ! ghdl -e $STD --workdir=$TMP/$name -o $TMP/$name/tb $tb 2>>$TMP/$name/log; then
        echo "BUILD FAILED: $name"; cat $TMP/$name/log; exit 1
    fi
}
# check <label> <want: pass|fail> <name> <tb> <stop> [generics...]
check() {
    local label=$1 want=$2 name=$3 tb=$4 stop=$5; shift 5
    local out got
    out=$(ghdl -r $STD --workdir=$TMP/$name $tb "$@" --stop-time=$stop 2>&1 |
          grep -v "metavalue\|NUMERIC_STD")
    if echo "$out" | grep -q '\*\*\* PASS' && ! echo "$out" | grep -q 'FAIL:\|assertion failure\|error)'; then
        got=pass; else got=fail; fi
    if [ $got = $want ]; then
        npass=$((npass+1))
        if [ $want = pass ]; then echo "  ok      $label"
        else echo "  ok      $label  [fails, as it must: $(echo "$out" | grep -o 'FAIL:.*' | head -1 | cut -c1-70)]"; fi
    else
        nfail=$((nfail+1)); echo "  WRONG   $label  (wanted $want, got $got)"
        echo "$out" | tail -5 | sed 's/^/            /'
    fi
}

echo "== the reader vs the strict card"
build new $RDR tb_sd_strict sd_model_strict.vhdl
check "SDHC card: init, 5 reads, 3 writes, N_RC respected"   pass new tb_sd_strict 900ms
check "SDSC card (byte addressing)"                          pass new tb_sd_strict 900ms -gSDHC=false
check "fastest legal response (N_CR = 1 byte)"               pass new tb_sd_strict 900ms -gNCR_BYTES=1
check "slowest legal response (N_CR = 8 bytes)"              pass new tb_sd_strict 900ms -gNCR_BYTES=8
check "card that wants 16 clocks, not 8"                     pass new tb_sd_strict 900ms -gNRC_BITS=16
check "card busy for 5 bytes after every select"             pass new tb_sd_strict 900ms -gSELECT_BUSY_BYTES=5
check "card ignores the first 3 CMD0s"                       pass new tb_sd_strict 900ms -gCMD0_DEAF=3
check "card busy for ever   -> clean error, no hang"         pass new tb_sd_strict 900ms -gEXPECT=2 -gSELECT_BUSY_BYTES=100000
check "card never answers   -> clean error, no hang"         pass new tb_sd_strict 900ms -gEXPECT=2 -gCMD0_DEAF=1000

echo "== the failure, reproduced (historic readers from git)"
git show $PREFIX_COMMIT:vm/vhdl/onechipbook_kronos/src/sd_reader.vhdl > $TMP/rdr_prefix.vhdl   # (an old commit: the path before the 2026-12-05 restructure)
git show $JULY_COMMIT:vm/vhdl/tang_nano_kronos/src/sd_reader.vhdl     > $TMP/rdr_july.vhdl
build prefix $TMP/rdr_prefix.vhdl tb_sd_strict sd_model_strict.vhdl
build july   $TMP/rdr_july.vhdl   tb_sd_strict_july sd_model_strict.vhdl
check "$PREFIX_COMMIT reader: CMD0 ok, CMD8 'illegal', CMD55 ok, error (board, July)" pass prefix tb_sd_strict 900ms -gEXPECT=1
check "$JULY_COMMIT reader: ACMD41 taken for CMD0, R1=01 for ever (board, July)"      pass july tb_sd_strict_july 900ms
check "control: $PREFIX_COMMIT reader is fine once the card forgives N_RC"            pass prefix tb_sd_strict 900ms -gNRC_BITS=0
check "MUTANT $PREFIX_COMMIT reader on the strict card"                               fail prefix tb_sd_strict 900ms

echo "== mutants of the current reader"
# no wait-for-ready: leave ST_SEL after one byte whatever the card says
sed 's/if rx_byte = x"FF" or init_ph = 0 then/if true then/' $RDR > $TMP/rdr_m1.vhdl
# no CMD0 retry: a silent or confused card is simply believed
sed -e 's/elsif init_ph = 0 and poll_cnt >= 15 then/elsif false then/' \
    -e 's/if init_ph = 0 and r1 \/= x"01" then/if false then/' $RDR > $TMP/rdr_m2.vhdl
# the gap itself gone: straight to ST_SEND, CS low, as before the fix
sed "s/cs_r <= '1'; state <= ST_DESEL;/cs_r <= '0'; state <= ST_SEND;/" $RDR > $TMP/rdr_m3.vhdl
for m in 1 2 3; do
    cmp -s $RDR $TMP/rdr_m$m.vhdl && { echo "mutant $m did not apply"; exit 1; }
    build m$m $TMP/rdr_m$m.vhdl tb_sd_strict sd_model_strict.vhdl
done
check "MUTANT no wait-for-ready, card busy after select"     fail m1 tb_sd_strict 900ms -gSELECT_BUSY_BYTES=5
check "MUTANT no CMD0 retry, card ignores the first CMD0s"   fail m2 tb_sd_strict 900ms -gCMD0_DEAF=3
check "MUTANT no inter-command gap"                          fail m3 tb_sd_strict 900ms

if [ "${1:-}" != quick ]; then
    echo "== older benches (forgiving card model, real disk controller)"
    for t in tb_sdwrite tb_gettime tb_mbr tb_io2; do
        build $t $RDR $t ../src/sd_disk_controller.vhdl sd_model_xd0.vhdl
    done
    check "io2 write, 3 sectors"                 pass tb_sdwrite tb_sdwrite 4000ms
    check "io2 write, card refuses CMD24"        pass tb_sdwrite tb_sdwrite 4000ms -gFAILMODE=true
    check "io2 write to unit 1"                  pass tb_sdwrite tb_sdwrite 4000ms -gDISKNO=1
    check "io2 write to a unit that is not there" pass tb_sdwrite tb_sdwrite 4000ms -gDISKNO=2
    check "gettime"                              pass tb_gettime tb_gettime 200ms
    # the 20K's soft clock: the CPU sets the controller's time of day (2026-11-24)
    build tb_soft_clock $RDR tb_soft_clock ../src/sd_disk_controller.vhdl sd_model_xd0.vhdl ../../tang20k/src/soft_clock.vhdl
    check "soft clock: a card's settable gettime"  pass tb_soft_clock tb_soft_clock 300ms
    check "MBR partition map"                    pass tb_mbr tb_mbr 4000ms
    # tb_io2 prints checksums instead of PASS: compare with xd0.dsk's (July 2026)
    out=$(ghdl -r $STD --workdir=$TMP/tb_io2 tb_io2 --stop-time=4000ms 2>&1 | grep DONE)
    if echo "$out" | grep -q "OP1s16 DONE nwords=1024 xor=123546922" &&
       echo "$out" | grep -q "OP2s336 DONE nwords=1024 xor=270347801"; then
        npass=$((npass+1)); echo "  ok      io2 read at the hardware SPI divider: both checksums match xd0.dsk"
    else
        nfail=$((nfail+1)); echo "  WRONG   io2 read checksums"; echo "$out" | sed 's/^/            /'
    fi
fi

echo
if [ $nfail = 0 ]; then echo "ALL $npass CHECKS OK"; else echo "$nfail WRONG, $npass ok"; exit 1; fi
