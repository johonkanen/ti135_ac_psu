library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;

-- The host's registers on an AXI4-Lite slave port in another clock (the SoC's peripheral clock): one write or
-- read at a time, taken across to the host's clock by a request that stands until it is answered.
--
-- A write is taken when its address and its data are both there. The request's address, data and strobes are
-- held from before its toggle until the answer's toggle comes back through two flip-flops on each way, so only
-- the toggles cross as changing signals.
entity emmc_bus_axi is
    port(
        -- the AXI side
        axi_clock : in std_logic;
        axi_reset : in std_logic := '0';       -- in the AXI clock: no request waited for, nothing answered
        awaddr    : in std_logic_vector(9 downto 0);
        awvalid   : in std_logic;
        awready   : out std_logic;
        wdata     : in std_logic_vector(31 downto 0);
        wstrb     : in std_logic_vector(3 downto 0);
        wvalid    : in std_logic;
        wready    : out std_logic;
        bresp     : out std_logic_vector(1 downto 0);
        bvalid    : out std_logic;
        bready    : in std_logic;
        araddr    : in std_logic_vector(9 downto 0);
        arvalid   : in std_logic;
        arready   : out std_logic;
        rdata     : out std_logic_vector(31 downto 0);
        rresp     : out std_logic_vector(1 downto 0);
        rvalid    : out std_logic;
        rlast     : out std_logic;
        rready    : in std_logic;

        -- the host's side (emmc_host_pkg's records)
        clock     : in std_logic;
        bus_in    : out emmc_bus_in_record;
        bus_out   : in emmc_bus_out_record
    );
end entity emmc_bus_axi;

architecture rtl of emmc_bus_axi is

    type axi_states is (idle, requested, write_response, read_response);
    signal axi_state : axi_states := idle;

    -- the request, held in the AXI clock's domain
    signal is_write  : boolean := false;
    signal address   : std_logic_vector(9 downto 0) := (others => '0');
    signal data      : std_logic_vector(31 downto 0) := (others => '0');
    signal strobes   : std_logic_vector(3 downto 0) := "0000";
    signal request   : std_logic := '0';                         -- toggles for a request
    signal answer    : std_logic := '0';                         -- toggles back for its answer
    signal read_data : std_logic_vector(31 downto 0) := (others => '0');   -- held in the host's domain

    signal request_sync : std_logic_vector(2 downto 0) := "000";
    signal answer_sync  : std_logic_vector(2 downto 0) := "000";
    attribute async_reg : boolean;
    attribute async_reg of request_sync, answer_sync : signal is true;

    signal awready_r, wready_r, bvalid_r, arready_r, rvalid_r : std_logic := '0';
    signal rdata_r : std_logic_vector(31 downto 0) := (others => '0');

    type host_states is (waiting, reading, taking);
    signal host_state : host_states := waiting;
    signal bus_r : emmc_bus_in_record := emmc_bus_in_init;

begin

    awready <= awready_r;
    wready  <= wready_r;
    bvalid  <= bvalid_r;
    bresp   <= "00";
    arready <= arready_r;
    rvalid  <= rvalid_r;
    rdata   <= rdata_r;
    rresp   <= "00";
    rlast   <= '1';
    bus_in  <= bus_r;

    axi_side : process(axi_clock)
    begin
        if rising_edge(axi_clock) then
            answer_sync <= answer_sync(1 downto 0) & answer;
            awready_r   <= '0';
            wready_r    <= '0';
            arready_r   <= '0';

            CASE axi_state is
                WHEN idle =>
                    if awvalid = '1' and wvalid = '1' then
                        awready_r <= '1';
                        wready_r  <= '1';
                        is_write  <= true;
                        address   <= awaddr;
                        data      <= wdata;
                        strobes   <= wstrb;
                        request   <= not request;
                        axi_state <= requested;
                    elsif arvalid = '1' then
                        arready_r <= '1';
                        is_write  <= false;
                        address   <= araddr;
                        request   <= not request;
                        axi_state <= requested;
                    end if;

                WHEN requested =>
                    if answer_sync(2) /= answer_sync(1) then
                        if is_write then
                            bvalid_r  <= '1';
                            axi_state <= write_response;
                        else
                            rdata_r   <= read_data;
                            rvalid_r  <= '1';
                            axi_state <= read_response;
                        end if;
                    end if;

                WHEN write_response =>
                    if bready = '1' then
                        bvalid_r  <= '0';
                        axi_state <= idle;
                    end if;

                WHEN read_response =>
                    if rready = '1' then
                        rvalid_r  <= '0';
                        axi_state <= idle;
                    end if;
            end CASE;

            if axi_reset = '1' then
                bvalid_r  <= '0';
                rvalid_r  <= '0';
                axi_state <= idle;
            end if;
        end if;
    end process;

    host_side : process(clock)
    begin
        if rising_edge(clock) then
            request_sync <= request_sync(1 downto 0) & request;
            bus_r.write  <= false;
            bus_r.read   <= false;

            CASE host_state is
                WHEN waiting =>
                    if request_sync(2) /= request_sync(1) then
                        bus_r.address <= unsigned(address);
                        bus_r.wdata   <= data;
                        bus_r.wstrb   <= strobes;
                        if is_write then
                            bus_r.write <= true;
                            answer      <= not answer;
                        else
                            bus_r.read  <= true;
                            host_state  <= reading;
                        end if;
                    end if;

                WHEN reading =>
                    host_state <= taking;       -- the registers answer on the clock after the read

                WHEN taking =>
                    read_data  <= bus_out.rdata;
                    answer     <= not answer;
                    host_state <= waiting;
            end CASE;
        end if;
    end process;

end architecture rtl;
