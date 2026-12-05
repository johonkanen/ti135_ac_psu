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
package axi_master_pkg is

    ------------------------------------------------------------------------
    -- the user's side
    type memory_request_record is record
        write_requested : boolean;
        read_requested  : boolean;
        address         : std_logic_vector(31 downto 0);
        data            : std_logic_vector(31 downto 0);
    end record;

    type memory_response_record is record
        busy       : boolean;
        write_done : boolean;
        read_ready : boolean;
        failed     : boolean;
        data       : std_logic_vector(31 downto 0);
    end record;

    constant init_memory_request : memory_request_record :=
        (write_requested => false, read_requested => false, address => (others => '0'), data => (others => '0'));
    constant init_memory_response : memory_response_record :=
        (busy => false, write_done => false, read_ready => false, failed => false, data => (others => '0'));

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

    ------------------------------------------------------------------------
    -- the AXI4 master port: 32 bit addresses, 128 bit data (the SoC's memory port). What a master of single,
    -- full width beats needs; the identifiers, cache, protection and quality fields are the platform's.
    constant axi_data_bytes : positive := 16;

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
        request.write_requested <= false;
        request.read_requested  <= false;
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

end package body axi_master_pkg;
