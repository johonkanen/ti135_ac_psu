library ieee;
    use ieee.std_logic_1164.all;

    use work.scope_pkg.all;
    use work.dhb_modulator_pkg.all;

-- dhb_test's ports: the DHB's driver (its precharge, bursts and runs).
package dhb_test_pkg is

    type dhb_test_in_record is record
        phase             : dhb_phase;      -- from the voltage controller, carrier clock counts
        trip              : boolean;        -- the protection's: all gates off at once
        primary_voltage   : scope_sample;   -- the DC links as ADC counts (the same scaling), the precharge's
        secondary_voltage : scope_sample;
        hold              : boolean;        -- the bridge kept running past its run time
        stop              : boolean;        -- pulses
        start             : boolean;
        align             : boolean;        -- a pulse a 40 kHz period (the sample timer's last clock): the starts' mark
    end record;

    constant dhb_test_in_init : dhb_test_in_record :=
        (phase => 0, trip => false, primary_voltage => (others => '0'), secondary_voltage => (others => '0'),
         hold => false, stop => false, start => false, align => false);

    type dhb_test_out_record is record
        probe           : scope_sample;
        bridge_running  : boolean;          -- both legs running (after the precharge)
        primary_gates   : dhb_leg_gates;    -- in dhb_clock's domain
        secondary_gates : dhb_leg_gates;
    end record;

end package dhb_test_pkg;
