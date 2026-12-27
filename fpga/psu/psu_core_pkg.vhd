library ieee;
    use ieee.std_logic_1164.all;

    use work.dhb_modulator_pkg.all;
    use work.ad_subsystem_pkg.all;
    use work.lcd_display_pkg.all;
    use work.apb_pkg.all;
    use work.remote_update_pkg.all;

-- psu_core's ports: the register bus's APB slave, the power board's and the face panel's pins by what they are
-- (the card's top level puts them on its nets), the FPGA's reconfiguration interface.
package psu_core_pkg is

    -- the register bus as an APB slave, in clock's domain: register r at byte offset 4 r
    subtype psu_apb_in_record  is apb_in_record;
    subtype psu_apb_out_record is apb_out_record;

    type psu_pins_in_record is record
        adc        : ad_pins_in_record;   -- the two muxed ADCs' and the three current modulators' data
        touch_dout : std_logic;           -- the touch controller's data
        cfg        : reconfiguration_in_record;   -- the FPGA's reconfiguration interface
        console_rx : std_logic;           -- the SoC's console (its UART's transmit line), for the LCD
        soc_reset  : std_logic;           -- the SoC in reset (any clock): the LCD's console again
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
        -- the relays, '1' closed: the one over the input's precharge resistor (gpio_bypass_rly_isolated: found on
        -- the bench, 2026-12-08), and the one between the output filter and the terminal ACOUT1 (gpio_bypass_rly_iso, the
        -- baseboard's R79): closed by the supply sequencer for an output on and in a discharge
        precharge_bypass_relay : std_logic;
        output_relay           : std_logic;
        gate_power_pwm         : std_logic_vector(1 to 6);   -- the gate driver supplies' transformer drives
        lcd                    : lcd_display_out_record;     -- the face panel's LCD
        touch_cs               : std_logic;                  -- and its touch controller
        touch_clk              : std_logic;
        touch_din              : std_logic;
        outputs_enable         : std_logic;   -- high once the outputs have been driven for 10 ms (the translators')
        -- the FPGA's internal reconfiguration (remote_update)
        cfg                    : reconfiguration_out_record;   -- the FPGA's reconfiguration interface
    end record;

end package psu_core_pkg;
