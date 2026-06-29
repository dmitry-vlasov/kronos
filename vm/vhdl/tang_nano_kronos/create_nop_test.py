#!/usr/bin/env python3
"""
Create absolute simplest CPU test - just NOP and IDLE
to verify CPU can fetch and execute without any memory writes
"""

import struct

def create_nop_idle_test():
    """
    Simplest possible: Just execute NOPs then IDLE

    M-code:
    0x00 = NOP (if it exists)
    0x87 = IDLE

    If NOP doesn't exist, we can use LIB with values that get pushed/popped
    without storing anywhere
    """

    prog_bytes = []

    # Just IDLE immediately - absolutely simplest test
    # If CPU can fetch this and enter IDLE state, we know it's working
    prog_bytes.extend([0x87, 0x87, 0x87, 0x87])
    prog_bytes.extend([0x87, 0x87, 0x87, 0x87])
    prog_bytes.extend([0x87, 0x87, 0x87, 0x87])
    prog_bytes.extend([0x87, 0x87, 0x87, 0x87])

    # Convert to words
    words = []
    for i in range(0, len(prog_bytes), 4):
        word_bytes = prog_bytes[i:i+4]
        word = struct.unpack('<I', bytes(word_bytes))[0]
        words.append(word)

    return words, prog_bytes

def words_to_vhdl(words, func_name="init_idle_test"):
    """Convert to VHDL"""
    lines = []
    lines.append(f"function {func_name} return ram_type is")
    lines.append("    variable temp : ram_type := (others => (others => '0'));")
    lines.append("begin")
    lines.append("    -- Absolute simplest test: Just IDLE")
    lines.append("    -- CPU should: fetch instruction at PC=0, execute IDLE, set idle=1")
    lines.append("    -- Expected LED2: OFF (cpu_idle=1)")
    lines.append("    -- Expected LED1: ON (cpu_halted=0)")

    for i, word in enumerate(words):
        lines.append(f"    temp({i}) := X\"{word:08X}\";  -- IDLE instructions")

    lines.append("    return temp;")
    lines.append("end function;")

    return '\n'.join(lines)

if __name__ == '__main__':
    words, prog_bytes = create_nop_idle_test()

    print("Program bytes:", ' '.join(f'{b:02X}' for b in prog_bytes))
    print(f"Size: {len(prog_bytes)} bytes ({len(words)} words)")
    print()
    print(words_to_vhdl(words))

    with open('idle_test_init.vhdl', 'w') as f:
        f.write(words_to_vhdl(words))

    print("\nWritten to idle_test_init.vhdl")
    print("\nThis test just has IDLE instructions.")
    print("If CPU works at all, LED2 should turn OFF immediately.")
    print("If LED1 turns OFF (halted), CPU trapped on IDLE or before reaching it.")
