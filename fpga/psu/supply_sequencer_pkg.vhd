library ieee;
    use ieee.std_logic_1164.all;

    use work.fixed_format_pkg.all;

-- supply_sequencer's ports: what it watches and what it starts and stops.
package supply_sequencer_pkg is

    -- what the sequencer sees of each power stage driver, and what it tells it
    type sequencer_boost_status is record
        running      : boolean;
        at_reference : boolean;   -- the primary DC link at the boost's reference
    end record;
    type sequencer_dhb_status is record
        running : boolean;        -- the DHB's bridge running (after its precharge)
    end record;
    type sequencer_output_status is record
        running : boolean;
        active  : boolean;        -- armed or running, its ramp down too
        relay_quiet : boolean;   -- no voltage on either side of the output relay, the bridge off (relay_guard)
        filter_quiet : boolean;  -- none in the output filter, the bridge off (relay_guard)
        discharge_at_zero : boolean;   -- a discharge running, the output filter brought to 0 V
    end record;

    type sequencer_boost_command is record
        start    : boolean;       -- a clock's pulse
        hold_off : boolean;       -- a level: the boost stopped and kept off (while the bypass relay closes)
    end record;
    type sequencer_dhb_command is record
        start : boolean;          -- a clock's pulse
        hold  : boolean;          -- a level: the DHB kept running past its run time
    end record;
    type sequencer_output_command is record
        arm  : boolean;           -- pulses
        stop : boolean;           -- the output alone stopped
        hold_low : boolean;       -- a level: both of the bridge's low side switches held on (output_low_hold)
        discharge : boolean;      -- a level: the output bridge the secondary link's discharge (with arm it starts), the
                                  -- DHB and the boost kept off
    end record;

    type supply_sequencer_in_record is record
        trip         : boolean;
        gates_all_on : boolean;   -- every gate driver supply is on
        boost        : sequencer_boost_status;
        dhb          : sequencer_dhb_status;
        output       : sequencer_output_status;
        secondary_voltage : fixed_number;   -- the secondary DC link, filtered
        stop         : boolean;   -- a clock's pulse: stop (the face panel's STOP)
    end record;

    constant supply_sequencer_in_init : supply_sequencer_in_record :=
        (trip => false, gates_all_on => false, boost => (others => false), dhb => (running => false),
         output => (others => false), secondary_voltage => fixed_zero, stop => false);

    type supply_sequencer_out_record is record
        gates_on   : boolean;     -- the supplies held on
        clear_trip : boolean;     -- a clock's pulse
        boost      : sequencer_boost_command;
        dhb        : sequencer_dhb_command;
        output     : sequencer_output_command;
        stop       : boolean;     -- a clock's pulse: everything stopped
        bypass_relay : boolean;   -- a level: the input's precharge resistor bypassed (the relay closed)
        output_allowed : boolean;  -- a level: the output relay closed (or not used), an armed output may start
        output_relay : boolean;   -- a level: the relay between the output filter and the terminal closed
    end record;

    constant supply_sequencer_out_init : supply_sequencer_out_record :=
        (gates_on => false, clear_trip => false, boost => (others => false), dhb => (others => false),
         output => (others => false), stop => false, bypass_relay => false,
         output_allowed => false, output_relay => false);

end package supply_sequencer_pkg;
