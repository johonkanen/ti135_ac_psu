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
--   1  RW the delay from the gate's rise to the request, clocks, 0..4095, less than the DHB's period (337: the
--         reading 5.7 us after the gate's rise, in the plateau of 5.2 .. 6.3 us found on the bench). With the
--         output bridge running the place also has to fall clear of its edges' blanking (5 us) and its own
--         conversions, which hold the ADC from 5 to 8 us after an edge: a request has to come after that, a
--         reading 11 us or more after an edge, before the next. The DHB's gate rises with the output's edges at a
--         duty of 0.5 and lies symmetrically about the output's longer part at the others, so on this card's
--         alignment the places from 4.75 to 6.25 us are clear at every duty. 6.16 us (395, before 2026-12-23) had
--         readings through a 50 Hz sine, but at 0.5 it met the next edge and the other place's readings were
--         used, off by +-2.6 V on the bench; 2.5 us (719) had none within +-20 V of output
--   2  R  the primary's requests made
--   3  R  the secondary's
--   4  RW the blanking after an edge of the output bridge's gates, clocks, 0..4095 (625: 5 us; 0: none). On the
--         bench (2026-12-10, a 50 Hz sine) the secondary link's reading is off by -17 .. +9 V in the first
--         microsecond after an edge of either leg, +-1.5 V at 3 .. 4 us and under 1 V from 4 .. 5 us on: blank is
--         true from an edge of either gate for this long, and the secondary ADC makes no link conversion then
--         (board_adc's sync_b_blank)
--   5  RW how long the links' last synchronous reading is used with none new, clocks, 1..1048575 (62500: 500 us; in
--         the sine the reading's value stayed the same for up to 287 us),
--         then the free running one (link_reading): longer where the blanking and the output's own conversions
--         leave no link reading for a time
--
--   6  R  the primary ADC's link conversions made
--   7  R  the secondary ADC's (fewer than its requests by those the output's requests and the blanking took)
--   8  RW the time without a conversion of the secondary's link after which another way is tried, clocks,
--         0..1048575 (6250: 50 us, two periods of the output; 0: never). The DHB runs four periods to the output
--         bridge's one, so at a held duty the same requests are lost every period, at some duties all of them, and
--         link_reading would hand on the free running reading for good (on the bench it read up to 157 V of a
--         130 V link for 13 readings on end; the overvoltage protection trips at 8 over 150 V). The ways:
--           0 register 1's place, the whole blanking    2 register 1's place, half the blanking
--           1 register 9's place, the whole blanking    3 register 9's place, half the blanking
--         a way on each time this passes without a conversion (from 3 to 2 and again), a way back after 8
--         conversions. The blanking is never less than half: a reading right after an edge is as wrong as the
--         free running one. Three times this and a period of the output have to be less than register 5's time
--   9  RW the other place's delay, as register 1 (719: 2.5 us after the gate's rise, right on the bench 2026-12-10)
--
--   in   gate              - the DHB primary's high side gate, in clock's domain (dhb_driver's probe)
--   out  request           - the primary's, a clock's pulse
--   out  request_secondary - the secondary's
--   out  enabled           - bit 0
--   in   output_gates      - the output bridge's legs' high side gates, in clock's domain
--   out  blank             - true for register 4's clocks from an edge of either
--   out  recent_clocks     - register 5
--   in   made              - a clock's pulse with a link conversion's result: 0 the primary ADC's, 1 the secondary's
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
        enabled      : out boolean;
        output_gates  : in std_logic_vector(1 downto 0) := "00";
        blank         : out boolean;
        recent_clocks : out natural range 0 to 2**20-1;
        made          : in std_logic_vector(1 downto 0) := "00"
    );
end entity link_sync;

architecture rtl of link_sync is

    type natural_pair is array (0 to 1) of natural range 0 to 4095;
    type unsigned_pair is array (0 to 1) of unsigned(31 downto 0);
    type boolean_pair is array (0 to 1) of boolean;

    signal control_r : std_logic_vector(31 downto 0) := x"00010200";
    signal delay_r   : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(337, 32));
    signal gate_before : std_logic := '0';
    signal blank_r   : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(625, 32));
    signal recent_r  : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(62500, 32));
    signal made_count : unsigned_pair := (others => (others => '0'));
    signal output_gates_before : std_logic_vector(1 downto 0) := "00";
    signal blank_count : natural range 0 to 4095 := 0;
    -- the way the secondary's link is read (register 8), the clocks since its last conversion, the conversions
    -- made this way
    signal patience_r : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(6250, 32));
    signal other_delay_r : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(719, 32));
    signal way       : natural range 0 to 3 := 0;
    signal lapse     : natural range 0 to 2**20-1 := 0;
    signal way_conversions : natural range 0 to 7 := 0;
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
    blank             <= blank_count > 0;
    recent_clocks     <= to_integer(unsigned(recent_r(19 downto 0)));

    process(clock)
        variable every : natural range 0 to 255;
        variable delay : natural range 0 to 4095;
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_data_to_address(bus_in, bus_out, g_base_address + 0, control_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, delay_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 2, std_logic_vector(requests(0)));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 3, std_logic_vector(requests(1)));

            connect_data_to_address(bus_in, bus_out, g_base_address + 4, blank_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 5, recent_r);

            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 6, std_logic_vector(made_count(0)));
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 7, std_logic_vector(made_count(1)));
            connect_data_to_address(bus_in, bus_out, g_base_address + 8, patience_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 9, other_delay_r);

            -- another way while the secondary's conversions stay away
            if control_r(0) = '0' or unsigned(patience_r(19 downto 0)) = 0 then
                way   <= 0;
                lapse <= 0;
                way_conversions <= 0;
            elsif made(1) = '1' then
                lapse <= 0;
                if way = 0 then
                    way_conversions <= 0;
                elsif way_conversions = 7 then
                    way <= way - 1;
                    way_conversions <= 0;
                else
                    way_conversions <= way_conversions + 1;
                end if;
            elsif lapse >= to_integer(unsigned(patience_r(19 downto 0))) then
                lapse <= 0;
                way_conversions <= 0;
                if way < 3 then
                    way <= way + 1;
                else
                    way <= 2;
                end if;
            else
                lapse <= lapse + 1;
            end if;

            for i in 0 to 1 loop
                if made(i) = '1' then
                    made_count(i) <= made_count(i) + 1;
                end if;
            end loop;

            gate_before <= gate;

            -- the blanking: from an edge of either of the output's gates, started again by each
            output_gates_before <= output_gates;
            if output_gates /= output_gates_before then
                if way < 2 then
                    blank_count <= to_integer(unsigned(blank_r(11 downto 0)));
                else
                    blank_count <= to_integer(unsigned(blank_r(11 downto 1)));
                end if;
            elsif blank_count > 0 then
                blank_count <= blank_count - 1;
            end if;

            for i in 0 to 1 loop
                request_r(i) <= false;
                if i = 0 then
                    every := to_integer(unsigned(control_r(15 downto 8)));
                    delay := to_integer(unsigned(delay_r(11 downto 0)));
                else
                    every := to_integer(unsigned(control_r(23 downto 16)));
                    if way = 0 or way = 2 then
                        delay := to_integer(unsigned(delay_r(11 downto 0)));
                    else
                        delay := to_integer(unsigned(other_delay_r(11 downto 0)));
                    end if;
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
                    if count(i) >= delay then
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
