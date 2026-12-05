library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;


-- touch_reader's ports: the face panel's touch controller (SPI) and the STOP button's press.
package touch_reader_pkg is

    type touch_reader_in_record is record
        dout : std_logic;   -- from the controller
    end record;

    constant touch_reader_in_init : touch_reader_in_record :=
        (dout => '0');

    type touch_reader_out_record is record
        cs   : std_logic;
        clk  : std_logic;
        din  : std_logic;   -- to the controller
        stop : boolean;   -- the stop button pressed: a clock's pulse
    end record;

end package touch_reader_pkg;
