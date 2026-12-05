library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- ring_writer's ports: records of 16 bytes written around a ring in the SoC's memory. A user calls these in
-- its clocked process (or drives the record's fields):
--
--     init_ring_write(ring_in);                          -- each clock, before the others
--     restart_ring(ring_in, base_address, records);      -- the ring from its first record again, at this place
--     if ring_is_ready(ring_out) and not ring_is_full(ring_out) then
--         write_record(ring_in, data);                   -- bits 7..0 the record's first byte in the memory
--     end if;
--     in_memory := get_written(ring_out);                -- records in the memory since the restart
--
-- A record written while the ring is not ready or is full is lost. The place must be inside the writer's window
-- and start at a 4 kB page: else the ring is refused, its records dropped, nothing written.
package ring_writer_pkg is

    type ring_write_in_record is record
        restart : boolean;
        base    : std_logic_vector(31 downto 0);   -- with restart: the ring's first byte
        records : unsigned(31 downto 0);           -- with restart: its length
        write   : boolean;
        data    : std_logic_vector(127 downto 0);
    end record;

    type ring_write_out_record is record
        is_ready : boolean;                 -- the restart done
        is_full  : boolean;                 -- a record written now is lost
        written  : unsigned(31 downto 0);   -- records in the memory since the restart (the memory has answered)
        refused  : boolean;                 -- the ring's place is not allowed
        errors   : unsigned(15 downto 0);   -- bursts the memory answered with an error, since the restart
    end record;

    constant init_ring_write_in : ring_write_in_record :=
        (restart => false, base => (others => '0'), records => (others => '0'), write => false,
         data => (others => '0'));

    procedure init_ring_write(signal ring_in : out ring_write_in_record);
    procedure restart_ring(signal ring_in : out ring_write_in_record;
                           base : in std_logic_vector(31 downto 0); records : in unsigned(31 downto 0));
    procedure write_record(signal ring_in : out ring_write_in_record; data : in std_logic_vector(127 downto 0));

    function ring_is_ready(ring_out : ring_write_out_record) return boolean;
    function ring_is_full(ring_out : ring_write_out_record) return boolean;
    function get_written(ring_out : ring_write_out_record) return unsigned;

end package ring_writer_pkg;

package body ring_writer_pkg is

    procedure init_ring_write(signal ring_in : out ring_write_in_record) is
    begin
        ring_in.restart <= false;
        ring_in.write   <= false;
    end procedure;

    procedure restart_ring(signal ring_in : out ring_write_in_record;
                           base : in std_logic_vector(31 downto 0); records : in unsigned(31 downto 0)) is
    begin
        ring_in.restart <= true;
        ring_in.base    <= base;
        ring_in.records <= records;
    end procedure;

    procedure write_record(signal ring_in : out ring_write_in_record; data : in std_logic_vector(127 downto 0)) is
    begin
        ring_in.write <= true;
        ring_in.data  <= data;
    end procedure;

    function ring_is_ready(ring_out : ring_write_out_record) return boolean is
    begin
        return ring_out.is_ready;
    end function;

    function ring_is_full(ring_out : ring_write_out_record) return boolean is
    begin
        return ring_out.is_full;
    end function;

    function get_written(ring_out : ring_write_out_record) return unsigned is
    begin
        return ring_out.written;
    end function;

end package body ring_writer_pkg;
