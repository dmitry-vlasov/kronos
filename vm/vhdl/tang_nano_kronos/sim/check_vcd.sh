#!/bin/bash
echo "Checking key signals at key timestamps:"
echo ""
echo "Time         u_adr       stall  ready_d ready_s  reset"
echo "--------------------------------------------------------"

for time in 0 1000000000 1017500000 1054500000 2000000000; do
    u_adr=$(grep -A2000 "^#$time\$" kronos.vcd | grep "^b.*;\." | head -1 | awk '{print $1}' | sed 's/^b//')
    stall=$(grep -A2000 "^#$time\$" kronos.vcd | grep "^[01]C$" | head -1)
    ready_d=$(grep -A2000 "^#$time\$" kronos.vcd | grep "^[01]b$" | head -1)
    ready_s=$(grep -A2000 "^#$time\$" kronos.vcd | grep "^[01]c$" | head -1)
    reset=$(grep -A2000 "^#$time\$" kronos.vcd | grep "^[01]B$" | head -1)

    printf "%-12s %-11s %-6s %-7s %-7s %s\n" "$time" "$u_adr" "$stall" "$ready_d" "$ready_s" "$reset"
done
