library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;

-- The DC links' readings taken synchronously to the DHB (off by default): a request for the board ADCs'
-- synchronous conversions a set delay after the rise of the DHB primary's high side gate, every n-th period.
-- The muxed ADCs otherwise run free of the DHB, or follow the output bridge's sync requests, so a link's
-- reading falls anywhere in the DHB's period, or at a place that moves with the output's duty: on the bench
-- (2026-12-08 and 12-10, idle at 130 V) a link's single readings scatter 1.2 V taken anywhere and 0.2 .. 0.3 V
-- at one place, and the reading is right on the plateaus between the DHB's edges and up to 2 V off at them.
-- board_adc converts lead clocks (3 us) after the request: the reading's place in the DHB's period is the
-- delay plus the lead, modulo the period (160 kHz: 781.25 clocks of 125 MHz).
--
-- The request goes to the primary ADC's sync (its position vdc_in) and to the secondary ADC's second sync
-- (its position vdc_out), which gives way to the output bridge's requests there (board_adc). ad_subsystem
-- hands the scaler these readings in place of the free running ones while enabled is high and they come.
--
-- register map, offsets from g_base_address
--   0  RW bit0 enable (0), bits 15:8 every n-th period, 1..255 (1: 160,000 requests a second)
--   1  RW the delay from the gate's rise to the request, clocks, 0..4095 (719: the reading 2.5 us after the
--         gate's rise, between the places 2.0 and 3.0 us found right on the bench)
--   2  R  requests made
--
--   in   gate        - the DHB primary's high side gate, in clock's domain (dhb_driver's probe)
--   out  request     - a clock's pulse
--   out  enabled     - bit 0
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
        enabled      : out boolean
    );
end entity link_sync;

architecture rtl of link_sync is

    signal control_r : std_logic_vector(31 downto 0) := x"00000100";
    signal delay_r   : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(719, 32));
    signal requests  : unsigned(31 downto 0) := (others => '0');
    signal gate_before : std_logic := '0';
    signal periods   : natural range 0 to 255 := 0;
    signal waiting   : boolean := false;
    signal count     : natural range 0 to 4095 := 0;
    signal request_r : boolean := false;

begin

    request      <= request_r;
    enabled      <= control_r(0) = '1';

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
