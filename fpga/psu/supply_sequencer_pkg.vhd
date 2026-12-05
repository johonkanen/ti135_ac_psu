-- supply_sequencer's ports: what it watches and what it starts and stops.
package supply_sequencer_pkg is

    type supply_sequencer_in_record is record
        trip               : boolean;
        gates_all_on       : boolean;   -- every gate driver supply is on
        boost_running      : boolean;
        boost_at_reference : boolean;   -- the primary DC link at the boost's reference
        dhb_running        : boolean;   -- the DHB's bridge running (after its precharge)
        output_running     : boolean;
        output_active      : boolean;   -- armed or running, its ramp down too
        stop               : boolean;   -- a clock's pulse: stop (the face panel's STOP)
    end record;

    constant supply_sequencer_in_init : supply_sequencer_in_record := (others => false);

    type supply_sequencer_out_record is record
        gates_on    : boolean;   -- the supplies held on
        clear_trip  : boolean;   -- pulses, this and the starts and stops below
        boost_start : boolean;
        dhb_start   : boolean;
        dhb_hold    : boolean;   -- a level: the DHB kept running past its run time
        output_arm  : boolean;
        output_stop : boolean;   -- the output alone stopped
        stop        : boolean;   -- everything stopped
    end record;

    constant supply_sequencer_out_init : supply_sequencer_out_record := (others => false);

end package supply_sequencer_pkg;
