library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.scope_pkg.all;

-- sdm_adc's ports: the sigma-delta current measurements (three modulators on this card: the records are that wide).
package sdm_adc_pkg is

    -- the modulators: the input bridge's, the output bridge's, the DHB's (sdm_adc's g_channels must be this)
    constant sdm_channels : natural := 3;

    type sdm_adc_in_record is record
        sample       : boolean;   -- a pulse (the output bridge's modulator, twice a period): the period means taken at it
        marker       : std_logic;   -- recorded with channel 1's raw bits
        period_start : boolean;   -- the modulator's period starts, for the midpoint sampler
        mid_sample   : boolean;   -- a pulse twice a period (the period's start and middle): the filtered values taken
        mid_middle   : boolean;   -- with mid_sample: the middle's (mids then given)
        mid_start_weight : natural range 0 to 8;   -- with it: the start's sample's weight in mids, eighths
        sdm_data     : std_logic_vector(0 to sdm_channels - 1);   -- the modulators' bits
    end record;

    constant sdm_adc_in_init : sdm_adc_in_record :=
        (sample => false, marker => '0', period_start => false, mid_sample => false, mid_middle => false,
         mid_start_weight => 4,
         sdm_data => (others => '0'));

    type sdm_adc_out_record is record
        results        : scope_sample_array(0 to sdm_channels - 1);   -- filtered at the modulators' clock
        stream         : scope_sample_array(0 to sdm_channels - 1);   -- the same filtered value at every bit (20 MS/s)
        mids           : scope_sample_array(0 to sdm_channels - 1);   -- of the last three mid samples (weighted_mid)
        mids_ready     : boolean;
        means          : scope_sample_array(0 to sdm_channels - 1);   -- over a switching period
        is_new         : boolean;
        sampled        : scope_sample_array(0 to sdm_channels - 1);   -- the period means at sample's pulses
        sampled_ready  : boolean;
        raw_bits       : scope_sample;   -- channel 1's raw bits with the marker
        midpoint       : scope_sample;   -- the output current's midpoint sampler
        midpoint_ready : boolean;
        sdm_clock      : std_logic;   -- the modulators' clock
    end record;

    -- mids from the last three mid samples, the previous middle's, the start's and this middle's, w the start's
    -- weight in eighths: ((8 - w) (a + c) / 2 + w b) / 8, rounded; with 4, (a + 2 b + c) / 4
    function weighted_mid(a, b, c : integer; w : natural range 0 to 8) return integer;

end package sdm_adc_pkg;

package body sdm_adc_pkg is

    function weighted_mid(a, b, c : integer; w : natural range 0 to 8) return integer is
    begin
        return to_integer(shift_right(to_signed((8 - w) * (a + c) + 2 * w * b + 8, 32), 4));
    end function;

end package body sdm_adc_pkg;
