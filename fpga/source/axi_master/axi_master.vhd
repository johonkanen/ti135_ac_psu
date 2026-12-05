library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;

-- An AXI4 master for axi_master_pkg's memory accesses: a request's 32 bit word written to or read from the
-- memory port, one beat a request, or a block of beats in one burst. The port is 128 bits wide and its
-- interconnect takes full width beats only, so a word's beat is the 16 bytes around it: a write's strobes pick
-- the word's four bytes, a read takes them from the beat.
--
-- A block write sends its address at once and asks for the beats one at a time as they fit into a buffer of
-- four, which feeds the write channel; whoever answers the wants does so on the clock it sees one, so a beat
-- comes two clocks after its want and the buffer keeps one beat a clock going. A block read takes the read
-- channel's beats as they come (rready stays high through the burst) and passes each on as a clock's strobe.
--
-- Only addresses from g_first_address to g_last_address go to the port, and a block only if all of it lies there
-- and in one 4 kB page; a request outside fails at once, without an AXI transaction (the memory behind the port
-- is all of the SoC's, Linux's included). A refused block write still asks for its beats and drops them.
--
-- Requests and responses are in clock's domain (the port's); memory_access_cdc brings them from another one.
-- The valids, readys and strobes come from flip-flops.
entity axi_master is
    generic(
        g_first_address : unsigned(31 downto 0) := x"00000000";
        g_last_address  : unsigned(31 downto 0) := x"ffffffff"
    );
    port(
        clock           : in std_logic;
        reset           : in std_logic;
        memory_request  : in memory_request_record;
        memory_response : out memory_response_record;
        axi_out         : out axi_master_out_record;
        axi_in          : in axi_master_in_record
    );
end entity axi_master;

architecture rtl of axi_master is

    type states is (idle, writing, write_response, read_address, read_data,
                    block_writing, block_write_response, block_read_address, block_read_data);
    signal state    : states := idle;
    signal axi      : axi_master_out_record := init_axi_master_out;
    signal response : memory_response_record := init_memory_response;
    signal lane     : natural range 0 to 3 := 0;

    -- a block write: the beats still to ask for, those asked for and not yet come, the buffer before the write
    -- channel, the beats put on it; dropping marks a refused block, whose beats are asked for and dropped
    constant buffer_beats : positive := 4;
    type beat_buffer is array (0 to buffer_beats-1) of std_logic_vector(8*axi_data_bytes-1 downto 0);
    signal beat_store   : beat_buffer := (others => (others => '0'));
    signal head, tail   : natural range 0 to buffer_beats-1 := 0;
    signal buffered     : natural range 0 to buffer_beats := 0;
    signal wants_left   : block_beats_range := 0;
    signal coming       : natural range 0 to buffer_beats := 0;
    signal beats        : block_beats_range := 0;
    signal loaded       : block_beats_range := 0;
    signal dropping     : boolean := false;
    signal address_sent : boolean := false;
    signal block_failed : boolean := false;

    -- a block from address lies in the window and in one 4 kB page, and has beats
    function block_is_allowed(address : unsigned(31 downto 0); count : block_beats_range) return boolean is
        variable first, last : unsigned(32 downto 0);
    begin
        first := resize(address(31 downto 4) & "0000", 33);
        last  := first + to_unsigned(axi_data_bytes * count, 33) - 1;
        return count > 0 and block_stays_in_page(address, count)
            and first >= resize(g_first_address, 33) and last <= resize(g_last_address, 33);
    end function;

begin

    axi_out         <= axi;
    memory_response <= response;

    process(clock)
        variable address_done, data_done : boolean;
        variable address : unsigned(31 downto 0);
        variable word    : natural range 0 to 3;
        variable fill    : natural range 0 to buffer_beats;
        variable asked   : natural range 0 to buffer_beats;
    begin
        if rising_edge(clock) then
            response.write_done        <= false;
            response.read_ready        <= false;
            response.block_done        <= false;
            response.block_data_wanted <= false;
            response.block_data_ready  <= false;

            CASE state is
                WHEN idle =>
                    address := unsigned(memory_request.address);
                    word    := to_integer(address(3 downto 2));
                    if memory_request.block_write_requested then
                        beats        <= memory_request.beats;
                        wants_left   <= memory_request.beats;
                        coming       <= 0;
                        buffered     <= 0;
                        head         <= 0;
                        tail         <= 0;
                        loaded       <= 0;
                        dropping     <= not block_is_allowed(address, memory_request.beats);
                        address_sent <= not block_is_allowed(address, memory_request.beats);
                        if block_is_allowed(address, memory_request.beats) then
                            axi.awaddr  <= std_logic_vector(address(31 downto 4)) & "0000";
                            axi.awlen   <= std_logic_vector(to_unsigned(memory_request.beats - 1, 8));
                            axi.awvalid <= '1';
                            axi.wstrb   <= (others => '1');
                            axi.bready  <= '1';
                        end if;
                        response.busy <= true;
                        state <= block_writing;
                    elsif memory_request.block_read_requested then
                        if not block_is_allowed(address, memory_request.beats) then
                            response.failed     <= true;
                            response.block_done <= true;
                        else
                            axi.araddr   <= std_logic_vector(address(31 downto 4)) & "0000";
                            axi.arlen    <= std_logic_vector(to_unsigned(memory_request.beats - 1, 8));
                            axi.arvalid  <= '1';
                            block_failed <= false;
                            response.busy <= true;
                            state <= block_read_address;
                        end if;
                    elsif memory_request.write_requested or memory_request.read_requested then
                        if address < g_first_address or address > g_last_address then
                            response.failed     <= true;
                            response.write_done <= memory_request.write_requested;
                            response.read_ready <= not memory_request.write_requested;
                        elsif memory_request.write_requested then
                            axi.awaddr  <= std_logic_vector(address(31 downto 4)) & "0000";
                            axi.awlen   <= x"00";
                            axi.awvalid <= '1';
                            axi.wlast   <= '1';
                            axi.wdata   <= memory_request.data & memory_request.data
                                         & memory_request.data & memory_request.data;
                            axi.wstrb   <= (others => '0');
                            axi.wstrb(4*word + 3 downto 4*word) <= "1111";
                            axi.wvalid  <= '1';
                            axi.bready  <= '1';
                            response.busy <= true;
                            state <= writing;
                        else
                            axi.araddr  <= std_logic_vector(address(31 downto 4)) & "0000";
                            axi.arlen   <= x"00";
                            axi.arvalid <= '1';
                            lane        <= word;
                            response.busy <= true;
                            state <= read_address;
                        end if;
                    end if;

                WHEN writing =>
                    address_done := axi.awvalid = '0';
                    data_done    := axi.wvalid = '0';
                    if axi.awvalid = '1' and axi_in.awready = '1' then
                        axi.awvalid  <= '0';
                        address_done := true;
                    end if;
                    if axi.wvalid = '1' and axi_in.wready = '1' then
                        axi.wvalid <= '0';
                        data_done  := true;
                    end if;
                    if address_done and data_done then
                        state <= write_response;
                    end if;

                WHEN write_response =>
                    if axi_in.bvalid = '1' then
                        axi.bready          <= '0';
                        response.failed     <= axi_in.bresp(1) = '1';
                        response.write_done <= true;
                        response.busy       <= false;
                        state <= idle;
                    end if;

                WHEN read_address =>
                    if axi_in.arready = '1' then
                        axi.arvalid <= '0';
                        axi.rready  <= '1';
                        state <= read_data;
                    end if;

                WHEN read_data =>
                    if axi_in.rvalid = '1' then
                        axi.rready          <= '0';
                        response.data       <= axi_in.rdata(32*lane + 31 downto 32*lane);
                        response.failed     <= axi_in.rresp(1) = '1';
                        response.read_ready <= true;
                        response.busy       <= false;
                        state <= idle;
                    end if;

                WHEN block_writing =>
                    -- the beats into the buffer and out of it onto the write channel, the wants for more
                    fill   := buffered;
                    asked  := coming;
                    if memory_request.block_data_written then
                        asked := asked - 1;
                        if not dropping then
                            beat_store(tail) <= memory_request.block_data;
                            tail <= (tail + 1) mod buffer_beats;
                            fill := fill + 1;
                        end if;
                    end if;
                    if axi.wvalid = '1' and axi_in.wready = '1' then
                        axi.wvalid <= '0';
                    end if;
                    if (axi.wvalid = '0' or axi_in.wready = '1') and buffered > 0 then
                        axi.wdata  <= beat_store(head);
                        axi.wlast  <= '1' when loaded = beats - 1 else '0';
                        axi.wvalid <= '1';
                        head   <= (head + 1) mod buffer_beats;
                        loaded <= loaded + 1;
                        fill   := fill - 1;
                    end if;
                    if wants_left > 0 and (dropping or buffered + coming < buffer_beats) then
                        response.block_data_wanted <= true;
                        wants_left <= wants_left - 1;
                        asked := asked + 1;
                    end if;
                    buffered <= fill;
                    coming   <= asked;

                    if axi.awvalid = '1' and axi_in.awready = '1' then
                        axi.awvalid  <= '0';
                        address_sent <= true;
                    end if;

                    if dropping then
                        if wants_left = 0 and asked = 0 then
                            response.failed     <= true;
                            response.block_done <= true;
                            response.busy       <= false;
                            state <= idle;
                        end if;
                    elsif (address_sent or axi_in.awready = '1') and loaded = beats
                        and (axi.wvalid = '0' or axi_in.wready = '1') then
                        -- the address taken and every beat
                        state <= block_write_response;
                    end if;

                WHEN block_write_response =>
                    if axi_in.bvalid = '1' then
                        axi.bready          <= '0';
                        response.failed     <= axi_in.bresp(1) = '1';
                        response.block_done <= true;
                        response.busy       <= false;
                        state <= idle;
                    end if;

                WHEN block_read_address =>
                    if axi_in.arready = '1' then
                        axi.arvalid <= '0';
                        axi.rready  <= '1';
                        state <= block_read_data;
                    end if;

                WHEN block_read_data =>
                    if axi_in.rvalid = '1' then
                        response.block_data_ready <= true;
                        response.block_data       <= axi_in.rdata;
                        block_failed <= block_failed or axi_in.rresp(1) = '1';
                        if axi_in.rlast = '1' then
                            axi.rready          <= '0';
                            response.failed     <= block_failed or axi_in.rresp(1) = '1';
                            response.block_done <= true;
                            response.busy       <= false;
                            state <= idle;
                        end if;
                    end if;
            end CASE;

            if reset = '1' then
                state       <= idle;
                axi.awvalid <= '0';
                axi.wvalid  <= '0';
                axi.bready  <= '0';
                axi.arvalid <= '0';
                axi.rready  <= '0';
                response    <= init_memory_response;
            end if;
        end if;
    end process;

end architecture rtl;
