library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;

-- measurement_scaler's output, as the controls and protections take it: the scaled values, each updated in its
-- turn, and a strobe with the channel just updated. As many values as the scaler has channels:
--   signal scaled : scaled_measurements_record(values(0 to channels - 1));
package measurement_scaler_pkg is

    -- to the scaler: the channels' raw ADC counts, and a strobe each when a new one is there
    type raw_measurements_record is record
        values : fixed_array;
        ready  : std_logic_vector;
    end record;

    type scaled_measurements_record is record
        values  : fixed_array;   -- fixed point, 20 fractional bits
        ready   : boolean;       -- a clock's strobe: values(channel) is new
        channel : natural;
    end record;

end package measurement_scaler_pkg;
