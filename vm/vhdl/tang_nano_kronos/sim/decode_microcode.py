#!/usr/bin/env python3
"""
Kronos CPU Microcode Boot Sequence Decoder

Extracts and decodes microcode ROM entries from Microcode.vhdl,
using field definitions from uCmdBits.vhdl.

Bit field layout (40-bit microinstruction, MSB first in the string):
  bits 39:36  ub_trap   (4 bits)
  bits 35:25  ub_addr   (11-bit microcode target address)
  bits 32:25  ub_const  (8-bit constant, overlaps lower part of addr)
  bits 24:23  ub_goto   (2 bits: 00=return/dispatch, 01=call, 10=cond_goto, 11=sequential)
  bits 22:20  ub_flag   (3 bits: condition)
  bits 19:15  ub_alu    (5 bits)
  bits 14:10  ub_reg_z  (5 bits: destination)
  bits  9: 5  ub_reg_y  (5 bits: operand)
  bits  4: 0  ub_reg_x  (5 bits: operand)

Pipeline note: The Kronos uses speculative execution for cond_goto.
  When goto=10, the CPU speculatively jumps to the target address.
  If the flag condition (from ub_flag, delayed 2 pipeline stages)
  evaluates to false, it falls back to the sequential address.
  flag=000 ("always") and flag=111 map to constant '1', so
  cond_goto with flag=always is effectively an unconditional jump.
"""

import re
import sys
import os

# ---------------------------------------------------------------------------
# Lookup tables
# ---------------------------------------------------------------------------

REG_NAMES = {
    0b00000: "R0",
    0b00001: "R1",
    0b00010: "R2",
    0b00011: "R3",
    0b00100: "R4",
    0b00101: "R5",
    0b00110: "R6",
    0b00111: "R7",
    0b01000: "R8",
    0b01001: "bs",       # base segment
    0b01010: "p",        # procedure descriptor
    0b01011: "g",        # global frame
    0b01100: "l",        # local frame
    0b01101: "m",        # interrupt mask
    0b01110: "s",        # stack pointer
    0b01111: "f",        # code frame
    0b10000: "stk",      # stack (push/pop)
    0b10001: "h",        # heap limit
    0b10010: "pc",       # program counter
    0b10011: "imm",      # immediate from i_bus
    0b10100: "io",       # I/O port
    0b10101: "mrd",      # memory read (triggers a0_read)
    0b10110: "mwr",      # memory write (triggers a0_write)
    0b10111: "drop_stk", # drop stack
    0b11000: "tlb",      # TLB
    0b11001: "base",     # base register
    0b11010: "copt",     # copy-of-top
    0b11011: "nil",      # /dev/null
    0b11100: "swap",     # swap TOS
    0b11101: "trap",     # trap register
    0b11110: "R30",      # unnamed
    0b11111: "const",    # constant from ub_const field
}

ALU_NAMES = {
    0b00000: "X",        # Z = X (pass through)
    0b00001: "Y",        # Z = Y (pass through)
    0b00010: "NOT_X",    # Z = NOT X
    0b00011: "AND",      # Z = X AND Y
    0b00100: "OR",       # Z = X OR Y
    0b00101: "XOR",      # Z = X XOR Y
    0b00110: "ADD",      # Z = X + Y
    0b00111: "SUB",      # Z = X - Y
    0b01000: "BIC",      # bit clear
    0b01001: "ALU_09",
    0b01010: "MUL0",     # multiply step 0
    0b01011: "MUL1",     # multiply step 1
    0b01100: "ALU_12",
    0b01101: "ALU_13",
    0b01110: "ADD_XB",   # add with byte extract
    0b01111: "LXB",      # load byte (extract)
    0b10000: "SXB",      # store byte
    0b10001: "LSS",      # less than
    0b10010: "LEQ",      # less or equal
    0b10011: "GTR",      # greater than
    0b10100: "GEQ",      # greater or equal
    0b10101: "EQU",      # equal
    0b10110: "NEQ",      # not equal
    0b10111: "Y_XB0",    # Y with byte 0 from X
    0b11000: "SHR",      # shift right
    0b11001: "ALU_25",
    0b11010: "LXB_NC",   # load byte no carry
    0b11011: "SHRS",     # shift right signed
    0b11100: "ALU_28",
    0b11101: "ALU_29",
    0b11110: "ROR_XY",   # rotate right
    0b11111: "ROL_XY",   # rotate left
}

GOTO_NAMES = {
    0b00: "dispatch",   # return / dispatch (next from opcode decode)
    0b01: "call",       # subroutine call to addr
    0b10: "cond_goto",  # conditional branch to addr (speculative)
    0b11: "next",       # sequential (PC+1)
}

FLAG_NAMES = {
    0b000: "always",
    0b001: "zero",
    0b010: "not_zero",
    0b011: "carry",
    0b100: "not_carry",
    0b101: "sp_nonzero",
    0b110: "positive",
    0b111: "always7",
}


# ---------------------------------------------------------------------------
# Bit extraction helpers
# ---------------------------------------------------------------------------

def bits(word, hi, lo):
    """Extract bits [hi:lo] from a 40-bit integer."""
    mask = (1 << (hi - lo + 1)) - 1
    return (word >> lo) & mask


def decode_entry(word40):
    """Decode a 40-bit microinstruction into a dict of fields."""
    d = {}
    d["trap"]    = bits(word40, 39, 36)
    d["addr"]    = bits(word40, 35, 25)
    d["const"]   = bits(word40, 32, 25)
    d["goto"]    = bits(word40, 24, 23)
    d["flag"]    = bits(word40, 22, 20)
    d["alu"]     = bits(word40, 19, 15)
    d["reg_z"]   = bits(word40, 14, 10)
    d["reg_y"]   = bits(word40,  9,  5)
    d["reg_x"]   = bits(word40,  4,  0)
    return d


def reg_name(code):
    return REG_NAMES.get(code, f"R{code}")


def alu_name(code):
    return ALU_NAMES.get(code, f"alu_{code:02d}")


def goto_name(code):
    return GOTO_NAMES.get(code, f"goto_{code}")


def flag_name(code):
    return FLAG_NAMES.get(code, f"flag_{code}")


def short_desc(d):
    """Short one-line description for flow diagrams."""
    z = reg_name(d["reg_z"])
    y = reg_name(d["reg_y"])
    x = reg_name(d["reg_x"])
    alu_v = d["alu"]
    alu_s = alu_name(alu_v)

    if d["reg_z"] == 0b11011 and alu_v == 0:
        op = "nop"
    elif alu_v == 0:
        op = f"{z}:={x}"
    elif alu_v == 1:
        op = f"{z}:={y}"
    elif alu_v == 6:
        op = f"{z}:={x}+{y}"
    elif alu_v == 7:
        op = f"{z}:={x}-{y}"
    else:
        op = f"{z}:={alu_s}({x},{y})"
    return op


def side_effects_str(d):
    """Side-effects annotation string."""
    annot = ""
    if d["reg_y"] == 0b10101:
        annot += " [MEM_RD]"
    if d["reg_z"] == 0b10110:
        annot += " [MEM_WR]"
    if d["reg_z"] == 0b10010:
        annot += " [WR_PC]"
    if d["reg_z"] == 0b01111:
        annot += " [WR_F]"
    if d["reg_z"] == 0b01110:
        annot += " [WR_S]"
    if d["reg_z"] == 0b01100:
        annot += " [WR_L]"
    if d["reg_z"] == 0b01011:
        annot += " [WR_G]"
    if d["reg_z"] == 0b01101:
        annot += " [WR_M]"
    if d["reg_z"] == 0b10000:
        annot += " [PUSH]"
    if d["reg_z"] == 0b11000:
        annot += " [TLB_WR]"
    if d["reg_x"] == 0b11111:
        annot += f" [K=0x{d['const']:02X}]"
    return annot


# ---------------------------------------------------------------------------
# Human-readable description of a micro-operation
# ---------------------------------------------------------------------------

def describe(d, addr_idx):
    """Build a one-line human-readable description."""
    parts = []

    z = reg_name(d["reg_z"])
    y = reg_name(d["reg_y"])
    x = reg_name(d["reg_x"])
    alu = d["alu"]
    alu_s = alu_name(alu)

    # ALU operation description
    if alu == 0b00000:   # X passthrough
        if d["reg_z"] != 0b11011:
            parts.append(f"{z} := {x}")
        else:
            parts.append(f"nop({x})")
    elif alu == 0b00001:
        if d["reg_z"] != 0b11011:
            parts.append(f"{z} := {y}")
        else:
            parts.append(f"nop({y})")
    elif alu == 0b00010:
        parts.append(f"{z} := NOT {x}")
    elif alu == 0b00110:
        parts.append(f"{z} := {x} + {y}")
    elif alu == 0b00111:
        parts.append(f"{z} := {x} - {y}")
    elif alu == 0b00011:
        parts.append(f"{z} := {x} AND {y}")
    elif alu == 0b00100:
        parts.append(f"{z} := {x} OR {y}")
    elif alu == 0b00101:
        parts.append(f"{z} := {x} XOR {y}")
    else:
        parts.append(f"{z} := {alu_s}({x}, {y})")

    # Special register side-effects
    side = []
    if d["reg_y"] == 0b10101:
        side.append("MEM_READ")
    if d["reg_z"] == 0b10110:
        side.append("MEM_WRITE")
    if d["reg_z"] == 0b10010:
        side.append("WRITE_PC")
    if d["reg_z"] == 0b01111:
        side.append("WRITE_F")
    if d["reg_z"] == 0b01110:
        side.append("WRITE_S")
    if d["reg_z"] == 0b01100:
        side.append("WRITE_L")
    if d["reg_z"] == 0b01011:
        side.append("WRITE_G")
    if d["reg_z"] == 0b01101:
        side.append("WRITE_M")
    if d["reg_z"] == 0b10000:
        side.append("PUSH_STK")
    if d["reg_x"] == 0b10000:
        side.append("read_stk")
    if d["reg_y"] == 0b10000:
        side.append("read_stk_y")
    if d["reg_z"] == 0b10100:
        side.append("IO_WRITE")
    if d["reg_x"] == 0b10100 or d["reg_y"] == 0b10100:
        side.append("IO_READ")
    if d["reg_z"] == 0b11000:
        side.append("TLB_WRITE")
    if d["reg_x"] == 0b11111:
        side.append(f"const_x=0x{d['const']:02X}")
    if side:
        parts.append("[" + ", ".join(side) + "]")

    # Goto / flow
    gt = d["goto"]
    fl = d["flag"]
    if gt == 0b00:
        parts.append("-> dispatch/return")
    elif gt == 0b01:
        parts.append(f"-> call {d['addr']}")
    elif gt == 0b10:
        cond = flag_name(fl)
        parts.append(f"-> if {cond} goto {d['addr']}")
    else:
        fl_info = ""
        if fl != 0:
            fl_info = f" (flag={flag_name(fl)})"
        parts.append(f"-> seq (next={addr_idx + 1}){fl_info}")

    if d["trap"] != 0:
        parts.append(f"TRAP={d['trap']}")

    return "  ".join(parts)


# ---------------------------------------------------------------------------
# Parse the VHDL file
# ---------------------------------------------------------------------------

def parse_microcode(filepath):
    """Extract binary strings from the Microcode.vhdl ROM constant."""
    rom = []
    pattern = re.compile(r'"([01]{40})"')
    with open(filepath, "r") as f:
        in_rom = False
        for line in f:
            if "constant rom" in line:
                in_rom = True
            if in_rom:
                m = pattern.search(line)
                if m:
                    rom.append(int(m.group(1), 2))
            if in_rom and ");" in line:
                break
    return rom


# ---------------------------------------------------------------------------
# Detect if a range of addresses forms a loop with a counter
# ---------------------------------------------------------------------------

def detect_loop(rom, loop_start, loop_end):
    """Check if addresses [loop_start..loop_end] form a counter-based loop.
    Returns (counter_reg, exit_addr) or None."""
    for addr in range(loop_start, loop_end + 1):
        d = decode_entry(rom[addr])
        # Look for SUB with flag=not_zero -- typical loop counter pattern
        if d["alu"] == 0b00111 and d["flag"] == 0b010:  # SUB, not_zero
            counter = reg_name(d["reg_z"])
            # Exit goes to the instruction after the loop-back jump
            exit_addr = loop_end + 1
            return counter, exit_addr
    return None


# ---------------------------------------------------------------------------
# Trace helper
# ---------------------------------------------------------------------------

PAD = f"{'':6}{'':6}{'':12}{'':8}{'':13}{'':10}{'':11}{'':11}{'':11}"


def print_trace_line(step, pc, d, desc):
    """Print a single trace line."""
    gt_s = goto_name(d["goto"])
    fl_s = flag_name(d["flag"])
    alu_s = alu_name(d["alu"])
    z_s = reg_name(d["reg_z"])
    y_s = reg_name(d["reg_y"])
    x_s = reg_name(d["reg_x"])

    target_s = ""
    if d["goto"] in (0b01, 0b10):
        target_s = str(d["addr"])
    elif d["goto"] == 0b11:
        target_s = f"({pc+1})"

    print(f"{step:4d}  {pc:4d}  {gt_s:<10} {target_s:>6}  "
          f"{fl_s:<11} {alu_s:<8} {z_s:<9} {y_s:<9} {x_s:<9}  {desc}")

    # Print annotations for important side-effects
    annotations = []
    if d["reg_y"] == 0b10101:
        annotations.append("*** MEMORY READ ***")
    if d["reg_z"] == 0b10110:
        annotations.append("*** MEMORY WRITE ***")
    if d["reg_z"] == 0b10010:
        annotations.append("*** WRITE PC ***")
    if d["reg_z"] == 0b01111:
        annotations.append("*** WRITE F (code frame) ***")
    if d["reg_z"] == 0b01110:
        annotations.append("*** WRITE S (stack ptr) ***")
    if d["reg_z"] == 0b01100:
        annotations.append("*** WRITE L (local frame) ***")
    if d["reg_z"] == 0b01011:
        annotations.append("*** WRITE G (global frame) ***")
    if d["reg_z"] == 0b01101:
        annotations.append("*** WRITE M (int mask) ***")
    if d["reg_z"] == 0b10000:
        annotations.append("*** PUSH STACK ***")
    if d["reg_z"] == 0b11000:
        annotations.append("*** TLB WRITE ***")
    if d["trap"] != 0:
        annotations.append(f"*** TRAP {d['trap']} ***")
    if annotations:
        print(f"{PAD} {' '.join(annotations)}")


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    vhdl_path = "/home/dmitry/dev/kronos/vm/vhdl/tang_nano_kronos/src/Microcode.vhdl"

    if len(sys.argv) > 1:
        vhdl_path = sys.argv[1]

    print(f"Reading microcode from: {vhdl_path}")
    rom = parse_microcode(vhdl_path)
    print(f"Loaded {len(rom)} microcode entries.\n")

    # -------------------------------------------------------------------
    # Part 1: Decoded listing of addresses 0..100
    # -------------------------------------------------------------------
    limit = min(101, len(rom))
    print("=" * 130)
    print("DECODED MICROCODE LISTING  (addresses 0 - 100)")
    print("=" * 130)
    hdr = (f"{'Addr':>4}  {'Trap':>4}  {'Goto':<10} {'Target':>6}  "
           f"{'Flag':<11} {'ALU':<8} {'Z':<9} {'Y':<9} {'X':<9}  Description")
    print(hdr)
    print("-" * 130)

    for i in range(limit):
        d = decode_entry(rom[i])
        gt_s = goto_name(d["goto"])
        fl_s = flag_name(d["flag"])
        alu_s = alu_name(d["alu"])
        z_s = reg_name(d["reg_z"])
        y_s = reg_name(d["reg_y"])
        x_s = reg_name(d["reg_x"])
        trap_s = f"{d['trap']:X}" if d["trap"] else "."
        target_s = ""
        if d["goto"] in (0b01, 0b10):
            target_s = str(d["addr"])
        elif d["goto"] == 0b11:
            target_s = f"({i+1})"
        desc = describe(d, i)
        print(f"{i:4d}  {trap_s:>4}  {gt_s:<10} {target_s:>6}  "
              f"{fl_s:<11} {alu_s:<8} {z_s:<9} {y_s:<9} {x_s:<9}  {desc}")

    # -------------------------------------------------------------------
    # Part 2: Trace boot execution from address 0
    # -------------------------------------------------------------------
    print("\n")
    print("=" * 130)
    print("BOOT SEQUENCE TRACE  (starting at address 0)")
    print("=" * 130)
    print()
    print("Following the microcode execution flow from reset (rs_mode=00 -> address 0).")
    print("The Kronos uses speculative execution for cond_goto: the CPU always takes")
    print("the jump, then falls back if the condition (set by a prior instruction's")
    print("ub_flag field) evaluates to false. cond_goto with flag=always is unconditional.")
    print()
    print("For loops (backward cond_goto with always), the trace shows the loop body")
    print("once and then skips to the exit point (the address after the loop-back jump).")
    print()

    trace_hdr = (f"{'Step':>4}  {'uPC':>4}  {'Goto':<10} {'Target':>6}  "
                 f"{'Flag':<11} {'ALU':<8} {'Z':<9} {'Y':<9} {'X':<9}  Description")
    print(trace_hdr)
    print("-" * 130)

    visited_count = {}
    pc = 0
    step = 0
    max_steps = 500
    call_stack = []

    while step < max_steps and pc < len(rom):
        visited_count[pc] = visited_count.get(pc, 0) + 1
        if visited_count[pc] > 2:
            print(f"  --- Address {pc} visited too many times, stopping trace. ---")
            break

        d = decode_entry(rom[pc])
        gt = d["goto"]
        fl = d["flag"]
        desc = describe(d, pc)

        print_trace_line(step, pc, d, desc)
        step += 1

        # Determine next address
        next_pc = pc + 1

        if gt == 0b11:
            next_pc = pc + 1
        elif gt == 0b01:
            call_stack.append(pc + 1)
            next_pc = d["addr"]
            print(f"{PAD} --> CALL to {d['addr']}, return to {pc+1}")
        elif gt == 0b10:
            if fl == 0b000 or fl == 0b111:
                # Unconditional goto (always true)
                if d["addr"] <= pc:
                    # Backward jump -- this is a loop
                    loop_info = detect_loop(rom, d["addr"], pc)
                    if loop_info:
                        counter, exit_addr = loop_info
                        print(f"{PAD} --> LOOP back to {d['addr']} "
                              f"(counter={counter}, exits to {exit_addr} when counter=0)")
                        next_pc = exit_addr
                    else:
                        print(f"{PAD} --> unconditional GOTO {d['addr']} (backward, loop)")
                        next_pc = d["addr"]
                else:
                    print(f"{PAD} --> unconditional GOTO {d['addr']}")
                    next_pc = d["addr"]
            else:
                # True conditional -- trace fall-through
                next_pc = pc + 1
                print(f"{PAD} --> cond: if {flag_name(fl)} goto {d['addr']}, "
                      f"else fall through to {next_pc}")
        elif gt == 0b00:
            if call_stack:
                ret = call_stack.pop()
                next_pc = ret
                print(f"{PAD} --> RETURN to {ret}")
            else:
                print(f"{PAD} --> DISPATCH (opcode decode)")
                if step > 3:
                    print(f"\n  --- Boot initialization complete. "
                          f"CPU enters instruction fetch/decode. ---\n")
                    break
                next_pc = pc + 1

        pc = next_pc
        if pc >= len(rom):
            print(f"\n  --- uPC out of range ({pc}). Stopping trace. ---")
            break

    # -------------------------------------------------------------------
    # Part 3: Summary tables
    # -------------------------------------------------------------------
    print()
    print("=" * 130)
    print("BOOT AREA: SIGNIFICANT REGISTER WRITES  (addresses 0-100)")
    print("=" * 130)
    print()
    print(f"{'Addr':>4}  {'Operation':<45}  {'Side-effects'}")
    print("-" * 90)

    for i in range(min(101, len(rom))):
        d = decode_entry(rom[i])
        ops = []
        if d["reg_y"] == 0b10101:
            ops.append("MEM_READ")
        if d["reg_z"] == 0b10110:
            ops.append("MEM_WRITE")
        if d["reg_z"] == 0b10010:
            ops.append("WRITE_PC")
        if d["reg_z"] == 0b01111:
            ops.append("WRITE_F")
        if d["reg_z"] == 0b01110:
            ops.append("WRITE_S")
        if d["reg_z"] == 0b01100:
            ops.append("WRITE_L")
        if d["reg_z"] == 0b01011:
            ops.append("WRITE_G")
        if d["reg_z"] == 0b01101:
            ops.append("WRITE_M")
        if d["reg_z"] == 0b10000:
            ops.append("PUSH_STK")
        if d["reg_z"] == 0b11000:
            ops.append("TLB_WRITE")
        if d["reg_z"] == 0b10100:
            ops.append("IO_WRITE")
        if ops:
            z = reg_name(d["reg_z"])
            y = reg_name(d["reg_y"])
            x = reg_name(d["reg_x"])
            alu_v = d["alu"]
            alu_s = alu_name(alu_v)
            if alu_v == 0:
                op_str = f"{z} := {x}"
            elif alu_v == 1:
                op_str = f"{z} := {y}"
            elif alu_v == 6:
                op_str = f"{z} := {x} + {y}"
            elif alu_v == 7:
                op_str = f"{z} := {x} - {y}"
            else:
                op_str = f"{z} := {alu_s}({x}, {y})"
            print(f"{i:4d}  {op_str:<45}  {', '.join(ops)}")

    # -------------------------------------------------------------------
    # Part 4: Flow diagram (text-based)
    # -------------------------------------------------------------------
    print()
    print("=" * 130)
    print("BOOT EXECUTION FLOW DIAGRAM")
    print("=" * 130)
    print()
    print("  Address 0  (reset entry point, rs_mode=00)")
    print("       |")

    pc = 0
    step = 0
    call_stack = []
    shown_count = {}
    max_flow = 200

    while step < max_flow and pc < len(rom):
        shown_count[pc] = shown_count.get(pc, 0) + 1
        if shown_count[pc] > 2:
            print(f"  [{pc:4d}]  ... (loop detected, stopping)")
            break

        d = decode_entry(rom[pc])
        gt = d["goto"]
        fl = d["flag"]

        op = short_desc(d)
        annot = side_effects_str(d)

        if gt == 0b11:
            fl_note = ""
            if d["flag"] != 0:
                fl_note = f"  (sets flag={flag_name(d['flag'])})"
            print(f"  [{pc:4d}]  {op}{annot}{fl_note}")
            print(f"       |  v (next)")
            pc = pc + 1
        elif gt == 0b01:
            print(f"  [{pc:4d}]  {op}{annot}")
            print(f"       +--CALL--> [{d['addr']}]  (ret to {pc+1})")
            call_stack.append(pc + 1)
            pc = d["addr"]
        elif gt == 0b10:
            if fl == 0b000 or fl == 0b111:
                if d["addr"] <= pc:
                    # backward unconditional goto = loop
                    loop_info = detect_loop(rom, d["addr"], pc)
                    if loop_info:
                        counter, exit_addr = loop_info
                        print(f"  [{pc:4d}]  {op}{annot}")
                        print(f"       +--LOOP back to [{d['addr']}] "
                              f"(counter={counter}, exit to [{exit_addr}])")
                        print(f"       |")
                        pc = exit_addr
                    else:
                        print(f"  [{pc:4d}]  {op}{annot}")
                        print(f"       +--GOTO--> [{d['addr']}]  (backward)")
                        pc = d["addr"]
                else:
                    print(f"  [{pc:4d}]  {op}{annot}")
                    print(f"       +--GOTO--> [{d['addr']}]")
                    pc = d["addr"]
            else:
                fl_s = flag_name(fl)
                print(f"  [{pc:4d}]  {op}{annot}")
                print(f"       +--if {fl_s}--> [{d['addr']}]  (else fall through)")
                print(f"       |  v")
                pc = pc + 1
        elif gt == 0b00:
            print(f"  [{pc:4d}]  {op}{annot}")
            if call_stack:
                ret = call_stack.pop()
                print(f"       +--RETURN--> [{ret}]")
                pc = ret
            else:
                print(f"       +--DISPATCH--> (enter instruction decode)")
                print(f"       |")
                print(f"  ===== END OF BOOT SEQUENCE =====")
                break

        step += 1

    print()

    # -------------------------------------------------------------------
    # Part 5: Boot sequence narrative
    # -------------------------------------------------------------------
    print("=" * 130)
    print("BOOT SEQUENCE NARRATIVE")
    print("=" * 130)
    print()
    print("Reset entry points (selected by rs_mode):")
    print("  rs_mode=00 -> address 0: Cold boot (normal boot from bootloader)")
    print("  rs_mode=01 -> address 1: Warm restart (goto 4)")
    print("  rs_mode=10 -> address 2: goto 7 (same as cold boot main path)")
    print("  rs_mode=11 -> address 3: goto 7 (same as cold boot main path)")
    print()
    print("Addresses 0-3 are the reset vector table. Each is a cond_goto(always)")
    print("to the appropriate initialization routine.")
    print()
    print("The main boot path (address 0 -> 7) proceeds as follows:")
    print()

    # Describe the first ~20 instructions with narrative
    important_ranges = [
        (7, 7, "Call TLB initialization subroutine at address 244"),
        (8, 8, "Set procedure descriptor P := 0x40 (64)"),
        (9, 9, "Set global frame G := 0x50 (80)"),
        (10, 10, "Set local frame L := 0x60 (96)"),
        (11, 11, "Set interrupt mask M := 0x00 (interrupts disabled)"),
        (12, 12, "Set heap limit H := 0xB0 (176)"),
        (13, 13, "Set stack pointer S := 0x70 (112)"),
        (14, 14, "Set code frame F := 0xC0 (192)"),
        (15, 15, "Set program counter PC := 0x00"),
        (16, 18, "Write initial values to memory at frame addresses "
                  "(store G at F, P-const, P XOR const)"),
        (19, 19, "Jump to address 1921 (instruction fetch/decode dispatch table)"),
    ]

    for start, end, narrative in important_ranges:
        for i in range(start, end + 1):
            d = decode_entry(rom[i])
            z = reg_name(d["reg_z"])
            y = reg_name(d["reg_y"])
            x = reg_name(d["reg_x"])
            alu_v = d["alu"]
            alu_s = alu_name(alu_v)
            if alu_v == 0:
                op = f"{z} := {x}"
            elif alu_v == 1:
                op = f"{z} := {y}"
            elif alu_v == 6:
                op = f"{z} := {x} + {y}"
            elif alu_v == 7:
                op = f"{z} := {x} - {y}"
            else:
                op = f"{z} := {alu_s}({x}, {y})"
            const_note = ""
            if d["reg_x"] == 0b11111:
                const_note = f" (const=0x{d['const']:02X})"
            gt = d["goto"]
            flow = ""
            if gt == 0b01:
                flow = f" CALL->{d['addr']}"
            elif gt == 0b10:
                flow = f" GOTO->{d['addr']}"
            elif gt == 0b00:
                flow = " DISPATCH"
            print(f"  [{i:3d}]  {op}{const_note}{flow}")
        print(f"         --> {narrative}")
        print()

    print("Subroutine at 244-251: TLB initialization")
    print("  Initializes base register to 0, then fills the TLB with identity-mapped")
    print("  entries. R3 serves as a counter (initialized via ROL to a large value),")
    print("  R2 as the step size, R1 as the current address. The loop writes R1 to TLB,")
    print("  decrements R3, and adds R2 to R1 until the counter expires.")
    print()

    # Show the subroutine
    for i in range(244, 252):
        d = decode_entry(rom[i])
        op = short_desc(d)
        annot = side_effects_str(d)
        gt = d["goto"]
        fl = d["flag"]
        flow = ""
        if gt == 0b01:
            flow = f" CALL->{d['addr']}"
        elif gt == 0b10:
            flow = f" if {flag_name(fl)} GOTO->{d['addr']}"
        elif gt == 0b00:
            flow = " RETURN"
        fl_note = ""
        if gt == 0b11 and fl != 0:
            fl_note = f" (flag={flag_name(fl)})"
        print(f"  [{i:3d}]  {op}{annot}{flow}{fl_note}")
    print()

    print("After TLB init returns to address 8, the boot code sets up the Kronos")
    print("processor state registers:")
    print("  - P  (procedure descriptor) = 0x40")
    print("  - G  (global frame)         = 0x50")
    print("  - L  (local frame)          = 0x60")
    print("  - M  (interrupt mask)       = 0x00 (all interrupts disabled)")
    print("  - H  (heap limit)           = 0xB0")
    print("  - S  (stack pointer)        = 0x70")
    print("  - F  (code frame)           = 0xC0")
    print("  - PC (program counter)      = 0x00")
    print()
    print("Then it writes initial values into the frame memory area (addresses 16-18)")
    print("and jumps to 1921, which enters the main instruction dispatch loop.")
    print("The Kronos CPU is now ready to fetch and execute Modula-2 bytecodes")
    print("starting at the code address determined by F and PC.")
    print()

    # Show what's at address 1921
    print("Address 1921 (dispatch entry point):")
    for i in range(1921, min(1930, len(rom))):
        d = decode_entry(rom[i])
        op = short_desc(d)
        annot = side_effects_str(d)
        gt = d["goto"]
        fl = d["flag"]
        flow = ""
        if gt == 0b01:
            flow = f" CALL->{d['addr']}"
        elif gt == 0b10:
            flow = f" if {flag_name(fl)} GOTO->{d['addr']}"
        elif gt == 0b00:
            flow = " DISPATCH"
        print(f"  [{i:4d}]  {op}{annot}{flow}")
    print()


if __name__ == "__main__":
    main()
