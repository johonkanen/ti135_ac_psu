library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.scope_pkg.all;

-- board_adc's ports: a muxed ADS7056, its results by mux position and its pins.
package board_adc_pkg is

    type board_adc_in_record is record
        sdo          : std_logic;   -- the ADC's data
        sync_request : boolean;     -- a clock's pulse: convert the sync position the lead time later
        sync_b_request : boolean;   -- the same for the second sync position; it gives way to sync_request
        sync_b_blank   : boolean;   -- while true a second sync conversion due is not made (a level, the main clock's)
    end record;

    constant board_adc_in_init : board_adc_in_record :=
        (sdo => '0', sync_request => false, sync_b_request => false, sync_b_blank => false);

    type board_adc_out_record is record
        latest       : unsigned(13 downto 0);   -- the latest conversion
        positions    : scope_sample_array(0 to 7);   -- each mux position's latest
        is_new       : boolean;   -- a clock's pulse
        mux          : std_logic_vector(2 downto 0);
        sclk         : std_logic;
        cs_n         : std_logic;
        new_position : natural range 0 to 7;   -- the position is_new is for
        sync_result  : scope_sample;           -- the sync position's conversion at the latest sync request
        sync_is_new  : boolean;                -- a clock's pulse
        sync_b_result : scope_sample;          -- the second sync position's conversion
        sync_b_is_new : boolean;               -- a clock's pulse
    end record;

end package board_adc_pkg;
