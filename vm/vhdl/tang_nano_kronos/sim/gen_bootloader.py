#!/usr/bin/env python3
"""Generate VHDL init_ram lines for PUSH32-based bootloader.

Kronos bus uses WORD addresses. Console output at word address 0x7F000.

Each character: PUSH32(0x7F000) + PUSH8(char) + STORE = 8 bytes = 2 words.
  Word N:   0x07F00012  (bytes: 0x12, 0x00, 0xF0, 0x07 = PUSH32 first 4 bytes)
  Word N+1: 0x70XX1000  (bytes: 0x00, 0x10, XX, 0x70 = last byte + PUSH8 + char + STORE)

Halt: 0x00878300 (bytes: 0x00, 0x83, 0x87, 0x00 = PUSH 0, SETM, IDLE)
"""

messages = [
    "#booter: too small memory\r\n",
    "failed to mount XD0\r\n",
]

START_WORD = 6  # Code starts at word 6 (after boot header at words 0-5)

word_idx = START_WORD
for msg in messages:
    for ch in msg:
        char_hex = f"{ord(ch):02X}"
        print(f"        temp({word_idx}) := X\"07F00012\";  -- PUSH32 0x7F000")
        print(f"        temp({word_idx+1}) := X\"70{char_hex}1000\";  -- PUSH8 '{ch}' (0x{char_hex}) + STORE")
        word_idx += 2

print(f"        temp({word_idx}) := X\"00878300\";  -- HALT: push 0, SETM, IDLE")
print(f"\n-- Code uses words {START_WORD} to {word_idx} ({word_idx - START_WORD + 1} words)")
print(f"-- Total characters: {sum(len(m) for m in messages)}")
