#!/usr/bin/env python3

bits = "0000000000000011101000111000111111100011"
value = int(bits, 2)

print(f"Microcode at 0x0FA: {bits}")
print(f"Value: 0x{value:010X}")
print()

# Extract all fields
trap = (value >> 36) & 0xF
addr_field = (value >> 25) & 0x7FF
const_field = (value >> 25) & 0xFF
goto = (value >> 23) & 0x3
flag = (value >> 20) & 0x7
alu = (value >> 15) & 0x1F
reg_z = (value >> 10) & 0x1F
reg_y = (value >> 5) & 0x1F
reg_x = value & 0x1F

print(f"Bit fields:")
print(f"  trap (39:36)    = {trap:04b} = {trap}")
print(f"  addr (35:25)    = {addr_field:011b} = 0x{addr_field:03X} ({addr_field})")
print(f"  const (32:25)   = {const_field:08b} = 0x{const_field:02X} ({const_field})")
print(f"  goto (24:23)    = {goto:02b} = {goto} ({'CALL' if goto==1 else 'RET' if goto==2 else 'JMP' if goto==3 else '-'})")
print(f"  flag (22:20)    = {flag:03b} = {flag}")
print(f"  alu (19:15)     = {alu:05b} = {alu}")
print(f"  reg_z (14:10)   = {reg_z:05b} = 0x{reg_z:02X} (R{reg_z})")
print(f"  reg_y (9:5)     = {reg_y:05b} = 0x{reg_y:02X} (R{reg_y})")
print(f"  reg_x (4:0)     = {reg_x:05b} = 0x{reg_x:02X} (R{reg_x})")
print()

REGS = {
    0x03: "R03", 0x0F: "F", 0x1F: "CONST"
}

x_name = REGS.get(reg_x, f"R{reg_x:02X}")
y_name = REGS.get(reg_y, f"R{reg_y:02X}")
z_name = REGS.get(reg_z, f"R{reg_z:02X}")

print(f"Decoded:")
print(f"  {z_name} = ALU_{alu}({x_name}, {y_name}) | {'JMP' if goto==3 else 'UNK'} 0x{addr_field:03X} IF_{flag}")
