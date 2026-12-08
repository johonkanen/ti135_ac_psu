library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.scope_pkg.all;
    use work.dhb_modulator_pkg.all;
    use work.dhb_bridge_pkg.all;
    use work.dhb_driver_pkg.all;

-- The DHB's driver: its precharge, a burst of the primary leg alone that stops itself after a set number of
-- carrier periods, its pulses at a fixed width or widening on a ramp, and with a run time set, the bridge running
-- after it for that long (both legs, the phase from the voltage controller), on past it while hold is high, then
-- everything off. The secondary leg's gates can be swapped (inverted: the transformer's winding direction), the
-- same as half a period of phase. trip turns all four gates off at once, ends the burst and keeps it from starting
-- again until the trip is gone. dhb_test drives it from its registers, the supply sequencer through dhb_test.
--
-- dhb_bridge runs on dhb_clock (200 MHz: 160 kHz is 1250 counts, dhb_bridge_pkg's dhb_period_counts; 100 ns of dead time 20). The precharge's start
-- dead time is half a period less the pulse; with a ramp it comes down a clock every ramp periods towards the
-- nominal 20. Its voltages are the measured DC links as ADC counts (the same scaling for both): the precharge ends
-- when the secondary is within margin counts of the primary (charged); without a run time the burst ends there.
-- A precharge also ends after its burst periods, and everything on stop.
--
-- An aligned start (settings.aligned): the carrier starts with the burst and runs on through the run, so where
-- its periods lie against the 40 kHz bridges' period (four of its periods, dhb_period_counts) is set by when
-- the start crosses to dhb_clock. The start then waits for align (a pulse a 40 kHz period, the sample timer's
-- last clock) and start_offset clocks more: the DHB's edges at the same places of the 40 kHz period in every
-- run (to within a dhb_clock's period, the crossing's), and the offset moves them. A stop ends the wait.
--
-- The precharge compares averages: the readings carry the switching's noise, so each voltage is read every 64
-- clocks and 4096 readings averaged (2.1 ms); the averages cross to dhb_clock together, a toggle telling dhb_clock,
-- which takes them when it sees it, the latch then long stable. The phase crosses the same way, latched every 16
-- clocks, and the bridge takes it at each carrier period start. The start and stop pulses cross as toggles; the
-- state and counts come back through two flip-flops, as does the probe's view of the gates.
entity dhb_driver is
    generic(
        -- the longest burst, carrier periods (a testbench's shorter)
        g_max_periods     : natural := 75000;
        -- the longest run time, carrier periods (1500000: 10 s)
        g_max_run_periods : natural := 1500000
    );
    port(
        clock      : in std_logic;
        dhb_clock  : in std_logic;
        -- dhb_driver_pkg's records
        driver_in  : in dhb_driver_in_record;
        driver_out : out dhb_driver_out_record
    );
end entity dhb_driver;

architecture rtl of dhb_driver is

    constant max_periods   : natural := g_max_periods;
    constant period_counts : natural := dhb_period_counts;

    -- clock domain
    signal phase_count    : natural range 0 to 15 := 0;
    signal phase_toggle   : std_logic := '0';
    signal phase_hold     : dhb_phase := 0;
    signal volts_count    : natural range 0 to 63 := 0;
    signal volts_toggle   : std_logic := '0';
    signal primary_hold, secondary_hold : natural range 0 to 2**16-1 := 0;
    constant average_bits : natural := 12;          -- 4096 readings
    signal readings       : natural range 0 to 2**average_bits-1 := 0;
    signal primary_sum, secondary_sum : unsigned(16 + average_bits - 1 downto 0) := (others => '0');
    signal start_toggle   : std_logic := '0';
    type start_wait_type is (w_none, w_align, w_offset);
    signal start_wait     : start_wait_type := w_none;
    signal offset_left    : natural range 0 to 4095 := 0;
    signal stop_toggle    : std_logic := '0';
    signal status_sync    : std_logic_vector(7 downto 0) := (others => '0');   -- 2 x (mode, burst, charged)
    signal count_sync     : natural range 0 to max_periods := 0;
    signal run_count_sync : natural range 0 to 2**30 := 0;
    signal gates_sync     : std_logic_vector(9 downto 0) := (others => '0');   -- 2 x 5 lanes
    signal running_sync   : boolean := false;
    signal probe          : scope_sample := (others => '0');

    -- dhb_clock domain
    signal start_sync, stop_sync : std_logic_vector(2 downto 0) := "000";
    signal dhb_in     : dhb_input_record;
    signal start_dhb, stop_dhb : boolean := false;
    signal deadtime_start      : dhb_count := period_counts / 2 - 40;
    signal ramp_step           : dhb_count := 0;
    signal ramp_periods        : dhb_count := 1;
    signal dhb_out    : dhb_output_record;
    signal bursting   : boolean := false;
    signal burst_periods, burst_count : natural range 0 to max_periods := 0;
    signal mode_bits  : std_logic_vector(1 downto 0) := "00";
    signal burst_bit  : std_logic := '0';
    signal charged_bit : std_logic := '0';   -- the last burst ended charged
    signal running_bit : std_logic := '0';
    signal run_periods : natural range 0 to g_max_run_periods := 0;
    signal run_count   : natural range 0 to 2**30 := 0;   -- on past run_periods while held
    signal inverted    : boolean := false;
    signal phase_sync  : std_logic_vector(2 downto 0) := "000";
    signal phase_now   : dhb_phase := 0;
    signal secondary_pins : dhb_leg_gates := dhb_leg_gates_off;
    signal trip_sync   : std_logic_vector(1 downto 0) := "00";
    signal tripped     : boolean := false;
    signal margin      : natural range 0 to 1000 := 84;
    signal volts_sync  : std_logic_vector(2 downto 0) := "000";
    -- the measured DC links; "not charged" until the first ones arrive
    signal primary_volts   : natural range 0 to 2**20 := 2**20;
    signal secondary_volts : natural range 0 to 2**16-1 := 0;
    signal primary_gates, secondary_gates : dhb_leg_gates;

    attribute async_reg : boolean;
    attribute async_reg of start_sync, stop_sync, status_sync, gates_sync, volts_sync, phase_sync, trip_sync : signal is true;

begin

    driver_out <= (mode => status_sync(5 downto 4), bursting => status_sync(6) = '1', charged => status_sync(7) = '1',
                   burst_count => count_sync, run_count => run_count_sync, bridge_running => running_sync,
                   probe => probe, primary_gates => primary_gates, secondary_gates => secondary_gates);

    -- tripped, the gates off at once, whatever the bridge does
    primary_gates   <= dhb_leg_gates_off when tripped else dhb_out.primary_gates;
    secondary_gates <= dhb_leg_gates_off when tripped else secondary_pins;
    -- the secondary leg's gates, swapped when inverted: half a period of phase
    secondary_pins  <= (high => dhb_out.secondary_gates.low, low => dhb_out.secondary_gates.high) when inverted
                       else dhb_out.secondary_gates;

------------------------------------------------------------------------
    commands : process(clock)
    begin
        if rising_edge(clock) then
            -- the phase to dhb_clock every 16 clocks
            if phase_count < 15 then
                phase_count <= phase_count + 1;
            else
                phase_count  <= 0;
                phase_hold   <= driver_in.phase;
                phase_toggle <= not phase_toggle;
            end if;

            -- the voltages read every 64 clocks, 4096 readings averaged, to dhb_clock together
            if volts_count < 63 then
                volts_count <= volts_count + 1;
            else
                volts_count <= 0;
                if readings < 2**average_bits - 1 then
                    readings      <= readings + 1;
                    primary_sum   <= primary_sum + unsigned(driver_in.primary_voltage);
                    secondary_sum <= secondary_sum + unsigned(driver_in.secondary_voltage);
                else
                    readings       <= 0;
                    primary_hold   <= to_integer(shift_right(primary_sum + unsigned(driver_in.primary_voltage), average_bits));
                    secondary_hold <= to_integer(shift_right(secondary_sum + unsigned(driver_in.secondary_voltage), average_bits));
                    primary_sum    <= (others => '0');
                    secondary_sum  <= (others => '0');
                    volts_toggle   <= not volts_toggle;
                end if;
            end if;

            -- a start: at once, or aligned to the 40 kHz period's mark and the offset
            case start_wait is
                when w_none =>
                    if driver_in.start then
                        if driver_in.settings.aligned then
                            start_wait <= w_align;
                        else
                            start_toggle <= not start_toggle;
                        end if;
                    end if;
                when w_align =>
                    if driver_in.align then
                        offset_left <= driver_in.settings.start_offset;
                        start_wait  <= w_offset;
                    end if;
                when w_offset =>
                    if offset_left = 0 then
                        start_toggle <= not start_toggle;
                        start_wait   <= w_none;
                    else
                        offset_left <= offset_left - 1;
                    end if;
            end case;
            if driver_in.stop then
                stop_toggle <= not stop_toggle;
                start_wait  <= w_none;
            end if;

            -- back from dhb_clock: the mode and the burst flag, and the counts, which change once a period
            -- (thousands of clocks) and are only read
            status_sync    <= status_sync(3 downto 0) & charged_bit & burst_bit & mode_bits;
            running_sync   <= gates_sync(7) = '1';   -- running_bit, through two flip-flops
            count_sync     <= burst_count;
            run_count_sync <= run_count;
            gates_sync     <= gates_sync(4 downto 0) & secondary_pins.low & secondary_pins.high & running_bit
                              & dhb_out.primary_gates.low & dhb_out.primary_gates.high;
            -- lane 0 the burst, 1 and 2 the primary's gates, 3 running, 4 and 5 the secondary's
            probe          <= x"00" & "00" & gates_sync(9 downto 5) & status_sync(6);
        end if;
    end process;

------------------------------------------------------------------------
    bursts : process(dhb_clock)
    begin
        if rising_edge(dhb_clock) then
            start_sync <= start_sync(1 downto 0) & start_toggle;
            stop_sync  <= stop_sync(1 downto 0) & stop_toggle;
            volts_sync <= volts_sync(1 downto 0) & volts_toggle;
            phase_sync <= phase_sync(1 downto 0) & phase_toggle;
            if phase_sync(2) /= phase_sync(1) then
                phase_now <= phase_hold;
            end if;
            if volts_sync(2) /= volts_sync(1) then
                primary_volts   <= primary_hold;
                secondary_volts <= secondary_hold;
            end if;

            start_dhb <= false;
            stop_dhb  <= false;
            if driver_in.trip then
                trip_sync <= trip_sync(0) & '1';
            else
                trip_sync <= trip_sync(0) & '0';
            end if;
            tripped   <= trip_sync(1) = '1';

            if stop_sync(2) /= stop_sync(1) or tripped then
                stop_dhb <= true;
                bursting <= false;
            elsif start_sync(2) /= start_sync(1) and not bursting and dhb_out.state = off and not tripped then
                -- the settings as they are now
                deadtime_start <= period_counts / 2 - driver_in.settings.pulse;
                burst_periods  <= driver_in.settings.burst_periods;
                if driver_in.settings.ramp_periods = 0 then
                    ramp_step    <= 0;
                    ramp_periods <= 1;
                else
                    ramp_step    <= 1;
                    ramp_periods <= driver_in.settings.ramp_periods;
                end if;
                margin        <= driver_in.settings.margin;
                run_periods   <= driver_in.settings.run_periods;
                inverted      <= driver_in.settings.inverted;
                run_count     <= 0;
                charged_bit   <= '0';
                burst_count   <= 0;
                bursting      <= true;
                start_dhb     <= true;
            elsif bursting then
                if dhb_out.state = failed then
                    stop_dhb <= true;
                    bursting <= false;
                elsif dhb_out.charged and run_periods = 0 then
                    -- the secondary at the primary's voltage and no run time: done, before the bridge would run
                    stop_dhb    <= true;
                    bursting    <= false;
                    charged_bit <= '1';
                elsif dhb_out.state = running then
                    -- running: both legs, run_periods of them, and on while held
                    charged_bit <= '1';
                    if dhb_out.period_start then
                        if run_count >= run_periods and not driver_in.hold then
                            stop_dhb <= true;
                            bursting <= false;
                        elsif run_count < 2**30 then
                            run_count <= run_count + 1;
                        end if;
                    end if;
                elsif dhb_out.period_start and not dhb_out.charged then
                    -- precharging: the start of period n+1 after n whole periods: done
                    if burst_count >= burst_periods then
                        stop_dhb <= true;
                        bursting <= false;
                    else
                        burst_count <= burst_count + 1;
                    end if;
                end if;
            end if;

            mode_bits <= std_logic_vector(to_unsigned(dhb_mode'pos(dhb_out.state), 2));
            if bursting then burst_bit <= '1'; else burst_bit <= '0'; end if;
            if dhb_out.state = running then running_bit <= '1'; else running_bit <= '0'; end if;
        end if;
    end process;

    -- the precharge from the start dead time on the ramp if any, on the measured voltages (at the nominal dead
    -- time it holds there, the burst ends long before the timeout); running, the controller's phase within a
    -- quarter period
    dhb_in <= (start => start_dhb, stop => stop_dhb, phase => phase_now,
               primary_voltage => primary_volts, secondary_voltage => secondary_volts,
               settings => (period => period_counts, max_phase => period_counts / 4, run_deadtime => 20,
                            precharge => (deadtime_start => deadtime_start, deadtime_final => 20,
                                          ramp_step => ramp_step, ramp_periods => ramp_periods,
                                          margin => margin, timeout_periods => 1_000_000)));

    u_bridge : entity work.dhb_bridge
    port map(dhb_clock, dhb_in, dhb_out);

end architecture rtl;
