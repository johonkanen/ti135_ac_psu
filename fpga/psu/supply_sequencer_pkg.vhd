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
    end record;

    type sequencer_boost_command is record
        start : boolean;          -- a clock's pulse
    end record;
    type sequencer_dhb_command is record
        start : boolean;          -- a clock's pulse
        hold  : boolean;          -- a level: the DHB kept running past its run time
    end record;
    type sequencer_output_command is record
        arm  : boolean;           -- pulses
        stop : boolean;           -- the output alone stopped
    end record;

    type supply_sequencer_in_record is record
        trip         : boolean;
        gates_all_on : boolean;   -- every gate driver supply is on
        boost        : sequencer_boost_status;
        dhb          : sequencer_dhb_status;
        output       : sequencer_output_status;
        stop         : boolean;   -- a clock's pulse: stop (the face panel's STOP)
    end record;

    constant supply_sequencer_in_init : supply_sequencer_in_record :=
        (trip => false, gates_all_on => false, boost => (others => false), dhb => (running => false),
         output => (others => false), stop => false);

    type supply_sequencer_out_record is record
        gates_on   : boolean;     -- the supplies held on
        clear_trip : boolean;     -- a clock's pulse
        boost      : sequencer_boost_command;
        dhb        : sequencer_dhb_command;
        output     : sequencer_output_command;
        stop       : boolean;     -- a clock's pulse: everything stopped
    end record;

    constant supply_sequencer_out_init : supply_sequencer_out_record :=
        (gates_on => false, clear_trip => false, boost => (start => false), dhb => (others => false),
         output => (others => false), stop => false);

end package supply_sequencer_pkg;
