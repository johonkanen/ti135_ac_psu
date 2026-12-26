library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.fixed_format_pkg.all;
    use work.ad_subsystem_pkg.all;
    use work.board_adc_pkg.all;
    use work.sdm_adc_pkg.all;

-- The control board's two ADS7056, each behind its own 8 input analog mux
-- (source/adc/board_adc.vhd), with the pins and names of the power supply design
-- (ac_in_ac_out_lab_power_supply):
--   sec  registers at g_sec_address (700..), board_test's ADC: mux 0 vdc_out, 1 vac_out,
--        2 vfilter_out
--   pri  registers at g_pri_address (720..): mux 0 vac_in, 1 vdc_in, 3 vfilter_in. Its SPI
--        goes through the primary side's 150 Mbps digital isolators (SDO back on a 3.3 V
--        pin), so its bits arrive about 10 ns later than sec's: sample delays 3..6 read
--        clean frames (1 and 2 one bit early, 7 one bit late), 5 is used
-- sdm  registers at g_sdm_address (740..): the power stage's three isolated sigma-delta current
--      modulators on a common 20 MHz clock (source/adc/sdm_adc.vhd), channel 0 grid_inu
--      (iac_in), 1 output_inu (iac_out), 2 dab (i_dab); their filtered results are probes too.
-- Both run from power up with all eight mux positions enabled. The ADCs run from adc_clock
-- (200 MHz: 50 MHz SCLK, 2.5 MS/s each), the registers and results from clock. The latest
-- results, 0..16383, are probes of the scope.
entity ad_subsystem is
    generic(
        g_sec_address : natural := 700;
        g_pri_address : natural := 720;
        g_sdm_address : natural := 740
    );
    port(
        clock     : in std_logic;
        adc_clock : in std_logic;
        bus_in    : in fpga_interconnect_record;
        bus_out   : out fpga_interconnect_record;
        -- ad_subsystem_pkg's records: from the output bridge's modulator, to the scope, the measurements for the
        -- scaler, the pins
        sync         : in ad_sync_record := ad_sync_init;
        scope        : out ad_scope_record;
        measurements : out ad_measurements_record;
        link_made    : out std_logic_vector(1 downto 0);   -- a link sync conversion's result: 0 the primary's, 1 the secondary's
        pins_in      : in ad_pins_in_record;
        pins_out     : out ad_pins_out_record
    );
end entity ad_subsystem;

architecture rtl of ad_subsystem is
    signal sec_result, pri_result : unsigned(13 downto 0);
    signal sec_pos, pri_pos       : scope_sample_array(0 to 7);
    signal sdm_res, sdm_mean      : scope_sample_array(0 to 2);
    -- the DC links' readings for the scaler: link_sync's conversions while they come, else the free running
    -- positions' (link_reading)
    signal sec_link_sync_value, sec_link_free_value, sec_link_value : signed(31 downto 0);
    signal pri_link_sync_value, pri_link_free_value, pri_link_value : signed(31 downto 0);
    signal sec_link_free_new, pri_link_free_new : boolean;
    signal sec_link_ready, pri_link_ready : std_logic;
    signal sec_sync_raw           : scope_sample;
    signal sec_sync               : scope_sample := (others => '0');   -- less its edge's offset
    signal sec_sync_raw_new       : boolean;
    signal sec_sync_new           : boolean := false;
    -- the edge the last sync request followed (latched at the request: its result comes some 4 us on, the next
    -- request 10 us or more after it)
    signal sync_offset            : signed(15 downto 0) := (others => '0');
    signal sdm_mid_samples        : scope_sample_array(0 to 2);
    signal sdm_mids_ready         : boolean;
    signal sdm_strm               : scope_sample_array(0 to 2);
    signal sdm_samp               : scope_sample_array(0 to 2);
    signal sdm_sampled_ready      : boolean;
    signal sdm_mid                : scope_sample;
    signal sdm_mid_ready          : boolean;
    signal sec_new, pri_new, sdm_new : boolean;
    signal sec_new_position, pri_new_position : natural range 0 to 7;
    signal bus_from_sec, bus_from_pri, bus_from_sdm : fpga_interconnect_record := init_fpga_interconnect;
    -- scope's and pins_out's fields: read here too, so signals of their own
    signal sec_latest, pri_latest       : scope_sample;
    signal sec_positions, pri_positions : scope_sample_array(0 to 7);
    signal sdm_results, sdm_means, sdm_sampled : scope_sample_array(0 to 2);
    signal sdm_raw_bits, sdm_midpoint   : scope_sample;
    signal sec_sclk, sec_cs_n, pri_sclk, pri_cs_n, sdm_clock : std_logic;
    signal sec_mux, pri_mux             : std_logic_vector(2 downto 0);

    -- board_adc's ports (u_sec_adc)
    signal sec_adc_in  : board_adc_in_record := board_adc_in_init;
    signal sec_adc_out : board_adc_out_record;

    -- board_adc's ports (u_pri_adc)
    signal pri_adc_in  : board_adc_in_record := board_adc_in_init;
    signal pri_adc_out : board_adc_out_record;

    -- sdm_adc's ports (u_sdm_adc)
    signal sdm_adc_in  : sdm_adc_in_record := sdm_adc_in_init;
    signal sdm_adc_out : sdm_adc_out_record;

begin
    pins_out <= (sec => (sclk => sec_sclk, cs_n => sec_cs_n, mux => sec_mux),
                 pri => (sclk => pri_sclk, cs_n => pri_cs_n, mux => pri_mux), sdm_clock => sdm_clock);
    scope <= (sec_latest => sec_latest, sec_positions => sec_positions, pri_latest => pri_latest,
              pri_positions => pri_positions, sdm_results => sdm_results, sdm_stream => sdm_strm, sdm_means => sdm_means,
              sdm_sampled => sdm_sampled, sdm_raw_bits => sdm_raw_bits, sdm_midpoint => sdm_midpoint,
              sec_sync => sec_sync, sdm_mids => sdm_mid_samples, pri_sync => pri_adc_out.sync_result,
              sec_link_sync => sec_adc_out.sync_b_result);

    -- the secondary's sync conversions: the output bridge's (vfilt_out), and giving way to them link_sync's (vdc_out)
    sec_adc_in <= (sdo => pins_in.sec_sdo, sync_request => sync.adc_request, sync_b_request => sync.link_request_secondary,
                   sync_b_blank => sync.link_blank);
    u_sec_adc : entity work.board_adc
    generic map(g_base_address => g_sec_address)
    port map(
         clock     => clock
        ,bus_in    => bus_in
        ,bus_out   => bus_from_sec
        ,adc_clock => adc_clock
        ,adc_in    => sec_adc_in
        ,adc_out   => sec_adc_out
    );
    sec_result <= sec_adc_out.latest;
    sec_pos <= sec_adc_out.positions;
    sec_new <= sec_adc_out.is_new;
    sec_mux <= sec_adc_out.mux;
    sec_sclk <= sec_adc_out.sclk;
    sec_cs_n <= sec_adc_out.cs_n;
    sec_new_position <= sec_adc_out.new_position;

    pri_adc_in <= (sdo => pins_in.pri_sdo, sync_request => sync.link_request, sync_b_request => false,
                   sync_b_blank => false);
    u_pri_adc : entity work.board_adc
    generic map(g_base_address => g_pri_address, g_sample_delay => 5, g_sync_position => 1)   -- sync: vdc_in
    port map(
         clock     => clock
        ,bus_in    => bus_in
        ,bus_out   => bus_from_pri
        ,adc_clock => adc_clock
        ,adc_in    => pri_adc_in
        ,adc_out   => pri_adc_out
    );
    pri_result <= pri_adc_out.latest;
    pri_pos <= pri_adc_out.positions;
    pri_new <= pri_adc_out.is_new;
    pri_mux <= pri_adc_out.mux;
    pri_sclk <= pri_adc_out.sclk;
    pri_cs_n <= pri_adc_out.cs_n;
    pri_new_position <= pri_adc_out.new_position;

    sdm_adc_in <= (sample => sync.sdm_sample, marker => sync.sdm_marker, period_start => sync.sdm_period_start,
                   mid_sample => sync.mid_request, mid_middle => sync.mid_is_middle,
                   mid_start_weight => sync.mid_start_weight, sdm_data => pins_in.sdm_data);
    u_sdm_adc : entity work.sdm_adc
    generic map(g_base_address => g_sdm_address, g_channels => 3)
    port map(
         clock     => clock
        ,bus_in    => bus_in
        ,bus_out   => bus_from_sdm
        ,adc_clock => adc_clock
        ,adc_in    => sdm_adc_in
        ,adc_out   => sdm_adc_out
    );
    sdm_res <= sdm_adc_out.results;
    sdm_strm <= sdm_adc_out.stream;
    sec_sync_raw <= sec_adc_out.sync_result;
    sec_sync_raw_new <= sec_adc_out.sync_is_new;

    -- the sync reading less the offset of the edge its request followed (none with the bridge off): the readings
    -- after leg 1's rising and falling edges have errors of their own (the edges' common mode tails, issues.md 21)
    sync_correction : process(clock)
        variable corrected : signed(17 downto 0);
    begin
        if rising_edge(clock) then
            if sync.adc_request then
                if not sync.adc_after_edge then
                    sync_offset <= (others => '0');
                elsif sync.adc_after_rising then
                    sync_offset <= sync.sync_offset_rising;
                else
                    sync_offset <= sync.sync_offset_falling;
                end if;
            end if;
            sec_sync_new <= sec_sync_raw_new;
            if sec_sync_raw_new then
                corrected := signed(std_logic_vector'("00" & sec_sync_raw)) - resize(sync_offset, 18);
                if corrected < 0 then
                    corrected := (others => '0');
                elsif corrected > 16383 then
                    corrected := to_signed(16383, 18);
                end if;
                sec_sync <= std_logic_vector(corrected(15 downto 0));
            end if;
        end if;
    end process;
    sdm_mid_samples <= sdm_adc_out.mids;
    sdm_mids_ready  <= sdm_adc_out.mids_ready;
    sdm_mean <= sdm_adc_out.means;
    sdm_new <= sdm_adc_out.is_new;
    sdm_samp <= sdm_adc_out.sampled;
    sdm_sampled_ready <= sdm_adc_out.sampled_ready;
    sdm_raw_bits <= sdm_adc_out.raw_bits;
    sdm_mid <= sdm_adc_out.midpoint;
    sdm_mid_ready <= sdm_adc_out.midpoint_ready;
    sdm_clock <= sdm_adc_out.sdm_clock;

    bus_out    <= bus_from_sec and bus_from_pri and bus_from_sdm;
    sec_latest <= to_probe(sec_result);
    pri_latest <= to_probe(pri_result);
    sec_positions <= sec_pos;
    pri_positions <= pri_pos;
    sdm_results   <= sdm_res;
    sdm_means     <= sdm_mean;
    sdm_sampled   <= sdm_samp;
    sdm_midpoint  <= sdm_mid;
    -- 25: the output current's midpoint samples (twice a period)
    measurements.values(25)       <= resize(signed(sdm_mid), 32);
    measurements.ready(25) <= '1' when sdm_mid_ready else '0';
    -- 26: vfilt_out converted 8 us after each of the output bridge's edges, less that edge's offset
    measurements.values(26)       <= resize(signed('0' & sec_sync), 32);
    measurements.ready(26) <= '1' when sec_sync_new else '0';

    -- the values_out for the scaler: the ADC counts as they are (unsigned 0..16383), the
    -- sigma-delta results sign extended; a strobe for the position a result is new for, all
    -- three sigma-delta channels at once
    -- vdc_out (sec position 0) and vdc_in (pri position 1) from link_sync's conversions while those are used
    link_made(0) <= '1' when pri_adc_out.sync_is_new else '0';
    link_made(1) <= '1' when sec_adc_out.sync_b_is_new else '0';
    sec_link_sync_value <= resize(signed('0' & sec_adc_out.sync_b_result), 32);
    sec_link_free_value <= resize(signed('0' & sec_pos(0)), 32);
    sec_link_free_new   <= sec_new and sec_new_position = 0;
    u_sec_link_reading : entity work.link_reading
    port map(clock => clock, enabled => sync.link_enabled, recent_clocks => sync.link_recent_clocks,
             sync_value => sec_link_sync_value, sync_new => sec_adc_out.sync_b_is_new,
             free_value => sec_link_free_value, free_new => sec_link_free_new,
             value => sec_link_value, ready => sec_link_ready, sync_used => open);

    pri_link_sync_value <= resize(signed('0' & pri_adc_out.sync_result), 32);
    pri_link_free_value <= resize(signed('0' & pri_pos(1)), 32);
    pri_link_free_new   <= pri_new and pri_new_position = 1;
    u_pri_link_reading : entity work.link_reading
    port map(clock => clock, enabled => sync.link_enabled, recent_clocks => sync.link_recent_clocks,
             sync_value => pri_link_sync_value, sync_new => pri_adc_out.sync_is_new,
             free_value => pri_link_free_value, free_new => pri_link_free_new,
             value => pri_link_value, ready => pri_link_ready, sync_used => open);

    measurement_channels : for p in 0 to 7 generate
        sec_channel : if p = 0 generate
            measurements.values(p) <= sec_link_value;
            measurements.ready(p)  <= sec_link_ready;
        else generate
            measurements.values(p) <= resize(signed('0' & sec_pos(p)), 32);
            measurements.ready(p)  <= '1' when sec_new and sec_new_position = p else '0';
        end generate;
        pri_channel : if p = 1 generate
            measurements.values(8 + p) <= pri_link_value;
            measurements.ready(8 + p)  <= pri_link_ready;
        else generate
            measurements.values(8 + p) <= resize(signed('0' & pri_pos(p)), 32);
            measurements.ready(8 + p)  <= '1' when pri_new and pri_new_position = p else '0';
        end generate;
    end generate;
    sdm_channels : for c in 0 to 2 generate
        measurements.values(16 + c)       <= resize(signed(sdm_res(c)), 32);
        measurements.ready(16 + c) <= '1' when sdm_new else '0';
        -- 19..21: their means over a switching period
        measurements.values(19 + c)       <= resize(signed(sdm_mean(c)), 32);
        measurements.ready(19 + c) <= '1' when sdm_new else '0';
        -- 22..24: the means at the sample pulses
        measurements.values(22 + c)       <= resize(signed(sdm_samp(c)), 32);
        measurements.ready(22 + c) <= '1' when sdm_sampled_ready else '0';
        -- 27..29: the filtered values at the output bridge's mid sample
        measurements.values(27 + c)       <= resize(signed(sdm_mid_samples(c)), 32);
        measurements.ready(27 + c) <= '1' when sdm_mids_ready else '0';
    end generate;

end architecture rtl;
