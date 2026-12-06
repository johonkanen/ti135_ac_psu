library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;
    use work.ring_writer_pkg.all;
    use work.async_fifo_pkg.all;

-- Records of 16 bytes written around a ring in the SoC's memory, straight through the memory port (an AXI4
-- master of write bursts): the scope's capture ring without a DMA between.
--
-- The user's side (clock) is ring_writer_pkg's two records; the records cross to the memory port's clock
-- (axi_clock) in a FIFO. There a record is one 128 bit beat, and whatever the FIFO holds goes out in a burst of
-- up to g_burst_beats beats, ended at the bursts' boundaries in the memory and at the ring's end: a lone record
-- is in the memory as soon as a full burst's, so nothing waits for more, and no padding is needed to push the
-- last ones out. ring_out.written counts a burst's records when the memory has answered it.
--
-- axi_reset (the SoC's reset) drops the ring as a refused one: records dropped until the next restart.
--
-- A restart takes the ring's place (base, records) and starts at its first record: the burst under way finishes,
-- what the FIFO still holds is dropped, then the ring is ready. The place must lie in g_first_address ..
-- g_last_address and start at a 4 kB page (a burst then never crosses one); else the ring is refused: its
-- records dropped, nothing written.
entity ring_writer is
    generic(
        g_first_address     : unsigned(31 downto 0) := x"00000000";
        g_last_address      : unsigned(31 downto 0) := x"ffffffff";
        g_fifo_address_bits : positive := 9;      -- the FIFO's records, a power of two
        g_burst_beats       : positive := 16      -- a power of two, 256 at most (4 kB)
    );
    port(
        clock     : in std_logic;
        ring_in   : in ring_write_in_record;
        ring_out  : out ring_write_out_record;

        axi_clock : in std_logic;
        axi_reset : in std_logic;
        axi_out   : out axi_master_out_record;
        axi_in    : in axi_master_in_record
    );
end entity ring_writer;

architecture rtl of ring_writer is

    ------------------------------------------------------------------------ the user's side
    signal fifo_write_in  : fifo_write_in_record(data(127 downto 0));
    signal fifo_write_out : fifo_write_out_record;
    signal held_base      : std_logic_vector(31 downto 0) := (others => '0');
    signal held_records   : unsigned(31 downto 0) := (others => '0');
    signal restarting     : boolean := false;
    signal restart_again  : boolean := false;
    signal restart_toggle : std_logic := '0';
    signal restarted_sync : std_logic_vector(2 downto 0) := "000";
    signal count_sync     : std_logic_vector(2 downto 0) := "000";
    signal count_taken    : std_logic := '0';
    signal user_written   : unsigned(31 downto 0) := (others => '0');
    signal user_errors    : unsigned(15 downto 0) := (others => '0');
    signal refused_sync   : std_logic_vector(1 downto 0) := "00";

    ------------------------------------------------------------------------ the memory port's side
    signal fifo_read_in  : fifo_read_in_record := (read => false);
    signal fifo_read_out : fifo_read_out_record(data(127 downto 0));

    type states is (idle, plan, address, fetch, fetch_wait, beat, send, response, drain, settle, discard);
    signal state : states := idle;
    signal axi   : axi_master_out_record := init_axi_master_out;

    signal restart_sync    : std_logic_vector(2 downto 0) := "000";
    signal restart_pending : boolean := false;
    signal restarted_toggle : std_logic := '0';
    signal quiet           : natural range 0 to 15 := 0;

    signal base       : unsigned(31 downto 0) := (others => '0');
    signal records    : unsigned(31 downto 0) := (others => '0');
    signal position   : unsigned(31 downto 0) := (others => '0');   -- the next record of the ring
    signal burst      : natural range 0 to 256 := 0;                -- the burst's records
    signal beats_left : natural range 0 to 256 := 0;
    signal written    : unsigned(31 downto 0) := (others => '0');
    signal errors     : unsigned(15 downto 0) := (others => '0');
    signal refused    : std_logic := '1';                           -- until a ring has been given

    -- the counts to the user's side: held steady while a toggle tells of them
    signal count_toggle  : std_logic := '0';
    signal count_busy    : boolean := false;
    signal taken_sync    : std_logic_vector(2 downto 0) := "000";
    signal sent_written  : unsigned(31 downto 0) := (others => '0');
    signal sent_errors   : unsigned(15 downto 0) := (others => '0');

    attribute async_reg : boolean;
    attribute async_reg of restarted_sync, count_sync, refused_sync, restart_sync, taken_sync : signal is true;

    function minimum_of(a, b : natural) return natural is
    begin
        if a < b then return a; else return b; end if;
    end function;

begin

    u_fifo : entity work.async_fifo
    generic map(g_width => 128, g_address_bits => g_fifo_address_bits)
    port map(write_clock => clock, write_in => fifo_write_in, write_out => fifo_write_out,
             read_clock => axi_clock, read_in => fifo_read_in, read_out => fifo_read_out);

    ------------------------------------------------------------------------ the user's side
    -- records only into a ring that is ready
    fifo_write_in <= (write => ring_in.write and not restarting and not ring_in.restart, data => ring_in.data);

    ring_out <= (is_ready => not restarting and not ring_in.restart, is_full => fifo_write_out.is_full, written => user_written,
                 refused => refused_sync(1) = '1', errors => user_errors);

    user_side : process(clock)
        variable busy  : boolean;
        variable again : boolean;
    begin
        if rising_edge(clock) then
            restarted_sync <= restarted_sync(1 downto 0) & restarted_toggle;
            count_sync     <= count_sync(1 downto 0) & count_toggle;
            refused_sync   <= refused_sync(0) & refused;

            -- the counts, steady since before their toggle
            if count_sync(2) /= count_sync(1) then
                user_written <= sent_written;
                user_errors  <= sent_errors;
                count_taken  <= not count_taken;
            end if;

            busy  := restarting;
            again := restart_again;
            if ring_in.restart then
                held_base    <= ring_in.base;
                held_records <= ring_in.records;
                user_written <= (others => '0');
                user_errors  <= (others => '0');
                again := true;
            end if;
            -- the memory's side has done one: the ring is ready, unless another was asked for meanwhile
            if busy and restarted_sync(2) /= restarted_sync(1) then
                busy := false;
            end if;
            if again and not busy then
                restart_toggle <= not restart_toggle;
                busy  := true;
                again := false;
            end if;
            restarting    <= busy;
            restart_again <= again;
        end if;
    end process;

    ------------------------------------------------------------------------ the memory port's side
    axi_out <= axi;

    memory_side : process(axi_clock)
        variable ring_end : unsigned(36 downto 0);
        variable in_burst : natural range 0 to 255;
        variable to_end   : unsigned(31 downto 0);
        variable length   : natural range 0 to 256;
        variable next_position : unsigned(31 downto 0);
    begin
        if rising_edge(axi_clock) then
            restart_sync <= restart_sync(1 downto 0) & restart_toggle;
            taken_sync   <= taken_sync(1 downto 0) & count_taken;
            fifo_read_in.read <= false;

            if restart_sync(2) /= restart_sync(1) then
                restart_pending <= true;
            end if;

            -- the counts to the user's side whenever they have changed
            if count_busy then
                if taken_sync(2) /= taken_sync(1) then
                    count_busy <= false;
                end if;
            elsif sent_written /= written or sent_errors /= errors then
                sent_written <= written;
                sent_errors  <= errors;
                count_toggle <= not count_toggle;
                count_busy   <= true;
            end if;

            CASE state is
                WHEN idle =>
                    if restart_pending then
                        restart_pending <= false;
                        quiet <= 0;
                        state <= drain;
                    elsif not fifo_read_out.is_empty then
                        if refused = '1' then
                            fifo_read_in.read <= true;
                            state <= discard;
                        else
                            state <= plan;
                        end if;
                    end if;

                WHEN discard =>
                    state <= idle;

                -- what the FIFO holds now, up to the burst's boundary and the ring's end
                WHEN plan =>
                    in_burst := to_integer(position(7 downto 0)) mod g_burst_beats;
                    to_end   := records - position;
                    length   := minimum_of(fifo_read_out.count, g_burst_beats - in_burst);
                    if to_end < length then
                        length := to_integer(to_end(8 downto 0));
                    end if;
                    burst       <= length;
                    beats_left  <= length;
                    axi.awaddr  <= std_logic_vector(base + shift_left(position, 4));
                    axi.awlen   <= std_logic_vector(to_unsigned(length - 1, 8));
                    axi.awvalid <= '1';
                    state <= address;

                WHEN address =>
                    if axi_in.awready = '1' then
                        axi.awvalid <= '0';
                        state <= fetch;
                    end if;

                WHEN fetch =>
                    fifo_read_in.read <= true;
                    state <= fetch_wait;

                WHEN fetch_wait =>
                    state <= beat;

                WHEN beat =>
                    axi.wdata  <= fifo_read_out.data;
                    axi.wstrb  <= (others => '1');
                    axi.wlast  <= '1' when beats_left = 1 else '0';
                    axi.wvalid <= '1';
                    state <= send;

                WHEN send =>
                    if axi_in.wready = '1' then
                        axi.wvalid <= '0';
                        beats_left <= beats_left - 1;
                        if beats_left = 1 then
                            axi.bready <= '1';
                            state <= response;
                        else
                            state <= fetch;
                        end if;
                    end if;

                WHEN response =>
                    if axi_in.bvalid = '1' then
                        axi.bready <= '0';
                        next_position := position + burst;
                        if next_position >= records then
                            next_position := (others => '0');
                        end if;
                        position <= next_position;
                        written  <= written + burst;
                        if axi_in.bresp(1) = '1' and errors /= x"ffff" then
                            errors <= errors + 1;
                        end if;
                        state <= idle;
                    end if;

                -- a restart: what the FIFO holds is dropped, until nothing has come for a while (the user's side
                -- writes nothing more until the restart is done)
                WHEN drain =>
                    if not fifo_read_out.is_empty then
                        fifo_read_in.read <= true;
                        quiet <= 0;
                    elsif quiet = 15 then
                        base     <= unsigned(held_base);
                        records  <= held_records;
                        position <= (others => '0');
                        written  <= (others => '0');
                        errors   <= (others => '0');
                        ring_end := resize(unsigned(held_base), 37) + shift_left(resize(held_records, 37), 4);
                        if held_records = 0 or held_base(11 downto 0) /= x"000"
                           or unsigned(held_base) < g_first_address
                           or ring_end > resize(g_last_address, 37) + 1 then
                            refused <= '1';
                        else
                            refused <= '0';
                        end if;
                        state <= settle;
                    else
                        quiet <= quiet + 1;
                    end if;

                -- the user's side has the zeroed counts before it hears that the ring is ready
                WHEN settle =>
                    if not count_busy and sent_written = 0 and sent_errors = 0 and written = 0 then
                        restarted_toggle <= not restarted_toggle;
                        state <= idle;
                    end if;
            end CASE;

            -- a reset drops the ring: nothing more is written until the user gives it again (the memory is the
            -- SoC's, which a reset of the SoC hands back to its boot code: U-Boot relocates itself to the top of
            -- the memory, where a ring may be; issues.md 12)
            if axi_reset = '1' then
                state       <= idle;
                axi.awvalid <= '0';
                axi.wvalid  <= '0';
                axi.bready  <= '0';
                refused     <= '1';
                restart_pending <= false;
            end if;
        end if;
    end process;

end architecture rtl;
