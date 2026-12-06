-- The measurement scaler's channels: the measurements the controls and protections use, picked
-- from the ADC subsystem's (ad_subsystem's measurements, numbered there). Only these are scaled;
-- the scope takes every measurement as counts directly.
package scaler_channels_pkg is

    constant scaler_channels : natural := 9;

    -- the scaler's channel numbers
    constant scaled_vdc_out         : natural := 0;   -- the secondary DC link
    constant scaled_vfilt_out       : natural := 1;   -- the output filter's capacitor, 8 us after the output
                                                      -- bridge's edge, once a period
    constant scaled_vdc_in          : natural := 2;   -- the primary DC link
    constant scaled_iac_out         : natural := 3;   -- the output current, filtered
    constant scaled_i_dab           : natural := 4;   -- the DHB's current, filtered
    constant scaled_iac_out_sampled : natural := 5;   -- the output current at the output bridge's
                                                      -- mid sample (once a period, its average)
    constant scaled_iac_in          : natural := 6;   -- the input current's period mean
    constant scaled_vfilt_in        : natural := 7;   -- the input filter's capacitor
    constant scaled_vac_in          : natural := 8;   -- the input's voltage

    -- each one's measurement in ad_subsystem's numbering
    type measurement_index_array is array (0 to scaler_channels - 1) of natural;
    constant measurement_of : measurement_index_array := (
        scaled_vdc_out         => 0,    -- sec mux 0
        scaled_vfilt_out       => 26,   -- sec mux 2 converted synchronously (board_adc's sync)
        scaled_vdc_in          => 9,    -- pri mux 1
        scaled_iac_out         => 17,   -- sdm 1
        scaled_i_dab           => 18,   -- sdm 2
        scaled_iac_out_sampled => 28,   -- sdm 1 at the mid sample
        scaled_iac_in          => 19,   -- sdm 0's period mean
        scaled_vfilt_in        => 11,   -- pri mux 3
        scaled_vac_in          => 8);   -- pri mux 0

end package scaler_channels_pkg;
