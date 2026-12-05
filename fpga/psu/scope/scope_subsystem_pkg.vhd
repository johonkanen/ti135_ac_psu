library ieee;
    use ieee.std_logic_1164.all;

    use work.scope_pkg.all;
    use work.ad_subsystem_pkg.all;

-- scope_subsystem's ports: what it can record, and its stream of records for the scope's DMA.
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

    -- the records' stream (AXI stream, 64 bits: a record is two words), the DMA's ready the other way
    type scope_stream_record is record
        tvalid : std_logic;
        tdata  : std_logic_vector(63 downto 0);
        tkeep  : std_logic_vector(7 downto 0);
        tlast  : std_logic;
    end record;

end package scope_subsystem_pkg;
