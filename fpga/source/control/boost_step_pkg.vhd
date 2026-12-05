library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;
    use work.output_control_program_pkg.boost_max_readings;

-- What goes between the input boost's control (input_boost_control) and the processor its PI runs on
-- (output_control_processor): a step asked for with its inputs, the step's results.
package boost_step_pkg is

    -- A step a switching period, or with reset the control's reset; the inputs held by the boost until its next
    -- request: the link's readings' sum and count over the period, its reference, the reference's ramp (V/ms),
    -- d_max / 2, the PI's gains (24 fractional bits: duty/V, duty/V a period), the reference's prefilter (24: its
    -- share of a period's difference)
    type boost_step_request_record is record
        request : boolean;
        reset   : boolean;
        v_sum   : fixed_number;
        count   : natural range 0 to boost_max_readings;
        v_ref   : fixed_number;
        ramp    : fixed_number;
        d_half  : fixed_number;
        kp      : signed(31 downto 0);
        ki      : signed(31 downto 0);
        alpha   : signed(31 downto 0);
    end record;

    constant boost_step_request_init : boost_step_request_record :=
        (request => false, reset => false, v_sum => fixed_zero, count => 0, v_ref => fixed_zero, ramp => fixed_zero,
         d_half => fixed_zero, kp => (others => '0'), ki => (others => '0'), alpha => (others => '0'));

    -- A step's results, all written by its ready: the duty, the on time in half clocks, the reference as ramped,
    -- the link's mean
    type boost_step_result_record is record
        ready   : boolean;
        duty    : fixed_number;
        on_half : fixed_number;
        target  : fixed_number;
        v       : fixed_number;
    end record;

    constant boost_step_result_init : boost_step_result_record :=
        (ready => false, duty => fixed_zero, on_half => fixed_zero, target => fixed_zero, v => fixed_zero);

end package boost_step_pkg;
