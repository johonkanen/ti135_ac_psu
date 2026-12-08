library ieee;
    use ieee.std_logic_1164.all;

    use work.scope_pkg.all;
    use work.dhb_modulator_pkg.all;

-- dhb_driver's ports: the DHB's driver (its precharge, bursts and runs), its commands in the clock's domain, its
-- gates in dhb_clock's. A user calls, in a process of its own (a combinational one too: assign the record's
-- init first, then the calls):
--
--     driver_in <= dhb_driver_in_init;                 -- or init_dhb_driver(driver_in): no start or stop
--     start_dhb(driver_in);                            -- a burst from off, with the settings as they are now
--     stop_dhb(driver_in);                             -- everything off
--     if dhb_is_running(driver_out) then ...           -- both legs running (after the precharge)
--
-- The settings are taken at a start; the phase, the DC links, hold and trip every clock.
package dhb_driver_pkg is

    -- the settings, already limited by the user (dhb_test's registers)
    type dhb_driver_settings is record
        pulse         : natural range 1 to 100;       -- the precharge's start pulse, dhb_clock counts
        burst_periods : natural;                      -- the precharge's longest, carrier periods
        ramp_periods  : natural range 0 to 2**16-1;   -- carrier periods a ramp step of one clock, 0 none
        margin        : natural range 0 to 1000;      -- charged within this many ADC counts of the primary
        run_periods   : natural;                      -- the run after the precharge, carrier periods
        inverted      : boolean;                      -- the secondary leg's gates swapped
        aligned       : boolean;                      -- a start waits for align, then start_offset clocks
        start_offset  : natural range 0 to 4095;      -- clocks from align to the start (its crossing to dhb_clock)
    end record;

    constant dhb_driver_settings_init : dhb_driver_settings :=
        (pulse => 40, burst_periods => 3000, ramp_periods => 0, margin => 84, run_periods => 0, inverted => false,
         aligned => false, start_offset => 0);

    type dhb_driver_in_record is record
        start             : boolean;        -- a clock's pulse: a burst from off
        stop              : boolean;        -- a clock's pulse: everything off
        align             : boolean;        -- a clock's pulse a 40 kHz period (the sample timer's): an aligned start's mark
        hold              : boolean;        -- the bridge kept running past its run time
        trip              : boolean;        -- the protection's: all gates off at once
        phase             : dhb_phase;      -- from the voltage controller, carrier clock counts
        primary_voltage   : scope_sample;   -- the DC links as ADC counts (the same scaling), the precharge's
        secondary_voltage : scope_sample;
        settings          : dhb_driver_settings;
    end record;

    constant dhb_driver_in_init : dhb_driver_in_record :=
        (start => false, stop => false, align => false, hold => false, trip => false, phase => 0,
         primary_voltage => (others => '0'), secondary_voltage => (others => '0'),
         settings => dhb_driver_settings_init);

    type dhb_driver_out_record is record
        -- in the clock's domain
        mode            : std_logic_vector(1 downto 0);   -- 0 off, 1 precharging, 2 running, 3 failed
        bursting        : boolean;                        -- a burst under way
        charged         : boolean;                        -- the last burst ended charged
        burst_count     : natural;                        -- carrier periods of the last burst
        run_count       : natural;                        -- carrier periods run in the last burst
        bridge_running  : boolean;                        -- both legs running (after the precharge)
        probe           : scope_sample;   -- lane 0 a burst, 1 and 2 the primary's gates, 3 running, 4 and 5 the
                                          -- secondary's
        -- in dhb_clock's domain
        primary_gates   : dhb_leg_gates;
        secondary_gates : dhb_leg_gates;
    end record;

    procedure init_dhb_driver(signal driver_in : out dhb_driver_in_record);
    procedure start_dhb(signal driver_in : out dhb_driver_in_record);
    procedure stop_dhb(signal driver_in : out dhb_driver_in_record);
    function dhb_is_running(driver_out : dhb_driver_out_record) return boolean;
    function dhb_is_charged(driver_out : dhb_driver_out_record) return boolean;
    function dhb_failed(driver_out : dhb_driver_out_record) return boolean;

end package dhb_driver_pkg;

package body dhb_driver_pkg is

    procedure init_dhb_driver(signal driver_in : out dhb_driver_in_record) is
    begin
        driver_in.start <= false;
        driver_in.stop  <= false;
    end procedure;

    procedure start_dhb(signal driver_in : out dhb_driver_in_record) is
    begin
        driver_in.start <= true;
    end procedure;

    procedure stop_dhb(signal driver_in : out dhb_driver_in_record) is
    begin
        driver_in.stop <= true;
    end procedure;

    function dhb_is_running(driver_out : dhb_driver_out_record) return boolean is
    begin
        return driver_out.bridge_running;
    end function;

    function dhb_is_charged(driver_out : dhb_driver_out_record) return boolean is
    begin
        return driver_out.charged;
    end function;

    function dhb_failed(driver_out : dhb_driver_out_record) return boolean is
    begin
        return driver_out.mode = "11";
    end function;

end package body dhb_driver_pkg;
