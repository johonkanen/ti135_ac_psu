library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.scope_pkg.all;

-- output_control_processor's ports to the output bridge and the scope (the boost's steps: boost_step_pkg).
package output_control_processor_pkg is

    type output_control_processor_in_record is record
        run          : boolean;   -- the bridge running
        u            : fixed_number;   -- the voltage reference it applies now
        closed_loop  : boolean;   -- the closed loop running
        v_ref        : fixed_number;   -- its reference
        period_start : boolean;   -- the modulator's period starts
        mid_at_middle : boolean;  -- the current's sample this period at the period's middle (else its start)
    end record;

    constant output_control_processor_in_init : output_control_processor_in_record :=
        (run => false, u => fixed_zero, closed_loop => false, v_ref => fixed_zero, period_start => false,
         mid_at_middle => true);

    type output_control_processor_out_record is record
        u_ref           : fixed_number;   -- the bridge's reference, for the modulator, with
        ready           : boolean;   -- a clock's ready
        observer_probes : scope_sample_array(0 to 3);   -- 64 counts a volt, 256 an ampere: i, v, du, iload
        control_probes  : scope_sample_array(0 to 1);   -- i_ref, u_ref
    end record;

end package output_control_processor_pkg;
