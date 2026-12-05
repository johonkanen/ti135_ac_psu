library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;

-- An AXI4 master for axi_master_pkg's memory accesses: a request's 32 bit word written to or read from the
-- memory port, one beat a request. The port is 128 bits wide and its interconnect takes full width beats only, so
-- the beat is the 16 bytes around the word: a write's strobes pick the word's four bytes, a read takes them from
-- the beat.
--
-- Only addresses from g_first_address to g_last_address go to the port; a request outside fails at once, without
-- an AXI transaction (the memory behind the port is all of the SoC's, Linux's included).
--
-- Requests and responses are in clock's domain (the port's); memory_access_cdc brings them from another one.
-- The valids and readys come from flip-flops.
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

    type states is (idle, writing, write_response, read_address, read_data);
    signal state    : states := idle;
    signal axi      : axi_master_out_record := init_axi_master_out;
    signal response : memory_response_record := init_memory_response;
    signal lane     : natural range 0 to 3 := 0;

begin

    axi_out         <= axi;
    memory_response <= response;

    process(clock)
        variable address_done, data_done : boolean;
        variable address : unsigned(31 downto 0);
        variable word    : natural range 0 to 3;
    begin
        if rising_edge(clock) then
            response.write_done <= false;
            response.read_ready <= false;

            CASE state is
                WHEN idle =>
                    address := unsigned(memory_request.address);
                    word    := to_integer(address(3 downto 2));
                    if memory_request.write_requested or memory_request.read_requested then
                        if address < g_first_address or address > g_last_address then
                            response.failed     <= true;
                            response.write_done <= memory_request.write_requested;
                            response.read_ready <= not memory_request.write_requested;
                        elsif memory_request.write_requested then
                            axi.awaddr  <= std_logic_vector(address(31 downto 4)) & "0000";
                            axi.awvalid <= '1';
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
