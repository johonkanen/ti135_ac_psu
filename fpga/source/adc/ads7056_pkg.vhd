library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;


-- ads7056's ports: the ADS7056's SPI frames, its settings and its results.
package ads7056_pkg is

    type ads7056_in_record is record
        sclk_high    : natural range 1 to 15;   -- SCLK's high and low times, clocks
        sclk_low     : natural range 1 to 15;
        cs_high      : natural range 1 to 255;   -- CS high between conversions, clocks
        sample_delay : natural range 0 to 31;   -- clocks from SCLK's edge to the sample
        start        : boolean;   -- a clock's pulse: a conversion
        calibrate    : boolean;   -- a clock's pulse: the offset calibration
        sdo          : std_logic;   -- the ADC's data
    end record;

    constant ads7056_in_init : ads7056_in_record :=
        (sclk_high => 1, sclk_low => 1, cs_high => 1, sample_delay => 0, start => false, calibrate => false, sdo => '0');

    type ads7056_out_record is record
        is_ready       : boolean;
        is_calibrated  : boolean;
        result         : unsigned(13 downto 0);
        result_is_new  : boolean;   -- a clock's pulse
        leading_error  : boolean;   -- the frame's leading zeros were not
        trailing_error : boolean;
        sample_taken   : boolean;   -- the input sampled: the mux may move
        sclk           : std_logic;
        cs_n           : std_logic;
    end record;

end package ads7056_pkg;
