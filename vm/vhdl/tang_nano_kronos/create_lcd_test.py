#!/usr/bin/env python3
"""
Create M-code that writes directly to LCD buffer to prove CPU execution.

LCD buffer address: 0x7F800 - 0x7FBFF (30x16 chars = 480 bytes)
Position 17 (after "Kronos CPU Ready") = 0x7F800 + 17 = 0x7F811

M-code instructions we'll use:
  0x12 = LIW (Load Immediate Word) - Push(Next4())
  0x13 = LIG (Load Indirect Global) - Push(mem[G + Next()])
  0x33 = SIG (Store Indirect Global) - mem[G + Next()] = Pop()

Wait, that won't work either - still need G set properly.

Let me check for instructions that do absolute stores...
Looking at VM.cpp more carefully:

Actually, let's use the memory-mapped approach:
The Kronos CPU uses Wishbone bus to access memory.
When PC executes, it fetches from memory.
When it does stores, it writes via Wishbone.

The trick is: can we write to 0x7F811 directly?

Let me check what instructions exist for absolute addressing...

Alternative approach: Write a program that uses STACK to build an address,
then use an indexed store.

Better idea: Let's check the ACTUAL reset state of the CPU registers.
If any register starts at a known value, we can use relative addressing.

For now, let's create a program that:
1. Writes pattern 0x41 ('A') to addresses 0, 1, 2, 3 using STG
2. This will write to [G+0], [G+1], [G+2], [G+3]
3. We can examine memory via Wishbone to see if it changed

Actually - even simpler: Just execute NOPs and IDLE.
If CPU enters IDLE state, LED2 will turn OFF (cpu_idle signal)

"""

import struct

def create_lcd_write_test():
    """
    Create a program that attempts to write 'T','E','S','T' to LCD buffer
    using various M-code instructions.

    Since we don't know initial G value, let's try:
    1. Setting up stack with values
    2. Using different store instructions

    For now: Just prove CPU runs by having it NOT idle at start
    """

    prog_bytes = []

    # Strategy: Create a program that does MANY instructions before IDLE
    # This way we can see CPU activity on LED2 (cpu_idle)

    # Load bunch of immediates (CPU will be busy)
    for i in range(10):
        prog_bytes.extend([0x10, 0x41 + i])  # LIB 'A'+i

    # Now do some stack operations
    # 0x60 = ADD (if it exists)
    prog_bytes.extend([0x60, 0x60, 0x60])

    # Finally IDLE
    prog_bytes.extend([0x87, 0x87, 0x87, 0x87])

    # Pad to word boundary
    while len(prog_bytes) % 4 != 0:
        prog_bytes.append(0x00)

    # Convert to words
    words = []
    for i in range(0, len(prog_bytes), 4):
        word_bytes = prog_bytes[i:i+4]
        word = struct.unpack('<I', bytes(word_bytes))[0]
        words.append(word)

    return words, prog_bytes

def create_uart_write_test():
    """
    Create program that writes to UART using absolute addressing trick.

    UART is at 0x7FC00.
    We need to store a byte there.

    Let's try:
    1. LIW 0x7FC00  ; Push UART address
    2. LIB 'H'      ; Push character
    3. Use some store instruction that pops address and value

    Looking at VM.cpp:
    - 0x50 = SXB: writes byte to [address+offset] - but how does it get address?

    Let me check...
    """

    prog_bytes = []

    # Try different approach: Assuming G might start at 0 or some base,
    # let's write to low memory addresses and check with memory view

    # Write 'C','P','U','!' to addresses 0-3 (relative to G)
    # LIB 'C', STG 0
    prog_bytes.extend([0x10, ord('C'), 0x31, 0x00])
    # LIB 'P', STG 1
    prog_bytes.extend([0x10, ord('P'), 0x31, 0x01])
    # LIB 'U', STG 2
    prog_bytes.extend([0x10, ord('U'), 0x31, 0x02])
    # LIB '!', STG 3
    prog_bytes.extend([0x10, ord('!'), 0x31, 0x03])

    # Now loop writing to UART (assuming we can somehow)
    # Actually, just IDLE
    prog_bytes.extend([0x87, 0x87, 0x87, 0x87])

    # Pad
    while len(prog_bytes) % 4 != 0:
        prog_bytes.append(0x00)

    words = []
    for i in range(0, len(prog_bytes), 4):
        word_bytes = prog_bytes[i:i+4]
        word = struct.unpack('<I', bytes(word_bytes))[0]
        words.append(word)

    return words, prog_bytes

def words_to_vhdl(words, func_name="init_test_ram"):
    """Convert words to VHDL"""
    lines = []
    lines.append(f"function {func_name} return ram_type is")
    lines.append("    variable temp : ram_type := (others => (others => '0'));")
    lines.append("begin")
    lines.append("    -- Simple CPU execution test")

    for i, word in enumerate(words):
        lines.append(f"    temp({i}) := X\"{word:08X}\";")

    lines.append("    return temp;")
    lines.append("end function;")

    return '\n'.join(lines)

if __name__ == '__main__':
    print("=== UART Write Test ===")
    words, prog_bytes = create_uart_write_test()
    print("Program bytes:", ' '.join(f'{b:02X}' for b in prog_bytes))
    print(f"Size: {len(prog_bytes)} bytes ({len(words)} words)")
    print()
    print(words_to_vhdl(words, "init_cpu_test"))

    with open('cpu_test_init.vhdl', 'w') as f:
        f.write(words_to_vhdl(words, "init_cpu_test"))

    print("\nWritten to cpu_test_init.vhdl")
    print("\nThis program writes 'CPU!' to memory[G+0..3]")
    print("If G=0, it writes to start of RAM")
    print("Then enters IDLE state (LED2 will turn OFF)")
