-- usb_ukp: the UKP, a tiny 4-bit microcontroller that bit-bangs a LOW-SPEED (1.5 Mbit/s)
-- USB host port, and its HID front end. A VHDL translation (2026-11-26) of `ukp` and
-- `usb_hid_host` from nand2mario/usb_hid_host (src/usb_hid_host.v, commit 678b013,
-- Apache-2.0, see LICENSE.usb_hid_host; based on hi631's Tang Nano 9K core). The original
-- Verilog is kept beside this file as the reference.
--
-- Changes against the original:
--   * one fast clock + a clock ENABLE instead of a dedicated 12 MHz clock: ce must average
--     12 MHz (usb_mouse makes it with a phase accumulator from the system clock, because
--     the host's one usable PLL has no output to spare). Every register below moves only
--     when ce = '1', so the logic is exactly the 12 MHz original, one fast clock wide.
--   * only what a MOUSE needs leaves the HID front end (the keyboard and gamepad decoders
--     are dropped to save logic elements); typ still tells keyboard/mouse/gamepad apart.
--   * the descriptor registers keep only 4..6 (class, subclass, protocol): VID/PID were
--     never compared; of a packet's 8 bytes only 0, 6 and 7 are kept (all the firmware saves);
--     the program counter is 10 bits (the program is 536 nibbles): 742 -> fewer LEs.
--   * the D+/D- tri-state is left to the caller: dp_o/dm_o/oe out, dp_i/dm_i in.
-- Statement order inside the process is the Verilog's, because later assignments win in
-- both languages (the watchdog's pc <= 0 overrides the pc control, for example).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity usb_ukp is
    port (
        clk, ce  : in  std_logic;
        rst_n    : in  std_logic;
        dp_i     : in  std_logic;          -- D+, D- as seen on the pads (synchronised by the caller)
        dm_i     : in  std_logic;
        dp_o     : out std_logic;
        dm_o     : out std_logic;
        oe       : out std_logic;          -- '1' = drive dp_o/dm_o, '0' = high impedance
        typ      : out std_logic_vector(1 downto 0);  -- 0 none, 1 keyboard, 2 mouse, 3 gamepad
        rep      : out std_logic;          -- '1' for one ce period after each report
        btn      : out std_logic_vector(7 downto 0) := (others => '0');  -- mouse: {..., middle, right, left}
        dx, dy   : out signed(7 downto 0) := (others => '0'); -- mouse: this report's motion (USB: +dy = DOWN)
        conerr   : out std_logic);
end usb_ukp;

architecture rtl of usb_ukp is
    constant S_OPCODE  : integer := 0;
    constant S_LDI0    : integer := 1;
    constant S_LDI1    : integer := 2;
    constant S_B0      : integer := 3;
    constant S_B1      : integer := 4;
    constant S_B2      : integer := 5;
    constant S_S0      : integer := 6;
    constant S_S1      : integer := 7;
    constant S_S2      : integer := 8;
    constant S_TOGGLE0 : integer := 9;
    constant S_TOGGLE1 : integer := 10;

    signal inst       : std_logic_vector(3 downto 0);
    signal insth      : std_logic_vector(3 downto 0) := x"0";
    signal connected  : std_logic := '0';
    signal inst_ready, up, um, cond, dmis : std_logic := '0';
    signal nak        : std_logic := '0';
    signal ug, nrzon  : std_logic := '0';
    signal mbit       : std_logic := '0';
    signal state      : integer range 0 to 15 := 0;
    signal wk, sb     : unsigned(7 downto 0) := (others => '0');
    signal sadr       : unsigned(3 downto 0) := (others => '0');
    signal pc, wpc    : unsigned(9 downto 0) := (others => '0');     -- 14 bits upstream; the program is 536
    signal timing     : unsigned(2 downto 0) := (others => '0');
    signal lb4, lb4w  : std_logic_vector(3 downto 0) := x"0";
    signal interval   : unsigned(13 downto 0) := (others => '0');
    signal bitadr     : unsigned(6 downto 0) := (others => '0');
    signal data       : std_logic_vector(7 downto 0) := (others => '0');
    signal nrztxct, nrzrxct : unsigned(2 downto 0) := (others => '0');
    signal dpi, dmi, dmid, ukprdyd : std_logic := '0';
    signal conct      : unsigned(23 downto 0) := (others => '0');
    signal ukprdy     : std_logic := '0';
    signal ukpdat     : std_logic_vector(7 downto 0) := (others => '0');
    signal save       : std_logic := '0';
    signal save_r, save_b : unsigned(3 downto 0) := (others => '0');

    signal interval_cy, nxt, branch, retpc, jmppc, dbit, sample, ukpstb : std_logic;

    -- the HID front end
    -- the firmware saves only bytes 0, 6 and 7 of a packet (save 4 6 / 5 7 / 6 0)
    signal dat0, dat6, dat7 : std_logic_vector(7 downto 0) := (others => '0');
    signal dsel       : std_logic_vector(7 downto 0);
    signal rcvct      : unsigned(3 downto 0) := (others => '0');
    signal strobe_r, rdy_r, report_i, save_delayed, connected_r : std_logic := '0';
    signal reg4, reg5, reg6 : std_logic_vector(7 downto 0) := (others => '0');
    signal typ_i      : std_logic_vector(1 downto 0) := "00";

    function b(c : boolean) return std_logic is begin if c then return '1'; else return '0'; end if; end;
    function iv(v : std_logic_vector) return integer is begin return to_integer(unsigned(v)); end;
begin
    rom : entity work.usb_hid_rom port map (clk => clk, adr => pc, data => inst);

    interval_cy <= b(interval = 12001);
    nxt <= not b(state = S_OPCODE and (
              (iv(inst) = 2 and dmi = '1') or
              ((iv(inst) = 4 or iv(inst) = 5) and timing /= 0) or
              (iv(inst) = 13 and (sample = '0' or ((dpi = '1' or dmi = '1') and wk /= 1))) or
              (iv(inst) = 14 and interval_cy = '0')));
    branch <= b(state = S_B1 and cond = '1');
    retpc  <= b(state = S_OPCODE and iv(inst) = 7);
    jmppc  <= b(state = S_OPCODE and iv(inst) = 15);
    dbit   <= sb(7 - to_integer(sadr(2 downto 0)));
    sample <= b(inst_ready = '1' and state = S_OPCODE and iv(inst) = 13 and timing = 4);
    ukpstb <= b(nrzon = '0' and ukprdy = '1' and bitadr(2 downto 0) = 4 and timing = 2);
    conerr <= conct(23) or not rst_n;
    dp_o <= up; dm_o <= um; oe <= ug;

    process (clk)
        variable tx_bit : integer range 0 to 7;
    begin
        if rising_edge(clk) then if ce = '1' then
            if rst_n = '0' then
                pc <= (others => '0'); connected <= '0'; cond <= '0'; inst_ready <= '0';
                state <= S_OPCODE; timing <= (others => '0'); mbit <= '0';
                bitadr <= (others => '0'); nak <= '1'; ug <= '0';
            else
                dpi <= dp_i; dmi <= dm_i;
                save <= '0';
                if inst_ready = '1' then
                    -- instruction decoding
                    case state is
                        when S_OPCODE =>
                            insth <= inst;
                            if iv(inst) = 1 then state <= S_LDI0; end if;                       -- ldi
                            if iv(inst) = 3 then sadr <= to_unsigned(3, 4); state <= S_S0; end if; -- out4
                            if iv(inst) = 4 then ug <= '1'; up <= '0'; um <= '0'; end if;        -- out0
                            if iv(inst) = 5 then ug <= '0'; end if;                              -- hiz
                            if iv(inst) = 6 then sadr <= to_unsigned(7, 4); state <= S_S0; end if; -- outb
                            if inst(3 downto 2) = "10" then                                      -- bz bc bnak djnz
                                state <= S_B0;
                                case inst(1 downto 0) is
                                    when "00"   => cond <= not dmi;
                                    when "01"   => cond <= connected;
                                    when "10"   => cond <= nak;
                                    when others => cond <= b(wk /= 1);
                                end case;
                            end if;
                            if iv(inst) = 11 or (iv(inst) = 13 and sample = '1') then wk <= wk - 1; end if;
                            if iv(inst) = 15 then state <= S_B2; cond <= '1'; end if;            -- jmp
                            if iv(inst) = 12 then state <= S_TOGGLE0; end if;
                        when S_LDI0 => wk(3 downto 0) <= unsigned(inst); state <= S_LDI1;
                        when S_LDI1 => wk(7 downto 4) <= unsigned(inst); state <= S_OPCODE;
                        when S_B2   => lb4w <= inst; state <= S_B0;
                        when S_B0   => lb4 <= inst; state <= S_B1;
                        when S_B1   => state <= S_OPCODE;
                        when S_S0   => sb(3 downto 0) <= unsigned(inst); state <= S_S1;
                        when S_S1   => sb(7 downto 4) <= unsigned(inst); state <= S_S2; mbit <= '1';
                        when S_TOGGLE0 =>
                            if iv(inst) = 15 then connected <= not connected;
                            else save_r <= unsigned(inst); end if;
                            state <= S_TOGGLE1;
                        when S_TOGGLE1 =>
                            if iv(inst) /= 15 then save_b <= unsigned(inst); save <= '1'; end if;
                            state <= S_OPCODE;
                        when others => null;
                    end case;
                    -- pc control
                    if mbit = '0' then
                        if jmppc = '1' then wpc <= pc + 4; end if;
                        if nxt = '1' or branch = '1' or retpc = '1' then
                            if retpc = '1' then pc <= wpc;
                            elsif branch = '1' then
                                if iv(insth) = 15 then pc <= unsigned(std_logic_vector'(lb4 & lb4w & "00"));  -- jmp (inst = bits 13:10, 0 here)
                                else pc <= unsigned(std_logic_vector'(inst & lb4 & "00")); end if;            -- branch
                            else pc <= pc + 1;
                            end if;
                            inst_ready <= '0';
                        end if;
                    end if;
                else
                    inst_ready <= '1';
                end if;
                -- bit transmission (out4/outb)
                if mbit = '1' and timing = 0 then
                    if ug = '0' then nrztxct <= (others => '0');
                    elsif dbit = '1' then nrztxct <= nrztxct + 1;
                    else nrztxct <= (others => '0'); end if;
                    if iv(insth) = 6 then
                        if nrztxct /= 6 then
                            if dbit = '0' then up <= not up; um <= up; else um <= not up; end if;
                        else
                            up <= not up; um <= up; nrztxct <= (others => '0');
                        end if;
                    else
                        tx_bit := to_integer(sadr(1 downto 0));
                        up <= sb(4 + tx_bit); um <= sb(to_integer(sadr(2 downto 0)));
                    end if;
                    ug <= '1';
                    if nrztxct /= 6 then sadr <= sadr - 1; end if;
                    if sadr = 0 then mbit <= '0'; state <= S_OPCODE; end if;
                end if;
                -- start instruction
                dmid <= dmi;
                if inst_ready = '1' and state = S_OPCODE and iv(inst) = 2 then
                    bitadr <= (others => '0'); nak <= '1'; nrzrxct <= (others => '0');
                elsif ug = '0' and dmi /= dmid then timing <= to_unsigned(1, 3);
                else timing <= timing + 1;
                end if;
                -- IN instruction
                if sample = '1' then
                    if bitadr = 8 then nak <= dmi; end if;
                    if nrzrxct /= 6 then
                        data(6 downto 0) <= data(7 downto 1);
                        data(7) <= dmis xnor dmi;
                        bitadr <= bitadr + 1; nrzon <= '0';
                    else nrzon <= '1';
                    end if;
                    dmis <= dmi;
                    if (dmis xnor dmi) = '1' then nrzrxct <= nrzrxct + 1;
                    else nrzrxct <= (others => '0'); end if;
                    if dmi = '0' and dpi = '0' then ukprdy <= '0'; end if;   -- SE0: end of packet
                end if;
                if ug = '0' then
                    if bitadr = 24 then ukprdy <= '1'; end if;               -- skip the first 3 bytes
                    if bitadr = 88 then ukprdy <= '0'; end if;               -- deliver the next 8
                end if;
                if bitadr > 11 and bitadr(2 downto 0) = 0 and timing = 2 then ukpdat <= data; end if;
                -- timing
                if interval_cy = '1' then interval <= (others => '0'); else interval <= interval + 1; end if;
                -- connection status and watchdog
                ukprdyd <= ukprdy;
                if (ukprdy = '1' and ukprdyd = '0') or
                   (inst_ready = '1' and state = S_OPCODE and iv(inst) = 2) then
                    conct <= (others => '0');
                elsif conct(23 downto 22) /= "11" then
                    conct <= conct + 1;
                else
                    pc <= (others => '0'); conct <= (others => '0');      -- watchdog: restart the firmware
                end if;
            end if;
        end if; end if;
    end process;

    -- ---------------------------------------------------- the HID front end (mouse only)
    dsel <= dat0 when save_b(2 downto 0) = "000" else dat6 when save_b(2 downto 0) = "110" else dat7;
    typ <= typ_i; rep <= report_i;

    process (clk)
    begin
        if rising_edge(clk) then if ce = '1' then
            rdy_r <= ukprdy; strobe_r <= ukpstb;
            report_i <= '0';
            if ukprdy = '0' then
                rcvct <= (others => '0');
            elsif ukpstb = '1' and strobe_r = '0' then
                case to_integer(rcvct) is
                    when 0 => dat0 <= ukpdat;
                    when 6 => dat6 <= ukpdat;
                    when 7 => dat7 <= ukpdat;
                    when others => null;
                end case;
                if typ_i = "10" then
                    case to_integer(rcvct) is
                        when 0 => btn <= ukpdat;
                        when 1 => dx <= signed(ukpdat);
                        when 2 => dy <= signed(ukpdat);
                        when others => null;
                    end case;
                end if;
                rcvct <= rcvct + 1;
            end if;
            if ukprdy = '0' and rdy_r = '1' and typ_i /= "00" then report_i <= '1'; end if;

            -- device recognition: the firmware saves the interface descriptor's
            -- class/subclass/protocol bytes, and the end of the last save decides
            save_delayed <= save;
            if save = '1' then
                case to_integer(save_r) is
                    when 4 => reg4 <= dsel;
                    when 5 => reg5 <= dsel;
                    when 6 => reg6 <= dsel;
                    when others => null;
                end case;
            elsif save_delayed = '1' and to_integer(save_r) = 6 then
                if reg4 = x"03" then                         -- HID
                    if reg5 = x"01" then                     -- boot device
                        if reg6 = x"01" then typ_i <= "01"; else typ_i <= "10"; end if;
                    else typ_i <= "11";                      -- gamepad
                    end if;
                else typ_i <= "00";
                end if;
            end if;
            connected_r <= connected;
            if connected = '0' and connected_r = '1' then typ_i <= "00"; end if;
        end if; end if;
    end process;
end rtl;
