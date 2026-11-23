#!/bin/bash
# Bus model checks (doc/BUS.md):   bash sim/run_kbus.sh      (WAVE=1 also writes a .ghw, ~7 min in all)
#   1. the scenario suite on ideal, moderate and near-limit wires   -> must PASS
#   2. wires beyond the limit, and a rogue driver on the data lines -> must FAIL
#   3. mutants: the RTL broken on purpose, one rule at a time       -> must FAIL
# 2 and 3 are what make 1 worth believing: a bench that cannot fail proves nothing.
set -u
cd "$(dirname "$0")"
STD="--std=93"
OUT=${KBUS_WORK:-work_kbus}
rm -rf "$OUT" && mkdir -p "$OUT"
rc=0
command_not_found_handle() { echo "   WRONG: \"$1\" is not a command (script bug)"; rc=1; return 127; }

TB=tb_kbus      # which bench 'expect' runs: tb_kbus (engine level) or tb_kbus_regs (CPU level)
build() {   # $1 = rtl dir, $2 = workdir
    mkdir -p "$2"
    ghdl -a $STD --workdir="$2" "$1"/kbus_pkg.vhdl "$1"/kbus_arbiter.vhdl "$1"/kbus_engine.vhdl \
         "$1"/kbus_sync.vhdl "$1"/kbus_dpram.vhdl "$1"/kbus_regs.vhdl "$1"/kbus_node.vhdl "$1"/kbus_txfill.vhdl \
         ../../onechipbook_kronos/src/sdram_controller.vhdl ../../onechipbook_kronos/sim/sdram_model.vhdl \
         "$1"/kbus_exerciser.vhdl "$1"/kbus_bench_report.vhdl "$1"/kbus_alive.vhdl \
         "$1"/kbus_bench_top.vhdl ../boards/ocb/bench_ocb.vhdl \
         kbus_tb_pkg.vhdl kbus_node_sim.vhdl tb_kbus.vhdl \
         kbus_cpu_sim.vhdl kbus_regnode_sim.vhdl tb_kbus_regs.vhdl tb_kbus_exer.vhdl \
         tb_kbus_alive.vhdl tb_kbus_slotpair.vhdl tb_kbus_hw.vhdl tb_kbus_txfill.vhdl &&
    ghdl -e $STD --workdir="$2" tb_kbus && ghdl -e $STD --workdir="$2" tb_kbus_regs &&
    ghdl -e $STD --workdir="$2" tb_kbus_exer &&
    ghdl -e $STD --workdir="$2" tb_kbus_alive && ghdl -e $STD --workdir="$2" tb_kbus_slotpair &&
    ghdl -e $STD --workdir="$2" tb_kbus_hw && ghdl -e $STD --workdir="$2" tb_kbus_txfill
}
run() {     # $1 = workdir, rest = generics; returns 0 on PASS
    local w=$1; shift
    [ "${1:-}" = none ] && shift
    ( cd "$w" && timeout 300 ghdl -r $STD --workdir=. $TB "$@" --stop-time=200ms 2>&1 ) \
        | grep -av metavalue > "$w/last.log"
    grep -aq '\*\*\* PASS' "$w/last.log"
}
expect() {  # $1 = PASS|FAIL, $2 = label, $3 = workdir, rest = generics
    local want=$1 label=$2 w=$3; shift 3
    if run "$w" "$@"; then got=PASS; else got=FAIL; fi
    if [ "$got" = "$want" ]; then
        printf '   ok    %-46s %s' "$label" "$got"
        [ "$got" = FAIL ] && printf '  (%s)' "$(grep -a -m1 -o 'FAIL: .*\|MONITOR: .*' "$w/last.log" | cut -c1-60)"
        printf '\n'
    else
        printf '   WRONG %-46s %s, wanted %s\n' "$label" "$got" "$want"; rc=1
        tail -3 "$w/last.log"
    fi
}

echo "== the design"
build ../rtl "$OUT/good" || { echo "does not compile"; exit 1; }
expect PASS "ideal wires"                       "$OUT/good" -gSKEW_SET=0
expect PASS "ideal wires, all nodes on both clock edges" "$OUT/good" -gSKEW_SET=0 -gHOST2X=0
expect PASS "moderate delays and clock skew"    "$OUT/good" -gSKEW_SET=1
expect PASS "delays and skew near the limit"    "$OUT/good" -gSKEW_SET=2
expect PASS "a node a whole cycle late"         "$OUT/good" -gSKEW_SET=4
expect PASS "long soak, 1500 random packets"    "$OUT/good" -gSKEW_SET=2 -gSOAK=500
echo "== the bench must be able to fail"
expect FAIL "data inside a receiver's setup window" "$OUT/good" -gSKEW_SET=3
expect FAIL "a rogue driver on the data lines"  "$OUT/good" -gROGUE=1
echo "== the register layer: three CPUs running one driver"
TB=tb_kbus_regs
expect PASS "host without packet buffers"            "$OUT/good" -gHOSTBUF=0 -gSKEW_SET=1
expect PASS "host with a receive buffer"             "$OUT/good" -gHOSTBUF=1 -gSKEW_SET=1
expect PASS "host with both buffers"                 "$OUT/good" -gHOSTBUF=2 -gSKEW_SET=1
expect PASS "no buffers, wires near the limit"       "$OUT/good" -gHOSTBUF=0 -gSKEW_SET=2
expect PASS "both buffers, near the limit, 600 packets" "$OUT/good" -gHOSTBUF=2 -gSKEW_SET=2 -gSOAK=200
expect PASS "no buffers, ideal wires, 600 packets"   "$OUT/good" -gHOSTBUF=0 -gSKEW_SET=0 -gSOAK=200
echo "== the bench link: two CPU-less bench tops (what goes into the boards) + a CPU node"
TB=tb_kbus_exer
expect PASS "exercisers, slow bus clock, serial report"  "$OUT/good"
echo "== the slot bench as built (bench_ocb + card1), and the card's alive gate"
TB=tb_kbus_slotpair
expect PASS "slot pair, BCLK 10.7 MHz"                   "$OUT/good" none
expect PASS "slot pair, BCLK 1.07 MHz"                   "$OUT/good" -gBCLK_DIV=10
TB=tb_kbus_alive
expect PASS "a card drives nothing without BCLK"         "$OUT/good" none
echo "== hardware-served channels (GPU.md 7): a card's DMA path beside the CPU's"
TB=tb_kbus_hw
expect PASS "channels 2/4 on hw_pkt, channel 3 on RX_PKT"  "$OUT/good" none
TB=tb_kbus_txfill
expect PASS "the host's DMA fill of the transmit buffer"  "$OUT/good" none
TB=tb_kbus
if [ "${WAVE:-0}" = 1 ]; then
    ( cd "$OUT/good" && ghdl -r $STD --workdir=. tb_kbus --wave=kbus.ghw --stop-time=200ms >/dev/null 2>&1 )
    echo "   waveform: $OUT/good/kbus.ghw   (gtkwave)"
fi

echo "== mutants: one rule of the design removed each time"
mutant() {  # $1 = label, $2 = file, $3 = edits 'OLD|||NEW[@@@OLD|||NEW]', $4 = tag, [$5.. = generics]
    local label=$1 file=$2 edit=$3 d="$OUT/mut_$4"
    local gen="-gSKEW_SET=1"; [ $# -gt 4 ] && { shift 4; gen="$*"; }
    [ "$gen" = none ] && gen=""
    mkdir -p "$d/rtl" && cp ../rtl/*.vhdl "$d/rtl/"
    python3 - "$d/rtl/$file" "$edit" <<'PY' || { echo "   WRONG mutant '$label' did not apply"; rc=1; return; }
import sys
p, e = sys.argv[1], sys.argv[2]
s = open(p).read()
for one in e.split('@@@'):
    old, new = one.split('|||')
    assert s.count(old) >= 1, "pattern not found: " + old[:40]
    s = s.replace(old, new, 1)
open(p, 'w').write(s)
PY
    build "$d/rtl" "$d/w" >/dev/null 2>&1 || { echo "   WRONG mutant '$label' does not compile"; rc=1; return; }
    expect FAIL "$label" "$d/w" $gen
}
mutant "receiver acknowledges without checking the CRC" kbus_engine.vhdl \
       "if crc = x\"0000\" and rbad = '0' then|||if rbad = '0' then" crc
mutant "sender ignores RDY# at the word boundary" kbus_engine.vhdl \
       "'0' when revoked = '1' or rdy_q = '1' else|||'0' when revoked = '1' else@@@if rdy_q = '0' and tx_valid = '1' then
                                    load_word;|||if tx_valid = '1' then
                                    load_word;@@@elsif rdy_q = '0' and tx_valid = '1' then|||elsif tx_valid = '1' then" flow
mutant "sender samples the acknowledge too early" kbus_engine.vhdl \
       "if tcnt = T_STATUS then|||if tcnt = 0 then" status
mutant "sender takes a 'ready' level for an acknowledge" kbus_engine.vhdl \
       "if tcnt = T_ACKHI and rdy_q = '0' then|||if false then" ackhi
mutant "sender never gives up on a stall" kbus_engine.vhdl \
       "elsif tcnt = T_STALL then|||elsif false then" stall
mutant "receiver accepts packets for other nodes" kbus_engine.vhdl \
       "if bd_q(7 downto 4) /= MY_ID then|||if false then" addr
mutant "receiver ignores 'not armed'" kbus_engine.vhdl \
       "if rx_q_ok = '1' then|||if true then" armed
mutant "sender keeps going when the grant is withdrawn" kbus_engine.vhdl \
       "revoked <= gnt_q;|||revoked <= '0';" revoke
mutant "the shared CRC is never re-initialised" kbus_engine.vhdl \
       "elsif (tstate = T_IDLE or tstate = T_REQ) and rstate = R_IDLE then|||elsif false then" crcinit

echo "== mutants of the register layer (run against the CPU-level bench)"
TB=tb_kbus_regs
mutant "a window write beyond LEN reaches the engine" kbus_regs.vhdl \
       "want_pay <= cyc and we and win and tx_busy and b2s(tx_left /= 0) and not tx_kicked;|||want_pay <= cyc and we and win;" pay -gHOSTBUF=0
mutant "a header is accepted while a packet is busy" kbus_regs.vhdl \
       "and b2s(adr = x\"6\") and not tx_busy and size_ok;|||and b2s(adr = x\"6\") and size_ok;" hdrbusy -gHOSTBUF=2
mutant "the channel mask is ignored" kbus_regs.vhdl \
       "rx_q_ok    <= arm_b and chan_open and len_fits and not rx_blocked;|||rx_q_ok    <= arm_b and len_fits and not rx_blocked;" chmask -gHOSTBUF=0
mutant "a buffered receiver hands over bad packets" kbus_regs.vhdl \
       "                        if rx_ok = '1' then
                            avail_t|||                        if true then
                            avail_t" rxbad -gHOSTBUF=0
mutant "no hardware retry" kbus_regs.vhdl \
       "if tx_result = TXR_OK or tries = TX_TRIES - 1 then|||if true then" noretry -gHOSTBUF=0
mutant "CANCEL is ignored by the transmit buffer" kbus_regs.vhdl \
       "if cancel_b /= cancel_p and bs /= B_IDLE and bs /= B_CANCEL then|||if false then" nocancel -gHOSTBUF=0
mutant "CANCEL is ignored by the engine" kbus_engine.vhdl \
       "                    if tx_cancel = '1' then
                        tflush|||                    if false then
                        tflush" engcancel -gHOSTBUF=0
mutant "the interrupt line never rises" kbus_regs.vhdl \
       "irq   <= (ie_tx and tx_done_f) or (ie_rx and rx_pkt) or (ie_knock and knock_f);|||irq   <= '0';" noirq -gHOSTBUF=0
mutant "a CPU access may wait for ever" kbus_regs.vhdl \
       "if not done and stall = (stall'range => '1') then|||if false then" nostall -gHOSTBUF=0
mutant "a whole received packet is announced before its CRC" kbus_regs.vhdl \
       "                    if rx_sop = '1' then
                        wp <= (others => '0');|||                    if rx_sop = '1' then
                        avail_t <= not avail_t;
                        wp <= (others => '0');" early -gHOSTBUF=0
echo "== mutant of the alive gate (run against its own bench)"
TB=tb_kbus_alive
mutant "the card ignores the alive gate" kbus_bench_top.vhdl \
       "brst <= rst or not alive;|||brst <= rst;@@@bd      <= bd_o    when own_oe = '1' and alive = '1' else|||bd      <= bd_o    when own_oe = '1' else@@@req_n(i) <= req_o when i = NODE_ID and alive = '1' else 'Z';|||req_n(i) <= req_o when i = NODE_ID else 'Z';" alive none
echo "== mutants of the exerciser (run against the bench-link bench)"
TB=tb_kbus_exer
mutant "the exerciser does not compare what it receives" kbus_exerciser.vhdl \
       "if dat_i /= exp then mism <= '1'; end if;|||null;" excmp none
mutant "the exerciser never frees its receiver" kbus_exerciser.vhdl \
       "when S_RXACK  => go('0', '1', x\"3\", x\"00000002\");|||when S_RXACK  => go('0', '1', x\"3\", x\"00000000\");" exack none
mutant "the exerciser sends a different pattern than it checks" kbus_exerciser.vhdl \
       "std_logic_vector(seq - 1), t_chan,|||std_logic_vector(seq), t_chan," expat none
TB=tb_kbus

# Three ownership rules are pure margin in this implementation: with every input
# and output registered, 8-9 idle cycles separate two owners even without them
# (the bench measures and checks that gap). They stay in the RTL as insurance
# against a later "optimisation"; if one of these lines ever says FAIL, the
# margin has been eaten and the rule has become load-bearing.
echo "== margins: rules that may be removed without harm today (must still PASS)"
margin() {
    local label=$1 file=$2 edit=$3 d="$OUT/mar_$4"
    mkdir -p "$d/rtl" && cp ../rtl/*.vhdl "$d/rtl/"
    python3 - "$d/rtl/$file" "$edit" <<'PY' || { echo "   WRONG margin '$label' did not apply"; rc=1; return; }
import sys
p, e = sys.argv[1], sys.argv[2]
old, new = e.split('|||')
s = open(p).read()
assert s.count(old) >= 1, "pattern not found"
open(p, 'w').write(s.replace(old, new, 1))
PY
    build "$d/rtl" "$d/w" >/dev/null 2>&1 || { echo "   WRONG margin '$label' does not compile"; rc=1; return; }
    expect PASS "$label" "$d/w" -gSKEW_SET=2
}
margin "a grant counts without GNT# seen high first" kbus_engine.vhdl \
       "if gnt_armed = '1' and gnt_q = '0'|||if gnt_q = '0'" armed
margin "sender does not re-check that the bus is idle" kbus_engine.vhdl \
       "and frame_q = '1' and frame_qq = '1' then|||then" idle
margin "arbiter grants with no turnaround count" kbus_arbiter.vhdl \
       "elsif cnt = T_TURN then|||elsif true then" turn

echo
[ $rc = 0 ] && echo "*** ALL CHECKS BEHAVED AS EXPECTED" || echo "*** SOMETHING IS WRONG"
exit $rc
