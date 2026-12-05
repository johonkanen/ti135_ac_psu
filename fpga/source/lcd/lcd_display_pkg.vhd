library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;


-- lcd_display's ports: the face panel's LCD (SPI, write only) and its backlight.
package lcd_display_pkg is

    type lcd_display_out_record is record
        cs    : std_logic;
        reset : std_logic;
        dc    : std_logic;   -- data, not command
        sck   : std_logic;
        mosi  : std_logic;
        led   : std_logic;   -- the backlight
    end record;

end package lcd_display_pkg;
