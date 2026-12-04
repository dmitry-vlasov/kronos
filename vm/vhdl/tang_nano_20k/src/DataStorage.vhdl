-- FORK OF ../../onechipbook_kronos/src/DataStorage.vhdl for the Tang Nano 20K --
-- THE BYTE STORE (2026-11-29, ROADMAP direction 6). Register code 30 (rg_mwb,
-- free in the 5.0 core) as a z operand is a memory write like rg_mwr, of ONE
-- BYTE: y's low byte into byte xb_lane of the word at x + offset, where xb_lane
-- is the byte index the ALU latched on its last alu_add_xb (KronosALU.vhdl). The
-- microcode calls it mem_wbyte (Kronos.mkas); the cache does the merge
-- (DataCacheFM_split.vhdl, BYTEST in mk_datacache_split.py) and says whether it
-- can (bw_ok), which Kronos.vhdl turns into flag code 7 -- so a cache built
-- without byte stores sends the microcode back to its read-merge-write loops.
-- THE S CHECK FROM REGISTERS (2026-11-29, timing headroom; the lines marked S
-- CHECK). A write to S that exceeds H stalls a cycle and traps (40h). The check
-- compared z_bus -- for a load, the cache's read data straight from its block
-- RAMs -- so every build's critical path was RAM -> z_bus -> the 32-bit compare
-- -> ready -> stall -> everything. Now the compare takes z_alu (an ALU result:
-- a register) or, for an S LOADED from memory, d0_hold (the cache's latched
-- read word), one cycle later: the first cycle of an S load always waits
-- (s_hold), the second checks the latched word -- the same stall-then-trap as
-- before, a cycle later. The microcode loads S from memory in one place only:
-- restore_regs (every process switch), which costs that one cycle.
-- Kept board-local: the OneChipBook's core has no byte store, and its file is
-- compiled into the flashed host bitstream. Everything else is unchanged.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use work.Kronos_Types.all;
use work.uCmdBits.all;

-- Note: data on x_bus and y_bus is delayed 1 clock cycle relative to addresses.
-- Data and address transitions are synchronized by rasing edge of clock.

entity DataStorage is
    generic (
        address_size : in integer := 32;
        NINT         : positive := 4;               -- interrupt lines
        -- PREFETCH /= 0 (build.sh FETCH=1, direction 8 phase 2): the byte
        -- fetcher is src/Fetch.vhdl's FetchUnit -- a 2-word prefetch buffer
        -- whose OWN readiness replaces d1_ready in `ready`, so the core runs
        -- while the fetch side refills. Needs the PREFETCH=1 cache (stall-free
        -- port-1 acceptance). 0 = 5.0/cpu's InstructionFetch, as always.
        -- PREFETCH = 2 (build.sh NOBYP=1): the same fetcher with NOBYP = 1
        -- (i_ready without the landing bypass, see Fetch.vhdl).
        PREFETCH     : integer := 0);
    port (
        -- Wishbone interface
	adr_o   : out std_logic_vector(address_size - 1 downto 0);
        bl_o    : out std_logic_vector(1 downto 0);     -- burst reads: words - 1
	dat_i   : in std_logic_vector(31 downto 0);
	dat_o   : out std_logic_vector(31 downto 0);
	we_o    : out std_logic;
	cyc_o   : out std_logic;
	stb_o   : out std_logic;
	lock_o  : out std_logic;
	ack_i   : in std_logic;
	err_i   : in std_logic;
        -- Staged signals                                       to stage
        x_addr  : in std_logic_vector(4 downto 0);              -- R
	x_bus	: inout std_logic_vector(31 downto 0);          -- E
	x_ofs	: in std_logic_vector(4 downto 0);              -- E
        x_sreg  : in std_logic;                                 -- R
        y_addr  : in std_logic_vector(4 downto 0);              -- R
	y_bus	: inout std_logic_vector(31 downto 0);          -- E
        y_sreg  : in std_logic;                                 -- R
        z_addr  : in std_logic_vector(4 downto 0);              -- R
	z_bus	: in std_logic_vector(31 downto 0);             -- W
	z_mem	: out std_logic_vector(31 downto 0);            -- W
	z_mem_en: out std_logic;                                -- W
        z_sreg  : in std_logic;                                 -- R
        xb_lane : in std_logic_vector(1 downto 0);              -- E (BYTE STORE: the ALU's byte index)
        z_alu   : in std_logic_vector(31 downto 0);             -- W (S CHECK: z_bus's ALU half)
        bw_ok   : out std_logic;                                -- the cache does byte stores
        c_bus   : in std_logic_vector(7 downto 0);              -- R
        trap_mem: out std_logic;                                -- W
        trap_sh : out std_logic;                                -- W
        int_en  : out std_logic_vector(NINT-1 downto 0);        -- W+1
        -- Instructions bus
        i_bus   : out std_logic_vector(7 downto 0);             
        i_read  : in std_logic;
        i_error : out std_logic;
        -- IMM8 FUSE (PREFETCH only; tied off in lockstep)
        i_bus2  : out std_logic_vector(7 downto 0);
        i_ok2   : out std_logic;
        i_err2  : out std_logic;
        i_read2 : in std_logic := '0';
        i_fuse  : in std_logic := '0';
        -- BRANCH COMMITS (step 3; PREFETCH only, tied off in lockstep)
        i_ok2r  : out std_logic;
        i_bus3  : out std_logic_vector(7 downto 0);
        i_ok3   : out std_logic;
        i_err3  : out std_logic;
        i_take  : in std_logic := '0';
        i_hint  : in std_logic := '0';
        i_hdir  : in std_logic := '0';
        i_hras  : in std_logic := '0';
        i_rpush : in std_logic := '0';
        i_dec_pc: in std_logic;
        i_inc_pc: in std_logic;
        i_rst_pc: in std_logic;
        cmd_end : in std_logic;
        -- Misc
        ready   : out std_logic;
        stall   : in std_logic;
        trap    : in std_logic;
	clock	: in std_logic;
	reset	: in std_logic;
        clean_req : in std_logic := '0';                        -- the cache's clean walk (Kronos.vhdl)
        clean_ok  : out std_logic;                              -- ...which this cache has
        -- DEBUG (2026-11-29, the 54 MHz hang): outputs only
        dbg_pc  : out std_logic_vector(23 downto 0);            -- the fetch PC
        dbg_dc  : out std_logic_vector(7 downto 0);             -- the cache's two port states
        dbg_rdy : out std_logic_vector(1 downto 0));            -- perf banks 2/3: d0_ready & the fetch's ready

end DataStorage;

architecture Behaviour of DataStorage is

    constant rg_mwb : std_logic_vector(4 downto 0) := "11110";   -- 30: BYTE STORE
    signal a0_byte  : std_logic;

    signal a0_bus   : std_logic_vector(31 downto 0);
    signal a0_read  : std_logic;
    signal a0_write : std_logic;
    signal d0_error : std_logic;
    signal d0_ready : std_logic;
    signal mem_dat  : std_logic;
    signal wr_pc    : std_logic;
    signal wr_f     : std_logic;
    signal wr_tlb   : std_logic;
    signal wr_base  : std_logic;
    signal pc_out   : std_logic_vector(23 downto 0);
    signal y_addr1  : std_logic_vector(4 downto 0);
    signal y_sreg1  : std_logic;
    signal z_addr1  : std_logic_vector(4 downto 0);
    signal z_addr2  : std_logic_vector(4 downto 0);
    signal z_sreg1  : std_logic;
    signal z_sreg2  : std_logic;
    signal h_reg    : std_logic_vector(31 downto 0);
    signal trap1    : std_logic;
    signal rg_s_chk : std_logic;
    signal rg_s_err : std_logic;
    signal d0_hold  : std_logic_vector(31 downto 0);   -- S CHECK: the cache's latched read word
    signal s_wr     : std_logic;                       -- S CHECK: this W stage writes S...
    signal s_hold   : std_logic;                       -- ...from memory, first cycle: wait
    signal s_ld_w   : std_logic := '0';                -- ...the cycle after: d0_hold has it
    signal s_src    : std_logic_vector(31 downto 0);   -- the value written, from a register
    signal s_over   : std_logic;                       -- S > H

    signal x_regs0  : std_logic_vector(31 downto 0);
    signal y_regs0  : std_logic_vector(31 downto 0);
    signal x_regs1  : std_logic_vector(31 downto 0);
    signal y_regs1  : std_logic_vector(31 downto 0);
    signal x_bypass : boolean;
    signal y_bypass : boolean;
    signal regs_we0 : std_logic;
    signal regs_we1 : std_logic;

    signal a1_bus   : std_logic_vector(31 downto 0);
    signal a1_read  : std_logic;
    signal d1_out   : std_logic_vector(31 downto 0);
    signal d1_error : std_logic;
    signal d1_ready : std_logic;
    signal d1_vld   : std_logic;                      -- BURST: per-word strobes
    signal d1_last  : std_logic;
    signal a1_blen  : std_logic_vector(1 downto 0);   -- the fetch's burst ask
    signal i_ready_s: std_logic;                       -- PREFETCH (see `ready`)

    signal x_bus0   : std_logic_vector(31 downto 0);
    signal y_bus0   : std_logic_vector(31 downto 0);

    -- synthesis translate_off
    signal x_addr1  : std_logic_vector(4 downto 0);
    signal x_sreg1  : std_logic;
    -- synthesis translate_on

begin

    -- synthesis translate_off
    print_trace : process (clock) 
	variable ln : line;
    begin
	if trace and clock'event and clock = '1' then
            x_addr1 <= x_addr;
            x_sreg1 <= x_sreg;
	    write(ln, "X[");
	    write_hex(ln, x_addr1);
	    write(ln, "]=");
	    write_hex(ln, x_bus);
	    write(ln, ", Y[");
	    write_hex(ln, y_addr1);
	    write(ln, "]=");
	    write_hex(ln, y_bus);
	    write(ln, ", Z[");
	    write_hex(ln, z_addr2);
	    write(ln, "]=");
	    write_hex(ln, z_bus);
	    write(ln, ", c_bus ");
	    write_hex(ln, c_bus);
	    writeline(std.textio.output, ln);
	end if;
    end process print_trace;
    -- synthesis translate_on

    d_cache : entity work.DataCache
        generic map(
            address_size => address_size)
	port map (
	    adr_o    => adr_o,
	    dat_i    => dat_i,
            dat_o    => dat_o,
	    we_o     => we_o,
            cyc_o    => cyc_o,
            stb_o    => stb_o,
            lock_o   => lock_o,
	    ack_i    => ack_i,
	    err_i    => err_i,
	    a0_bus   => a0_bus,
	    a0_read  => a0_read,
	    a0_write => a0_write,
	    a0_byte  => a0_byte,
	    a0_lane  => xb_lane,
	    bw_ok    => bw_ok,
	    a0_wtlb  => wr_tlb,
	    a0_wbase => wr_base,
	    d0_in    => y_bus,
	    d0_out   => z_mem,
	    d0_hold  => d0_hold,
	    d0_error => d0_error,
            d0_ready => d0_ready,
	    a1_bus   => a1_bus,
            a1_blen  => a1_blen,
            bl_o     => bl_o,
            d1_vld   => d1_vld,
            d1_last  => d1_last,
	    a1_read  => a1_read,
	    d1_out   => d1_out,
	    d1_error => d1_error,
            d1_ready => d1_ready,
            stall    => stall,
	    clock    => clock,
	    reset    => reset,
            clean_req => clean_req,
            clean_ok => clean_ok,
            dbg_st   => dbg_dc);

    dbg_pc <= pc_out;
    dbg_rdy <= d0_ready & i_ready_s;   -- perf_ctr banks 2/3 (the stall split): read by the top through a register

    g_fetch0 : if PREFETCH = 0 generate
        i_cache : entity work.InstructionFetch
            port map (
	        pc_inp  => z_bus,
                pc_out  => pc_out,
	        write_pc=> wr_pc,
	        write_f => wr_f,
                dec_pc  => i_dec_pc,
                inc_pc  => i_inc_pc,
                reset_pc=> i_rst_pc,
                cmd_end => cmd_end,
	        i_bus   => i_bus,
	        i_read  => i_read,
	        i_error => i_error,
	        a_bus   => a1_bus,
	        a_read  => a1_read,
	        d_bus   => d1_out,
	        d_error => d1_error,
                stall   => stall,
                trap    => trap,
	        clock   => clock,
	        reset   => reset);
        i_ready_s <= d1_ready;   -- lockstep: the port's state stalls the core
        a1_blen <= "00";         -- BURST: the lockstep fetcher never bursts
        i_bus2 <= (others => '0');   -- IMM8 FUSE: no second lane in lockstep
        i_ok2  <= '0';
        i_err2 <= '0';
        i_ok2r <= '0';               -- BRANCH COMMITS: no side slot either
        i_bus3 <= (others => '0');
        i_ok3  <= '0';
        i_err3 <= '0';
    end generate g_fetch0;

    g_fetch1 : if PREFETCH /= 0 generate
        i_cache : entity work.FetchUnit
            generic map (NOBYP => PREFETCH / 2)
            port map (
	        pc_inp  => z_bus,
                pc_out  => pc_out,
	        write_pc=> wr_pc,
	        write_f => wr_f,
                dec_pc  => i_dec_pc,
                inc_pc  => i_inc_pc,
                reset_pc=> i_rst_pc,
                cmd_end => cmd_end,
	        i_bus   => i_bus,
	        i_read  => i_read,
	        i_error => i_error,
                i_ready => i_ready_s,
                i_bus2  => i_bus2,                    -- IMM8 FUSE
                i_ok2   => i_ok2,                     -- IMM8 FUSE
                i_err2  => i_err2,                    -- IMM8 FUSE
                i_read2 => i_read2,                   -- IMM8 FUSE
                i_fuse  => i_fuse,                    -- IMM8 FUSE
                i_ok2r  => i_ok2r,                    -- BRANCH COMMITS
                i_bus3  => i_bus3,                    -- BRANCH COMMITS
                i_ok3   => i_ok3,                     -- BRANCH COMMITS
                i_err3  => i_err3,                    -- BRANCH COMMITS
                i_take  => i_take,                    -- BRANCH COMMITS
                i_hint  => i_hint,                    -- BRANCH COMMITS
                i_hdir  => i_hdir,                    -- BRANCH COMMITS
                i_hras  => i_hras,                    -- BRANCH COMMITS
                i_rpush => i_rpush,                   -- BRANCH COMMITS
	        a_bus   => a1_bus,
                a_blen  => a1_blen,                   -- BURST
	        a_read  => a1_read,
	        d_bus   => d1_out,
	        d_error => d1_error,
                d_ready => d1_ready,
                d_vld   => d1_vld,                    -- BURST
                d_last  => d1_last,                   -- BURST
                stall   => stall,
                trap    => trap,
	        clock   => clock,
	        reset   => reset);
    end generate g_fetch1;

    regs_block: for i in z_bus'range generate
    begin
         regs_block_a0: entity work.DistrRam
         port map (       D => z_bus(i),
                         WE => regs_we0,
                       WCLK => clock,
                          A => z_addr2(3 downto 0),
                       DPRA => x_addr(3 downto 0),
                        DPO => x_regs0(i));

         regs_block_a1: entity work.DistrRam
         port map (       D => z_bus(i),
                         WE => regs_we1,
                       WCLK => clock,
                          A => z_addr2(3 downto 0),
                       DPRA => x_addr(3 downto 0),
                        DPO => x_regs1(i));

         regs_block_b0: entity work.DistrRam
         port map (       D => z_bus(i),
                         WE => regs_we0,
                       WCLK => clock,
                          A => z_addr2(3 downto 0),
                       DPRA => y_addr(3 downto 0),
                        DPO => y_regs0(i));

         regs_block_b1: entity work.DistrRam
         port map (       D => z_bus(i),
                         WE => regs_we1,
                       WCLK => clock,
                          A => z_addr2(3 downto 0),
                       DPRA => y_addr(3 downto 0),
                        DPO => y_regs1(i));
    end generate regs_block;

    -- i_ready_s: lockstep = d1_ready (the port's state); PREFETCH = the fetch
    -- unit's own readiness (a wanted byte is missing), and port 1 refills
    -- while the core runs
    ready <= d0_ready and i_ready_s and rg_s_chk;

    regs_we0 <= not trap and not trap1 and not z_sreg2 and not z_addr2(4);
    regs_we1 <= not trap and not trap1 and not z_sreg2 and z_addr2(4);

    z_mem_en <= mem_dat;
    a0_bus <= x_bus + x_ofs;
    trap_mem <= mem_dat and d0_error;
    trap_sh <= rg_s_err;

    -- S CHECK (see the header): from registers only -- z_alu, or for a load the
    -- cache's latched word a cycle later; z_bus = z_alu whenever mem_dat = '0'
    s_wr   <= '1' when z_sreg2 = '0' and z_addr2 = rg_s else '0';
    s_hold <= s_wr and mem_dat and not s_ld_w;
    s_src  <= d0_hold when mem_dat = '1' else z_alu;
    s_over <= '1' when s_wr = '1' and s_hold = '0' and s_src > h_reg else '0';
    rg_s_chk <= '0' when s_hold = '1' else rg_s_err when s_over = '1' else '1';

    wr_f    <= not trap when z_sreg1 = '0' and z_addr1 = rg_f    else '0';
    wr_pc   <= not trap when z_sreg1 = '1' and z_addr1 = rg_pc   else '0';
    wr_tlb  <= not trap when z_sreg1 = '1' and z_addr1 = rg_tlb  else '0';
    wr_base <= not trap when z_sreg1 = '1' and z_addr1 = rg_base else '0';
    a0_read <= not trap when y_sreg1 = '1' and y_addr1 = rg_mrd  else '0';
    a0_write<= not trap when z_sreg1 = '1' and (z_addr1 = rg_mwr or z_addr1 = rg_mwb) else '0';
    a0_byte <= '1' when z_addr1 = rg_mwb else '0';     -- (with a0_write: the byte store)

    x_bus <= z_bus when x_bypass else x_bus0;
    y_bus <= z_bus when y_bypass else y_bus0;

    process (clock)
    begin
        if clock'event and clock = '1' then
            if stall = '0' then
                rg_s_err <= '0';
                s_ld_w <= '0';
            else
                if d0_ready = '1' and s_over = '1' then
                    rg_s_err <= '1';
                end if;
                if d0_ready = '1' and s_hold = '1' then      -- S CHECK: the load is in d0_hold
                    s_ld_w <= '1';
                end if;
            end if;
        end if;
    end process;

    addr_regs : process (clock)
    begin
	if clock'event and clock = '1' and stall = '0' then
            trap1 <= trap;
            mem_dat <= a0_read or a0_write;
	    z_addr1 <= z_addr;
	    z_addr2 <= z_addr1;
            z_sreg1 <= z_sreg;
            z_sreg2 <= z_sreg1;
            y_sreg1 <= y_sreg;
            y_addr1 <= y_addr;
	    x_bypass <= x_sreg = '0' and z_sreg1 = '0' and x_addr = z_addr1;
	    y_bypass <= y_sreg = '0' and z_sreg1 = '0' and y_addr = z_addr1;
            if trap = '0' and trap1 = '0' then
                if z_sreg2 = '1' and z_addr2 = rg_h then
                    h_reg <= z_bus;
                end if;
                if z_sreg2 = '0' and z_addr2 = rg_m then
                    -- OneChipBook: take the interrupt-enable mask from the LOW
                    -- bits of M, not 19..16.
                    --
                    -- This disk image's OS is built for the Kronos-3 VM, and
                    -- that VM gates interrupts on the low bits:
                    --     device/SIO traps 0Ch..3Eh   if (M & 0x1)
                    --     timer trap 1                if (M & 0x2)
                    -- Traced live from the running OS, the only M values it
                    -- ever writes are 800000F8h / 800000FBh / 00000003h -- it
                    -- toggles exactly bits 0 and 1 (the driver's di()/ei()),
                    -- and bits 19..16 are ZERO in every one of them. With the
                    -- stock mapping int_en is therefore permanently "0000", no
                    -- interrupt line can ever fire, and console input dies at
                    -- the login prompt: the OS enables the DL11 receive
                    -- interrupt, we assert cpu_ireq(0), and the CPU never takes
                    -- it -- so the OS never reads RBUF.
                    --
                    -- Lines 2 and 3 are device lines too (ATA / undef), so they
                    -- share bit 0; they are tied off at the top level anyway.
                    -- The 5.0 tree keeps the original mapping for Spartan-3,
                    -- which is why this is an OneChipBook-local copy.
                    int_en(0) <= z_bus(0);
                    int_en(1) <= z_bus(1);
                    int_en(2) <= z_bus(0);
                    int_en(3) <= z_bus(0);
                    for i in 4 to NINT-1 loop        -- more device lines: the host's VIRQ on 4
                        int_en(i) <= z_bus(0);
                    end loop;
                end if;
            end if;
            if x_sreg = '1' and x_addr = rg_io then
                x_bus0 <= "11111111111111111111000000000000";
            elsif x_sreg = '1' and x_addr = rg_pc then
                x_bus0 <= "00000000" & pc_out;
            elsif x_sreg = '1' and x_addr = rg_swap then
                x_bus0 <= x_bus;
            elsif x_sreg = '1' then
                x_bus0 <= "000000000000000000000000" & c_bus;
            elsif z_sreg2 = '0' and x_addr = z_addr2 then
                x_bus0 <= z_bus;
            elsif x_addr(4) = '0' then
                x_bus0 <= x_regs0;
            else
                x_bus0 <= x_regs1;
            end if;
            if y_sreg = '1' and y_addr = rg_nil then
                y_bus0 <= "01111111111111111111111110000000";
            elsif y_sreg = '1' and y_addr = rg_pc then
                y_bus0 <= "00000000" & pc_out;
            elsif y_sreg = '1' then
                y_bus0 <= "000000000000000000000000" & c_bus;
            elsif z_sreg2 = '0' and y_addr = z_addr2 then
                y_bus0 <= z_bus;
            elsif y_addr(4) = '0' then
                y_bus0 <= y_regs0;
            else
                y_bus0 <= y_regs1;
            end if;
        end if;
    end process addr_regs;

end Behaviour;

