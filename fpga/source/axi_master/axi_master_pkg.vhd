library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- The FPGA logic's access to the SoC's memory (the DDR): what a module that wants to read or write memory uses,
-- and the AXI4 master port behind it.
--
-- A user has two ports, memory_request (out) and memory_response (in), and calls these in its clocked process:
--
--     init_memory_access(memory_request);                     -- each clock, before the requests
--     if not memory_is_busy(memory_response) then
--         request_write(memory_request, address, data);       -- or request_read(memory_request, address);
--     end if;
--     if write_is_done(memory_response) then ...              -- a clock's strobe
--     if read_is_ready(memory_response) then
--         word <= get_read_data(memory_response);             -- a clock's strobe, the data stays until the next
--     if access_failed(memory_response) then ...              -- with the strobe: the address outside the
--                                                             -- master's window, or the memory's error response
--
-- One access at a time, a 32 bit word at a byte address (its two lowest bits ignored). A request made while one
-- is under way is ignored: ask memory_is_busy first. axi_master answers in its own clock domain;
-- memory_access_cdc takes the two records between a user's clock and the memory port's.
--
-- Blocks: up to max_block_beats beats of 128 bits (4 kB) in one AXI burst, at a 16 byte aligned address (its
-- four lowest bits ignored), never across a 4 kB page (block_stays_in_page tells):
--
--     request_block_write(memory_request, address, beats);
--     if block_data_is_wanted(memory_response) then           -- a clock's strobe for each beat, in order
--         write_block_data(memory_request, beat);             -- on the clock the strobe is seen, every time
--     end if;
--
--     request_block_read(memory_request, address, beats);
--     if block_data_is_ready(memory_response) then            -- a clock's strobe for each beat, in order
--         beat := get_block_data(memory_response);            -- bits 7..0 the beat's first byte in the memory
--     end if;
--
--     if block_is_done(memory_response) then ...              -- a clock's strobe after the last beat; with
--                                                             -- access_failed as for a word
--
-- The side that receives the beats paces them: a write's beats are asked for one at a time and each want must be
-- answered on the clock it is seen, a read's arrive at most one a clock and each must be taken then. A block
-- outside the window, across a page or of no beats is refused at once (access_failed with block_is_done, no AXI
-- transaction; a write's beats are still asked for, and dropped). A block is one access: the busy flag covers it.
package axi_master_pkg is

    constant axi_data_bytes  : positive := 16;    -- the memory port's beat
    constant max_block_beats : positive := 256;   -- an AXI4 burst's longest, 4 kB of the port's beats
    constant page_bytes      : positive := 4096;  -- a burst never crosses one

    subtype block_beats_range is natural range 0 to max_block_beats;

    ------------------------------------------------------------------------
    -- the user's side
    type memory_request_record is record
        write_requested       : boolean;
        read_requested        : boolean;
        block_write_requested : boolean;
        block_read_requested  : boolean;
        address               : std_logic_vector(31 downto 0);
        data                  : std_logic_vector(31 downto 0);
        beats                 : block_beats_range;   -- with a block request
        block_data_written    : boolean;             -- a write's beat, answering a want
        block_data            : std_logic_vector(8*axi_data_bytes-1 downto 0);
    end record;

    type memory_response_record is record
        busy              : boolean;
        write_done        : boolean;
        read_ready        : boolean;
        block_done        : boolean;
        failed            : boolean;
        data              : std_logic_vector(31 downto 0);
        block_data_wanted : boolean;             -- a write's next beat, wanted on this clock
        block_data_ready  : boolean;             -- a read's next beat, in block_data on this clock
        block_data        : std_logic_vector(8*axi_data_bytes-1 downto 0);
    end record;

    constant init_memory_request : memory_request_record :=
        (write_requested => false, read_requested => false, block_write_requested => false,
         block_read_requested => false, address => (others => '0'), data => (others => '0'), beats => 0,
         block_data_written => false, block_data => (others => '0'));
    constant init_memory_response : memory_response_record :=
        (busy => false, write_done => false, read_ready => false, block_done => false, failed => false,
         data => (others => '0'), block_data_wanted => false, block_data_ready => false,
         block_data => (others => '0'));

    procedure init_memory_access(signal request : out memory_request_record);

    procedure request_write(signal request : out memory_request_record;
                            address : in std_logic_vector(31 downto 0);
                            data    : in std_logic_vector(31 downto 0));
    procedure request_write(signal request : out memory_request_record;
                            address : in unsigned(31 downto 0);
                            data    : in std_logic_vector(31 downto 0));

    procedure request_read(signal request : out memory_request_record;
                           address : in std_logic_vector(31 downto 0));
    procedure request_read(signal request : out memory_request_record;
                           address : in unsigned(31 downto 0));

    function memory_is_busy(response : memory_response_record) return boolean;
    function write_is_done(response : memory_response_record) return boolean;
    function read_is_ready(response : memory_response_record) return boolean;
    function access_failed(response : memory_response_record) return boolean;
    function get_read_data(response : memory_response_record) return std_logic_vector;

    procedure request_block_write(signal request : out memory_request_record;
                                  address : in std_logic_vector(31 downto 0);
                                  beats   : in block_beats_range);
    procedure request_block_write(signal request : out memory_request_record;
                                  address : in unsigned(31 downto 0);
                                  beats   : in block_beats_range);
    procedure request_block_read(signal request : out memory_request_record;
                                 address : in std_logic_vector(31 downto 0);
                                 beats   : in block_beats_range);
    procedure request_block_read(signal request : out memory_request_record;
                                 address : in unsigned(31 downto 0);
                                 beats   : in block_beats_range);

    function block_data_is_wanted(response : memory_response_record) return boolean;
    procedure write_block_data(signal request : out memory_request_record;
                               data : in std_logic_vector(8*axi_data_bytes-1 downto 0));
    function block_data_is_ready(response : memory_response_record) return boolean;
    function get_block_data(response : memory_response_record) return std_logic_vector;
    function block_is_done(response : memory_response_record) return boolean;

    -- a block of beats from address (its four lowest bits ignored) ends in the 4 kB page it starts in
    function block_stays_in_page(address : unsigned(31 downto 0); beats : block_beats_range) return boolean;

    ------------------------------------------------------------------------
    -- the AXI4 master port: 32 bit addresses, 128 bit data (the SoC's memory port). What a master of full width
    -- beats needs; the identifiers, cache, protection and quality fields are the platform's.

    type axi_master_out_record is record
        awvalid : std_logic;
        awaddr  : std_logic_vector(31 downto 0);
        awlen   : std_logic_vector(7 downto 0);
        awsize  : std_logic_vector(2 downto 0);
        awburst : std_logic_vector(1 downto 0);
        wvalid  : std_logic;
        wdata   : std_logic_vector(8*axi_data_bytes-1 downto 0);
        wstrb   : std_logic_vector(axi_data_bytes-1 downto 0);
        wlast   : std_logic;
        bready  : std_logic;
        arvalid : std_logic;
        araddr  : std_logic_vector(31 downto 0);
        arlen   : std_logic_vector(7 downto 0);
        arsize  : std_logic_vector(2 downto 0);
        arburst : std_logic_vector(1 downto 0);
        rready  : std_logic;
    end record;

    type axi_master_in_record is record
        awready : std_logic;
        wready  : std_logic;
        bvalid  : std_logic;
        bresp   : std_logic_vector(1 downto 0);
        arready : std_logic;
        rvalid  : std_logic;
        rdata   : std_logic_vector(8*axi_data_bytes-1 downto 0);
        rresp   : std_logic_vector(1 downto 0);
        rlast   : std_logic;
    end record;

    constant axi_full_width : std_logic_vector(2 downto 0) := "100";   -- 16 bytes a beat
    constant axi_incr       : std_logic_vector(1 downto 0) := "01";

    constant init_axi_master_out : axi_master_out_record := (
        awvalid => '0', awaddr => (others => '0'), awlen => (others => '0'), awsize => axi_full_width,
        awburst => axi_incr, wvalid => '0', wdata => (others => '0'), wstrb => (others => '0'), wlast => '1',
        bready => '0', arvalid => '0', araddr => (others => '0'), arlen => (others => '0'),
        arsize => axi_full_width, arburst => axi_incr, rready => '0');

end package axi_master_pkg;

package body axi_master_pkg is

    procedure init_memory_access(signal request : out memory_request_record) is
    begin
        request.write_requested       <= false;
        request.read_requested        <= false;
        request.block_write_requested <= false;
        request.block_read_requested  <= false;
        request.block_data_written    <= false;
    end procedure;

    procedure request_write(signal request : out memory_request_record;
                            address : in std_logic_vector(31 downto 0);
                            data    : in std_logic_vector(31 downto 0)) is
    begin
        request.write_requested <= true;
        request.address         <= address;
        request.data            <= data;
    end procedure;

    procedure request_write(signal request : out memory_request_record;
                            address : in unsigned(31 downto 0);
                            data    : in std_logic_vector(31 downto 0)) is
    begin
        request_write(request, std_logic_vector(address), data);
    end procedure;

    procedure request_read(signal request : out memory_request_record;
                           address : in std_logic_vector(31 downto 0)) is
    begin
        request.read_requested <= true;
        request.address        <= address;
    end procedure;

    procedure request_read(signal request : out memory_request_record;
                           address : in unsigned(31 downto 0)) is
    begin
        request_read(request, std_logic_vector(address));
    end procedure;

    function memory_is_busy(response : memory_response_record) return boolean is
    begin
        return response.busy;
    end function;

    function write_is_done(response : memory_response_record) return boolean is
    begin
        return response.write_done;
    end function;

    function read_is_ready(response : memory_response_record) return boolean is
    begin
        return response.read_ready;
    end function;

    function access_failed(response : memory_response_record) return boolean is
    begin
        return response.failed;
    end function;

    function get_read_data(response : memory_response_record) return std_logic_vector is
    begin
        return response.data;
    end function;

    procedure request_block_write(signal request : out memory_request_record;
                                  address : in std_logic_vector(31 downto 0);
                                  beats   : in block_beats_range) is
    begin
        request.block_write_requested <= true;
        request.address               <= address;
        request.beats                 <= beats;
    end procedure;

    procedure request_block_write(signal request : out memory_request_record;
                                  address : in unsigned(31 downto 0);
                                  beats   : in block_beats_range) is
    begin
        request_block_write(request, std_logic_vector(address), beats);
    end procedure;

    procedure request_block_read(signal request : out memory_request_record;
                                 address : in std_logic_vector(31 downto 0);
                                 beats   : in block_beats_range) is
    begin
        request.block_read_requested <= true;
        request.address              <= address;
        request.beats                <= beats;
    end procedure;

    procedure request_block_read(signal request : out memory_request_record;
                                 address : in unsigned(31 downto 0);
                                 beats   : in block_beats_range) is
    begin
        request_block_read(request, std_logic_vector(address), beats);
    end procedure;

    function block_data_is_wanted(response : memory_response_record) return boolean is
    begin
        return response.block_data_wanted;
    end function;

    procedure write_block_data(signal request : out memory_request_record;
                               data : in std_logic_vector(8*axi_data_bytes-1 downto 0)) is
    begin
        request.block_data_written <= true;
        request.block_data         <= data;
    end procedure;

    function block_data_is_ready(response : memory_response_record) return boolean is
    begin
        return response.block_data_ready;
    end function;

    function get_block_data(response : memory_response_record) return std_logic_vector is
    begin
        return response.block_data;
    end function;

    function block_is_done(response : memory_response_record) return boolean is
    begin
        return response.block_done;
    end function;

    function block_stays_in_page(address : unsigned(31 downto 0); beats : block_beats_range) return boolean is
    begin
        return to_integer(address(11 downto 4)) + beats <= page_bytes / axi_data_bytes;
    end function;

end package body axi_master_pkg;
