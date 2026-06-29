#!/usr/bin/env python3
"""
Create a minimal Kronos bootloader that prints messages and halts.

Uses the Kronos M-code instruction set:
- 0x00-0x0F: Push small constant (0-15)
- 0x10 xx:   Push byte constant
- 0x11 lo hi: Push 16-bit constant
- 0x12 b0 b1 b2 b3: Push 32-bit constant
- 0x83:      SETM (Set interrupt Mask = Pop())
- 0x87:      IDLE (halt when M=0)
- 0x88:      ADD
- 0x93:      IO 3 = character output (print Pop() as char)

The bootloader also writes to address 0x7F000 (console output)
which is mapped to the LCD display on the FPGA board.
On the VHDL hardware, this is done via regular memory store.

Memory layout:
- Words 0-1: Process descriptor pointer (P = mem[1])
- Words 0x90 (144): Process descriptor
  - mem[144] = G (global frame pointer)
  - mem[145] = L (local frame pointer)
  - mem[146] = PC (program counter - byte offset in code segment)
  - mem[147] = M (interrupt mask)
  - mem[148] = S (stack pointer)
  - mem[149] = H (stack limit)
- Word G: F (code frame pointer = start of code segment)
- Words F..F+N: Code segment (M-code bytecodes)

The bootloader keeps the original boot sector's data structures
but replaces the code with a simple message printer + halt.
"""

import struct
import sys

def create_bootloader():
    """Create a minimal bootloader that prints messages."""

    # Start with original boot sector for compatibility
    with open('/home/dmitry/dev/kronos/xd0.dsk', 'rb') as f:
        boot = bytearray(f.read(2048))

    # The original boot sector layout:
    # mem[0] = 0x00000090  (word at address 0)
    # mem[1] = 0x00000090  (P = process descriptor at word 0x90 = 144)
    #
    # Process descriptor at word 144:
    # mem[144] = 0x000001B1 = 433  (G = global frame)
    # mem[145] = 0x000001B7 = 439  (L = local frame)
    # mem[146] = 0x00000000        (PC = 0, byte offset in code)
    # mem[147] = 0x00000000        (M = interrupt mask)
    # mem[148] = 0x000001BC = 444  (S = stack pointer)
    # mem[149] = 0x000003A5 = 933  (H = stack limit)
    #
    # Global frame:
    # mem[433] = F (code frame pointer)
    # Originally F = 0x1B2 = 434 (code starts at word 434)
    #
    # Code execution starts at code[PC] = byte 0 of mem[F]

    # We'll put our new code at word 434 (same F value = 0x1B2)
    # Keep the original process descriptor structure

    # Build the M-code program
    # This program outputs characters to 0x7F000 (console/LCD)
    # using memory-mapped I/O (the same way the original bootloader does)

    # The original bootloader uses some routine to write to UART.
    # Looking at the M-code, stores to memory go through the bus,
    # so mem[0x1FC00] = char_value would write to 0x7F000
    # (0x1FC00 * 4 = 0x7F000 bytes)
    #
    # But simpler: use IO 3 (opcode 0x93) which does printf("%c", Pop())
    # The VHDL CPU's IO 3 micro-instruction should generate a bus write
    # to the I/O port, which we can intercept.
    #
    # Actually, let's look at what the ORIGINAL bootloader does.
    # It writes to address 0x7F000 which is a BYTE address on the bus.
    # In M-code terms, this is word address 0x1FC00 (0x7F000 / 4).
    # But M-code addresses are WORD addresses, so:
    #   mem[0x1FC00] = value  would write word 0x1FC00
    #   which goes to bus byte address 0x1FC00 * 4 = 0x7F000
    #
    # Wait, looking at the emulator more carefully:
    #   code = (byte*)&mem[0]
    #   IR = code[PC++]
    # So PC is a BYTE offset into the code segment.
    # And mem[addr] accesses WORD at word address addr.
    # The bus address = word_address * 4 (to get byte address).
    #
    # So to write to bus address 0x7F000:
    #   word_address = 0x7F000 / 4 = 0x1FC00
    #   We need: mem[0x1FC00] = char_value
    #
    # In M-code:
    #   Push(char_value)    ; 0x10 xx
    #   Push(0x1FC00)       ; 0x12 b0 b1 b2 b3 = 0x12 0x00 0xFC 0x01 0x00
    #   Store [Pop()+0]     ; 0x70  -> mem[Pop() + 0] = Pop()

    # Actually wait - 0x70 does: int i = Pop(); mem[Pop() + 0] = i;
    # So the ORDER matters: push value first, then address
    # No wait: Pop() pops the top. So if we push value then address:
    #   Stack: [value, address]  (address on top)
    #   0x70: i = Pop() -> i = address; mem[Pop() + 0] = i -> mem[value] = address
    # That's wrong! We need address first on stack, then value on top.
    #
    # Looking at the emulator again:
    #   case 0x70: { int i = Pop(); mem[Pop() + (IR & 0xF)] = i; break; }
    # So i = top of stack (the value to store)
    # Pop() again = second item (the address)
    # mem[address + 0] = value
    #
    # So we need to push ADDRESS first, then VALUE:
    #   Push(0x1FC00)       ; address
    #   Push(char_value)    ; value
    #   0x70                ; mem[Pop2() + 0] = Pop1()

    # Messages to display
    messages = [
        "#booter: too small memory\r\n",
        "failed to mount XD0\r\n",
    ]

    code = bytearray()

    # Helper: push a 32-bit value
    def push32(val):
        return bytes([0x12, val & 0xFF, (val >> 8) & 0xFF, (val >> 16) & 0xFF, (val >> 24) & 0xFF])

    # Helper: push a byte value
    def push8(val):
        return bytes([0x10, val & 0xFF])

    # Console address (word address for 0x7F000 byte address)
    CONSOLE_ADDR = 0x7F000 // 4  # = 0x1FC00

    # Output each message character by character
    for msg in messages:
        for ch in msg:
            # Push address
            code += push32(CONSOLE_ADDR)
            # Push character value
            code += push8(ord(ch))
            # Store: mem[address + 0] = value
            code += bytes([0x70])

    # After printing, set M=0 and IDLE (halt)
    code += bytes([0x00])  # Push 0
    code += bytes([0x83])  # SETM (M = 0)
    code += bytes([0x87])  # IDLE (halt with M=0)

    print(f"Generated M-code: {len(code)} bytes")
    print(f"Code words needed: {(len(code) + 3) // 4}")

    # Pack code bytes into 32-bit words (little-endian)
    code_words = []
    for i in range(0, len(code), 4):
        chunk = code[i:i+4]
        while len(chunk) < 4:
            chunk += b'\x00'  # Pad with NOP-like bytes
        word = struct.unpack('<I', chunk)[0]
        code_words.append(word)

    print(f"Code words: {len(code_words)}")

    # Place code at word 6 (words 0-5 are header, 6-131 are unused zeros)
    F = 6
    print(f"Code starts at word {F} (byte offset 0x{F*4:X})")

    # Write code into boot sector
    for i, word in enumerate(code_words):
        offset = (F + i) * 4
        if offset + 4 > 2048:
            print(f"ERROR: Code exceeds boot sector size at word {F + i}!")
            return None
        struct.pack_into('<I', boot, offset, word)

    # Update F in global frame: mem[433] = F = 6
    struct.pack_into('<I', boot, 433 * 4, F)

    # Keep the process descriptor intact (words 132-149 and 160+ area)
    # These contain G, L, PC, M, S, H and other boot structures

    print(f"\nBoot sector structure:")
    print(f"  P = mem[1] = 0x{struct.unpack_from('<I', boot, 4)[0]:08X}")
    print(f"  G = mem[144] = 0x{struct.unpack_from('<I', boot, 144*4)[0]:08X}")
    print(f"  L = mem[145] = 0x{struct.unpack_from('<I', boot, 145*4)[0]:08X}")
    print(f"  PC = mem[146] = 0x{struct.unpack_from('<I', boot, 146*4)[0]:08X}")
    print(f"  M = mem[147] = 0x{struct.unpack_from('<I', boot, 147*4)[0]:08X}")
    print(f"  S = mem[148] = 0x{struct.unpack_from('<I', boot, 148*4)[0]:08X}")
    print(f"  H = mem[149] = 0x{struct.unpack_from('<I', boot, 149*4)[0]:08X}")
    F_val = struct.unpack_from('<I', boot, 433*4)[0]
    print(f"  F = mem[G] = mem[433] = 0x{F_val:08X}")

    print(f"\nFirst code words at F={F}:")
    for i in range(min(10, len(code_words))):
        word = struct.unpack_from('<I', boot, (F+i)*4)[0]
        print(f"  mem[{F+i}] = 0x{word:08X}")

    # Generate VHDL initialization
    print(f"\nGenerating VHDL init_ram assignments...")
    vhdl_lines = []
    for i in range(512):  # 512 words = 2048 bytes
        word = struct.unpack_from('<I', boot, i * 4)[0]
        if word != 0:
            vhdl_lines.append(f"        temp({i}) := X\"{word:08X}\";")

    print(f"  Non-zero words: {len(vhdl_lines)}")

    return boot, vhdl_lines

if __name__ == '__main__':
    result = create_bootloader()
    if result:
        boot, vhdl_lines = result

        # Save binary
        with open('minimal_boot.bin', 'wb') as f:
            f.write(boot)
        print(f"\nSaved minimal_boot.bin ({len(boot)} bytes)")

        # Save VHDL init
        with open('minimal_boot_init.vhdl', 'w') as f:
            f.write("-- Minimal bootloader initialization\n")
            f.write("-- Prints messages and halts (no memory test)\n\n")
            for line in vhdl_lines:
                f.write(line + "\n")
        print(f"Saved minimal_boot_init.vhdl")
