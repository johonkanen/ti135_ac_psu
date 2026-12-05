library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fixed_format_pkg.all;

-- waveform_player's ports: the output voltage's arbitrary waveform, played as the closed loop's reference.
package waveform_player_pkg is

    type waveform_player_in_record is record
        start   : boolean;   -- a clock's pulse: the waveform from its first point
        step    : boolean;   -- a clock's pulse a period: one more period of the point held
        running : boolean;   -- low: stopped
    end record;

    constant waveform_player_in_init : waveform_player_in_record :=
        (start => false, step => false, running => false);

    type waveform_player_out_record is record
        v_ref    : fixed_number;   -- the point being held
        finished : boolean;   -- after the set number of passes
    end record;

end package waveform_player_pkg;
