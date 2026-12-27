library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.ads7056_pkg.all;
    use work.board_adc_pkg.all;
    use work.async_fifo_pkg.all;

-- The ADS7056 of the control board behind an 8 input analog mux.
--
-- The ADC and the mux run from adc_clock (200 MHz: 50 MHz SCLK, 2.5 MS/s); the registers
-- and the results are in the main clock domain. Settings cross over when a register is
-- written, the results come back through a dual clock FIFO.
--
-- The enabled mux positions are sampled in turn. The ADC delivers a sample in the frame
-- after the one that took it. Its sample and hold takes the sample at the CS falling edge and
-- holds it 100 ns later, so the mux is switched to the next position hold clocks after CS
-- falls and settles while the frame runs; the next frame starts when settle clocks have
-- passed since the switch. The result read in a frame belongs to the position sampled by
-- the previous frame, the first result after a calibration or a stop is dropped.
--
-- Synchronous conversions: a sync_request (a pulse in the main clock domain) converts the sync
-- position exactly lead clocks after it (the CS falling edge, the ADC's sample), to sample at a
-- set point of a switching period away from its edges. From the request no other frame starts:
-- the running one ends, the mux moves to the sync position and settles (a frame is ~0.4 us and
-- the settling 2 us, so a lead of 3 us does), and the frame starts at the lead's end; the
-- positions go on in turn after it, with the one whose turn it was: requests every few microseconds
-- (link_sync's, 160 kHz) leave time for one or two conversions between them, and going on from the sync position
-- had only the position after it converted, the others never. Its result is sync_result with sync_is_new, apart from the
-- positions' results; a request without the sync enabled, or while the ADC is stopped, does
-- nothing.
--
-- A second sync request, sync_b_request, converts a second position the same way (the same lead; its result
-- sync_b_result with sync_b_is_new) and gives way to the first: it is dropped when a request is already
-- waiting for its instant, and a sync_request that comes while it waits takes its place.
-- A second sync conversion is also not made when sync_b_blank is true at its instant (link_sync: the output
-- bridge's edges disturb a link's reading for some microseconds; the level crosses two flip-flops, 10 ns).
-- One made whose blanking comes within the hold clocks (register 16) of its start is dropped: the edge fell while
-- the sample was taken, or just before it with the level still on its way (27 V off in link_fallback_tb).
-- So sync_request's conversions are on their instants whatever sync_b_request does (the output voltage after the output
-- bridge's edges; the second for a DC link at a set place of the DHB's period, link_sync).
--
-- register map, offsets from g_base_address, times in adc_clock clocks
--   0  RW control: bit0 run, bits 15:8 enabled mux positions
--      W: bit1 recalibrate the ADC offset
--   1  RW SCLK: bits 3:0 high clocks, bits 7:4 low clocks
--   2  RW settle clocks after switching the mux. On the control board a floating input
--      leaves charge that takes about 2 us to settle (the default, about 470 kS/s over
--      eight positions); inputs driven at low impedance may use much less, a single
--      enabled position converts at the full rate regardless.
--   3  R  conversions
--   4  R  status: bit0 calibrated, bits 10:8 mux position of the last conversion
--   5  RW clocks between frames (CS high), a frame is 18 SCLKs plus these
--   6  RW sample delay: a bit is read delay+1 clocks after the SCLK falling edge that ends
--      its period. On the board SDO changes 5..10 ns after the SCLK rising edges as seen
--      from the core, at 50 MHz SCLK delays 1 and 2 read the right bits, 3 reads every
--      bit one SCLK late (twice the value)
--   7  R  frames with a bad leading (bits 15:0) / trailing (bits 31:16) zero bit pair
--   8..15  R  latest result of mux position 0..7
--   16 RW hold clocks: the mux switches this long after CS falls, 20 (100 ns) by default
--   17 RW sync: bit0 enable (1), bits 10:8 the sync position (g_sync_position), bits 31:16 the
--      lead, clocks from the request to the conversion (600: 3 us); bit1 the second sync's enable (1),
--      bits 14:12 its position (g_sync_b_position)
--   18 R  the latest sync conversion (as the positions' results)
--   19 R  sync conversions
entity board_adc is
    generic(
        g_base_address : natural := 700;
        -- power-up sample delay (register 6): 1 for board_test's ADC, measured on the board
        g_sample_delay : natural range 0 to 31 := 1;
        -- the mux position converted on sync_request (register 17)
        g_sync_position : natural range 0 to 7 := 2;
        -- the mux position converted on sync_b_request
        g_sync_b_position : natural range 0 to 7 := 0
    );
    port(
        clock        : in std_logic;
        bus_in       : in fpga_interconnect_record;
        bus_out      : out fpga_interconnect_record;


        adc_clock    : in std_logic;

        -- board_adc_pkg's records
        adc_in : in board_adc_in_record := board_adc_in_init;
        adc_out : out board_adc_out_record
    );
end entity board_adc;

architecture rtl of board_adc is

    function to_slv(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n, 32));
    end function;

    -- main clock domain
    signal control      : std_logic_vector(31 downto 0) := x"0000FF01";
    signal sclk_setting : std_logic_vector(31 downto 0) := x"00000022";   -- 50 MHz
    signal settle_r     : std_logic_vector(31 downto 0) := to_slv(400);   -- 2 us, see below
    signal cs_high_r    : std_logic_vector(31 downto 0) := to_slv(8);     -- 400 ns frames
    signal delay_r      : std_logic_vector(31 downto 0) := to_slv(g_sample_delay);
    signal hold_r       : std_logic_vector(31 downto 0) := to_slv(20);    -- 100 ns
    signal sync_r       : std_logic_vector(31 downto 0) := to_slv(600 * 65536 + g_sync_b_position * 4096 + g_sync_position * 256 + 3);
    signal sync_result_r     : scope_sample := (others => '0');
    signal sync_conversions  : unsigned(31 downto 0) := (others => '0');
    signal sync_toggle  : std_logic := '0';
    signal sync_b_toggle : std_logic := '0';
    signal sync_b_result_r : scope_sample := (others => '0');
    signal conversions  : unsigned(31 downto 0) := (others => '0');
    signal leading_errors, trailing_errors : unsigned(15 downto 0) := (others => '0');
    signal status       : std_logic_vector(31 downto 0);
    signal settings_toggle, calibrate_toggle : std_logic := '0';
    signal calibrated_sync : std_logic_vector(1 downto 0) := "00";

    type result_array is array (0 to 7) of std_logic_vector(31 downto 0);
    signal results       : result_array := (others => (others => '0'));
    signal positions_r   : scope_sample_array(0 to 7) := (others => (others => '0'));
    signal latest_r      : unsigned(13 downto 0) := (others => '0');
    signal last_position : natural range 0 to 7 := 0;

    -- result FIFO: sync, trailing error, leading error, position, value
    constant fifo_width : natural := 21;
    signal fifo_write, fifo_read : boolean := false;
    signal fifo_full, fifo_empty : boolean;
    signal fifo_in, fifo_out : std_logic_vector(fifo_width-1 downto 0) := (others => '0');
    signal fifo_write_in  : fifo_write_in_record(data(fifo_width-1 downto 0));
    signal fifo_write_out : fifo_write_out_record;
    signal fifo_read_in   : fifo_read_in_record;
    signal fifo_read_out  : fifo_read_out_record(data(fifo_width-1 downto 0));
    signal fifo_valid : boolean_vector(0 to 0) := (others => false);

    -- adc clock domain
    signal toggle_sync, calibrate_sync : std_logic_vector(2 downto 0) := "000";
    signal run          : boolean := true;
    signal mask         : std_logic_vector(7 downto 0) := x"FF";
    signal sclk_high, sclk_low : natural range 1 to 15 := 2;
    signal settle       : natural range 0 to 2**16-1 := 400;
    signal hold         : natural range 0 to 255 := 20;
    signal cs_high      : natural range 1 to 255 := 8;
    signal sample_delay : natural range 0 to 31 := g_sample_delay;
    signal calibrated_bit : std_logic := '0';

    signal start, calibrate : boolean := false;
    signal adc_is_ready, is_calibrated, result_is_new, sample_taken : boolean;
    signal leading_error, trailing_error : boolean;
    signal result : unsigned(13 downto 0);

    signal position          : natural range 0 to 7 := 0;   -- mux selection
    signal frame_position    : natural range 0 to 7 := 0;   -- sampled by the running frame
    signal sampled_position  : natural range 0 to 7 := 0;   -- sampled by the previous frame
    signal sample_is_pending : boolean := false;
    signal frame_has_sample  : boolean := false;
    signal settle_count      : natural range 0 to 2**16-1 := 0;
    signal hold_count        : natural range 0 to 255 := 0;
    signal switch_pending    : boolean := false;            -- the mux moves on after hold
    signal switch_to         : natural range 0 to 7 := 0;   -- to this
    signal turn              : natural range 0 to 7 := 0;   -- the position to convert next, the syncs apart
    signal sync_sync         : std_logic_vector(2 downto 0) := "000";
    signal sync_enable       : boolean := true;
    signal sync_position     : natural range 0 to 7 := g_sync_position;
    signal sync_lead         : natural range 0 to 2**16-1 := 600;
    signal sync_b_sync       : std_logic_vector(2 downto 0) := "000";
    signal blank_main        : std_logic := '0';
    signal blank_sync        : std_logic_vector(1 downto 0) := "00";
    signal sync_b_enable     : boolean := true;
    signal sync_b_position   : natural range 0 to 7 := g_sync_b_position;
    signal armed_position    : natural range 0 to 7 := g_sync_position;   -- the waiting request's
    signal armed_is_b        : boolean := false;
    signal start_is_b, frame_is_b, sampled_is_b : boolean := false;
    signal b_watch           : natural range 0 to 263 := 0;     -- the second sync's sample being taken, clocks left
    signal frame_b_spoiled   : boolean := false;            -- blanked meanwhile
    signal sampled_b_spoiled : boolean := false;
    signal sync_armed        : boolean := false;            -- a request: waiting for its instant
    signal sync_wait         : natural range 0 to 2**16-1 := 0;
    signal start_is_sync     : boolean := false;            -- the frame started is the sync one
    signal frame_is_sync     : boolean := false;
    signal sampled_is_sync   : boolean := false;

    attribute async_reg : boolean;
    attribute async_reg of toggle_sync, calibrate_sync, calibrated_sync, sync_sync, sync_b_sync, blank_sync : signal is true;

    function next_enabled(mask : std_logic_vector(7 downto 0); current : natural) return natural is
        variable p : natural range 0 to 7;
    begin
        for i in 1 to 8 loop
            p := (current + i) mod 8;
            if mask(p) = '1' then
                return p;
            end if;
        end loop;
        return current;
    end function;

    function at_least_1(v : std_logic_vector(3 downto 0)) return natural is
    begin
        if v = "0000" then
            return 1;
        end if;
        return to_integer(unsigned(v));
    end function;

    function to_std(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;

    -- ads7056's ports (u_ads7056)
    signal ads7056_in  : ads7056_in_record := ads7056_in_init;
    signal ads7056_out : ads7056_out_record;

begin

    status    <= x"00000" & '0' & std_logic_vector(to_unsigned(last_position, 3))
                 & "0000000" & calibrated_sync(1);
    adc_out.positions <= positions_r;
    adc_out.latest    <= latest_r;
    adc_out.mux       <= std_logic_vector(to_unsigned(position, 3));
    adc_out.sync_result <= sync_result_r;
    adc_out.sync_b_result <= sync_b_result_r;

------------------------------------------------------------------------
    registers : process(clock)
        variable p : natural range 0 to 7;
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_data_to_address          (bus_in, bus_out, g_base_address + 0, control);
            connect_data_to_address          (bus_in, bus_out, g_base_address + 1, sclk_setting);
            connect_data_to_address          (bus_in, bus_out, g_base_address + 2, settle_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 3, std_logic_vector(conversions));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 4, status);
            connect_data_to_address          (bus_in, bus_out, g_base_address + 5, cs_high_r);
            connect_data_to_address          (bus_in, bus_out, g_base_address + 6, delay_r);
            connect_data_to_address          (bus_in, bus_out, g_base_address + 16, hold_r);
            connect_data_to_address          (bus_in, bus_out, g_base_address + 17, sync_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 18, x"0000" & sync_result_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 19, std_logic_vector(sync_conversions));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 7,
                std_logic_vector(trailing_errors) & std_logic_vector(leading_errors));
            for i in 0 to 7 loop
                connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 8 + i, results(i));
            end loop;

            -- a written setting is taken over by the adc clock domain
            for offset in 0 to 6 loop
                if write_is_requested_to_address(bus_in, g_base_address + offset) then
                    settings_toggle <= not settings_toggle;
                end if;
            end loop;
            if write_is_requested_to_address(bus_in, g_base_address + 16) or
               write_is_requested_to_address(bus_in, g_base_address + 17) then
                settings_toggle <= not settings_toggle;
            end if;
            if adc_in.sync_request then
                sync_toggle <= not sync_toggle;
            end if;
            if adc_in.sync_b_request then
                sync_b_toggle <= not sync_b_toggle;
            end if;
            if adc_in.sync_b_blank then blank_main <= '1'; else blank_main <= '0'; end if;
            if write_is_requested_to_address(bus_in, g_base_address) and get_slv_data(bus_in)(1) = '1' then
                calibrate_toggle <= not calibrate_toggle;
            end if;
            calibrated_sync <= calibrated_sync(0) & calibrated_bit;

            -- results from the adc clock domain: fifo_out is valid the clock after a read
            fifo_read  <= not fifo_empty and not fifo_read;
            fifo_valid(0) <= fifo_read and not fifo_empty;
            adc_out.is_new <= false;
            adc_out.sync_is_new <= false;
            adc_out.sync_b_is_new <= false;
            if fifo_valid(0) and fifo_out(19) = '1' and fifo_out(20) = '1' then
                -- the second sync conversion
                sync_b_result_r       <= "00" & fifo_out(13 downto 0);
                adc_out.sync_b_is_new <= true;
            elsif fifo_valid(0) and fifo_out(19) = '1' then
                -- the sync conversion: apart from the positions' results
                sync_result_r       <= "00" & fifo_out(13 downto 0);
                adc_out.sync_is_new <= true;
                sync_conversions    <= sync_conversions + 1;
            elsif fifo_valid(0) then
                p := to_integer(unsigned(fifo_out(16 downto 14)));
                results(p)     <= x"0000" & "00" & fifo_out(13 downto 0);
                positions_r(p) <= "00" & fifo_out(13 downto 0);
                latest_r       <= unsigned(fifo_out(13 downto 0));
                last_position  <= p;
                adc_out.new_position   <= p;
                adc_out.is_new         <= true;
                conversions    <= conversions + 1;
                if fifo_out(17) = '1' then
                    leading_errors <= leading_errors + 1;
                end if;
                if fifo_out(18) = '1' then
                    trailing_errors <= trailing_errors + 1;
                end if;
            end if;
        end if;
    end process;

    u_result_fifo : entity work.async_fifo
    generic map(g_width => fifo_width, g_address_bits => 4)
    port map(write_clock => adc_clock, write_in => fifo_write_in, write_out => fifo_write_out,
             read_clock => clock, read_in => fifo_read_in, read_out => fifo_read_out);
    fifo_write_in <= (write => fifo_write, data => fifo_in);
    fifo_full     <= fifo_write_out.is_full;
    fifo_read_in  <= (read => fifo_read);
    fifo_out      <= fifo_read_out.data;
    fifo_empty    <= fifo_read_out.is_empty;

------------------------------------------------------------------------
    ads7056_in <= (sclk_high => sclk_high, sclk_low => sclk_low, cs_high => cs_high, sample_delay => sample_delay, start => start, calibrate => calibrate, sdo => adc_in.sdo);
    u_ads7056 : entity work.ads7056
    port map(
         clock   => adc_clock
        ,adc_in  => ads7056_in
        ,adc_out => ads7056_out
    );
    adc_is_ready <= ads7056_out.is_ready;
    is_calibrated <= ads7056_out.is_calibrated;
    result <= ads7056_out.result;
    result_is_new <= ads7056_out.result_is_new;
    leading_error <= ads7056_out.leading_error;
    trailing_error <= ads7056_out.trailing_error;
    sample_taken <= ads7056_out.sample_taken;
    adc_out.sclk <= ads7056_out.sclk;
    adc_out.cs_n <= ads7056_out.cs_n;

    sequencer : process(adc_clock)
        variable next_position : natural range 0 to 7;
    begin
        if rising_edge(adc_clock) then
            calibrated_bit <= to_std(is_calibrated);

            -- settings: the registers have been stable for several clocks when the toggle arrives
            toggle_sync    <= toggle_sync(1 downto 0) & settings_toggle;
            calibrate_sync <= calibrate_sync(1 downto 0) & calibrate_toggle;
            if toggle_sync(2) /= toggle_sync(1) then
                run          <= control(0) = '1';
                mask         <= control(15 downto 8);
                sclk_high    <= at_least_1(sclk_setting(3 downto 0));
                sclk_low     <= at_least_1(sclk_setting(7 downto 4));
                settle       <= to_integer(unsigned(settle_r(15 downto 0)));
                if cs_high_r(7 downto 0) = x"00" then
                    cs_high <= 1;
                else
                    cs_high <= to_integer(unsigned(cs_high_r(7 downto 0)));
                end if;
                sample_delay <= to_integer(unsigned(delay_r(4 downto 0)));
                hold         <= to_integer(unsigned(hold_r(7 downto 0)));
                sync_enable   <= sync_r(0) = '1';
                sync_position <= to_integer(unsigned(sync_r(10 downto 8)));
                sync_lead     <= to_integer(unsigned(sync_r(31 downto 16)));
                sync_b_enable   <= sync_r(1) = '1';
                sync_b_position <= to_integer(unsigned(sync_r(14 downto 12)));
            end if;

            -- a sync request: its conversion lead clocks from now (the crossing's clocks counted in)
            sync_sync   <= sync_sync(1 downto 0) & sync_toggle;
            sync_b_sync <= sync_b_sync(1 downto 0) & sync_b_toggle;
            blank_sync  <= blank_sync(0) & blank_main;
            if sync_sync(2) /= sync_sync(1) and sync_enable then
                -- the first sync's: also in place of a second one that waits
                sync_armed     <= true;
                armed_position <= sync_position;
                armed_is_b     <= false;
                if sync_lead > 3 then
                    sync_wait <= sync_lead - 3;
                else
                    sync_wait <= 0;
                end if;
            elsif sync_b_sync(2) /= sync_b_sync(1) and sync_b_enable and not sync_armed then
                -- the second sync's: only when none waits
                sync_armed     <= true;
                armed_position <= sync_b_position;
                armed_is_b     <= true;
                if sync_lead > 3 then
                    sync_wait <= sync_lead - 3;
                else
                    sync_wait <= 0;
                end if;
            elsif sync_wait > 0 then
                sync_wait <= sync_wait - 1;
            end if;
            calibrate <= calibrate_sync(2) /= calibrate_sync(1);

            start      <= false;
            fifo_write <= false;

            -- the second sync's sample: blanked while it is taken and held
            if b_watch > 0 then
                b_watch <= b_watch - 1;
                if blank_sync(1) = '1' then
                    frame_b_spoiled <= true;
                end if;
            end if;

            -- the mux settles from its last switch
            if settle_count < 2**16-1 then
                settle_count <= settle_count + 1;
            end if;

            if not run or mask = x"00" or calibrate then
                sample_is_pending <= false;
                frame_has_sample  <= false;
                sync_armed        <= false;
            elsif sync_armed then
                -- no other frame until the sync one: the running frame ends, the mux goes to the sync
                -- position and settles, the frame starts on the instant
                if adc_is_ready and not start and not switch_pending then
                    if position /= armed_position then
                        position     <= armed_position;
                        settle_count <= 0;
                    elsif sync_wait = 0 then
                        -- the second sync's not made while blanked
                        if not (armed_is_b and blank_sync(1) = '1') then
                            start         <= true;
                            start_is_sync <= true;
                            start_is_b    <= armed_is_b;
                            if armed_is_b then
                                b_watch         <= hold + 8;    -- the CS edge, the hold and the level's crossing
                                frame_b_spoiled <= false;
                            end if;
                        end if;
                        sync_armed    <= false;
                    end if;
                end if;
            elsif adc_is_ready and not start and not switch_pending and settle_count >= settle then
                if mask(position) = '1' then
                    start <= true;
                else
                    -- the selected position was disabled, move on without a sample
                    position     <= next_enabled(mask, position);
                    turn         <= next_enabled(mask, position);
                    settle_count <= 0;
                end if;
            end if;

            if sample_taken then
                -- the sample is taken, the mux moves on once it is held
                frame_position   <= position;
                frame_has_sample <= true;
                frame_is_sync    <= start_is_sync;
                frame_is_b       <= start_is_b;
                start_is_sync    <= false;
                start_is_b       <= false;
                hold_count       <= 0;
                -- after a sync conversion the position whose turn it was
                next_position := turn when start_is_sync else next_enabled(mask, position);
                turn             <= next_position;
                switch_to        <= next_position;
                switch_pending   <= next_position /= position;
            elsif switch_pending then
                if hold_count + 1 >= hold then
                    position       <= switch_to;
                    settle_count   <= 0;
                    switch_pending <= false;
                else
                    hold_count <= hold_count + 1;
                end if;
            end if;

            if result_is_new then
                -- this frame read out the sample of the previous frame
                if sample_is_pending and not (sampled_is_b and sampled_b_spoiled) then
                    fifo_in    <= to_std(sampled_is_b) & to_std(sampled_is_sync) & to_std(trailing_error) & to_std(leading_error)
                                  & std_logic_vector(to_unsigned(sampled_position, 3)) & std_logic_vector(result);
                    fifo_write <= true;
                end if;
                sampled_position  <= frame_position;
                sampled_is_sync   <= frame_is_sync;
                sampled_is_b      <= frame_is_b;
                sampled_b_spoiled <= frame_b_spoiled;
                sample_is_pending <= frame_has_sample and run;
                frame_has_sample  <= false;
                frame_is_sync     <= false;
                frame_is_b        <= false;
            end if;
        end if;
    end process;

end architecture rtl;
