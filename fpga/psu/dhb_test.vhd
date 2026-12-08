library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.dhb_test_pkg.all;
    use work.dhb_driver_pkg.all;

-- A hardware test of the DHB through its driver (dhb_driver, which has the precharge, the bursts, the runs, the
-- trip's cut-off, the crossings to dhb_clock): its settings from the registers, limited here, and its starts and
-- stops from the bus or from start and stop (the supply sequencer's, the face panel's), whichever comes; the bus's
-- first. A burst of the primary leg alone stops itself after a set number of carrier periods, its pulses at a fixed
-- width or widening on a ramp; with a run time the bridge runs after the precharge for that long, both legs, the
-- phase from the voltage controller, and on past it while hold is high. The secondary leg's gates can be swapped
-- (inverted), the same as half a period of phase: this transformer's winding needs it, so it is the default (on the
-- bench 2026-12-06, not inverted a run's first period drew -50 A and tripped; inverted it ran at a few amperes).
-- trip (dhb_protection) turns all four gates off at once.
--
-- register map, offsets from g_base_address
--   0  W  bit0 start a burst (from off), bit1 stop
--      R  bits 1:0 the bridge's mode (0 off, 1 precharging, 2 running, 3 failed),
--         bit 8 a burst running, bit 9 the last burst ended charged
--   1  RW burst length in carrier periods, 1..75000 (3000: 18.75 ms at 160 kHz; at most 469 ms)
--   2  RW pulse width in dhb_clock counts, 1..100 (40: 200 ns, twice the dead time)
--   3  R  carrier periods of the last burst
--   4  RW periods a ramp step of one clock, 0 no ramp (the default), else 20..65535
--   5  RW charged within this many ADC counts of the primary, 0..1000 (84: 5 V)
--   6  RW run time after the precharge in carrier periods, 0..1500000 (0: stop when charged; at most 9.4 s)
--   7  RW bit0 the secondary leg inverted (its high and low side gates swapped), 1 by default
--   8  R  carrier periods run in the last burst (the held ones too)
--   9  RW the start's place in the 40 kHz period: bit 12 aligned (1: a start waits for the sample timer's
--         period end, then bits 11:0 clocks, 0..3124 (0), before it crosses to dhb_clock; the DHB's edges are
--         then at the same places of the 40 kHz bridges' period in every run), 0: a start at once
entity dhb_test is
    generic(
        g_base_address : natural := 780;
        -- the longest burst, carrier periods (a testbench's shorter, to see it in milliseconds)
        g_max_periods     : natural := 75000;
        -- the longest run time, carrier periods (1500000: 10 s; a testbench's shorter)
        g_max_run_periods : natural := 1500000
    );
    port(
        clock         : in std_logic;
        bus_in        : in fpga_interconnect_record;
        bus_out       : out fpga_interconnect_record;
        -- a scope probe, synchronous to clock: lane 0 a burst running, 1 and 2 the primary's
        -- high and low side gates, 3 the bridge running, 4 and 5 the secondary's gates
        dhb_clock     : in std_logic;
        -- dhb_test_pkg's records
        test_in       : in dhb_test_in_record := dhb_test_in_init;
        test_out      : out dhb_test_out_record
    );
end entity dhb_test;

architecture rtl of dhb_test is

    constant max_pulse        : natural := 100;
    constant min_ramp_periods : natural := 20;   -- the fastest ramp: start to nominal in ~80 ms

    function bit_of(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;

    function to_slv(n : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(n, 32));
    end function;

    function limit(v : std_logic_vector; low, high : natural) return natural is
    begin
        if unsigned(v) > high then
            return high;
        elsif unsigned(v) < low then
            return low;
        end if;
        return to_integer(unsigned(v));
    end function;

    signal periods_r : std_logic_vector(31 downto 0) := to_slv(3000);
    signal pulse_r   : std_logic_vector(31 downto 0) := to_slv(40);
    signal ramp_r    : std_logic_vector(31 downto 0) := to_slv(0);
    signal margin_r  : std_logic_vector(31 downto 0) := to_slv(84);
    signal run_r     : std_logic_vector(31 downto 0) := to_slv(0);
    signal invert_r  : std_logic_vector(31 downto 0) := to_slv(1);   -- inverted: this transformer's winding
    signal align_r   : std_logic_vector(31 downto 0) := to_slv(4096);   -- aligned, no offset
    signal stop_in_d, start_in_d : boolean := false;

    signal driver_in  : dhb_driver_in_record := dhb_driver_in_init;
    signal driver_out : dhb_driver_out_record;

begin

    test_out <= (probe => driver_out.probe, bridge_running => dhb_is_running(driver_out),
                 primary_gates => driver_out.primary_gates, secondary_gates => driver_out.secondary_gates);

    -- the driver's inputs: a start or a stop from a write to register 0, else from start or stop rising; the
    -- settings as the registers have them now, limited
    commands : process(all)
    begin
        driver_in <= (start => false, stop => false, align => test_in.align, hold => test_in.hold, trip => test_in.trip,
                      phase => test_in.phase, primary_voltage => test_in.primary_voltage,
                      secondary_voltage => test_in.secondary_voltage,
                      settings => (pulse => limit(pulse_r, 1, max_pulse),
                                   burst_periods => limit(periods_r, 1, g_max_periods),
                                   ramp_periods => 0, margin => limit(margin_r, 0, 1000),
                                   run_periods => limit(run_r, 0, g_max_run_periods),
                                   inverted => invert_r(0) = '1',
                                   aligned => align_r(12) = '1',
                                   start_offset => limit(align_r(11 downto 0), 0, 3124)));
        if unsigned(ramp_r) /= 0 then
            driver_in.settings.ramp_periods <= limit(ramp_r, min_ramp_periods, 2**16-1);
        end if;
        if write_is_requested_to_address(bus_in, g_base_address) then
            if get_slv_data(bus_in)(0) = '1' then
                start_dhb(driver_in);
            end if;
            if get_slv_data(bus_in)(1) = '1' then
                stop_dhb(driver_in);
            end if;
        elsif test_in.stop and not stop_in_d then
            stop_dhb(driver_in);
        elsif test_in.start and not start_in_d then
            start_dhb(driver_in);
        end if;
    end process;

    registers : process(clock)
    begin
        if rising_edge(clock) then
            init_bus(bus_out);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 0,
                x"00000" & "00" & bit_of(dhb_is_charged(driver_out)) & bit_of(driver_out.bursting) & "000000"
                & driver_out.mode);
            connect_data_to_address(bus_in, bus_out, g_base_address + 1, periods_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 2, pulse_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 3, to_slv(driver_out.burst_count));
            connect_data_to_address(bus_in, bus_out, g_base_address + 4, ramp_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 5, margin_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 6, run_r);
            connect_data_to_address(bus_in, bus_out, g_base_address + 7, invert_r);
            connect_read_only_data_to_address(bus_in, bus_out, g_base_address + 8, to_slv(driver_out.run_count));
            connect_data_to_address(bus_in, bus_out, g_base_address + 9, align_r);
            stop_in_d  <= test_in.stop;
            start_in_d <= test_in.start;
        end if;
    end process;

    u_driver : entity work.dhb_driver
    generic map(g_max_periods => g_max_periods, g_max_run_periods => g_max_run_periods)
    port map(clock => clock, dhb_clock => dhb_clock, driver_in => driver_in, driver_out => driver_out);

end architecture rtl;
