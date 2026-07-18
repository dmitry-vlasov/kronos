library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use work.Kronos_Types.all;

-- CacheEn Write Hit Dirty
--    0      0     0     0      Read
--    0      0     0     1      Read
--    0      0     1     0      Read
--    0      0     1     1      ????
--    0      1     0     0      Write
--    0      1     0     1      Write
--    0      1     1     0      Write
--    0      1     1     1      Write
--    1      0     0     0      Read
--    1      0     0     1      Flush, Read
--    1      0     1     0      Cache
--    1      0     1     1      Cache
--    1      1     0     0      Cache
--    1      1     0     1      Cache, Flush
--    1      1     1     0      Cache
--    1      1     1     1      Cache

entity DataCache is
    generic (
        address_size : in integer := 32);
    port (
        -- Wishbone interface
	adr_o   : out std_logic_vector(address_size - 1 downto 0);
	dat_i   : in std_logic_vector(31 downto 0);
	dat_o   : out std_logic_vector(31 downto 0);
	we_o    : out std_logic;
	cyc_o   : out std_logic;
	stb_o   : out std_logic;
        lock_o  : out std_logic;
	ack_i   : in std_logic;
	err_i   : in std_logic;
        -- Port 0 signals
	a0_bus  : in std_logic_vector(31 downto 0);
	a0_read : in std_logic;
	a0_write: in std_logic;
	a0_wtlb : in std_logic;
	a0_wbase: in std_logic;
	d0_in   : in std_logic_vector(31 downto 0);
	d0_out  : out std_logic_vector(31 downto 0);
	d0_error: out std_logic;
	d0_ready: out std_logic;
        -- Port 1 signals
	a1_bus  : in std_logic_vector(31 downto 0);
	a1_read : in std_logic;
	d1_out  : out std_logic_vector(31 downto 0);
	d1_error: out std_logic;
	d1_ready: out std_logic;
        -- Clock
        stall   : in std_logic;
	clock   : in std_logic;
	reset   : in std_logic);
end DataCache;

architecture Variant1 of DataCache is

    -- Directly mapped two port cache
    -- Write-back

    type STATE_TYPE is (IDLE, CACHE, FLUSH, WRITE, READ);

    constant page_offs_bits  : integer := 12;
    constant cache_hash_bits : integer := 9;
    constant tlb_hash_bits   : integer := 9;

    -- Offset inside a page:
    subtype va_offs is integer range page_offs_bits - 1 downto 0;
    -- Virtual page no:
    subtype va_page is integer range a0_bus'high downto page_offs_bits;
    -- Part of page offset that is not cache index:
    subtype va_df is integer range page_offs_bits - 1 downto cache_hash_bits;
    -- Virtual page hash - TLB index:
    subtype va_tlb_hash is integer range tlb_hash_bits + page_offs_bits - 1 downto page_offs_bits;
    -- Un-hashed part of virtual page no:
    subtype va_tlb_key is integer range a0_bus'high downto tlb_hash_bits + page_offs_bits;
    -- Virtual address hash - cache index:
    subtype va_cache_hash is integer range cache_hash_bits - 1 downto 0;
    -- Un-hashed part of virtual address:
    subtype va_cache_key is integer range address_size - 1 downto cache_hash_bits;

    -- Cache entry fields:
    subtype cache_key is integer range va_cache_key'high - va_cache_key'low downto 0;
    constant cache_valid : integer := cache_key'high + 1;
    constant cache_dirty : integer := cache_valid + 1;

    -- TLB entry fields:
    constant tlb_tag_re : integer := 0; -- read enable
    constant tlb_tag_we : integer := 1; -- write enable
    constant tlb_tag_ce : integer := 2; -- cache enable
    -- TLB entry field: frame, 20 bits max
    subtype tlb_frame is integer range tlb_tag_ce + address_size - va_page'low downto tlb_tag_ce + 1;
    -- TLB entry field: page key, 11 bits
    subtype tlb_key is integer range tlb_frame'high + va_tlb_key'high + 1 - va_tlb_key'low downto tlb_frame'high + 1;
    -- TLB entry field: translation table base, 20 bits max
    subtype tlb_base is integer range tlb_key'high + address_size - va_page'low downto tlb_key'high + 1;

    signal rd0_state   : STATE_TYPE;
    signal rd1_state   : STATE_TYPE;
    signal a0_write1   : std_logic;
    signal a0_stb      : std_logic;
    signal a1_stb      : std_logic;
    signal d0_in1      : std_logic_vector(31 downto 0);
    signal a0_bus1     : std_logic_vector(31 downto 0);
    signal a1_bus1     : std_logic_vector(31 downto 0);
    signal di0_data    : std_logic_vector(31 downto 0);
    signal di1_data    : std_logic_vector(31 downto 0);
    signal do0_data    : std_logic_vector(31 downto 0);
    signal do1_data    : std_logic_vector(31 downto 0);
    signal di0_keys    : std_logic_vector(31 downto 0);
    signal di1_keys    : std_logic_vector(31 downto 0);
    signal do0_keys    : std_logic_vector(31 downto 0);
    signal do1_keys    : std_logic_vector(31 downto 0);
    signal cache_hash0 : std_logic_vector(va_cache_hash);
    signal cache_hash1 : std_logic_vector(va_cache_hash);
    signal cache_en0   : std_logic;
    signal cache_en1   : std_logic;
    signal cache_hit0  : std_logic;
    signal cache_hit1  : std_logic;
    -- bypass levers -- mirrors src/DataCacheFM.vhdl, see the note there.
    signal cache_dirty0: std_logic;
    signal cache_dirty1: std_logic;
    signal tag_ce0     : std_logic;
    signal d0_ready_i  : std_logic;
    signal d1_ready_i  : std_logic;
    signal cache_ready0: std_logic;
    signal cache_ready1: std_logic;
    signal do0_rg_data : std_logic_vector(31 downto 0);
    signal do0_rg_error: std_logic;
    signal do1_rg_data : std_logic_vector(31 downto 0);
    signal do1_rg_error: std_logic;
    signal we0         : std_logic;
    signal we0key      : std_logic;
    signal we0dat      : std_logic;
    signal we1         : std_logic;
    signal ack_any     : std_logic;
    signal collision   : std_logic;
    signal d0_ready1   : std_logic;
    signal tlb_data0   : std_logic_vector(63 downto 0);
    signal tlb_data1   : std_logic_vector(63 downto 0);
    signal tlb_in      : std_logic_vector(63 downto 0);
    signal tlb_match0  : std_logic;
    signal tlb_match1  : std_logic;
    signal tlb_tags_ok0: std_logic;
    signal tlb_tags_ok1: std_logic;
    signal tlb_frame0  : std_logic_vector(tlb_frame);
    signal tlb_frame1  : std_logic_vector(tlb_frame);
    signal base        : std_logic_vector(address_size - 1 downto va_page'low) := (others => '0');  -- init 0 (Altera power-up)
    signal tlb_en      : std_logic;
    signal tlb_off     : std_logic;
    signal mem_cacheable0 : std_logic;
    signal tlb_hit0    : std_logic;
    signal tlb_hit1    : std_logic;

begin

    -- [trace stripped for GHDL]

    cache_keys : entity work.BlockRam
	port map (
	    clock => clock,
	    en0   => '1',
	    en1   => '1',
	    we0   => we0key,
	    we1   => we1,
	    a0    => cache_hash0,
	    a1    => cache_hash1,
            di0   => di0_keys,
            di1   => di1_keys,
            do0   => do0_keys,
            do1   => do1_keys);

    cache_data : entity work.BlockRam
	port map (
	    clock => clock,
	    en0   => '1',
	    en1   => '1',
	    we0   => we0dat,
	    we1   => we1,
	    a0    => cache_hash0,
	    a1    => cache_hash1,
	    di0   => di0_data,
	    di1   => di1_data,
	    do0   => do0_data,
	    do1   => do1_data);

    tlb0 : entity work.BlockRam
	port map (
	    clock => clock,
	    en0   => tlb_en,
	    en1   => a1_stb,
	    we0   => a0_wtlb,
	    we1   => '0',
	    a0    => a0_bus(va_tlb_hash),
	    a1    => a1_bus(va_tlb_hash),
	    di0   => tlb_in(31 downto 0),
	    di1   => (31 downto 0 => '0'),
	    do0   => tlb_data0(31 downto 0),
	    do1   => tlb_data1(31 downto 0));

    tlb1 : entity work.BlockRam
	port map (
	    clock => clock,
	    en0   => tlb_en,
	    en1   => a1_stb,
	    we0   => a0_wtlb,
	    we1   => '0',
	    a0    => a0_bus(va_tlb_hash),
	    a1    => a1_bus(va_tlb_hash),
	    di0   => tlb_in(63 downto 32),
	    di1   => (31 downto 0 => '0'),
	    do0   => tlb_data0(63 downto 32),
	    do1   => tlb_data1(63 downto 32));

    lock_o <= '0'; -- TODO: implement 'lock_o'

    ack_any <= ack_i or err_i;

    d0_ready_i <= '1' when rd0_state = IDLE else cache_ready0 when rd0_state = CACHE else '0';
    d1_ready_i <= '1' when rd1_state = IDLE else cache_ready1 when rd1_state = CACHE else '0';
    d0_ready <= d0_ready_i;
    d1_ready <= d1_ready_i;

    tlb_off <= '1' when base = (base'range => '0') else '0';

    a0_stb <= not stall and (a0_read or a0_write);
    a1_stb <= not stall and a1_read;

    cache_ready0 <= cache_hit0 and (not a0_write1 or do0_keys(cache_dirty));
    cache_ready1 <= cache_hit1;

    cache_hash0 <= a0_bus(va_cache_hash) when d0_ready_i = '1' else a0_bus1(va_cache_hash);
    cache_hash1 <= a1_bus(va_cache_hash) when d1_ready_i = '1' else a1_bus1(va_cache_hash);

    collision <= '1' when a0_bus1(va_cache_hash) = a1_bus1(va_cache_hash) and
        (rd0_state = CACHE or d0_ready1 = '0') else '0';

    -- Physical RAM is [0, 2^17) = 512 KB (a0_bus1(18:17) = "00"); the region
    -- above it is NON-CACHEABLE during tlb_off. This makes the booter's
    -- memory_top() out-of-range probe READ miss the cache and go to memory,
    -- which reads 0 (past physical RAM) -> the probe's NEQ mismatches and
    -- memory_top stops there -- exactly the reference VM's out-of-range-read=0
    -- behaviour. (The uncached refill READ also takes the top-level bus error,
    -- giving the interrupt-3 memory fault the booter also watches for.) The
    -- data cache masks this otherwise: it write-back-caches the probe's store,
    -- so the read-back would hit and match. AND over the whole cache_en0 since
    -- the tlb_hit0/tagce term is also 1 during tlb_off. Boundary must be a
    -- power of two (single high bit) and a >=64K multiple, as memory_top fills a
    -- 64K block before probing its top; 2^17 = 512 KB is the minimum that boots.
    cache_en0 <= ((tlb_off and not a0_bus1(31)) or (tlb_hit0 and tlb_data0(tlb_tag_ce))) and mem_cacheable0;
    -- Must track RAM_TOP in OneChipBookM3b (0x70000 = 1792 KB): cacheable is
    -- everything below it, i.e. NOT the top eighth of the 19-bit space. Dead
    -- logic while the cache is bypassed (cache_en0 only feeds we0/cache_hit0,
    -- both forced to 0), but kept correct so restoring the cache is safe.
    mem_cacheable0 <= '0' when a0_bus1(18 downto 16) = "111" else '1';
    cache_en1 <= tlb_off or (tlb_hit1 and tlb_data1(tlb_tag_ce));

    -- CACHE BYPASS (mirrors src/DataCacheFM.vhdl for hardware): force every access
    -- to MISS so reads come straight from SDRAM, never the BlockRam. See src note.
    --   cache_hit0 <= cache_en0 and do0_keys(cache_valid) when do0_keys(cache_key) = di0_keys(cache_key) else '0';
    --   cache_hit1 <= cache_en1 and do1_keys(cache_valid) and not collision when do1_keys(cache_key) = di1_keys(cache_key) else '0';
    cache_hit0 <= '0';
    cache_hit1 <= '0';

    -- FULL bypass -- never write the cache RAMs, never mark a line dirty, treat
    -- every page as non-cacheable so stores write through. Forcing only the hits
    -- to 0 left stores flowing through the BlockRam and reaching SDRAM via a
    -- FLUSH that READS it (dat_o <= do0_data) while the other port refilled it --
    -- undefined on a Cyclone M4K, so garbage went into SDRAM. Invisible here
    -- (GHDL's BlockRam is deterministic); it derailed the real board at io2 op#2.
    -- See src/DataCacheFM.vhdl for the full note and how to restore the cache.
    we0 <= '0';                                 -- was: ack_any and cache_en0 when rd0_state = READ else '0'
    we1 <= '0';                                 -- was: ack_any and cache_en1 when rd1_state = READ else '0'
    we0dat <= '0';                              -- was: we0 or (a0_write and not stall)
    we0key <= '0';                              -- was: not d0_ready_i when rd0_state = CACHE else we0
    cache_dirty0 <= '0';                        -- was: do0_keys(cache_dirty)
    cache_dirty1 <= '0';                        -- was: do1_keys(cache_dirty)
    tag_ce0      <= '0';                        -- was: tlb_data0(tlb_tag_ce)

    tlb_en <= a0_stb or a0_wtlb;
    tlb_in(tlb_tag_re) <= d0_in(0);
    tlb_in(tlb_tag_we) <= d0_in(1);
    tlb_in(tlb_tag_ce) <= d0_in(2);
    tlb_in(tlb_frame)  <= d0_in(address_size - 1 downto va_page'low);
    tlb_in(tlb_key)    <= a0_bus(va_tlb_key);
    tlb_in(tlb_base)   <= base;

    tlb_match0 <= '1' when tlb_data0(tlb_base) & tlb_data0(tlb_key) = base & a0_bus1(va_tlb_key) else '0';
    tlb_match1 <= '1' when tlb_data1(tlb_base) & tlb_data1(tlb_key) = base & a1_bus1(va_tlb_key) else '0';

    tlb_tags_ok0 <= tlb_data0(tlb_tag_re) when a0_write1 = '0' else tlb_data0(tlb_tag_we);
    tlb_tags_ok1 <= tlb_data1(tlb_tag_re);

    tlb_hit0 <= tlb_off or (tlb_match0 and tlb_tags_ok0);
    tlb_hit1 <= tlb_off or (tlb_match1 and tlb_tags_ok1);

    tlb_frame0 <= a0_bus1(address_size - 1 downto page_offs_bits) when tlb_off = '1' else tlb_data0(tlb_frame);
    tlb_frame1 <= a1_bus1(address_size - 1 downto page_offs_bits) when tlb_off = '1' else tlb_data1(tlb_frame);

    di0_keys(cache_key) <= tlb_frame0 & a0_bus1(va_df);
    di1_keys(cache_key) <= tlb_frame1 & a1_bus1(va_df);
    di0_keys(cache_valid) <= ack_i when rd0_state = READ else tlb_hit0 and tlb_data0(tlb_tag_ce) and a0_write1;
    di1_keys(cache_valid) <= ack_i;
    di0_keys(cache_dirty) <= '0' when rd0_state = READ else di0_keys(cache_valid);
    di1_keys(cache_dirty) <= '0';
    di0_data <= dat_i when rd0_state = READ else d0_in;
    di1_data <= dat_i;
    d0_out <= do0_data when rd0_state = CACHE else do0_rg_data;
    d1_out <= do1_data when rd1_state = CACHE else do1_rg_data;
    d0_error <= do0_rg_error;
    d1_error <= do1_rg_error;

    process (clock)
        variable rd : boolean;
        variable wr : boolean;
        variable de_in : boolean;
        variable de_o0 : boolean;
        variable de_o1 : boolean;
        variable ae_a0 : boolean;
        variable ae_a1 : boolean;
        variable ae_o0 : boolean;
        variable ae_o1 : boolean;
    begin
	if clock'event and clock = '1' then
            if stall = '0' then
                if a0_wbase = '1' then
                    base <= d0_in(base'range);
                end if;
                if a1_read = '1' then
                    a1_bus1 <= a1_bus;
                end if;
                if a0_read = '1' or a0_write = '1' then
                    a0_bus1 <= a0_bus;
                end if;
                if a0_write = '1' then
                    d0_in1 <= d0_in;
                end if;
                a0_write1 <= a0_write;
            end if;

            rd := false;
            wr := false;
            de_in := false;
            de_o0 := false;
            de_o1 := false;
            ae_a0 := false;
            ae_a1 := false;
            ae_o0 := false;
            ae_o1 := false;
            
            d0_ready1 <= d0_ready_i;

            if reset = '1' then
                rd0_state <= IDLE;
                do0_rg_error <= '1';
            elsif rd0_state = IDLE then
                if a0_stb = '1' then
                    rd0_state <= CACHE;
                    do0_rg_error <= '0';
                end if;
            elsif rd0_state = CACHE then
                if cache_ready0 = '1' then
                    do0_rg_data <= do0_data;
                    do0_rg_error <= '0';
                    if a0_stb = '0' then
                        rd0_state <= IDLE;
                    end if;
                elsif tlb_hit0 = '0' then
                    do0_rg_error <= '1';
                    rd0_state <= IDLE;
                elsif cache_dirty0 = '1' then
                    rd0_state <= FLUSH;
                    ae_o0 := true;
                    de_o0 := true;
                    wr := true;
                elsif a0_write1 = '1' and (tlb_hit0 = '0' or tag_ce0 = '1') then
                    -- only update dirty, valid, key and error
                    rd0_state <= IDLE;
                    do0_rg_error <= not tlb_hit0;
                elsif a0_write1 = '1' then
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_in := true;
                    wr := true;
                else
                    rd0_state <= READ;
                    ae_a0 := true;
                    rd := true;
                end if;
            elsif rd0_state = FLUSH then
                if ack_any = '0' then
                    wr := true;
                elsif a0_write1 = '1' and (tlb_hit0 = '0' or tag_ce0 = '1') then
                    rd0_state <= IDLE;
                    do0_rg_error <= not tlb_hit0;
                elsif a0_write1 = '1' then
                    rd0_state <= WRITE;
                    ae_a0 := true;
                    de_in := true;
                    wr := true;
                else
                    rd0_state <= READ;
                    ae_a0 := true;
                    rd := true;
                end if;
            elsif rd0_state = READ then
                if ack_any = '0' then
                    rd := true;
                else
                    rd0_state <= IDLE;
                    do0_rg_data <= dat_i;
                    do0_rg_error <= err_i;
                end if;
            elsif rd0_state = WRITE then
                if ack_any = '0' then
                    wr := true;
                else
                    rd0_state <= IDLE;
                    do0_rg_error <= err_i;
                end if;
            end if;

            if reset = '1' then
                rd1_state <= IDLE;
                do1_rg_error <= '0';
            elsif rd1_state = IDLE then
                if a1_stb = '1' then
                    rd1_state <= CACHE;
                    do1_rg_error <= '0';
                end if;
            elsif rd1_state = CACHE then
                if cache_ready1 = '1' then
                    do1_rg_data <= do1_data;
                    do1_rg_error <= '0';
                    if a1_stb = '0' then
                        rd1_state <= IDLE;
                    end if;
                elsif tlb_hit1 = '0' then
                    do1_rg_error <= '1';
                    rd1_state <= IDLE;
                elsif rd or wr or collision = '1' then
                    null;
                elsif cache_dirty1 = '1' and cache_en1 = '1' then
                    rd1_state <= FLUSH;
                    ae_o1 := true;
                    de_o1 := true;
                    wr := true;
                else
                    rd1_state <= READ;
                    ae_a1 := true;
                    rd := true;
                end if;
            elsif rd1_state = FLUSH then
                if ack_any = '0' then
                    wr := true;
                else
                    rd1_state <= READ;
                    ae_a1 := true;
                    rd := true;
                end if;
            elsif rd1_state = READ then
                if ack_any = '0' then
                    rd := true;
                else
                    rd1_state <= IDLE;
                    do1_rg_data <= dat_i;
                    do1_rg_error <= err_i;
                end if;
            end if;

    -- [trace stripped for GHDL]

            if ae_a0 then
                adr_o <= tlb_frame0 & a0_bus1(va_offs);
            end if;
            if ae_a1 then
                adr_o <= tlb_frame1 & a1_bus1(va_offs);
            end if;
            if ae_o0 then
                adr_o <= do0_keys(cache_key) & a0_bus1(va_cache_hash);
            end if;
            if ae_o1 then
                adr_o <= do1_keys(cache_key) & a1_bus1(va_cache_hash);
            end if;

            if de_in then
                dat_o <= d0_in1;
            end if;
            if de_o0 then
                dat_o <= do0_data;
            end if;
            if de_o1 then
                dat_o <= do1_data;
            end if;

            if rd then
                cyc_o <= '1';
                stb_o <= '1';
                we_o <= '0';
            elsif wr then
                cyc_o <= '1';
                stb_o <= '1';
                we_o <= '1';
            else
                cyc_o <= '0';
                stb_o <= '0';
                we_o <= '0';
            end if;
	end if;
    end process;

end architecture Variant1;

