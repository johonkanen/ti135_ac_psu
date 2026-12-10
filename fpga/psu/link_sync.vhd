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
-- The primary's request goes to the primary ADC's sync (its position vdc_in), the secondary's to the secondary
-- ADC's second sync (its position vdc_out), which gives way to the output bridge's requests there (board_adc).
-- ad_subsystem hands the scaler these readings in place of the free running ones while enabled is high and
-- they come (link_reading).
--
-- Each ADC has its own every n-th period (the bench, 2026-12-10): the primary ADC with a request every period
-- converts little else (vac_in's and vdc_in's free running readings stopped), so every second; the secondary
-- every period: the output bridge's two requests in 25 us can each take the place of one of the link's, and
-- with one every second period (12.5 us) all were lost at duties of 0.5 and 0.69; of four, two are left.
--
-- register map, offsets from g_base_address
--   0  RW bit0 enable (0), bits 15:8 the primary's every n-th period, 1..255 (2: 80,000 requests a second),
--         bits 23:16 the secondary's (1: 160,000)
--   1  RW the delay from the gate's rise to the request, clocks, 0..4095 (719: the reading 2.5 us after the
--         gate's rise, between the places 2.0 and 3.0 us found right on the bench)
--   2  R  the primary's requests made
--   3  R  the secondary's
--
--   in   gate              - the DHB primary's high side gate, in clock's domain (dhb_driver's probe)
--   out  request           - the primary's, a clock's pulse
--   out  request_secondary - the secondary's
--   out  enabled           - bit 0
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
        request_secondary : out boolean;
        enabled      : out boolean
    );
end entity link_sync;

architecture rtl of link_sync is

    type natural_pair is array (0 to 1) of natural range 0 to 4095;
    type unsigned_pair is array (0 to 1) of unsigned(31 downto 0);
    type boolean_pair is array (0 to 1) of boolean;

    signal control_r : std_logic_vector(31 downto 0) := x"00010200";
    signal delay_r   : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(719, 32));
    signal gate_before : std_logic := '0';
    -- 0 the primary's, 1 the secondary's
    signal requests  : unsigned_pair := (others => (others => '0'));
    signal periods   : natural_pair := (others => 0);
    signal count     : natural_pair := (others => 0);
    signal waiting   : boolean_pair := (others => false);
    signal request_r : boolean_pair := (others => false);

begin

    request           <= request_r(0);
    request_secondary <= request_r(1);
    enabled           <= control_r(0) = '1';

    process(clock)
        variable every : natural range 0 to 255;
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_data_to_address(bus_in, bus_out, g_base_address + 0, control_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, delay_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 2, std_logic_vector(requests(0)));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 3, std_logic_vector(requests(1)));

            gate_before <= gate;

            for i in 0 to 1 loop
                request_r(i) <= false;
                if i = 0 then
                    every := to_integer(unsigned(control_r(15 downto 8)));
                else
                    every := to_integer(unsigned(control_r(23 downto 16)));
                end if;

                -- the gate's rise: every n-th starts the delay
                if gate = '1' and gate_before = '0' then
                    if periods(i) + 1 >= every then
                        periods(i) <= 0;
                        waiting(i) <= true;
                        count(i)   <= 0;
                    else
                        periods(i) <= periods(i) + 1;
                    end if;
                end if;

                if waiting(i) then
                    if count(i) >= to_integer(unsigned(delay_r(11 downto 0))) then
                        waiting(i) <= false;
                        if control_r(0) = '1' then
                            request_r(i) <= true;
                            requests(i)  <= requests(i) + 1;
                        end if;
                    else
                        count(i) <= count(i) + 1;
                    end if;
                end if;
            end loop;
        end if;
    end process;

end architecture rtl;
