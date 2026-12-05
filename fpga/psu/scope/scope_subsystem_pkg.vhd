library ieee;
    use ieee.std_logic_1164.all;

    use work.scope_pkg.all;
    use work.ad_subsystem_pkg.all;

-- scope_subsystem's ports: what it can record.
package scope_subsystem_pkg is

    -- everything the scope's sources come from
    type scope_probes_record is record
        status          : std_logic_vector(15 downto 0);
        adc             : ad_scope_record;                -- the ADC subsystem's (ad_subsystem_pkg)
        observer_probes : scope_sample_array(0 to 3);     -- output_control_processor's
        control_probes  : scope_sample_array(0 to 1);
        dhb_probe       : scope_sample;
        output_probe    : scope_sample;
        input_probe     : scope_sample;
    end record;

end package scope_subsystem_pkg;
