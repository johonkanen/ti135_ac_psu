library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.scope_pkg.all;
    use work.fixed_format_pkg.all;

-- ad_subsystem's ports: the card's two muxed ADCs (secondary and primary side) and the three sigma-delta
-- modulators, to the pins, the scope, the measurement scaler and from the output bridge's modulator.
package ad_subsystem_pkg is

    -- a muxed ADC's pins (an ADS7056 behind an 8:1 mux)
    type board_adc_pins_out_record is record
        sclk : std_logic;
        cs_n : std_logic;
        mux  : std_logic_vector(2 downto 0);
    end record;

    type ad_pins_out_record is record
        sec       : board_adc_pins_out_record;
        pri       : board_adc_pins_out_record;
        sdm_clock : std_logic;   -- the sigma-delta modulators' clock
    end record;

    type ad_pins_in_record is record
        sec_sdo  : std_logic;
        pri_sdo  : std_logic;
        sdm_data : std_logic_vector(0 to 2);   -- 0 the input bridge's, 1 the output bridge's, 2 the DHB's
    end record;

    -- from the output bridge's modulator, for the sigma-delta channels (sdm_adc)
    type ad_sync_record is record
        sdm_sample       : boolean;     -- a pulse twice a period: the period means are taken at it
        sdm_marker       : std_logic;   -- recorded with the output current modulator's raw bits
        sdm_period_start : boolean;     -- the modulator's period starts, for the midpoint sampler
        adc_request      : boolean;     -- the secondary board ADC's synchronous conversion (output_bridge_driver)
        adc_after_edge   : boolean;     -- with it: after a switching edge (else no offset)
        adc_after_rising : boolean;     -- with it: after leg 1's rising edge (else its falling one)
        sync_offset_rising  : signed(15 downto 0);   -- counts taken off a sync reading after the rising edge
        sync_offset_falling : signed(15 downto 0);   -- after the falling edge
        mid_request      : boolean;     -- the filtered currents' samples, twice a period (output_bridge_driver)
        mid_is_middle    : boolean;     -- with mid_request: the period's middle one
        mid_start_weight : natural range 0 to 8;   -- the start's sample's weight, eighths (full_bridge_pkg)
        link_request     : boolean;     -- the DC links' synchronous conversions (link_sync): the primary ADC's sync
                                        -- (vdc_in)
        link_request_secondary : boolean;  -- and the secondary ADC's second sync (vdc_out)
        link_blank       : boolean;     -- no link conversion on the secondary ADC now (the output's edges)
        link_recent_clocks : natural range 0 to 2**20-1;   -- link_reading's time
        link_enabled     : boolean;     -- the scaler's vdc_in and vdc_out from them while they come
    end record;

    constant ad_sync_init : ad_sync_record := (sdm_sample => false, sdm_marker => '0', sdm_period_start => false,
                                               adc_request => false, adc_after_edge => false, adc_after_rising => false,
                                               sync_offset_rising => (others => '0'), sync_offset_falling => (others => '0'),
                                               mid_request => false, mid_is_middle => false, mid_start_weight => 4,
                                               link_request => false, link_request_secondary => false,
                                               link_blank => false, link_recent_clocks => 62500,
                                               link_enabled => false);

    -- to the scope, synchronous to clock
    type ad_scope_record is record
        sec_latest    : scope_sample;
        sec_positions : scope_sample_array(0 to 7);
        pri_latest    : scope_sample;
        pri_positions : scope_sample_array(0 to 7);
        sdm_results   : scope_sample_array(0 to 2);
        sdm_stream    : scope_sample_array(0 to 2);   -- the same at every bit, 20 MS/s
        sdm_means     : scope_sample_array(0 to 2);
        sdm_sampled   : scope_sample_array(0 to 2);   -- the period means taken at sdm_sample's pulses
        sdm_raw_bits  : scope_sample;                 -- the output current modulator's raw bits with the marker
        sdm_midpoint  : scope_sample;                 -- the output current's midpoint sampler
        sec_sync      : scope_sample;                 -- the secondary ADC's synchronous conversion (vfilt_out)
        sdm_mids      : scope_sample_array(0 to 2);   -- the filtered currents at the output bridge's mid sample
        pri_sync      : scope_sample;                 -- the primary ADC's synchronous conversion (vdc_in, link_sync)
        sec_link_sync : scope_sample;                 -- the secondary ADC's second one (vdc_out, link_sync)
    end record;

    -- Every measurement for the scaler, raw counts, synchronous to clock: 0..7 the sec mux positions, 8..15 the pri
    -- ones (0..16383), 16..18 the sigma-delta results (signed, filtered at 20 MHz), 19..21 their means over a
    -- switching period, 22..24 those means taken at sdm_sample's pulses, 25 the midpoint sampler's, 26 the sec
    -- ADC's synchronous conversion (vfilt_out, 8 us after the output bridge's edge), 27..29 the filtered currents at
    -- the output bridge's mid sample (the middle of the period's longer part, its average); each with a strobe the
    -- clock a new value is there
    constant ad_measurements : natural := 30;
    type ad_measurements_record is record
        values : fixed_array(0 to ad_measurements - 1);
        ready  : std_logic_vector(0 to ad_measurements - 1);
    end record;

end package ad_subsystem_pkg;
