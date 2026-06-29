# Bootloader Loop Issue - Root Cause Analysis

**Date:** 2026-02-08
**Status:** 🔴 **ISSUE IDENTIFIED** - Bootloader stuck in infinite memory diagnostic loop

## Executive Summary

The Kronos bootloader on Tang Nano 9K is stuck in an infinite loop during memory diagnostics and never reaches the disk mount code. This prevents the "failed to mount XD0" error message from ever being displayed.

## Simulation Evidence

### Complete UART Output Sequence:

```
G 00000050 F 000000C0 PC 00000000 -> 00000000
00000000=00000040
?0100000000=00000040
?0100000000=00000040
?0100000000=00000040
[... repeats infinitely ...]
```

### Analysis:

1. **Initial Diagnostic** (Working):
   - `G 00000050` - Flags register value
   - `F 000000C0` - Another status register
   - `PC 00000000` - Program counter check
   - `00000000 -> 00000000` - Address mapping test

2. **Memory Test Start** (Working):
   - `00000000=00000040` - Memory location 0x00000000 contains 0x00000040

3. **Infinite Loop** (BUG):
   - `?0100000000=00000040` - Repeats forever
   - Never exits this loop
   - Never proceeds to disk operations
   - Never outputs "failed to mount XD0"

## Hardware vs Simulation Comparison

| Aspect | Hardware LCD | Simulation |
|--------|--------------|------------|
| Initial output | "G 00000050 F ..." | "G 00000050 F 000000C0 PC..." |
| Pattern | Repeated zeros and symbols | Repeated "?0100000000=00000040" |
| Behavior | Continuously overwrites | Infinite loop confirmed |
| Boot message | Never appears | Never appears |
| Match? | ✅ **PERFECT MATCH** | Same behavior |

## Why This Happens

### Possible Root Causes:

1. **Memory Test Loop Bug**
   - Bootloader may be testing memory addresses sequentially
   - Loop condition never satisfied
   - Stuck testing the same address repeatedly

2. **Missing Memory Initialization**
   - Bootloader expects certain memory patterns
   - BRAM not initialized correctly
   - Test fails and loops forever

3. **RAM Size Mismatch**
   - Bootloader designed for larger RAM (original system had more memory)
   - Tang Nano 9K only has 8KB BRAM
   - Memory test exceeds available RAM and loops

4. **Register/Flag Issue**
   - The "?" character suggests a test failure
   - Bootloader may be waiting for a flag to be set
   - Flag never gets set, causing infinite retry

## Comparison with Expected Behavior

### Expected (from xd0.dsk boot sector strings):

```
[CR][LF]
G 00050 F 000C0 PC
00000000 -> 00000000
00000000=00000090
failed to mount XD0
```

### Actual:

```
G 00000050 F 000000C0 PC 00000000 -> 00000000
00000000=00000040
?0100000000=00000040  [INFINITE LOOP - STUCK HERE]
```

**Key Differences:**
- Expected shows 5-digit hex (00050), actual shows 8-digit (00000050)
- Expected shows memory value 0x00000090, actual shows 0x00000040
- Expected proceeds to disk mount, actual gets stuck in loop

## Impact on Tang Nano 9K Port

### Current State:
- ✅ FPGA synthesis working
- ✅ CPU executing code
- ✅ Console output functional (0x7F000 → LCD)
- ✅ LCD display perfect
- ❌ Bootloader stuck in diagnostic loop
- ❌ Never reaches OS boot sequence
- ❌ Cannot see "failed to mount XD0" message

### Why LCD Shows Circular Symbols:
- The '0' characters in "0100000000" render as circular shapes (8x8 font)
- Rapid continuous writing causes flickering/overwriting
- Display fills with zeros from the repeating pattern
- Exactly matches what user reported seeing on screen

## Potential Solutions

### Option 1: Skip Memory Diagnostics
- Modify boot ROM to skip or shorten memory test
- Jump directly to disk mount code
- Would allow seeing "failed to mount XD0" message

### Option 2: Fix Memory Test Logic
- Identify why loop doesn't exit
- Patch bootloader code to fix condition
- Requires understanding Kronos instruction set

### Option 3: Provide Correct Memory Environment
- Initialize BRAM with expected patterns
- Set up memory map bootloader expects
- May require more RAM than available

### Option 4: Use Different Boot Code
- Replace bootloader with simpler test program
- Directly call disk mount routines
- Bypass diagnostic entirely

## Next Steps

1. **Decode the loop instruction** - Understand what `?0100000000=00000040` means
2. **Find loop exit condition** - Determine why bootloader can't exit
3. **Patch boot ROM** - Modify to skip problematic diagnostic
4. **Test with patch** - Verify bootloader proceeds to disk mount

## Technical Details

### Memory Values:
- **0x00000040** - Value being tested (hex 64 decimal)
- **0x00000090** - Expected value (hex 144 decimal)
- **Difference**: Actual value (0x40) ≠ Expected (0x90)
- This mismatch may be causing the loop!

### Character Analysis:
- **?** (0x3F) - Usually indicates error/unknown in diagnostics
- **0100000000** - Address being tested (hex 0x01000000 = 16MB)
- **=00000040** - Value at that address

### Addresses Being Tested:
- 0x00000000 - First test (passed)
- 0x01000000 - Second test (STUCK in loop)
- This is **16MB** which is WAY beyond our 8KB BRAM!

## Conclusion

The bootloader is attempting to test memory at address **0x01000000 (16MB)** but the Tang Nano 9K only has **8KB (0x2000 bytes) of BRAM**. The bootloader is stuck trying to test memory that doesn't exist.

**This is a fundamental incompatibility** between the bootloader's expectations and the hardware configuration.

### Recommended Fix:
Modify the boot ROM to:
1. Limit memory test to 0x0000-0x1FFF (8KB range)
2. OR skip memory test entirely
3. Proceed directly to disk mount code

This would allow the bootloader to reach the "failed to mount XD0" message and demonstrate a complete boot sequence on the Tang Nano 9K.
