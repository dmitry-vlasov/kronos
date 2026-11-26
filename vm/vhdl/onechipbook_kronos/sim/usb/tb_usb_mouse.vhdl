-- tb_usb_mouse: usb_mouse (the UKP low-speed host) against a modelled low-speed USB MOUSE.
--
-- The model works at the wire level: 1.5 Mbit/s, NRZI, bit stuffing, SYNC, EOP, CRC16;
-- J = D- high (its 1.5 k pull-up, 'H'), K = D+ high. It answers what a boot mouse answers:
-- ACK to SETUP+DATA0, the 24-byte configuration request in three 8-byte DATA packets,
-- zero-length status packets for SET_ADDRESS / SET_CONFIGURATION, and on endpoint 1 a
-- 4-byte report {buttons, dx, dy, wheel} or NAK. It records what it was asked, so the
-- bench can check the host's side of the protocol too.
--
-- Pass criteria (printed, and the run fails on any of them):
--   1. STATUS shows device type 2 (mouse) after the enumeration
--   2. the model saw SET_ADDRESS 1 and SET_CONFIGURATION 1 at the right addresses
--   3. MOTION adds up exactly the reports the model sent (and clears on read)
--   4. the buttons of the last report are in STATUS
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_usb_mouse is
    -- the device's turnaround, in bit times from the start of the EOP's J to its SYNC
    -- (USB: 2..7.5); the UKP needs about 4, see run_usb.sh's sweep
    generic (TURN10 : integer := 40; LOG : boolean := false);   -- TURN10 = tenths of a bit
end tb_usb_mouse;

architecture sim of tb_usb_mouse is
    constant CLK_HZ : integer := 25772727;
    constant TCLK   : time := 38.8 ns;
    constant TBIT   : time := 666.667 ns;

    signal clk    : std_logic := '0';
    signal reset  : std_logic := '1';
    signal dp, dm : std_logic;
    signal reg_adr, reg_rd : std_logic := '0';
    signal reg_dat : std_logic_vector(31 downto 0);

    -- what the model saw / did (for the checks)
    signal saw_setaddr, saw_setconf, saw_cfgreq, saw_setproto : boolean := false;
    signal sent_reports : integer := 0;
    signal sum_dx, sum_dy : integer := 0;
    signal last_btn : integer := 0;
    signal done : boolean := false;

    type bytes_t is array (natural range <>) of std_logic_vector(7 downto 0);

    function crc16(b : bytes_t; n : natural) return std_logic_vector is
        variable c : std_logic_vector(15 downto 0) := x"FFFF";
        variable fb : std_logic;
    begin
        for i in 0 to n - 1 loop
            for k in 0 to 7 loop
                fb := c(0) xor b(i)(k);
                c := '0' & c(15 downto 1);
                if fb = '1' then c := c xor x"A001"; end if;
            end loop;
        end loop;
        return not c;
    end;
begin
    clk <= not clk after TCLK / 2 when not done;

    -- the bus: the host's drivers (inside the DUT), the device's, the device's pull-up on
    -- D- and a weak pull-down on D+ (a floating D+ would read 'Z' in simulation)
    dp <= 'L';

    dut : entity work.usb_mouse
        generic map (CLK_HZ => CLK_HZ)
        port map (clk => clk, reset => reset, usb_dp => dp, usb_dm => dm,
                  reg_adr => reg_adr, reg_rd => reg_rd, reg_dat_o => reg_dat);

    -- ------------------------------------------------------------ the mouse
    mouse : process
        type state_t is (J, K, SE0);
        variable addr : integer := 0;           -- our USB address
        variable pend_addr : integer := -1;     -- SET_ADDRESS takes effect after its status stage
        variable rx : bytes_t(0 to 31);
        variable nrx : integer;
        variable last_tok : std_logic_vector(7 downto 0) := x"00";
        variable tok_addr, tok_ep : integer;
        variable setup : bytes_t(0 to 7);
        variable ctl_data : bytes_t(0 to 23);
        variable ctl_len, ctl_pos : integer := 0;   -- control IN data stage, -1 = status stage
        variable toggle1 : std_logic := '0';        -- DATA0/1 for endpoint 1
        variable rep_no : integer := 0;
        variable boot : boolean := false;     -- SET_PROTOCOL(0) seen: boot reports
        variable tx : bytes_t(0 to 15);
        variable tdx, tdy, tbtn : integer;

        impure function lstate return state_t is
        begin
            if (dp = '1' or dp = 'H') and not (dm = '1' or dm = 'H') then return K;
            elsif (dm = '1' or dm = 'H') and not (dp = '1' or dp = 'H') then return J;
            else return SE0; end if;
        end;

        -- receive one packet from the host: decode from the K that starts SYNC, sampling
        -- each bit in its middle and resynchronising on every transition; NRZI-decode,
        -- unstuff, stop at SE0. rx/nrx = the bytes after SYNC (PID first).
        -- A long SE0 (> 2.5 us) is a BUS RESET: nrx = -1. A short one (keep-alive) is skipped.
        procedure receive is
            variable prev, cur : state_t;
            variable ones, nbits, nb : integer;
            variable byte : std_logic_vector(7 downto 0);
            variable t0, tnext : time;
            variable all_b : bytes_t(0 to 32);
        begin
            loop
                wait on dp, dm until lstate /= J;
                if lstate = SE0 then
                    t0 := now;
                    wait on dp, dm until lstate /= SE0 for 5 us;
                    if now - t0 >= 2.5 us then
                        wait on dp, dm until lstate /= SE0;     -- bus reset: wait for its end
                        nrx := -1; return;
                    end if;
                else
                    exit;                                       -- K: SYNC starts
                end if;
            end loop;
            prev := J; tnext := now + TBIT / 2;
            ones := 0; nbits := 0; nb := 0;
            loop
                if tnext > now then wait on dp, dm for tnext - now; end if;
                if now < tnext then
                    tnext := now + TBIT / 2;                    -- an edge: sample half a bit on
                else
                    tnext := tnext + TBIT;
                    cur := lstate;
                    exit when cur = SE0;
                    if cur = prev then                          -- 1
                        byte := '1' & byte(7 downto 1); ones := ones + 1; nbits := nbits + 1;
                    elsif ones = 6 then                         -- a stuffed 0: drop it
                        ones := 0;
                    else                                        -- 0
                        byte := '0' & byte(7 downto 1); ones := 0; nbits := nbits + 1;
                    end if;
                    prev := cur;
                    if nbits = 8 then
                        if nb <= all_b'high then all_b(nb) := byte; end if;
                        nb := nb + 1; nbits := 0;
                    end if;
                end if;
            end loop;
            wait on dp, dm until lstate = J;                    -- end of the EOP
            if nb < 1 or all_b(0) /= x"80" then
                report "mouse: bad SYNC" severity warning; nrx := 0; return;
            end if;
            nrx := nb - 1;
            for i in 1 to nb - 1 loop
                if i - 1 <= rx'high and i <= all_b'high then rx(i - 1) := all_b(i); end if;
            end loop;
        end procedure;

        -- send one packet: SYNC, the bytes (PID first), EOP, then release the bus
        procedure send(b : bytes_t; n : natural) is
            variable lv : state_t := J;
            variable ones : integer := 0;
            procedure drive(s : state_t) is
            begin
                case s is
                    when J   => dp <= '0'; dm <= '1';
                    when K   => dp <= '1'; dm <= '0';
                    when SE0 => dp <= '0'; dm <= '0';
                end case;
                wait for TBIT;
            end procedure;
            procedure bit(v : std_logic) is
            begin
                if v = '0' then
                    if lv = J then lv := K; else lv := J; end if; ones := 0;
                else
                    ones := ones + 1;
                end if;
                drive(lv);
                if ones = 6 then                            -- stuff a 0
                    if lv = J then lv := K; else lv := J; end if; ones := 0;
                    drive(lv);
                end if;
            end procedure;
        begin
            wait for TBIT * TURN10 / 10;                        -- turnaround
            for i in 0 to 6 loop bit('0'); end loop; bit('1');   -- SYNC
            for i in 0 to n - 1 loop
                for q in 0 to 7 loop bit(b(i)(q)); end loop;
            end loop;
            drive(SE0); drive(SE0); drive(J);
            dp <= 'Z'; dm <= 'H';
        end procedure;

        procedure send_handshake(pid : std_logic_vector(7 downto 0)) is
            variable b : bytes_t(0 to 0);
        begin b(0) := pid; send(b, 1); end procedure;

        procedure send_data(pid : std_logic_vector(7 downto 0); d : bytes_t; n : natural) is
            variable b : bytes_t(0 to 10);
            variable c : std_logic_vector(15 downto 0);
        begin
            b(0) := pid;
            for i in 0 to n - 1 loop b(1 + i) := d(i); end loop;
            if n = 0 then c := crc16(d, 0); else c := crc16(d, n); end if;
            b(1 + n) := c(7 downto 0); b(2 + n) := c(15 downto 8);
            send(b, n + 3);
        end procedure;

        constant CFG : bytes_t(0 to 23) := (
            x"09", x"02", x"22", x"00", x"01", x"01", x"00", x"A0",   -- configuration
            x"32", x"09", x"04", x"00", x"00", x"01", x"03", x"01",   -- interface: class 3 (HID),
            x"02", x"00", x"09", x"21", x"11", x"01", x"00", x"01");  -- subclass 1 (boot), protocol 2 (mouse)
        variable z : bytes_t(0 to 0);
    begin
        dp <= 'Z'; dm <= 'Z';
        wait for 1 ms;
        dm <= 'H';                                          -- PLUG IN: the low-speed pull-up
        report "mouse: attached";
        loop
            receive;
            if LOG and nrx > 0 then
                report "mouse: got " & integer'image(nrx) & " bytes, PID " & to_hstring(rx(0))
                       & " " & to_hstring(rx(1)) & " " & to_hstring(rx(2));
            end if;
            if nrx = -1 then
                report "mouse: bus reset";
                addr := 0; pend_addr := -1; ctl_len := 0; boot := false;
            elsif nrx >= 3 and (rx(0) = x"2D" or rx(0) = x"69" or rx(0) = x"E1") then
                last_tok := rx(0);
                tok_addr := to_integer(unsigned(rx(1)(6 downto 0)));
                tok_ep := to_integer(unsigned(rx(2)(2 downto 0) & rx(1)(7)));
                if rx(0) = x"69" and tok_addr = addr then          -- IN
                    if tok_ep = 0 then
                        if ctl_len > 0 and ctl_pos < ctl_len then   -- data stage
                            for i in 0 to 7 loop tx(i) := CFG(ctl_pos + i); end loop;
                            if (ctl_pos / 8) mod 2 = 0 then send_data(x"4B", tx, 8);   -- DATA1 first
                            else send_data(x"C3", tx, 8); end if;
                            ctl_pos := ctl_pos + 8;
                        else                                        -- status stage
                            send_data(x"4B", z, 0);
                            if pend_addr >= 0 then
                                addr := pend_addr; pend_addr := -1;
                                report "mouse: address is now " & integer'image(addr);
                            end if;
                        end if;
                    elsif tok_ep = 1 then                           -- interrupt endpoint
                        if rep_no < 40 then
                            rep_no := rep_no + 1;
                            tbtn := rep_no mod 4; tdx := 5 - (rep_no mod 3) * 4; tdy := -3 + (rep_no mod 5);
                            tx(0) := std_logic_vector(to_unsigned(tbtn, 8));
                            tx(1) := std_logic_vector(to_signed(tdx, 8));
                            tx(2) := std_logic_vector(to_signed(tdy, 8));
                            tx(3) := x"00";
                            if not boot then
                                -- REPORT protocol, as the M-901 (2026-11-26): 12-bit X and Y packed
                                -- {buttons, X 7:0, Y 3:0 & X 11:8, Y 11:4, wheel}
                                tx(1) := std_logic_vector(to_signed(tdx, 12)(7 downto 0));
                                tx(2) := std_logic_vector(to_signed(tdy, 12)(3 downto 0))
                                         & std_logic_vector(to_signed(tdx, 12)(11 downto 8));
                                tx(3) := std_logic_vector(to_signed(tdy, 12)(11 downto 4));
                                tx(4) := x"00";
                                if toggle1 = '0' then send_data(x"C3", tx, 5); else send_data(x"4B", tx, 5); end if;
                            elsif toggle1 = '0' then send_data(x"C3", tx, 4); else send_data(x"4B", tx, 4); end if;
                            toggle1 := not toggle1;
                            sent_reports <= rep_no; last_btn <= tbtn;
                            sum_dx <= sum_dx + tdx; sum_dy <= sum_dy + tdy;
                        else
                            send_handshake(x"5A");                  -- NAK: nothing moved
                        end if;
                    end if;
                end if;
            elsif nrx >= 9 and rx(0) = x"C3" and last_tok = x"2D" and tok_addr = addr then
                -- the DATA0 of a SETUP
                for i in 0 to 7 loop setup(i) := rx(1 + i); end loop;
                send_handshake(x"D2");                              -- ACK
                ctl_len := 0; ctl_pos := 0;
                if setup(0) = x"80" and setup(1) = x"06" and setup(3) = x"02" then
                    ctl_len := to_integer(unsigned(setup(6))); saw_cfgreq <= true;
                    report "mouse: GET_DESCRIPTOR(configuration, " & integer'image(ctl_len) & ")";
                elsif setup(0) = x"00" and setup(1) = x"05" then
                    pend_addr := to_integer(unsigned(setup(2)));
                    if addr = 0 and pend_addr = 1 then saw_setaddr <= true; end if;
                    report "mouse: SET_ADDRESS " & integer'image(pend_addr);
                elsif setup(0) = x"21" and setup(1) = x"0B" then
                    boot := setup(2) = x"00"; saw_setproto <= addr = 1 and setup(2) = x"00";
                    report "mouse: SET_PROTOCOL " & integer'image(to_integer(unsigned(setup(2))))
                           & " at address " & integer'image(addr);
                elsif setup(0) = x"00" and setup(1) = x"09" then
                    if addr = 1 and setup(2) = x"01" then saw_setconf <= true; end if;
                    report "mouse: SET_CONFIGURATION " & integer'image(to_integer(unsigned(setup(2))))
                           & " at address " & integer'image(addr);
                end if;
            end if;
        end loop;
    end process;

    -- ------------------------------------------------------------ the CPU side
    cpu : process
        variable st : std_logic_vector(31 downto 0);
        variable got_dx, got_dy : integer := 0;
        variable ok : boolean := true;
        procedure rd(a : std_logic; v : out std_logic_vector(31 downto 0)) is
        begin
            -- as OneChipBook does it: the strobe for one cycle, the data taken in the next
            -- one (the io_ack cycle), the address held through both
            wait until rising_edge(clk);
            reg_adr <= a; reg_rd <= '1';
            wait until rising_edge(clk);
            reg_rd <= '0';
            wait for TCLK / 4;
            v := reg_dat;
            wait until rising_edge(clk);
        end procedure;
    begin
        reset <= '1';
        for i in 1 to 20 loop wait until rising_edge(clk); end loop;
        reset <= '0';
        -- poll at 50 Hz, as a driver would
        for t in 1 to 60 loop
            wait for 20 ms;
            rd('0', st);
            rd('1', st);
            got_dx := got_dx + to_integer(signed(st(15 downto 0)));
            got_dy := got_dy + to_integer(signed(st(31 downto 16)));
            exit when sent_reports >= 40 and t > 3;
        end loop;
        wait for 30 ms;                                    -- let the last report land
        rd('1', st);
        got_dx := got_dx + to_integer(signed(st(15 downto 0)));
        got_dy := got_dy + to_integer(signed(st(31 downto 16)));
        rd('0', st);
        report "STATUS " & to_hstring(st) & "  type " & integer'image(to_integer(unsigned(st(1 downto 0))))
               & "  reports " & integer'image(to_integer(unsigned(st(23 downto 16))))
               & "  buttons " & integer'image(to_integer(unsigned(st(15 downto 8))));
        report "model sent " & integer'image(sent_reports) & " reports, dx sum " & integer'image(sum_dx)
               & ", dy sum " & integer'image(sum_dy) & "; MOTION gave dx " & integer'image(got_dx)
               & ", dy " & integer'image(got_dy);
        if st(1 downto 0) /= "10" then report "FAIL: device type is not mouse" severity error; ok := false; end if;
        if not saw_setproto then report "FAIL: no SET_PROTOCOL(boot)" severity error; ok := false; end if;
        if not (saw_cfgreq and saw_setaddr and saw_setconf) then
            report "FAIL: enumeration incomplete" severity error; ok := false; end if;
        if sent_reports < 10 then report "FAIL: too few reports" severity error; ok := false; end if;
        -- STATUS counts every DATA packet after the type is known, so the zero-length status
        -- stages of SET_ADDRESS, SET_CONFIGURATION and SET_PROTOCOL add three (dx = dy = 0)
        if to_integer(unsigned(st(23 downto 16))) /= sent_reports + 3 then
            report "FAIL: report count" severity error; ok := false; end if;
        if got_dx /= sum_dx or got_dy /= sum_dy then report "FAIL: motion sums" severity error; ok := false; end if;
        if to_integer(unsigned(st(15 downto 8))) /= last_btn then report "FAIL: buttons" severity error; ok := false; end if;
        rd('1', st);
        if st /= x"00000000" then report "FAIL: MOTION not cleared" severity error; ok := false; end if;
        if ok then report "ALL PASS"; else report "FAILED" severity failure; end if;
        done <= true;
        stop;
    end process;
end sim;
