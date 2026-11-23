-- tb_gpu_dma -- the DMA engine on the real sdram20k (its write port) and the
-- strict SDRAM model, fed from a stand-in for kbus_regs' hardware-served packet
-- interface (a kbus_dpram holding the payload, hw_pkt / hw_hdr / hw_free as the
-- register block drives them). Checks, by reading the SDRAM back through the CPU
-- port: an addressed packet (channel 2) of 254 words, one that crosses a bank
-- boundary, a stream (channel 4) of three packets with DMA_ADR advancing, a
-- duplicate (same source and SEQ) dropped, out-of-range and empty packets
-- dropped, the counters, and the CPU port still served in between.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_gpu_dma is
end tb_gpu_dma;

architecture sim of tb_gpu_dma is
    constant PERIOD : time := 32407 ps;                 -- 30.857 MHz
    constant RDL : natural := 1;
    signal clk, dclk : std_logic := '0';
    signal reset : std_logic := '1';
    signal finished : boolean := false;
    -- the CPU port: driven by main (m) while main_busy, by the background cpu (c) otherwise
    signal adr, adr_m, adr_c : std_logic_vector(20 downto 0) := (others => '0');
    signal di, di_m, di_c, dout : std_logic_vector(31 downto 0) := (others => '0');
    signal we, we_m, we_c, stb, stb_m, stb_c, ack, ready : std_logic := '0';
    signal main_busy : std_logic := '0';
    -- the write port
    signal wr_req, wr_vld, wr_ack, wr_rdy, wr_done : std_logic;
    signal wr_adr : std_logic_vector(20 downto 0);
    signal wr_len : std_logic_vector(7 downto 0);
    signal wr_dat : std_logic_vector(31 downto 0);
    -- the device
    signal cke, csn, rasn, casn, wen : std_logic;
    signal dqm : std_logic_vector(3 downto 0);
    signal a : std_logic_vector(10 downto 0);
    signal ba : std_logic_vector(1 downto 0);
    signal dq : std_logic_vector(31 downto 0);
    -- the stand-in node
    signal hw_pkt, hw_free : std_logic := '0';
    signal hw_hdr, hw_q : std_logic_vector(31 downto 0) := (others => '0');
    signal hw_raddr : std_logic_vector(7 downto 0);
    signal pb_we : std_logic := '0';
    signal pb_wa : unsigned(7 downto 0) := (others => '0');
    signal pb_wd : std_logic_vector(31 downto 0) := (others => '0');
    -- registers
    signal reg_adr : std_logic_vector(1 downto 0) := "00";
    signal reg_di, reg_do : std_logic_vector(31 downto 0) := (others => '0');
    signal reg_stb, reg_we : std_logic := '0';
    signal fails : integer := 0;
    signal cpu_done : integer := 0;

    -- payload word k of packet p: a pure function
    function pw(p, k : integer) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned((p * 7919 + k * 104729 + 12345) mod 2 ** 30 + k, 32));
    end function;
begin
    clk  <= not clk after PERIOD / 2 when not finished else '0';
    dclk <= not clk;
    stb <= stb_m or stb_c;
    adr <= adr_m when stb_m = '1' else adr_c;
    di  <= di_m  when stb_m = '1' else di_c;
    we  <= we_m  when stb_m = '1' else we_c;

    ctl : entity work.sdram20k
        generic map (CLK_HZ => 30857142, T_INIT_US => 2)
        port map (clk => clk, reset => reset,
                  wb_adr => adr, wb_dat_i => di, wb_dat_o => dout, wb_we => we, wb_stb => stb, wb_cyc => stb,
                  wb_ack => ack, ready => ready, stat_req => open, stat_hit => open,
                  wr_req => wr_req, wr_adr => wr_adr, wr_len => wr_len, wr_dat => wr_dat, wr_vld => wr_vld,
                  wr_ack => wr_ack, wr_rdy => wr_rdy, wr_done => wr_done,
                  sd_cke => cke, sd_cs_n => csn, sd_ras_n => rasn, sd_cas_n => casn, sd_we_n => wen,
                  sd_dqm => dqm, sd_a => a, sd_ba => ba, sd_dq => dq);
    dev : entity work.sdram20k_model
        generic map (T_POWER => 2 us)
        port map (clk => dclk, cke => cke, cs_n => csn, ras_n => rasn, cas_n => casn, we_n => wen,
                  dqm => dqm, a => a, ba => ba, dq => dq);

    -- the packet buffer as kbus_regs holds it, read by the engine
    pbuf : entity work.kbus_dpram
        generic map (AW => 8, RD_LAT => RDL)
        port map (wclk => clk, we => pb_we, waddr => pb_wa, wdata => pb_wd,
                  rclk => clk, raddr => unsigned(hw_raddr), rdata => hw_q);

    dut : entity work.gpu_dma
        generic map (RD_LAT => RDL)
        port map (clk => clk, reset => reset,
                  reg_adr => reg_adr, reg_dat_i => reg_di, reg_dat_o => reg_do, reg_stb => reg_stb, reg_we => reg_we,
                  hw_pkt => hw_pkt, hw_hdr => hw_hdr, hw_raddr => hw_raddr, hw_q => hw_q, hw_free => hw_free,
                  wr_req => wr_req, wr_adr => wr_adr, wr_len => wr_len, wr_dat => wr_dat, wr_vld => wr_vld,
                  wr_ack => wr_ack, wr_rdy => wr_rdy, wr_done => wr_done);

    -- a CPU keeping the memory busy elsewhere while the DMA runs
    cpu : process
        variable n : integer := 0;
    begin
        wait until reset = '0';
        wait until rising_edge(clk) and ready = '1';
        wait for 50 us;
        while not finished loop
            wait until rising_edge(clk);
            if main_busy = '0' then
                adr_c <= std_logic_vector(to_unsigned(16#100000# + (n mod 4096), 21));
                di_c <= std_logic_vector(to_unsigned(n, 32)); we_c <= '1'; stb_c <= '1';
                wait until rising_edge(clk) and ack = '1';
                stb_c <= '0'; we_c <= '0';
                cpu_done <= cpu_done + 1; n := n + 1;
                wait for 7 * PERIOD;
            end if;
        end loop;
        wait;
    end process;

    main : process
        variable v : std_logic_vector(31 downto 0);
        variable bad : integer;
        procedure check(cond : boolean; msg : string) is
        begin
            if cond then report "PASS: " & msg severity note;
            else report "FAIL: " & msg severity note; fails <= fails + 1; end if;
        end procedure;
        -- take the CPU port: the background process finishes its access first
        procedure own_port is
        begin
            main_busy <= '1';
            wait until rising_edge(clk);
            wait until rising_edge(clk) and stb_c = '0';
        end procedure;
        procedure wreg(r : integer; val : integer) is
        begin
            wait until rising_edge(clk);
            reg_adr <= std_logic_vector(to_unsigned(r, 2)); reg_di <= std_logic_vector(to_unsigned(val, 32));
            reg_stb <= '1'; reg_we <= '1';
            wait until rising_edge(clk);
            reg_stb <= '0'; reg_we <= '0';
        end procedure;
        procedure rreg(r : integer; val : out std_logic_vector(31 downto 0)) is
        begin
            reg_adr <= std_logic_vector(to_unsigned(r, 2)); wait for 2 * PERIOD; val := reg_do;
        end procedure;
        -- a packet from node src, SEQ seq, on channel chan, len payload words:
        -- word 0 = address a0 when with_adr, data words pw(p, k) after it
        procedure packet(src, seq, chan, len : integer; with_adr : boolean; a0 : integer; p : integer) is
        begin
            for k in 0 to len - 1 loop
                wait until rising_edge(clk);
                pb_wa <= to_unsigned(k, 8); pb_we <= '1';
                if with_adr and k = 0 then pb_wd <= std_logic_vector(to_unsigned(a0, 32));
                elsif with_adr then pb_wd <= pw(p, k - 1);
                else pb_wd <= pw(p, k); end if;
            end loop;
            wait until rising_edge(clk);
            pb_we <= '0';
            hw_hdr <= "0000" & std_logic_vector(to_unsigned(seq, 4)) & std_logic_vector(to_unsigned(len, 8))
                      & std_logic_vector(to_unsigned(chan, 8)) & x"1" & std_logic_vector(to_unsigned(src, 4));
            hw_pkt <= '1';                              -- flags 0, SEQ, LEN, CHAN, dst 1, src
            wait until rising_edge(clk) and hw_free = '1';
            hw_pkt <= '0';                              -- as kbus_regs drops it on hw_free
            wait for 6 * PERIOD;
        end procedure;
        -- read n words at a0 through the CPU port and compare with pw(p, k0 + k)
        procedure verify(a0, n, p, k0 : integer; tag : string) is
        begin
            bad := 0;
            own_port;
            for k in 0 to n - 1 loop
                wait until rising_edge(clk);
                adr_m <= std_logic_vector(to_unsigned(a0 + k, 21)); we_m <= '0'; stb_m <= '1';
                wait until rising_edge(clk) and ack = '1';
                stb_m <= '0';
                if dout /= pw(p, k0 + k) then
                    bad := bad + 1;
                    if bad <= 3 then report "  mismatch " & tag & " word " & integer'image(k) severity note; end if;
                end if;
            end loop;
            check(bad = 0, tag & ": " & integer'image(n) & " words right, " & integer'image(bad) & " wrong");
            main_busy <= '0';
        end procedure;
    begin
        wait for 3 * PERIOD; reset <= '0';
        wait until rising_edge(clk) and ready = '1';
        wait for 60 us;                                 -- the background CPU is running by now

        -- 1. an addressed packet of 1 + 254 words to 1B8000h
        packet(0, 1, 2, 255, true, 16#1B8000#, 1);
        verify(16#1B8000#, 254, 1, 0, "channel 2, 254 words at 1B8000h");
        rreg(1, v); check(unsigned(v(15 downto 0)) = 1 and unsigned(v(23 downto 16)) = 0 and unsigned(v(31 downto 24)) = 0,
                          "one packet, nothing dropped");
        rreg(2, v); check(unsigned(v) = 254, "254 words counted");

        -- 2. the same source, the same SEQ: a retry, dropped; the memory keeps the first
        packet(0, 1, 2, 255, true, 16#1B8000#, 2);
        verify(16#1B8000#, 254, 1, 0, "duplicate dropped: memory unchanged");
        rreg(1, v); check(unsigned(v(31 downto 24)) = 1, "duplicate counted");

        -- 3. across a bank boundary (column FF -> 00 of the next bank)
        packet(0, 2, 2, 255, true, 16#1B80F0#, 3);
        verify(16#1B80F0#, 254, 3, 0, "channel 2 across the bank boundary at 1B8100h");

        -- 4. a stream: DMA_ADR set, three packets of 255, 255 and 190 words
        wreg(0, 16#1C0000#);
        packet(0, 3, 4, 255, false, 0, 4);
        packet(0, 4, 4, 255, false, 0, 5);
        packet(0, 5, 4, 190, false, 0, 6);
        verify(16#1C0000#, 255, 4, 0, "stream packet 1");
        verify(16#1C00FF#, 255, 5, 0, "stream packet 2");
        verify(16#1C01FE#, 190, 6, 0, "stream packet 3");
        rreg(0, v); check(unsigned(v(20 downto 0)) = 16#1C0000# + 700, "DMA_ADR advanced by 700");
        rreg(1, v); check(unsigned(v(15 downto 0)) = 5, "five packets written");
        rreg(2, v); check(unsigned(v) = 254 + 254 + 700, "words counted");

        -- 5. out of range: below the GPU's memory, and running past its top
        packet(0, 6, 2, 100, true, 16#100000#, 7);
        packet(0, 7, 2, 255, true, 16#1F3F80#, 8);
        rreg(1, v); check(unsigned(v(23 downto 16)) = 2 and unsigned(v(15 downto 0)) = 5, "two out-of-range packets dropped");
        own_port;
        wait until rising_edge(clk);
        adr_m <= std_logic_vector(to_unsigned(16#1F3F80#, 21)); we_m <= '0'; stb_m <= '1';
        wait until rising_edge(clk) and ack = '1';
        stb_m <= '0';
        check(dout /= pw(8, 0), "(control) the out-of-range packet did not land");
        main_busy <= '0';
        -- 6. the address alone = the hardware SETADR; an empty stream packet is dropped
        packet(0, 8, 2, 1, true, 16#1B8400#, 9);
        rreg(0, v); check(unsigned(v(20 downto 0)) = 16#1B8400#, "an address-only channel-2 packet set DMA_ADR");
        packet(0, 9, 4, 0, false, 0, 9);
        rreg(1, v); check(unsigned(v(23 downto 16)) = 3 and unsigned(v(15 downto 0)) = 6, "the empty stream packet dropped, the SETADR counted");
        packet(0, 10, 4, 32, false, 0, 11);
        verify(16#1B8400#, 32, 11, 0, "a stream after the SETADR packet");
        -- 7. the stream again after a write to DMA_ADR by the CPU
        wreg(0, 16#1BC000#);
        packet(0, 11, 4, 64, false, 0, 10);
        verify(16#1BC000#, 64, 10, 0, "stream restarted at 1BC000h");
        rreg(0, v); check(unsigned(v(20 downto 0)) = 16#1BC000# + 64, "DMA_ADR advanced by 64");
        check(cpu_done > 100, "the CPU port kept being served (" & integer'image(cpu_done) & " accesses)");
        wait for 1 us;
        finished <= true;
        wait for 1 us;
        report "cpu accesses " & integer'image(cpu_done) severity note;
        if fails = 0 then report "ALL PASS" severity note;
        else report integer'image(fails) & " FAILED" severity note; end if;
        stop;
    end process;
end sim;
