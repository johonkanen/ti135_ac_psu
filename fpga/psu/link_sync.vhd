library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;

-- The DC links' readings taken synchronously to the DHB (a prototype, off by default): a request for a board
-- ADC's synchronous conversion a set delay after the rise of the DHB primary's high side gate, every n-th
-- period. The muxed ADCs otherwise run free of the DHB (about 107,000 readings a second a position), so a
-- link's reading falls anywhere in the DHB's period: on the bench (2026-12-08, idle at 130 V) the primary
-- link's single readings scatter 1.2 V, 0.3 V taken at the quietest phase and 3.3 V on an edge. board_adc
-- converts its sync position lead clocks (3 us) after the request: the reading's place in the DHB's period is
-- the delay plus the lead, modulo the period (160 kHz: 781.25 clocks of 125 MHz).
--
-- The request goes to the primary ADC (its sync position vdc_in) and, with bit 1, to the secondary ADC in
-- place of the output bridge's requests (for the prototype, the output bridge off: its sync position set to
-- vdc_out by its register 17; the result is then in "vfilt_out sync").
--
-- register map, offsets from g_base_address
--   0  RW bit0 enable (0), bit1 the secondary ADC's sync requests from here too (0),
--         bits 15:8 every n-th period, 1..255 (2: 80,000 a second)
--   1  RW the delay from the gate's rise to the request, clocks, 0..4095 (0)
--   2  R  requests made
--
--   in   gate        - the DHB primary's high side gate, in clock's domain (dhb_driver's probe)
--   out  request     - a clock's pulse
--   out  to_secondary - bit 1
entity link_sync is
    generic(
        g_base_address : natural := 1420
    );
    port(
        clock        : in std_logic;
        bus_in       : in fpga_interconnect_record;
        bus_out      : out fpga_interconnect_record;
        gate         : in std_logic;
        request      : out boolean;
        to_secondary : out boolean
    );
end entity link_sync;

architecture rtl of link_sync is

    signal control_r : std_logic_vector(31 downto 0) := x"00000200";
    signal delay_r   : std_logic_vector(31 downto 0) := (others => '0');
    signal requests  : unsigned(31 downto 0) := (others => '0');
    signal gate_before : std_logic := '0';
    signal periods   : natural range 0 to 255 := 0;
    signal waiting   : boolean := false;
    signal count     : natural range 0 to 4095 := 0;
    signal request_r : boolean := false;

begin

    request      <= request_r;
    to_secondary <= control_r(1) = '1';

    process(clock)
        variable every : natural range 0 to 255;
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_data_to_address(bus_in, bus_out, g_base_address + 0, control_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, delay_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 2, std_logic_vector(requests));

            request_r   <= false;
            gate_before <= gate;
            every := to_integer(unsigned(control_r(15 downto 8)));

            -- the gate's rise: every n-th starts the delay
            if gate = '1' and gate_before = '0' then
                if periods + 1 >= every then
                    periods <= 0;
                    waiting <= true;
                    count   <= 0;
                else
                    periods <= periods + 1;
                end if;
            end if;

            if waiting then
                if count >= to_integer(unsigned(delay_r(11 downto 0))) then
                    waiting <= false;
                    if control_r(0) = '1' then
                        request_r <= true;
                        requests  <= requests + 1;
                    end if;
                else
                    count <= count + 1;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
