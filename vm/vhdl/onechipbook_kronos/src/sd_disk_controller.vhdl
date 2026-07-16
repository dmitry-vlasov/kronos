library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- SD-backed disk controller for the OneChipBook Kronos (milestone M3b).
--
-- One block owns the microSD card and provides both:
--   1. BOOT: after reset (and once the card is ready) it auto-loads the first
--      BOOT_SECTORS sectors into SDRAM at word 0 and raises boot_done -- this
--      replaces sd_boot_loader + bridge from M3a.
--   2. The Kronos "io2" (opcode 0x92) disk operations, VM-compatible
--      (vm/int/src/VM.cpp DiskOperation): the new microcode pops the io2
--      arguments and writes them into the registers below, then polls STATUS.
--
-- Registers (CPU I/O page, word offsets relative to 0x7F010):
--   +0  SEC    (w) 512-byte sector number (VM seeks sector*512)
--   +1  ADR    (w) unused by io2 (microcode keeps the target address); kept
--                  writable for debug
--   +2  LEN    (w) length in BYTES
--   +3  CMD    (w) VM op: 1 mount, 2 dismount, 3 getsize4kb, 4 read,
--                  5 write, 6 gettime  -- writing starts the operation
--       STATUS (r) bit0 = busy
--   +4  RESULT (r) result of the last op (valid at FLAGS.done): 1 ok, 0 fail
--   +5  FLAGS  (r) bit0 = data word available, bit1 = op done
--   +6  DSK    (w) disk number (only 0 is backed; others fail)
--   +7  DATA   (r) next data word; reading it consumes the word
--
-- CACHE COHERENCE is why data flows through the DATA register: the CPU's
-- write-back DataCache (shared by the instruction port) would go stale or
-- flush dirty lines over DMA-written memory. Instead the io2 MICROCODE reads
-- DATA (I/O page = uncached, address bit31 set via rg_io) and stores each
-- word through the cache -- coherent for both data reads and instruction
-- fetches by construction. The Wishbone DMA master below is used ONLY for
-- the boot phase, when the CPU is still in reset and the cache is cold.
--
-- Op support: 1/2 -> success; 3 -> one DATA word = DISK_4KB; 4 -> reads
-- (LEN+511)/512 sectors from SEC and delivers LEN/4 words via DATA
-- (little-endian assembly, matching the VM's x86 memory layout); 5/6 -> fail
-- (read-only bring-up; SD write is a later milestone).
--
-- Pacing: SD bytes arrive ~1000 clocks apart at CLK_DIV=64 while the
-- microcode drain loop takes tens of clocks per word, so a single delivery
-- word suffices (dma_over flags violations of that assumption).

entity sd_disk_controller is
    generic (
        CLK_DIV      : integer := 64;    -- sd_reader SPI divider
        BOOT_SECTORS : integer := 4;     -- sectors auto-loaded to word 0 at reset
        DISK_4KB     : integer := 197    -- getsize4kb answer (xd0.dsk = 808960 B)
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;                      -- active high
        -- register interface (decoded strobe from the I/O page)
        reg_adr   : in  std_logic_vector(2 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;                      -- one pulse per access
        reg_we    : in  std_logic;
        -- DMA master (to the SDRAM arbiter; cyc = stb)
        dma_adr   : out std_logic_vector(18 downto 0);
        dma_dat   : out std_logic_vector(31 downto 0);
        dma_stb   : out std_logic;
        dma_we    : out std_logic;
        dma_ack   : in  std_logic;
        -- status
        boot_done : out std_logic;
        boot_fail : out std_logic;
        busy_o    : out std_logic;
        -- SD card SPI
        sd_clk    : out std_logic;
        sd_cs     : out std_logic;
        sd_mosi   : out std_logic;
        sd_miso   : in  std_logic
    );
end sd_disk_controller;

architecture rtl of sd_disk_controller is
    -- sd_reader
    signal rd_req   : std_logic := '0';
    signal lba      : std_logic_vector(31 downto 0) := (others => '0');
    signal s_data   : std_logic_vector(7 downto 0);
    signal s_dvalid : std_logic;
    signal s_ready  : std_logic;
    signal s_error  : std_logic;

    -- registers
    signal r_sec    : unsigned(31 downto 0) := (others => '0');
    signal r_adr    : unsigned(18 downto 0) := (others => '0');
    signal r_len    : unsigned(31 downto 0) := (others => '0');
    signal r_dsk    : unsigned(31 downto 0) := (others => '0');
    signal r_result : std_logic := '0';
    signal r_busy   : std_logic := '0';
    signal op_done  : std_logic := '0';
    signal dat_valid: std_logic := '0';
    signal dat_reg  : std_logic_vector(31 downto 0) := (others => '0');

    -- engine
    type st_t is (D_WAITCARD, D_BOOT, D_IDLE, D_DISPATCH,
                  R_REQ, R_DATA, R_NEXT, R_FINISH, D_SIZE, D_FAILED);
    signal st        : st_t := D_WAITCARD;
    signal booting   : std_logic := '1';
    signal boot_done_r : std_logic := '0';
    signal boot_fail_r : std_logic := '0';

    signal cur_sec   : unsigned(31 downto 0) := (others => '0');
    signal secs_left : unsigned(15 downto 0) := (others => '0');
    signal words_left: unsigned(15 downto 0) := (others => '0');
    signal wr_ptr    : unsigned(18 downto 0) := (others => '0');
    signal bcount    : integer range 0 to 3 := 0;
    signal sbyte_cnt : integer range 0 to 511 := 0;
    signal wbuf      : std_logic_vector(23 downto 0) := (others => '0');

    -- DMA skid buffer
    signal dma_pend  : std_logic := '0';
    signal dma_adr_r : unsigned(18 downto 0) := (others => '0');
    signal dma_dat_r : std_logic_vector(31 downto 0) := (others => '0');
    signal dma_over  : std_logic := '0';   -- overrun diagnostic (should never set)

    signal cmd_op    : unsigned(3 downto 0) := (others => '0');

    -- re-init the card after a failed read, so the caller's retry loop
    -- (the booter does REPEAT read UNTIL ok) gets a fresh attempt
    signal rdr_clear : std_logic := '0';
    signal rdr_reset : std_logic;
begin
    rdr_reset <= reset or rdr_clear;

    sd : entity work.sd_reader
        generic map (CLK_DIV => CLK_DIV)
        port map (clk => clk, reset => rdr_reset, rd_req => rd_req, lba => lba,
                  data => s_data, data_valid => s_dvalid, ready => s_ready, error => s_error,
                  sd_clk => sd_clk, sd_cs => sd_cs, sd_mosi => sd_mosi, sd_miso => sd_miso);

    boot_done <= boot_done_r;
    boot_fail <= boot_fail_r;
    busy_o    <= r_busy;

    dma_stb <= dma_pend;
    dma_we  <= '1';
    dma_adr <= std_logic_vector(dma_adr_r);
    dma_dat <= dma_dat_r;

    -- register reads (combinational)
    reg_dat_o <=
        (0 => r_busy, others => '0')                     when reg_adr = "011" else
        (0 => r_result, others => '0')                   when reg_adr = "100" else
        (1 => op_done, 0 => dat_valid, others => '0')    when reg_adr = "101" else
        dat_reg                                          when reg_adr = "111" else
        std_logic_vector(r_sec)                          when reg_adr = "000" else
        std_logic_vector(r_len(31 downto 0))             when reg_adr = "010" else
        (others => '0');

    process (clk)
    begin
        if rising_edge(clk) then
            rd_req <= '0';
            rdr_clear <= '0';
            if reset = '1' then
                st <= D_WAITCARD; booting <= '1';
                boot_done_r <= '0'; boot_fail_r <= '0';
                r_busy <= '1'; r_result <= '0';
                op_done <= '0'; dat_valid <= '0';
                dma_pend <= '0'; dma_over <= '0';
                r_sec <= (others => '0'); r_adr <= (others => '0');
                r_len <= (others => '0'); r_dsk <= (others => '0');
            else
                -- DMA completion (boot phase only)
                if dma_pend = '1' and dma_ack = '1' then
                    dma_pend <= '0';
                end if;

                -- reading DATA consumes the word (delivery below may override)
                if reg_stb = '1' and reg_we = '0' and reg_adr = "111" then
                    dat_valid <= '0';
                end if;

                -- register writes (allowed while idle; CMD dispatches)
                if reg_stb = '1' and reg_we = '1' and r_busy = '0' then
                    case reg_adr is
                        when "000" => r_sec <= unsigned(reg_dat_i);
                        when "001" => r_adr <= unsigned(reg_dat_i(18 downto 0));
                        when "010" => r_len <= unsigned(reg_dat_i);
                        when "110" => r_dsk <= unsigned(reg_dat_i);
                        when "011" =>
                            cmd_op <= unsigned(reg_dat_i(3 downto 0));
                            r_busy <= '1'; op_done <= '0';
                            dat_valid <= '0'; r_result <= '0';
                            st <= D_DISPATCH;
                        when others => null;
                    end case;
                end if;

                case st is
                    -- ---------------- boot: card init then sectors 0..N-1 to word 0
                    when D_WAITCARD =>
                        if s_error = '1' then
                            boot_fail_r <= '1'; st <= D_FAILED;
                        elsif s_ready = '1' then
                            if BOOT_SECTORS > 0 then
                                cur_sec    <= (others => '0');
                                secs_left  <= to_unsigned(BOOT_SECTORS, 16);
                                words_left <= to_unsigned(BOOT_SECTORS*128, 16);
                                wr_ptr     <= (others => '0');
                                st <= R_REQ;
                            else
                                booting <= '0'; boot_done_r <= '1';
                                r_busy <= '0'; st <= D_IDLE;
                            end if;
                        end if;

                    when D_BOOT =>          -- (unused placeholder state)
                        st <= D_IDLE;

                    when D_IDLE =>
                        null;               -- waiting for a CMD write

                    when D_DISPATCH =>
                        -- single SD card backs every disk unit the booter/OS
                        -- references (the VM boots with disk0=disk1=same image),
                        -- so serve any disk number rather than only unit 0.
                        if false then
                            r_result <= '0'; op_done <= '1'; r_busy <= '0'; st <= D_IDLE;
                        else
                            case to_integer(cmd_op) is
                                when 1 | 2 =>           -- mount / dismount
                                    r_result <= '1'; op_done <= '1'; r_busy <= '0'; st <= D_IDLE;
                                when 3 =>               -- getsize4kb: one DATA word
                                    dat_reg <= std_logic_vector(to_unsigned(DISK_4KB, 32));
                                    dat_valid <= '1';
                                    st <= D_SIZE;
                                when 4 =>               -- read LEN bytes from SEC
                                    if r_len = 0 then
                                        r_result <= '1'; op_done <= '1'; r_busy <= '0'; st <= D_IDLE;
                                    else
                                        cur_sec    <= r_sec;
                                        secs_left  <= resize(shift_right(r_len + 511, 9), 16);
                                        words_left <= resize(shift_right(r_len, 2), 16);
                                        wr_ptr     <= r_adr;
                                        st <= R_REQ;
                                    end if;
                                when others =>          -- write / gettime / unknown
                                    r_result <= '0'; op_done <= '1'; r_busy <= '0'; st <= D_IDLE;
                            end case;
                        end if;

                    when D_SIZE =>
                        if dat_valid = '0' then          -- size word consumed
                            r_result <= '1'; op_done <= '1'; r_busy <= '0'; st <= D_IDLE;
                        end if;

                    -- ---------------- sector read engine (boot + op 4)
                    when R_REQ =>
                        if s_error = '1' then
                            st <= R_FINISH;
                        elsif s_ready = '1' then
                            lba <= std_logic_vector(cur_sec);
                            rd_req <= '1';
                            bcount <= 0; sbyte_cnt <= 0;
                            st <= R_DATA;
                        end if;

                    when R_DATA =>
                        if s_error = '1' then
                            st <= R_FINISH;
                        elsif s_dvalid = '1' then
                            case bcount is
                                when 0 => wbuf(7 downto 0)   <= s_data;
                                when 1 => wbuf(15 downto 8)  <= s_data;
                                when 2 => wbuf(23 downto 16) <= s_data;
                                when others => null;
                            end case;
                            if bcount = 3 then
                                bcount <= 0;
                                if words_left /= 0 then
                                    if booting = '1' then         -- boot: DMA to SDRAM
                                        if dma_pend = '1' then dma_over <= '1'; end if;
                                        dma_adr_r <= wr_ptr;
                                        dma_dat_r <= s_data & wbuf;   -- little-endian word
                                        dma_pend  <= '1';
                                        -- synthesis translate_off
                                        if wr_ptr = 0 or wr_ptr = 233 or wr_ptr = 342 or wr_ptr = 434 then
                                            report "BOOTLD word " & integer'image(to_integer(wr_ptr)) &
                                                   " = " & integer'image(to_integer(unsigned(s_data & wbuf))) severity note;
                                        end if;
                                        -- synthesis translate_on
                                        wr_ptr    <= wr_ptr + 1;
                                    else                          -- io2: DATA register
                                        if dat_valid = '1' then dma_over <= '1'; end if;
                                        dat_reg   <= s_data & wbuf;
                                        dat_valid <= '1';
                                    end if;
                                    words_left <= words_left - 1;
                                end if;
                            else
                                bcount <= bcount + 1;
                            end if;
                            if sbyte_cnt = 511 then      -- sector exhausted
                                sbyte_cnt <= 0;
                                st <= R_NEXT;
                            else
                                sbyte_cnt <= sbyte_cnt + 1;
                            end if;
                        end if;

                    when R_NEXT =>
                        if secs_left = 1 then
                            st <= R_FINISH;
                        else
                            secs_left <= secs_left - 1;
                            cur_sec   <= cur_sec + 1;
                            st <= R_REQ;
                        end if;

                    when R_FINISH =>
                        if booting = '1' then
                            if dma_pend = '0' then       -- last boot word flushed
                                if s_error = '1' then
                                    boot_fail_r <= '1'; st <= D_FAILED;
                                else
                                    booting <= '0'; boot_done_r <= '1';
                                    r_busy <= '0'; st <= D_IDLE;
                                end if;
                            end if;
                        elsif dat_valid = '0' then       -- last word consumed by microcode
                            if s_error = '1' then
                                r_result <= '0';
                                rdr_clear <= '1';        -- re-init card for the retry
                            else
                                r_result <= '1';
                            end if;
                            op_done <= '1'; r_busy <= '0'; st <= D_IDLE;
                        end if;

                    when D_FAILED =>
                        r_busy <= '0';                   -- boot failed; stay here
                end case;
            end if;
        end if;
    end process;
end rtl;
