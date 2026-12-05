library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- DL11-style serial console for the Kronos VM I/O convention.
--
-- The Excelsior booter/OS drive the console through inp/out (opcodes 0x90/0x91)
-- at I/O registers 177560b..177566b DIV 2 = 0x7FB8..0x7FBB; the new microcode
-- masks the register number to 12 bits and adds the I/O page base, so this
-- block appears at word addresses 0x7FFB8..0x7FFBB. Register semantics match
-- the VM (vm/int/src/SIO.cpp cI::inp/out):
--   +0 RCSR (r/w) bit7 = rx char available, bit6 = rx interrupt enable (stored)
--   +1 RBUF (r)   received byte; reading clears rx-available
--   +2 XCSR (r/w) bit7 = tx ready,          bit6 = tx interrupt enable (stored)
--   +3 XBUF (w)   byte to transmit
--
-- Physical side: minimal 8N1 UART on the OneChipBook DB9 (57600 by default).
-- tx_byte/tx_strobe mirror every transmitted byte so a testbench (or a future
-- LCD/VGA console) can observe the output stream without decoding serial.
--
-- RECEIVE FIFO (2026-09-14). A real DL11 has one receive register, and so did
-- this block: a byte that arrives before the previous one was read is lost.
-- On the ESP-01S link at 115200 that is every 87 us, and the OS keeps
-- interrupts off for far longer than that -- the io2 disk microcode polls the
-- SD controller for a whole 4 KB transfer (~170 ms) inside ONE instruction --
-- so SLIP frames arriving during disk I/O are shredded. RX_FIFO_DEPTH > 1
-- puts a FIFO behind RBUF (logic cells, since every M4K on the EP1C12 is
-- already taken by the caches, the microcode and the VGA) and counts what is
-- still lost: rx_ovr = bytes dropped because the FIFO was full, rx_hwm = the
-- deepest fill seen. Those two numbers are how the loss gets MEASURED rather
-- than guessed at. With RX_FIFO_DEPTH = 1 (the console) the behaviour is
-- exactly the original single register, including the overwrite semantics
-- the PS/2 injection relies on.

entity dl11_console is
    generic (
        BAUD_DIV      : integer := 373;      -- 21.47727 MHz / 57600
        RX_FIFO_DEPTH : integer := 1         -- 1 = the classic single register
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        -- register interface (decoded strobe; adr = word offset 0..3)
        reg_adr   : in  std_logic_vector(1 downto 0);
        reg_dat_i : in  std_logic_vector(31 downto 0);
        reg_dat_o : out std_logic_vector(31 downto 0);
        reg_stb   : in  std_logic;           -- one pulse per access
        reg_we    : in  std_logic;
        -- interrupt request lines (level; enabled + pending)
        rx_irq    : out std_logic;
        tx_irq    : out std_logic;
        -- serial pins
        uart_txd  : out std_logic;
        uart_rxd  : in  std_logic;
        -- local keyboard injection (PS/2, M5): delivers a byte straight into
        -- the receiver as if it had arrived on the wire. Defaulted so the
        -- serial-only instantiations need no change.
        rx_inj    : in  std_logic_vector(7 downto 0) := (others => '0');
        rx_inj_stb : in std_logic := '0';
        -- HARDWARE transmit injection, mirroring rx_inj on the receive side:
        -- lets on-chip logic (perf_report) print to the console without the CPU
        -- or the OS being involved. Accepted only when the transmitter is idle,
        -- and a CPU write always takes priority, so the OS can never lose a
        -- character to it. Defaulted off for the serial-only instantiations.
        tx_inj    : in  std_logic_vector(7 downto 0) := (others => '0');
        tx_inj_stb : in std_logic := '0';
        tx_idle   : out std_logic;
        -- Pulses for exactly one cycle when an INJECTED byte was actually
        -- loaded. The injector must not infer this from tx_idle falling: that
        -- also falls when the CPU transmits, so a refused byte would look
        -- accepted and be silently lost.
        tx_inj_ack : out std_logic;
        -- receive FIFO statistics (all zero when RX_FIFO_DEPTH = 1)
        rx_ovr    : out std_logic_vector(15 downto 0);   -- bytes dropped, FIFO full (saturates)
        rx_hwm    : out std_logic_vector(15 downto 0);   -- deepest fill since the last clear
        rx_fill   : out std_logic_vector(15 downto 0);   -- bytes waiting now
        stat_clr  : in  std_logic := '0';                -- pulse: clear rx_ovr and rx_hwm
        -- debug taps
        tx_byte   : out std_logic_vector(7 downto 0);
        tx_strobe : out std_logic;
        -- diagnostics for the console-input question:
        --   dbg_rx_ien  = the OS has ENABLED the receive interrupt, i.e. it
        --                 wants interrupt-driven input rather than polling
        --   dbg_rbuf_rd = the OS has READ the receive buffer, i.e. it actually
        --                 consumed a character we injected
        dbg_rx_ien  : out std_logic;
        dbg_rbuf_rd : out std_logic
    );
end dl11_console;

architecture rtl of dl11_console is
    signal dbg_rbuf_rd_i : std_logic := '0';
    -- receive side, as the CPU sees it
    signal rx_avail : std_logic := '0';
    signal rx_data  : std_logic_vector(7 downto 0) := (others => '0');
    signal rx_ien   : std_logic := '0';
    -- one-cycle events from the register block / the UART engine to the buffer
    signal rbuf_rd  : std_logic := '0';                  -- the CPU read RBUF this cycle
    signal uart_stb : std_logic := '0';                  -- a good frame just completed
    signal uart_byte : std_logic_vector(7 downto 0) := (others => '0');
    -- transmit side
    signal tx_ready : std_logic := '1';
    signal tx_ien   : std_logic := '0';

    -- UART TX engine
    signal txd_r     : std_logic := '1';
    signal tx_shift  : std_logic_vector(9 downto 0) := (others => '1');
    signal tx_bits   : integer range 0 to 10 := 0;
    signal tx_baud   : integer range 0 to BAUD_DIV-1 := 0;

    -- UART RX engine (mid-bit sampling)
    --
    -- GLITCH FILTER -- this is not belt-and-braces, it fixes a real failure.
    -- uart_txd is PIN_3 and uart_rxd is PIN_2: physically adjacent on the DB9.
    -- With nothing plugged in, the ~25k weak pull-up is no match for capacitive
    -- coupling from TX switching right next to it, and the receiver used to
    -- start a frame on a SINGLE low sample of rxd_s2 -- a 46ns glitch. Enough of
    -- those form a well-formed frame that the console feeds itself phantom
    -- characters, and since each one makes the OS print, printing makes more:
    --   OS prints -> TX toggles -> phantom char -> OS prints -> louder.
    -- On hardware that appears as an endless stream of shell prompts that no
    -- keystroke can stop, and it VANISHES the moment a USB-TTL is plugged in,
    -- because the adapter drives the line from a low impedance. That is exactly
    -- why it never reproduced while the capture cable was attached.
    --
    -- The PS/2 receiver has required 8 stable samples for this same reason
    -- ("a metre of keyboard cable picks up ringing"); the UART input never got
    -- the same treatment. A bit is BAUD_DIV = 373 clocks, so 8 samples costs
    -- 2% of a bit and rejects anything shorter than ~370ns.
    signal tx_inj_ack_i : std_logic := '0';
    signal rxd_s1, rxd_s2 : std_logic := '1';
    signal rxd_hist  : std_logic_vector(7 downto 0) := (others => '1');
    signal rxd_f     : std_logic := '1';   -- filtered line level
    signal rx_bits   : integer range 0 to 9 := 0;
    signal rx_baud   : integer range 0 to BAUD_DIV+BAUD_DIV/2 := 0;
    signal rx_shift  : std_logic_vector(7 downto 0) := (others => '0');
    signal rx_active : std_logic := '0';
begin
    uart_txd <= txd_r;
    rx_irq <= rx_avail and rx_ien;
    dbg_rx_ien  <= rx_ien;
    dbg_rbuf_rd <= dbg_rbuf_rd_i;
    tx_irq <= tx_ready and tx_ien;
    tx_idle <= tx_ready;
    tx_inj_ack <= tx_inj_ack_i;

    reg_dat_o <=
        (7 => rx_avail, 6 => rx_ien, others => '0') when reg_adr = "00" else
        X"000000" & rx_data                         when reg_adr = "01" else
        (7 => tx_ready, 6 => tx_ien, others => '0') when reg_adr = "10" else
        (others => '0');

    -- ------------------------------------------------ registers, TX, UART RX
    process (clk)
    begin
        if rising_edge(clk) then
            tx_strobe <= '0';
            tx_inj_ack_i <= '0';
            rbuf_rd  <= '0';
            uart_stb <= '0';
            rxd_s1 <= uart_rxd; rxd_s2 <= rxd_s1;   -- 2FF synchronizer
            -- ...then require 8 stable samples before believing a level change
            rxd_hist <= rxd_hist(6 downto 0) & rxd_s2;
            if rxd_hist = x"FF" then
                rxd_f <= '1';
            elsif rxd_hist = x"00" then
                rxd_f <= '0';
            end if;

            if reset = '1' then
                rx_ien <= '0'; tx_ien <= '0';
                tx_ready <= '1'; txd_r <= '1'; tx_bits <= 0;
                rx_active <= '0'; rx_bits <= 0;
            else
                -- ------------- register accesses
                if reg_stb = '1' then
                    if reg_we = '1' then
                        case reg_adr is
                            when "00" => rx_ien <= reg_dat_i(6);
                            when "10" => tx_ien <= reg_dat_i(6);
                            when "11" =>
                                if tx_ready = '1' then
                                    tx_shift <= '1' & reg_dat_i(7 downto 0) & '0'; -- stop,data,start
                                    tx_bits  <= 10; tx_baud <= 0;
                                    tx_ready <= '0';
                                    tx_byte   <= reg_dat_i(7 downto 0);
                                    tx_strobe <= '1';
                                end if;
                            when others => null;
                        end case;
                    else
                        if reg_adr = "01" then           -- reading RBUF consumes
                            rbuf_rd <= '1';
                            dbg_rbuf_rd_i <= '1';
                        end if;
                    end if;
                elsif tx_inj_stb = '1' and tx_ready = '1' then
                    -- Hardware-injected byte. Deliberately in the ELSIF: a CPU
                    -- register access this cycle wins outright, so on-chip
                    -- diagnostics can never displace an OS character.
                    tx_shift <= '1' & tx_inj & '0';      -- stop, data, start
                    tx_bits  <= 10; tx_baud <= 0;
                    tx_ready <= '0';
                    tx_byte   <= tx_inj;
                    tx_strobe <= '1';
                    tx_inj_ack_i <= '1';                 -- THIS byte was taken
                end if;

                -- ------------- UART TX
                if tx_bits /= 0 then
                    if tx_baud = BAUD_DIV-1 then
                        tx_baud  <= 0;
                        txd_r    <= tx_shift(0);
                        tx_shift <= '1' & tx_shift(9 downto 1);
                        if tx_bits = 1 then
                            tx_ready <= '1';
                        end if;
                        tx_bits <= tx_bits - 1;
                    else
                        tx_baud <= tx_baud + 1;
                    end if;
                end if;

                -- ------------- UART RX  (all decisions use the FILTERED level)
                if rx_active = '0' then
                    if rxd_f = '0' then                  -- start bit edge
                        rx_active <= '1';
                        rx_bits <= 0;
                        rx_baud <= 0;
                    end if;
                else
                    -- FALSE-START REJECTION. A real start bit is low for a whole
                    -- bit time, so re-check at the half-bit point and abandon the
                    -- frame if the line has already gone back high. Without this
                    -- the start bit is never validated at all: the first sample
                    -- lands at 1.5 bit times, which is the middle of DATA bit 0.
                    if rx_bits = 0 and rx_baud = BAUD_DIV/2 - 1 and rxd_f = '1' then
                        rx_active <= '0';
                        rx_baud   <= 0;
                    -- first sample point: 1.5 bit times after the start edge,
                    -- then one bit time between samples
                    elsif (rx_bits = 0 and rx_baud = BAUD_DIV+BAUD_DIV/2-1)
                       or (rx_bits /= 0 and rx_baud = BAUD_DIV-1) then
                        rx_baud <= 0;
                        if rx_bits = 8 then              -- stop bit position
                            rx_active <= '0';
                            if rxd_f = '1' then          -- valid frame
                                uart_byte <= rx_shift;
                                uart_stb  <= '1';
                            end if;
                        else
                            rx_shift <= rxd_f & rx_shift(7 downto 1);  -- LSB first
                            rx_bits  <= rx_bits + 1;
                        end if;
                    else
                        rx_baud <= rx_baud + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- ------------------------------------------------ receive buffer
    -- The classic DL11: ONE register. A new byte -- from the wire or from the
    -- keyboard injector -- always lands, overwriting whatever was unread
    -- (exactly as a real DL11 overruns), and a byte arriving in the same cycle
    -- the OS reads RBUF is kept rather than swallowed. The injector comes
    -- LAST so a keystroke beats a wire byte in that one-cycle race.
    single : if RX_FIFO_DEPTH <= 1 generate
        process (clk)
        begin
            if rising_edge(clk) then
                if reset = '1' then
                    rx_avail <= '0';
                else
                    if rbuf_rd = '1' then
                        rx_avail <= '0';
                    end if;
                    if uart_stb = '1' then
                        rx_data  <= uart_byte;
                        rx_avail <= '1';
                    end if;
                    if rx_inj_stb = '1' then
                        rx_data  <= rx_inj;
                        rx_avail <= '1';
                    end if;
                end if;
            end if;
        end process;
        rx_ovr  <= (others => '0');
        rx_hwm  <= (others => '0');
        rx_fill <= (others => '0');
    end generate;

    -- The FIFO. RBUF shows the oldest byte; the pop is delayed ONE cycle after
    -- the read strobe because the Kronos bus samples the data in the cycle
    -- AFTER the strobe (io_ack rises then) -- popping on the strobe itself
    -- would hand the CPU the NEXT byte. A byte that finds the FIFO full is
    -- dropped and counted; the count saturates rather than wrapping so a
    -- reading of 65535 still means "a lot", never "none".
    fifo : if RX_FIFO_DEPTH > 1 generate
        type fifo_t is array (0 to RX_FIFO_DEPTH-1) of std_logic_vector(7 downto 0);
        signal mem  : fifo_t := (others => (others => '0'));
        signal wp, rp : integer range 0 to RX_FIFO_DEPTH-1 := 0;
        signal cnt  : integer range 0 to RX_FIFO_DEPTH := 0;
        signal pop  : std_logic := '0';                  -- rbuf_rd delayed by one
        signal ovr  : unsigned(15 downto 0) := (others => '0');
        signal hwm  : integer range 0 to RX_FIFO_DEPTH := 0;
    begin
        rx_data  <= mem(rp);
        rx_avail <= '1' when cnt /= 0 else '0';
        rx_ovr   <= std_logic_vector(ovr);
        rx_hwm   <= std_logic_vector(to_unsigned(hwm, 16));
        rx_fill  <= std_logic_vector(to_unsigned(cnt, 16));

        process (clk)
            variable push : boolean;
            variable din  : std_logic_vector(7 downto 0);
            variable do_pop : boolean;
            variable ncnt : integer range 0 to RX_FIFO_DEPTH;
        begin
            if rising_edge(clk) then
                pop <= rbuf_rd;
                if reset = '1' then
                    wp <= 0; rp <= 0; cnt <= 0; ovr <= (others => '0'); hwm <= 0;
                else
                    -- one push source per cycle; the injector wins the race
                    -- (it is only wired on the console instance anyway)
                    push := false; din := uart_byte;
                    if rx_inj_stb = '1' then push := true; din := rx_inj;
                    elsif uart_stb = '1' then push := true;
                    end if;
                    do_pop := (pop = '1') and (cnt /= 0);
                    ncnt := cnt;
                    if do_pop then
                        if rp = RX_FIFO_DEPTH-1 then rp <= 0; else rp <= rp + 1; end if;
                        ncnt := ncnt - 1;
                    end if;
                    if push then
                        if ncnt = RX_FIFO_DEPTH then
                            if ovr /= x"FFFF" then ovr <= ovr + 1; end if;
                        else
                            mem(wp) <= din;
                            if wp = RX_FIFO_DEPTH-1 then wp <= 0; else wp <= wp + 1; end if;
                            ncnt := ncnt + 1;
                        end if;
                    end if;
                    cnt <= ncnt;
                    if ncnt > hwm then hwm <= ncnt; end if;
                    if stat_clr = '1' then
                        ovr <= (others => '0'); hwm <= 0;
                    end if;
                end if;
            end if;
        end process;
    end generate;
end rtl;
