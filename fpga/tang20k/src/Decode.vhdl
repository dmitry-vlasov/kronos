-- FORK OF ../../../vm/vhdl/5.0/cpu/Decode.vhdl -- adds ONE synthesis attribute (see the
-- `syn_ramstyle` note on `stack` below) and, behind generic FUSE (direction 8
-- phase 2 step 2, doc/PIPELINE.md 4.1), THE IMM8 FUSE. Kept board-local rather
-- than editing the shared file, which is compiled into the flashed-and-validated
-- OneChipBook bitstream.
--
-- THE IMM8 FUSE (FUSE=1, needs the FetchUnit's second lane -- build.sh FUSE=1):
-- µwords of the shape [ ... y_imm8 ... goto=ret ] finish their instruction and
-- hop to the shared `ret` skid word, whose only job is dispatching the next
-- opcode -- a whole cycle per LIB/LLA/LGA/LSA/ENTR and per not-taken JSFC/JSBC
-- (their offset-eating words). With the fetch unit serving the byte AFTER the
-- literal on i_bus2, such a word can dispatch in ITS OWN cycle: u_adr takes
-- "111" & i_bus2, cmd_end fires, i_read2 consumes both bytes (pc += 2), and
-- the skid is skipped. The fused word becomes exactly a 1-µword instruction,
-- which this machine runs back to back all day. Rules:
--   * the fuse set is STATIC, derived from the shared microcode (which is NOT
--     edited): FUSE_OP marks dispatch-table opcodes, FUSE_A1..A3 the goto/
--     fall_back-reached eat words; sim/check_fuse.py re-derives both from
--     Kronos.mkas and fails if these constants drift;
--   * fusing is OPPORTUNISTIC: it needs i_ok2 (the byte is already buffered),
--     i_error = i_err2 = '0', and no pending interrupt dispatch -- otherwise
--     the word runs UNFUSED exactly as today (goto=ret), so no new stall,
--     no new error path, and interrupt latency keeps its dispatch points
--     (an interrupt at a fused dispatch vectors exactly like at `ret`);
--   * the fused word's goto="10" side effects are suppressed (speculation
--     stays down; addr_jump is dead without speculation).
--
-- THE BRANCH COMMITS (TAKE=1, direction 8 phase 2 step 3 -- build.sh TAKE=1,
-- needs FUSE). A short conditional jump resolves while 0x71B/0x71F executes
-- under live speculation (`flag` then holds the dispatch word's own test --
-- the relay word's whole purpose). Today the machine then walks 2 more delay
-- words (taken) or falls back to the eat word (not taken). With the fetch
-- unit's lanes both outcomes can dispatch IN the resolve cycle:
--   * NOT TAKEN (nt_go): the stream's own bytes are the fall-through -- i_bus
--     is the offset, i_bus2 the next opcode. Dispatch on i_bus2, consume both
--     (i_read2/i_fuse, the imm8 fuse's exact mechanics): 4 cycles -> 3, and
--     the fall_back stall never happens. Uses the REGISTERED-ONLY i_ok2r so
--     the flag term never chains behind the landing bypass.
--   * TAKEN (take_go): the jump's own dispatch cycle hinted the fetch
--     (i_hint/i_hdir -- opcodes 1A/1B/1E/1F, offset on i_bus2), which
--     prefetched the target word into a SIDE SLOT. If it landed clean and
--     still belongs to this jump (i_ok3), dispatch its byte (i_bus3) and
--     commit the stream switch (i_take): 5 cycles -> 3. The executing
--     0x71B/0x71F word is a pure-control word; its inc/dec_pc is suppressed
--     by the fetch on i_take/i_fuse, its goto="10" speculation here.
--   * both are OPPORTUNISTIC like the fuse: any missing condition (byte not
--     buffered, side not landed, interrupt, trap, error) falls back to
--     today's path bit-exactly. An interrupt vectors at the `ret`-equivalent
--     dispatch points exactly as before.
-- RTN dispatches fire i_hras instead: the fetch pops its 4-entry return-
-- address stack (pushed at cl_m, i_rpush) and prefetches the predicted
-- return point; the REDIRECT five cycles later adopts the side word if the
-- address matches (FetchUnit's adopt) -- a pure I-miss hider, no commit.
-- The opcode patterns and cl_m's address are locked by sim/check_take.py.

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use work.uCmdBits.all;
use work.Kronos_Types.all;

entity Decode is
    generic (
        NINT    : positive := 4;                      -- interrupt lines (the OneChipBook uses 5)
        FUSE    : integer := 0;                       -- the imm8 fuse (needs PREFETCH)
        TAKE    : integer := 0);                      -- the branch commits (needs FUSE)
    port (
	i_bus	: in std_logic_vector(7 downto 0);
	i_read	: out std_logic;
        -- the imm8 fuse (FUSE=1): the FetchUnit's second lane
        i_bus2  : in std_logic_vector(7 downto 0) := (others => '0');
        i_ok2   : in std_logic := '0';
        i_err2  : in std_logic := '0';
        i_read2 : out std_logic;
        i_fuse  : out std_logic;
        -- the branch commits (TAKE=1): the side slot's lane and the hints
        i_ok2r  : in std_logic := '0';   -- i_ok2 from registered slots only
        i_bus3  : in std_logic_vector(7 downto 0) := (others => '0');
        i_ok3   : in std_logic := '0';   -- side slot landed, clean, still armed
        i_err3  : in std_logic := '0';
        i_take  : out std_logic;         -- commit: dispatch the hinted target
        i_hint  : out std_logic;         -- dispatching a short jump: hint it
        i_hdir  : out std_logic;         -- '1' = backward (subtract the offset)
        i_hras  : out std_logic;         -- dispatching RTN: hint the RAS top
        i_rpush : out std_logic;         -- cl_m executes: push the return point
	i_dec_pc: out std_logic;
	i_inc_pc: out std_logic;
	i_rst_pc: out std_logic;
	i_error : in std_logic;
        cmd_end : out std_logic;
	u_cmd	: out std_logic_vector(ucmd_bits0);
        c_bus   : out std_logic_vector(7 downto 0);
        flag    : in std_logic;
        ready   : out std_logic;
        idle    : out std_logic;
        halt    : in std_logic;
        halted  : out std_logic;
        trap_stk: in std_logic;
        trap_mem: in std_logic;
        trap_sh : in std_logic;
        int_en  : in std_logic_vector(NINT-1 downto 0);
        int_rq  : in std_logic_vector(NINT-1 downto 0);
        rs_mode : in std_logic_vector(1 downto 0);
	clock   : in std_logic;
        stall   : in std_logic;
        trap    : in std_logic;
	reset   : in std_logic;
        -- DEBUG (2026-11-29, the 54 MHz hang): outputs only, left open where nobody looks
        dbg_uadr: out std_logic_vector(10 downto 0);   -- the microcode address
        dbg_int : out std_logic_vector(4 downto 0));   -- int_act, int_vec(2..0), idle1
end Decode;

architecture Behavioral of Decode is

    constant ChipScope : boolean := false;

    type stack_array is array(2 downto 0) of std_logic_vector(uadr_bits);

    signal u_cmd_i     : std_logic_vector(ucmd_bits);
    signal u_adr       : std_logic_vector(uadr_bits);
    signal addr_next   : std_logic_vector(uadr_bits);
    signal addr_jump   : std_logic_vector(uadr_bits);
    signal speculation : std_logic;
    signal fall_back   : std_logic;
    signal trap_rg     : std_logic_vector(3 downto 0);
    signal trapped     : std_logic;
    signal stk_size    : integer range stack_array'high + 1 downto 0 := 0;
    signal stack       : stack_array;
    -- NOTE: the two accesses to `stack` below are written as explicit case
    -- statements rather than `stack(stk_size)` / `stack(stk_size - 1)`.
    -- GowinSynthesis extracts the variable-indexed form as a RAM and gives it
    -- read-first semantics, which Gowin's true dual-port BSRAM does not
    -- implement; place-and-route then fails with
    --   ERROR (PA2122) : Not support (DPB) WRITE_MODE0 = 2'b10
    -- A `syn_ramstyle => "registers"` attribute did NOT stop the extraction.
    -- Three entries of 11 bits is 33 flip-flops -- a block RAM was never the
    -- right implementation. Both sites are guarded (read by `stk_size /= 0`,
    -- write by `stk_size /= stack_array'high + 1`), so the case statements are
    -- exactly equivalent to the indexed forms.
    signal en_rom      : std_logic;
    signal cmd_end_i   : std_logic;
    signal int_time_rs : std_logic;
    signal int_ck      : std_logic_vector(NINT-1 downto 0);
    signal int_vec     : std_logic_vector(2 downto 0);      -- lines 0..7 -> microcode 0x6E0 + 2*line
    signal int_act     : std_logic;
    signal idle0       : std_logic;
    signal idle1       : std_logic;
    signal cmd_imm     : std_logic_vector(3 downto 0);
    signal trap_vec    : std_logic_vector(3 downto 0);
    signal trap_vec_r  : std_logic_vector(3 downto 0);
    signal trap_vec_e  : std_logic_vector(3 downto 0);
    signal i_read_i    : std_logic;

    -- THE IMM8 FUSE: the sets below are derived from the shared microcode and
    -- cross-checked by sim/check_fuse.py -- change them only through it.
    -- FUSE_OP_HEX: opcodes whose dispatch word is [ .. y_imm8 .. goto=ret ]
    -- (LIB LLA LGA LSA ENTR); FUSE_A1..A3: fusable words reached by goto or
    -- fall_back (ret_skip1 and the not-taken eat words of JSFC/JSBC).
    constant FUSE_OP_HEX : string := "10 14 15 16 c9";
    constant FUSE_A1 : std_logic_vector(10 downto 0) := conv_std_logic_vector(16#142#, 11);
    constant FUSE_A2 : std_logic_vector(10 downto 0) := conv_std_logic_vector(16#155#, 11);
    constant FUSE_A3 : std_logic_vector(10 downto 0) := conv_std_logic_vector(16#15c#, 11);

    function fuse_op_map(s : string) return std_logic_vector is
        variable m    : std_logic_vector(255 downto 0) := (others => '0');
        variable v    : integer := 0;
        variable have : boolean := false;
    begin
        for i in s'range loop
            case s(i) is
                when '0' to '9' =>
                    v := v * 16 + (character'pos(s(i)) - character'pos('0'));
                    have := true;
                when 'a' to 'f' =>
                    v := v * 16 + (character'pos(s(i)) - character'pos('a') + 10);
                    have := true;
                when others =>
                    if have then m(v) := '1'; end if;
                    v := 0; have := false;
            end case;
        end loop;
        if have then m(v) := '1'; end if;
        return m;
    end fuse_op_map;
    constant FUSE_OP_TAB : std_logic_vector(255 downto 0) := fuse_op_map(FUSE_OP_HEX);

    signal fuse_cur : std_logic := '0';   -- the current µword is fusable
    signal fuse_next: std_logic;
    signal fuse_go  : std_logic;          -- ...and this cycle actually fuses

    -- THE BRANCH COMMITS: cl_m's µaddress (the RAS push point -- the word
    -- that stores rg_pc into every local/intermediate call frame), locked by
    -- sim/check_take.py like the fuse sets.
    constant TAKE_CLM : std_logic_vector(10 downto 0) := conv_std_logic_vector(16#36B#, 11);
    signal inc_pc_i : std_logic := '0';   -- the registered 0x71B/0x71F decodes,
    signal dec_pc_i : std_logic := '0';   -- internal so the commits can read them
    signal rpush_i  : std_logic := '0';
    signal disp_ibus: std_logic;          -- the clean opcode-dispatch arm is live
    signal nt_go    : std_logic;          -- resolve cycle, not taken: dispatch i_bus2
    signal take_go  : std_logic;          -- resolve cycle, taken: dispatch i_bus3

begin

    -- synthesis translate_off
    print_trace : process (clock)
	variable ln : line;
    begin
       	if trace and clock'event and clock = '1' then
            if speculation = '1' then
                write(ln, "Decode: ");
                write(ln, "speculation, ");
	        write(ln, "flag ");
	        write(ln, flag);
                writeline(std.textio.output, ln);
            end if;
            if fall_back = '1' then
                write(ln, "Decode: ");
                write(ln, "*** fall back ***");
                writeline(std.textio.output, ln);
            end if;
            if en_rom = '1' then
                write(ln, "Decode: ");
	        write(ln, "addr ");
	        write_hex(ln, u_adr);
	        write(ln, ", jump ");
	        write_hex(ln, addr_jump);
	        write(ln, ", next ");
	        write_hex(ln, addr_next);
                write(ln, ", ucmd(u_adr) ");
                write_hex(ln, u_cmd_i(ub_addr));
	        write(ln, ", stk size ");
	        write(ln, stk_size);
	        write(ln, ", reset ");
	        write(ln, reset);
	        write(ln, ", goto ");
	        write(ln, u_cmd_i(ub_goto));
                writeline(std.textio.output, ln);
                if cmd_end_i = '1' then
                    write(ln, "Decode: Command done");
	            write(ln, ", trap ");
	            write(ln, trap);
	            write(ln, ", i_bus ");
	            write_hex(ln, i_bus);
	            write(ln, ", i_error ");
	            write(ln, i_error);
                    writeline(std.textio.output, ln);
                end if;
            end if;
	end if;
    end process print_trace;
    -- synthesis translate_on

    chipscope_cores: if ChipScope generate
        component icon port (
            control0   : inout std_logic_vector(35 downto 0));
        end component;
        component ila port (
            control    : inout std_logic_vector(35 downto 0);
            clk        : in std_logic;
            data       : in std_logic_vector(31 downto 0);
            trig0      : in std_logic_vector(7 downto 0));
        end component;
        signal control : std_logic_vector(35 downto 0);
        signal data    : std_logic_vector(31 downto 0);
        signal trig    : std_logic_vector(7 downto 0);
    begin
        i_icon : icon port map (
            control0    => control);
        i_ila : ila port map (
            control   => control,
            clk       => clock,
            data      => data,
            trig0     => trig);
        data <= "00000" & flag & stall & reset & u_cmd_i(ub_goto) & addr_next & u_adr;
        trig <= "00" & stall & u_cmd_i(ub_reg_z);
    end generate;

    rom : entity work.Microcode
        port map (
            clock => clock,
            en    => en_rom,
            addr  => u_adr,
	    data  => u_cmd_i);

    en_rom <= not stall or fall_back;
    ready <= not fall_back and (not idle1 or int_act);
    idle <= idle1;

    -- THE IMM8 FUSE: fuse_next watches the µaddress being read -- a dispatch
    -- into a FUSE_OP opcode ("111" & opcode covers normal AND fused
    -- dispatches, so fusable instructions chain) or a hop/fall_back onto a
    -- fusable eat word. fuse_go then commits only when the second byte is
    -- served clean and no interrupt wants the dispatch slot; otherwise the
    -- word runs unfused, exactly as today. stk_size = 0 holds structurally
    -- at any dispatch-reached word, and is checked anyway.
    fuse_next <= '1' when FUSE /= 0 and
                     ((u_adr(10 downto 8) = "111" and
                       FUSE_OP_TAB(conv_integer(u_adr(7 downto 0))) = '1')
                      or u_adr = FUSE_A1 or u_adr = FUSE_A2 or u_adr = FUSE_A3)
                 else '0';
    fuse_go <= '1' when fuse_cur = '1' and i_ok2 = '1' and i_err2 = '0'
                        and i_error = '0' and stk_size = 0
               else '0';
    -- THE BRANCH COMMITS: the resolve cycle is "0x71B/0x71F executes under
    -- live speculation" -- inc_pc_i/dec_pc_i high with speculation up happens
    -- only on a conditional relay path into those words. `flag` then holds
    -- the dispatch word's own test, the same signal and cycle that decide
    -- fall_back. ORJMP/ANDJMP arrive down the SAME relay, but their eat
    -- word pops the stack ([x=rg_stk y_imm8 goto=ret] -- not taken drops
    -- the operand, taken keeps it), so skipping it leaks an E-stack entry
    -- per not-taken jump (found the hard way: the kernel's bitblt args
    -- went negative -> trap 4A -> the ROM monitor, 2026-12-02). The
    -- commits therefore require addr_jump -- which at the resolve cycle
    -- holds exactly the word fall_back would run -- to be one of the two
    -- PURE eat words (FUSE_A2/A3, locked with the fuse sets); check_take.py
    -- verifies those words really are side-effect-free. Both commits also
    -- refuse interrupts, traps, errors and reset -- the old path then runs
    -- bit-exactly.
    nt_go <= '1' when TAKE /= 0 and (inc_pc_i = '1' or dec_pc_i = '1')
                      and speculation = '1' and flag = '0'
                      and (addr_jump = FUSE_A2 or addr_jump = FUSE_A3)
                      and i_ok2r = '1' and i_err2 = '0' and i_error = '0'
                      and stk_size = 0 and int_act = '0'
                      and trap = '0' and reset = '0'
             else '0';
    take_go <= '1' when TAKE /= 0 and (inc_pc_i = '1' or dec_pc_i = '1')
                        and speculation = '1' and flag = '1'
                        and (addr_jump = FUSE_A2 or addr_jump = FUSE_A3)
                        and i_ok3 = '1' and i_err3 = '0'
                        and stk_size = 0 and int_act = '0'
                        and trap = '0' and reset = '0'
               else '0';
    i_take <= take_go;
    -- the hints, live in a clean dispatch-select cycle: the short jumps
    -- 1A/1B/1E/1F (bits 7..3 = 00011, bit 1 = 1; bit 2 = backward) ask for
    -- their target word, RTN (0xCA) for the RAS top. The fetch samples them
    -- on the dispatch edge and does the arithmetic itself.
    i_hint <= '1' when TAKE /= 0 and disp_ibus = '1'
                       and i_bus(7 downto 3) = "00011" and i_bus(1) = '1'
              else '0';
    i_hdir <= i_bus(2);
    i_hras <= '1' when TAKE /= 0 and disp_ibus = '1' and i_bus = x"CA" else '0';
    i_rpush <= rpush_i when TAKE /= 0 else '0';
    -- active only when the fused arm of addr_mx actually executes (reset and
    -- fall_back outrank it there; stall gates all consumption in the fetch)
    i_read2 <= '1' when (fuse_go = '1' and int_act = '0'
                         and reset = '0' and fall_back = '0')
                        or nt_go = '1' else '0';
    i_fuse  <= '1' when (fuse_go = '1' and reset = '0' and fall_back = '0')
                        or nt_go = '1' else '0';
    dbg_uadr <= u_adr;
    dbg_int  <= int_act & int_vec & idle1;
    -- nt_go pre-empts the not-taken fall_back: the dispatch happens THIS
    -- cycle instead, so neither the fall_back stall nor the eat-word hop
    -- runs. A trap's fall_back is never pre-empted (nt_go requires trap=0).
    fall_back <= (speculation and not flag and not nt_go)
                 or (trap and not trapped);
    i_read <= i_read_i;
    i_inc_pc <= inc_pc_i;
    i_dec_pc <= dec_pc_i;
    u_cmd <= u_cmd_i(ucmd_bits0);
    cmd_end <= cmd_end_i;

    int_logic : process (clock) 
    begin
        if clock'event and clock = '1' then
            -- every line is sampled each clock (level); line 1, the timer, is
            -- latched until its vector is taken (it wants a pulse)
            for i in 0 to NINT-1 loop
                if i /= 1 then int_ck(i) <= int_rq(i); end if;
            end loop;
            if int_rq(1) = '1' then
                int_ck(1) <= '1';
            elsif int_time_rs = '1' and stall = '0' then
                int_ck(1) <= '0';
            end if;
            if stall = '0' then
                idle1 <= idle0;
            end if;
            if stall = '0' or idle1 = '1' then
                -- the highest enabled line that is up wins (the last assignment)
                int_act <= '0';
                for i in 0 to NINT-1 loop
                    if int_ck(i) = '1' and int_en(i) = '1' then
                        int_vec <= conv_std_logic_vector(i, 3);
                        int_act <= '1';
                    end if;
                end loop;
            end if;
        end if;        
    end process int_logic;

    addr_mx : process (clock, reset, addr_next, addr_jump, fall_back, u_cmd_i, i_bus,
            trap, trap_vec_e, stack, stk_size, int_vec, int_act, i_error, rs_mode,
            fuse_go, i_bus2, nt_go, take_go, i_bus3)
        variable jump_time : boolean;
        variable jump_done : boolean;
        variable jump_ibus : boolean;
    begin
        jump_time := false;
        jump_done := false;
        jump_ibus := false;
        if reset = '1' then
            u_adr <= (u_adr'high downto 2 => '0') & rs_mode;
        elsif fall_back = '1' then
            if trap = '1' then
                u_adr <= "1101111" & trap_vec_e;
            else
                u_adr <= addr_jump;
            end if;
        elsif nt_go = '1' then
            -- THE NT COMMIT: the branch resolved not-taken this cycle; the
            -- fall-through opcode is already on the second lane (i_bus is the
            -- offset byte, i_bus2 the byte after). Dispatch it now -- i_read2
            -- consumes both bytes and i_fuse puts the trap shadow on the
            -- opcode, the imm8 fuse's exact mechanics. The executing
            -- 0x71B/0x71F word is pure control; the fetch drops its
            -- inc/dec_pc on i_fuse, speculation is suppressed below.
            jump_done := true;
            u_adr <= "111" & i_bus2;
        elsif take_go = '1' then
            -- THE TAKEN COMMIT: the branch resolved taken and the hinted
            -- target word sits in the fetch's side slot. Dispatch its byte;
            -- i_take tells the fetch to switch the stream to the side word
            -- (pc := target + 1, trap shadow on the target).
            jump_done := true;
            u_adr <= "111" & i_bus3;
        elsif fuse_go = '1' then
            -- THE IMM8 FUSE: this word consumes its literal (y_imm8, i_read)
            -- and its only sequencing is the hop to the `ret` skid -- dispatch
            -- HERE instead, on the byte after the literal (i_bus2, consumed by
            -- i_read2). An interrupt takes the slot exactly as it would at
            -- `ret`: the next opcode stays unconsumed for the handler's return.
            if int_act = '1' then
                jump_done := true;
                jump_time := int_vec = "001";
                u_adr <= "1101110" & int_vec & "0";
            else
                jump_done := true;
                u_adr <= "111" & i_bus2;
            end if;
        elsif u_cmd_i(ub_goto) = "00" then
            if stk_size /= 0 then
                case stk_size is
                    when 1      => u_adr <= stack(0);
                    when 2      => u_adr <= stack(1);
                    when others => u_adr <= stack(2);   -- stk_size = 3
                end case;
            elsif int_act = '1' then
                jump_done := true;
                jump_time := int_vec = "001";
                u_adr <= "1101110" & int_vec & "0";
            else
                jump_done := true;
                jump_ibus := true;
                if i_error = '1' then
                    u_adr <= "11011110000";
                else
                    u_adr <= "111" & i_bus;
                end if;
            end if;
        elsif u_cmd_i(ub_goto) = "01" or u_cmd_i(ub_goto) = "10" then
            u_adr <= u_cmd_i(ub_addr);
        else
            u_adr <= addr_next;
        end if; 
        if jump_time then
            int_time_rs <= '1';
        else
            int_time_rs <= '0';
        end if;
        if jump_ibus or u_cmd_i(ub_reg_y) = rg_imm then
            i_read_i <= '1';
        else
            i_read_i <= '0';
        end if;
        if jump_done then
            cmd_end_i <= '1';
        else
            cmd_end_i <= '0';
        end if;
        if jump_ibus then
            disp_ibus <= '1';
        else
            disp_ibus <= '0';
        end if;
    end process addr_mx;

    u_cmd_mx : process (u_cmd_i, i_bus, cmd_imm, trap_rg)
    begin
        if u_cmd_i(ub_reg_y) = rg_imm then
            -- TODO: need to handle i_error here
            c_bus <= i_bus;
        elsif u_cmd_i(ub_reg_x) = rg_imm then
            c_bus <= "0000" & cmd_imm;
        elsif u_cmd_i(ub_reg_x) = rg_trap then
            c_bus <= "0000" & trap_rg;
        elsif u_cmd_i(ub_goto) = "10" or u_cmd_i(ub_goto) = "01" then
            c_bus <= "00000000";    
        else
            c_bus <= u_cmd_i(ub_const);
        end if;
    end process u_cmd_mx;

    trap_register : process (clock)
    begin
       	if clock'event and clock = '1' and stall = '0' then
            if reset = '1' then
                trap_rg <= "0000";
            elsif trap = '1' then
                trap_rg <= '0' & trap_sh & trap_mem & trap_stk;
            elsif i_read_i = '1' and i_error = '1' then
                trap_rg <= "1000";
            end if;
        end if;
    end process trap_register;

    addr_next_register : process (clock)
    begin
       	if clock'event and clock = '1' and (stall = '0' or fall_back = '1') then
            addr_next <= u_adr + 1;
	end if;
    end process addr_next_register;

    addr_jump_register : process (clock)
    begin
       	if clock'event and clock = '1' and stall = '0' then
            if reset = '1' then
                stk_size <= 0;
                addr_jump <= (addr_jump'range => '0');
            else
                case u_cmd_i(ub_goto) is
                when "00" =>
                    -- return
                    if stk_size /= 0 then
                        stk_size <= stk_size - 1;
                    end if;
                when "01" =>
                    -- call
                    if stk_size /= (stack_array'high + 1) then
                        case stk_size is
                            when 0      => stack(0) <= addr_next;
                            when 1      => stack(1) <= addr_next;
                            when others => stack(2) <= addr_next;  -- stk_size = 2
                        end case;
                        stk_size <= stk_size + 1;
                    end if;
                when "10" =>
                    -- conditional goto
                    addr_jump <= addr_next;
                when others =>
                    null;
                end case;
                if u_cmd_i(ub_reg_z) = rg_drop_stk then
                    stk_size <= 0;
                end if;
            end if;
	end if;
    end process addr_jump_register;

    process (clock)
    begin
       	if clock'event and clock = '1' then
            if stall = '0' then
                if fuse_go = '1' or nt_go = '1' or take_go = '1' then
                    -- fuse: the word's goto=ret is dead; commits: the
                    -- executing 0x71B/0x71F's goto=return-jump1 must not
                    -- re-arm speculation past the resolved branch
                    speculation <= '0';
                elsif u_cmd_i(ub_goto) = "10" then
	            speculation <= '1'; -- conditional jump
                else
	            speculation <= '0';
                end if;
                trapped <= '0';
                if reset = '1' or cmd_end_i = '1' then
                    trap_vec <= "0000";
                elsif u_cmd_i(ub_trap) /= "0000" then
                    trap_vec <= u_cmd_i(ub_trap);
                end if;
                trap_vec_r <= trap_vec;
                trap_vec_e <= trap_vec_r;
            elsif fall_back = '1' then
                speculation <= '0';
                trapped <= trap;
            end if;
	end if;
    end process;

    process (clock)
    begin
       	if clock'event and clock = '1' and en_rom = '1' then
            fuse_cur <= fuse_next;   -- aligned with the ROM word u_adr names
            if u_adr = "11100011011" then
                inc_pc_i <= '1';
            else
                inc_pc_i <= '0';
            end if;
            if u_adr = "11100011111" then
                dec_pc_i <= '1';
            else
                dec_pc_i <= '0';
            end if;
            if u_adr = TAKE_CLM then
                rpush_i <= '1';      -- cl_m executes next cycle: push rg_pc
            else
                rpush_i <= '0';
            end if;
            if u_adr = "11111001010" or u_adr(10 downto 4) = "1111101" then
                i_rst_pc <= '1';
            else
                i_rst_pc <= '0';
            end if;
            if u_adr = "11110000111" then
                idle0 <= '1';
            else
                idle0 <= '0';
            end if;
            if u_adr(10 downto 8) = "111" then
                cmd_imm <= u_adr(3 downto 0);
                if u_adr(7 downto 0) = "10000001" then
                    halted <= '1';
                else
                    halted <= '0';
                end if;
            end if;
	end if;
    end process;

end Behavioral;
