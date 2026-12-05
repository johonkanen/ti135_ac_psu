library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;

-- measurement_logger's records and registers: every scaled measurement as it arrives, written around a ring in
-- the SoC's memory, so the software can read the measurements' history without a capture.
--
-- A record is 16 bytes, little endian:
--   bytes  0..7   the clocks of 125 MHz since the FPGA started (the logic's clock; never reset)
--   bytes  8..11  the value, signed fixed point with 20 fractional bits (fixed_format_pkg, the scaler's)
--   byte   12     the scaler's channel (scaler_channels_pkg)
--   bytes 13..15  the record's number since the log's restart, its lowest 24 bits
-- Record n of the log (from 0 at the restart) is at the ring's record n modulo its length; the registers say how
-- many are in the memory.
--
-- Registers, offsets from the logger's base:
--   0  RW  the ring's first byte (a 4 kB page's, inside the logger's window)
--   1  RW  its records
--   2  W   1: restart the log at record 0 of this place
--      R   bit 0 the ring ready, bit 1 its place refused (outside the window, not at a page, or none yet: records
--          are then dropped), bits 31..16 the memory's error responses since the restart
--   3  R   the records in the memory since the restart, bits 31..0 (reading it takes bits 63..32 for register 4)
--   4  R   bits 63..32 of the count register 3 last read
--   5  R   the records dropped since the restart: the ring's FIFO was full
--   6  R   the clocks now, bits 31..0 (reading it takes bits 63..32 for register 7)
--   7  R   bits 63..32 of the clocks register 6 last read
package measurement_logger_pkg is

    constant log_record_bytes : positive := 16;
    constant log_registers    : positive := 8;

    constant log_ring_address    : natural := 0;
    constant log_ring_records    : natural := 1;
    constant log_command_status  : natural := 2;
    constant log_written_low     : natural := 3;
    constant log_written_high    : natural := 4;
    constant log_dropped         : natural := 5;
    constant log_clocks_low      : natural := 6;
    constant log_clocks_high     : natural := 7;

    constant log_restart_command : natural := 1;

    -- a record as the memory holds it: bits 7..0 its first byte
    function to_log_record(clocks : unsigned(63 downto 0); channel : natural; value : fixed_number;
                           number : unsigned) return std_logic_vector;

    -- and its fields (testbenches, checks)
    function log_record_clocks(log_record : std_logic_vector(127 downto 0)) return unsigned;
    function log_record_value(log_record : std_logic_vector(127 downto 0)) return fixed_number;
    function log_record_channel(log_record : std_logic_vector(127 downto 0)) return natural;
    function log_record_number(log_record : std_logic_vector(127 downto 0)) return unsigned;

end package measurement_logger_pkg;

package body measurement_logger_pkg is

    function to_log_record(clocks : unsigned(63 downto 0); channel : natural; value : fixed_number;
                           number : unsigned) return std_logic_vector is
        variable n : unsigned(number'length-1 downto 0) := number;
    begin
        return std_logic_vector(n(23 downto 0)) & std_logic_vector(to_unsigned(channel, 8))
             & std_logic_vector(value) & std_logic_vector(clocks);
    end function;

    function log_record_clocks(log_record : std_logic_vector(127 downto 0)) return unsigned is
    begin
        return unsigned(log_record(63 downto 0));
    end function;

    function log_record_value(log_record : std_logic_vector(127 downto 0)) return fixed_number is
    begin
        return signed(log_record(95 downto 64));
    end function;

    function log_record_channel(log_record : std_logic_vector(127 downto 0)) return natural is
    begin
        return to_integer(unsigned(log_record(103 downto 96)));
    end function;

    function log_record_number(log_record : std_logic_vector(127 downto 0)) return unsigned is
    begin
        return unsigned(log_record(127 downto 104));
    end function;

end package body measurement_logger_pkg;
