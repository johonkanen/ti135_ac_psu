library ieee;
    use ieee.std_logic_1164.all;

    use work.dhb_modulator_pkg.all;
    use work.ad_subsystem_pkg.all;
    use work.lcd_display_pkg.all;

-- psu_core's ports: the register bus's APB slave, the power board's and the face panel's pins by what they are
-- (the card's top level puts them on its nets), the FPGA's reconfiguration interface.
package psu_core_pkg is

    -- the register bus as an APB slave, in clock's domain: register r at byte offset 4 r
    type psu_apb_in_record is record
        psel    : std_logic;
        penable : std_logic;
        pwrite  : std_logic;
        paddr   : std_logic_vector(15 downto 0);
        pwdata  : std_logic_vector(31 downto 0);
    end record;

    type psu_apb_out_record is record
        prdata    : std_logic_vector(31 downto 0);
        pready    : std_logic;
        pslverror : std_logic;
    end record;

    type psu_pins_in_record is record
        adc        : ad_pins_in_record;   -- the two muxed ADCs' and the three current modulators' data
        touch_dout : std_logic;           -- the touch controller's data
        cfg_error  : std_logic;           -- the FPGA's: the last reconfiguration failed
    end record;

    type psu_pins_out_record is record
        adc                    : ad_pins_out_record;   -- the ADCs' clocks, selects and muxes; the modulators' clock
        -- the gates, '1' on: the DHB's legs, the output bridge's, the input bridge's
        dhb_primary            : dhb_leg_gates;
        dhb_secondary          : dhb_leg_gates;
        output_leg1            : dhb_leg_gates;
        output_leg2            : dhb_leg_gates;
        input_leg1             : dhb_leg_gates;
        input_leg2             : dhb_leg_gates;
        primary_bypass_relay   : std_logic;
        secondary_bypass_relay : std_logic;
        gate_power_pwm         : std_logic_vector(1 to 6);   -- the gate driver supplies' transformer drives
        lcd                    : lcd_display_out_record;     -- the face panel's LCD
        touch_cs               : std_logic;                  -- and its touch controller
        touch_clk              : std_logic;
        touch_din              : std_logic;
        outputs_enable         : std_logic;   -- high once the outputs have been driven for 10 ms (the translators')
        -- the FPGA's internal reconfiguration (remote_update)
        cfg_cbsel              : std_logic_vector(1 downto 0);
        cfg_ena                : std_logic;
        cfg_config             : std_logic;
    end record;

end package psu_core_pkg;
