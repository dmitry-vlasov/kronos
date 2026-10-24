-- kbus_arbiter -- central round-robin arbiter of the Kronos interprocessor bus.
--
-- Lives in the node that has the BUS_MASTER role (the host in the machine, a
-- Gowin board on the bench). One REQ#/GNT# pair per node, all active low.
-- Rules it enforces (doc/BUS.md, "Ownership rule"):
--   * a grant is given only after FRAME# has been high for T_TURN cycles;
--   * one packet per grant: GNT# goes high when the packet ends, even if the
--     same node wins the next round;
--   * a granted node that does not start within T_START cycles loses the grant;
--   * a packet longer than T_PKT cycles has its grant withdrawn -- a sane
--     master aborts on that (the last-resort watchdog; T_PKT = 0 leaves it out).
-- Inputs are registered on the rising edge, GNT# is launched on the falling
-- edge, like every other bus signal. SYNC2X / ce_r / ce_f as in kbus_engine.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbus_arbiter is
    generic (
        N       : positive := 4;
        SYNC2X  : boolean  := false;
        T_START : natural  := 16;
        T_TURN  : natural  := 4;
        T_PKT   : natural  := 32768);
    port (
        clk       : in  std_logic;
        ce_r      : in  std_logic := '1';
        ce_f      : in  std_logic := '1';
        rst       : in  std_logic;
        req_n     : in  std_logic_vector(N - 1 downto 0);
        frame_i   : in  std_logic;                          -- FRAME# as seen at this node
        gnt_n     : out std_logic_vector(N - 1 downto 0);
        ev_revoke : out std_logic);                         -- pulse: a grant was withdrawn
end kbus_arbiter;

architecture rtl of kbus_arbiter is
    type state_t is (A_IDLE, A_WAIT, A_BUSY, A_TURN);
    signal state   : state_t := A_TURN;
    signal req_q   : std_logic_vector(N - 1 downto 0) := (others => '1');
    signal frame_q : std_logic := '1';
    signal gnt_r   : std_logic_vector(N - 1 downto 0) := (others => '1');
    signal last    : integer range 0 to N - 1 := 0;
    function maxn(a, b, c : natural) return natural is
        variable m : natural := a;
    begin
        if b > m then m := b; end if;
        if c > m then m := c; end if;
        return m;
    end function;
    signal cnt     : integer range 0 to maxn(T_START, T_TURN, T_PKT) := 0;
    signal ce      : std_logic;
begin
    ce <= ce_r when SYNC2X else '1';

    process (clk)
        variable idx   : integer range 0 to N - 1;
        variable found : boolean;
    begin
        if rising_edge(clk) and ce = '1' then
            req_q   <= req_n;
            frame_q <= frame_i;
            ev_revoke <= '0';
            if rst = '1' then
                state <= A_TURN;
                gnt_r <= (others => '1');
                cnt   <= 0;
                last  <= 0;
            else
                case state is
                    when A_IDLE =>
                        found := false;
                        for i in 1 to N loop
                            idx := (last + i) mod N;
                            if not found and req_q(idx) = '0' then
                                found := true;
                                gnt_r <= (others => '1');
                                gnt_r(idx) <= '0';
                                last  <= idx;
                            end if;
                        end loop;
                        if found then
                            cnt   <= 0;
                            state <= A_WAIT;
                        end if;
                    when A_WAIT =>                      -- granted, packet not started yet
                        if frame_q = '0' then
                            cnt   <= 0;
                            state <= A_BUSY;
                        elsif cnt = T_START then
                            gnt_r <= (others => '1');
                            ev_revoke <= '1';
                            cnt   <= 0;
                            state <= A_TURN;
                        else
                            cnt <= cnt + 1;
                        end if;
                    when A_BUSY =>                      -- packet on the bus
                        if frame_q = '1' then
                            gnt_r <= (others => '1');
                            cnt   <= 0;
                            state <= A_TURN;
                        elsif T_PKT /= 0 and cnt = T_PKT then
                            if gnt_r /= (gnt_r'range => '1') then
                                ev_revoke <= '1';
                            end if;
                            gnt_r <= (others => '1');   -- master must abort; keep waiting
                        elsif T_PKT /= 0 then
                            cnt <= cnt + 1;
                        end if;
                    when A_TURN =>                      -- bus must stay idle T_TURN cycles
                        if frame_q = '0' then           -- a late starter got on the bus
                            cnt   <= 0;
                            state <= A_BUSY;
                        elsif cnt = T_TURN then
                            state <= A_IDLE;
                        else
                            cnt <= cnt + 1;
                        end if;
                end case;
            end if;
        end if;
    end process;

    gen_dual : if not SYNC2X generate
        process (clk)
        begin
            if falling_edge(clk) then
                gnt_n <= gnt_r;
            end if;
        end process;
    end generate;

    gen_2x : if SYNC2X generate
        process (clk)
        begin
            if rising_edge(clk) then
                if ce_f = '1' then
                    gnt_n <= gnt_r;
                end if;
            end if;
        end process;
    end generate;
end rtl;
