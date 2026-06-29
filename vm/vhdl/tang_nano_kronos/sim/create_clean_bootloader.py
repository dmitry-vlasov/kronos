#!/usr/bin/env python3
"""
Create a clean Kronos bootloader from scratch.

Based on the Kronos VM emulator (VM.cpp), the boot process is:
1. P = mem[1]  (process descriptor address)
2. G = mem[P+0]  (global frame pointer)
3. F = mem[G]  (code frame pointer - start of code segment)
4. code = &mem[F]  (code bytes start here)
5. L = mem[P+1]  (local frame pointer)
6. PC = mem[P+2]  (byte offset into code segment)
7. M = mem[P+3]  (interrupt mask)
8. S = mem[P+4]  (stack pointer)
9. H = mem[P+5]  (stack limit)
10. RestoreAStack: pop saved arithmetic stack from memory

M-code instruction set (from VM.cpp):
- 0x00-0x0F: Push(IR & 0xF)  - push small constant
- 0x10 xx:   Push(Next())     - push byte constant
- 0x12 b0 b1 b2 b3: Push(Next4())  - push 32-bit constant
- 0x1F xx:   PC -= Next()     - backward jump (unconditional)
- 0x70-0x7F: { i = Pop(); mem[Pop() + (IR&0xF)] = i; }  - store indirect
- 0x83:      SETM - M = Pop()
- 0x87:      IDLE - halt when M=0
- 0x88:      ADD
- 0x93:      IO 3 = printf("%c", Pop())

For the VHDL hardware, character output goes to bus address 0x7F000.
The CPU uses BYTE addressing on the bus. Word address = byte_addr / 4.
So 0x7F000 / 4 = 0x1FC00 is the word address for console output.

But wait - looking at the bus more carefully:
- wb_adr is the BYTE address from the CPU
- The CPU writes to address 0x7F000 directly
- In M-code, mem[] uses word addresses
- So mem[0x1FC00] would write to bus address 0x1FC00 * 4... no.

Let me check: the DataCache takes word addresses and generates bus transactions.
In the emulator, `mem[addr]` accesses word `addr`. The VHDL CPU's bus uses
the address_size parameter (19 bits). The word address goes through the cache
and TLB, and the resulting bus address is generated.

For uncached I/O:
- The bootloader probably uses the IO instruction (0x93 for output)
- Or it uses direct memory writes with TLB set to uncached mode

Actually, looking at the ORIGINAL bootloader output, it successfully writes
to 0x7F000. The simplest approach is to use IO 3 (opcode 0x93) which
is the direct character output in the emulator.

In the VHDL CPU, IO instructions are handled by microcode. Let me check
if IO 3 generates a bus transaction to the I/O port.
"""

import struct

def create_bootloader():
    """Create a clean bootloader from scratch."""

    boot = bytearray(2048)  # 512 words, all zeros

    # Memory layout:
    # Word 0: unused (first word)
    # Word 1: P = process descriptor address = 4
    # Word 2-3: unused
    # Word 4: G = global frame pointer = 10
    # Word 5: L = local frame pointer = 20
    # Word 6: PC = 0 (start of code)
    # Word 7: M = 0 (no interrupts)
    # Word 8: S = 30 (stack starts at word 30)
    # Word 9: H = 100 (stack limit)
    # Word 10: F = code frame pointer = 40
    # Words 11-19: global vars (unused)
    # Words 20-29: local vars (unused)
    # Words 30-39: stack area
    # Word 40+: CODE segment

    P = 4    # Process descriptor at word 4
    G = 10   # Global frame at word 10
    L = 20   # Local frame at word 20
    PC = 0   # Start at beginning of code
    M_val = 0  # No interrupt mask
    S = 30   # Stack pointer
    H = 100  # Stack limit
    F = 40   # Code frame at word 40

    # Also need: AStack save area at S
    # RestoreAStack reads mem[--S] = count, then pops 'count' values
    # So we need mem[S-1] = 0 (empty arithmetic stack)
    # Adjust: S points PAST the saved stack, so S=31 with mem[30]=0

    S = 31  # Stack pointer (one past the saved astack count)

    # Write process descriptor
    struct.pack_into('<I', boot, 1 * 4, P)     # mem[1] = P

    struct.pack_into('<I', boot, (P+0) * 4, G)   # mem[P+0] = G
    struct.pack_into('<I', boot, (P+1) * 4, L)   # mem[P+1] = L
    struct.pack_into('<I', boot, (P+2) * 4, PC)  # mem[P+2] = PC
    struct.pack_into('<I', boot, (P+3) * 4, M_val)  # mem[P+3] = M
    struct.pack_into('<I', boot, (P+4) * 4, S)   # mem[P+4] = S
    struct.pack_into('<I', boot, (P+5) * 4, H)   # mem[P+5] = H

    # Write global frame
    struct.pack_into('<I', boot, G * 4, F)       # mem[G] = F (code frame)

    # Write saved arithmetic stack (empty)
    # mem[S-1] = 0 (count of saved stack items)
    struct.pack_into('<I', boot, (S-1) * 4, 0)   # mem[30] = 0

    # Build M-code program
    code = bytearray()

    # Console output address: 0x7F000 (byte address on Wishbone bus)
    # The Kronos CPU sends the word address to the bus, which IS the byte address
    # since TLB is off at boot (base register = 0, tlb_off = '1')
    CONSOLE = 0x7F000

    # Helper functions for M-code
    def push32(val):
        """Push 32-bit constant: 0x12 b0 b1 b2 b3"""
        return bytes([0x12, val & 0xFF, (val >> 8) & 0xFF, (val >> 16) & 0xFF, (val >> 24) & 0xFF])

    def push8(val):
        """Push byte constant: 0x10 xx"""
        return bytes([0x10, val & 0xFF])

    # Write characters to console using memory-mapped I/O
    # mem[CONSOLE] = char_value
    # M-code: push addr, push value, 0x70 (store [Pop()+0] = Pop())
    messages = [
        "#booter: too small memory\r\n",
        "failed to mount XD0\r\n",
    ]

    for msg in messages:
        for ch in msg:
            code += push32(CONSOLE)        # Push console address
            code += push8(ord(ch))         # Push character
            code += bytes([0x70])          # Store: mem[Pop()+0] = Pop()

    # Halt: set M=0 then IDLE
    code += bytes([0x00])  # Push 0
    code += bytes([0x83])  # SETM (M = 0)
    code += bytes([0x87])  # IDLE (halt with M=0)

    print(f"Generated M-code: {len(code)} bytes ({(len(code)+3)//4} words)")
    print(f"Code starts at word {F} (byte offset 0x{F*4:X})")

    # Pack code into 32-bit words
    for i in range(0, len(code), 4):
        chunk = code[i:i+4]
        while len(chunk) < 4:
            chunk += b'\x00'
        word = struct.unpack('<I', chunk)[0]
        word_idx = F + i // 4
        if word_idx >= 512:
            print(f"ERROR: Code exceeds 2048 bytes at word {word_idx}")
            return None
        struct.pack_into('<I', boot, word_idx * 4, word)

    print(f"\nBoot sector structure:")
    print(f"  mem[1] = P = {P}")
    print(f"  mem[P+0] = G = {G}")
    print(f"  mem[P+1] = L = {L}")
    print(f"  mem[P+2] = PC = {PC}")
    print(f"  mem[P+3] = M = {M_val}")
    print(f"  mem[P+4] = S = {S}")
    print(f"  mem[P+5] = H = {H}")
    print(f"  mem[G] = F = {F}")
    print(f"  mem[S-1] = 0 (empty astack)")

    # Generate VHDL init
    vhdl_lines = []
    for i in range(512):
        word = struct.unpack_from('<I', boot, i * 4)[0]
        if word != 0:
            vhdl_lines.append(f"        temp({i}) := X\"{word:08X}\";")

    print(f"\nNon-zero words: {len(vhdl_lines)}")
    print(f"\nFirst code words:")
    for i in range(min(5, (len(code)+3)//4)):
        w = struct.unpack_from('<I', boot, (F+i)*4)[0]
        print(f"  temp({F+i}) = 0x{w:08X}")

    return boot, vhdl_lines

if __name__ == '__main__':
    result = create_bootloader()
    if result:
        boot, vhdl_lines = result

        with open('clean_boot.bin', 'wb') as f:
            f.write(boot)
        print(f"\nSaved clean_boot.bin ({len(boot)} bytes)")

        with open('clean_boot_init.vhdl', 'w') as f:
            f.write("-- Clean minimal bootloader\n")
            f.write("-- Prints messages using IO 3 and halts\n\n")
            for line in vhdl_lines:
                f.write(line + "\n")
        print(f"Saved clean_boot_init.vhdl")
