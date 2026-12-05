library ieee;
    use ieee.std_logic_1164.all;

-- An APB slave's ports as records: the register bus between the SoC, the clock crossing (apb_cdc) and the PSU
-- logic (psu_core). Byte addresses, 64 kB.
package apb_pkg is

    type apb_in_record is record        -- to the slave
        psel    : std_logic;
        penable : std_logic;
        pwrite  : std_logic;
        paddr   : std_logic_vector(15 downto 0);
        pwdata  : std_logic_vector(31 downto 0);
    end record;

    type apb_out_record is record       -- from the slave
        prdata    : std_logic_vector(31 downto 0);
        pready    : std_logic;
        pslverror : std_logic;
    end record;

end package apb_pkg;
