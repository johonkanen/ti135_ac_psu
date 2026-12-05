library ieee;
    use ieee.std_logic_1164.all;

-- An AXI stream: what goes with the data in one record, the widths the user's (constrain it:
-- axi_stream_record(tdata(7 downto 0), tkeep(0 downto 0), tdest(3 downto 0))), and the ready coming back as a
-- std_logic of its own. A beat passes on a clock when tvalid and the ready are both high.
--
-- The writer, in its process (a combinational one too: the calls assign every field):
--
--     init_stream(stream);                          -- nothing offered
--     write_stream(stream, data, last);             -- a beat offered, every byte kept
--     set_stream_dest(stream, dest);                -- the beat's destination (after the others)
--     if write_was_accepted(stream, ready) then ... -- the beat offered passes on this clock
--
-- The reader:
--
--     if stream_data_is_valid(stream) and stream_is_ready(ready) then
--         byte := get_stream_data(stream);          -- with stream_data_is_kept, stream_is_last, get_stream_dest
--     end if;
package axi_stream_pkg is

    type axi_stream_record is record
        tvalid : std_logic;
        tdata  : std_logic_vector;
        tkeep  : std_logic_vector;   -- a bit a byte of tdata: '0' a byte that does not count
        tdest  : std_logic_vector;
        tlast  : std_logic;          -- a packet's last beat
    end record;

    procedure init_stream(signal stream : out axi_stream_record);
    procedure write_stream(signal stream : out axi_stream_record; data : std_logic_vector; last : boolean);
    procedure write_stream(signal stream : out axi_stream_record; data : std_logic_vector; last : std_logic);
    procedure set_stream_dest(signal stream : out axi_stream_record; dest : std_logic_vector);

    function stream_data_is_valid(stream : axi_stream_record) return boolean;
    function stream_data_is_kept(stream : axi_stream_record) return boolean;   -- every byte of the beat
    function stream_is_last(stream : axi_stream_record) return boolean;
    function get_stream_data(stream : axi_stream_record) return std_logic_vector;
    function get_stream_dest(stream : axi_stream_record) return std_logic_vector;

    function stream_is_ready(ready : std_logic) return boolean;
    function write_was_accepted(stream : axi_stream_record; ready : std_logic) return boolean;

end package axi_stream_pkg;

package body axi_stream_pkg is

    procedure init_stream(signal stream : out axi_stream_record) is
    begin
        stream.tvalid <= '0';
        stream.tdata  <= (stream.tdata'range => '0');
        stream.tkeep  <= (stream.tkeep'range => '1');
        stream.tdest  <= (stream.tdest'range => '0');
        stream.tlast  <= '0';
    end procedure;

    procedure write_stream(signal stream : out axi_stream_record; data : std_logic_vector; last : boolean) is
    begin
        stream.tvalid <= '1';
        stream.tdata  <= data;
        stream.tkeep  <= (stream.tkeep'range => '1');
        stream.tdest  <= (stream.tdest'range => '0');
        if last then
            stream.tlast <= '1';
        else
            stream.tlast <= '0';
        end if;
    end procedure;

    procedure write_stream(signal stream : out axi_stream_record; data : std_logic_vector; last : std_logic) is
    begin
        write_stream(stream, data, last = '1');
    end procedure;

    procedure set_stream_dest(signal stream : out axi_stream_record; dest : std_logic_vector) is
    begin
        stream.tdest <= dest;
    end procedure;

    function stream_data_is_valid(stream : axi_stream_record) return boolean is
    begin
        return stream.tvalid = '1';
    end function;

    function stream_data_is_kept(stream : axi_stream_record) return boolean is
    begin
        return stream.tkeep = (stream.tkeep'range => '1');
    end function;

    function stream_is_last(stream : axi_stream_record) return boolean is
    begin
        return stream.tlast = '1';
    end function;

    function get_stream_data(stream : axi_stream_record) return std_logic_vector is
    begin
        return stream.tdata;
    end function;

    function get_stream_dest(stream : axi_stream_record) return std_logic_vector is
    begin
        return stream.tdest;
    end function;

    function stream_is_ready(ready : std_logic) return boolean is
    begin
        return ready = '1';
    end function;

    function write_was_accepted(stream : axi_stream_record; ready : std_logic) return boolean is
    begin
        return stream.tvalid = '1' and ready = '1';
    end function;

end package body axi_stream_pkg;
