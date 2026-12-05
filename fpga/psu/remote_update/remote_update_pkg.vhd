library ieee;
    use ieee.std_logic_1164.all;

-- The FPGA's internal reconfiguration interface, as remote_update drives it.
package remote_update_pkg is

    type reconfiguration_out_record is record
        cbsel  : std_logic_vector(1 downto 0);   -- the image to load
        ena    : std_logic;                      -- the select taken
        config : std_logic;                      -- the reload's trigger (asynchronous: straight from a flip-flop)
    end record;

    type reconfiguration_in_record is record
        error : std_logic;                       -- the last reconfiguration failed (the golden image was loaded)
    end record;

end package remote_update_pkg;
