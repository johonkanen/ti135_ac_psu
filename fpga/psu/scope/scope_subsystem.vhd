library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.fpga_interconnect_pkg.all;
    use work.scope_pkg.all;
    use work.scope_subsystem_pkg.all;
    use work.axi_master_pkg.all;
    use work.ring_writer_pkg.all;

-- The oscilloscope (source/fpga_scope):
--   a slave of the register bus at 600..
--   the deep capture's records written around a ring in the SoC's memory by ring_writer, straight through the
--   memory port (an AXI4 master in axi_clock's domain; no DMA). The ring's place is the software's, which
--   allocates it: registers 1390.. (scope_ring_registers), taken when a capture is armed:
--     0  RW  the ring's first byte (a 4 kB page's, inside the window)
--     1  RW  its records (16 bytes each)
--     2  R   bit 0 the ring ready, bit 1 its place refused (outside g_first_address .. g_last_address, not at a
--            page, or nothing: its records are dropped), bits 31..16 the memory's error responses since the arm
--     3  R   records in the memory since the arm (the scope's register 22 is the same count)
-- The scope runs on clock, which is also the sample clock.
entity scope_subsystem is
    generic(
        g_first_address : unsigned(31 downto 0) := x"00000000";
        g_last_address  : unsigned(31 downto 0) := x"ffffffff"
    );
    port(
        clock     : in std_logic;
        bus_in    : in fpga_interconnect_record;
        bus_out   : out fpga_interconnect_record;
        -- everything that can be recorded (scope_subsystem_pkg)
        sources   : in scope_probes_record;
        -- the ring writer's memory port (axi_master_pkg)
        axi_clock : in std_logic;
        axi_reset : in std_logic;
        axi_out   : out axi_master_out_record;
        axi_in    : in axi_master_in_record
    );
end entity scope_subsystem;

architecture rtl of scope_subsystem is

    constant scope_base : natural := work.fpga_registers_pkg.scope_registers.base;
    constant ring_base  : natural := work.fpga_registers_pkg.scope_ring_registers.base;

    -- probes: add a signal with a line below and its entry in probe_table
    constant probe_count : natural := 35;
    signal probes        : scope_sample_array(0 to probe_count-1) := (others => (others => '0'));
    -- names: 16 characters at most
    constant probe_table : probe_table_array(0 to probe_count-1) := (
        0  => probe_entry("counter 15:0", unsigned_probe),
        1  => probe_entry("counter 31:16", unsigned_probe),
        2  => probe_entry("status", digital_probe),
        3  => probe_entry("sec 0 vdc_out", unsigned_probe),
        4  => probe_entry("sec 1 vac_out", unsigned_probe),
        5  => probe_entry("sec 2 vfilt_out", unsigned_probe),
        6  => probe_entry("pri 0 vac_in", unsigned_probe),
        7  => probe_entry("pri 1 vdc_in", unsigned_probe),
        8  => probe_entry("pri 3 vfilt_in", unsigned_probe),
        9  => probe_entry("sdm iac_in", signed_probe),
        10 => probe_entry("sdm iac_out", signed_probe),
        11 => probe_entry("sdm i_dab", signed_probe),
        12 => probe_entry("dhb test", digital_probe),
        13 => probe_entry("output test", digital_probe),
        14 => probe_entry("sdm iac_in mean", signed_probe),
        15 => probe_entry("sdm iac_out mean", signed_probe),
        16 => probe_entry("sdm i_dab mean", signed_probe),
        17 => probe_entry("iac_out sampled", signed_probe),
        18 => probe_entry("observer i", signed_probe),
        19 => probe_entry("observer v", signed_probe),
        20 => probe_entry("observer du", signed_probe),
        21 => probe_entry("observer iload", signed_probe),
        22 => probe_entry("control i_ref", signed_probe),
        23 => probe_entry("control u_ref", signed_probe),
        24 => probe_entry("iac_out midpoint", signed_probe),
        25 => probe_entry("input test", digital_probe),
        26 => probe_entry("sdm iac_in 20M", signed_probe),
        27 => probe_entry("sdm iac_out 20M", signed_probe),
        28 => probe_entry("sdm i_dab 20M", signed_probe),
        29 => probe_entry("vfilt_out sync", unsigned_probe),
        30 => probe_entry("sdm iac_in mid", signed_probe),
        31 => probe_entry("sdm iac_out mid", signed_probe),
        32 => probe_entry("sdm i_dab mid", signed_probe),
        33 => probe_entry("vdc_in sync", unsigned_probe),
        34 => probe_entry("vdc_out sync", unsigned_probe));
    signal counter       : unsigned(31 downto 0) := (others => '0');

    signal capture_reset, capture_write, capture_flush : boolean;
    signal capture_is_full, capture_is_ready           : boolean;
    signal capture_data    : std_logic_vector(127 downto 0);
    signal capture_written : unsigned(31 downto 0);

    signal bus_from_capture, bus_from_ring : fpga_interconnect_record := init_fpga_interconnect;
    signal ring_address : std_logic_vector(31 downto 0) := (others => '0');
    signal ring_records : std_logic_vector(31 downto 0) := (others => '0');
    signal ring_in      : ring_write_in_record;
    signal ring_out     : ring_write_out_record;
    signal ring_status  : std_logic_vector(31 downto 0);
    signal in_memory    : std_logic_vector(127 downto 0);

    function to_std_logic(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;

begin

    process(clock)
    begin
        if rising_edge(clock) then
            counter <= counter + 1;
        end if;
    end process;
    probes(0)  <= to_probe(counter(15 downto 0));
    probes(1)  <= to_probe(counter(31 downto 16));
    probes(2)  <= sources.status;
    -- the muxed ADCs' converted positions only: sec 0..2, pri 0, 1 and 3
    probes(3)  <= sources.adc.sec_positions(0);
    probes(4)  <= sources.adc.sec_positions(1);
    probes(5)  <= sources.adc.sec_positions(2);
    probes(6)  <= sources.adc.pri_positions(0);
    probes(7)  <= sources.adc.pri_positions(1);
    probes(8)  <= sources.adc.pri_positions(3);
    probes(9 to 11)  <= sources.adc.sdm_results;
    probes(12) <= sources.dhb_probe;        -- lane 0 a burst, 1 the primary's high side, 2 its low side
    probes(13) <= sources.output_probe;     -- lane 0 running, 1 stepped, 2 and 3 the legs' high sides
    probes(14 to 16) <= sources.adc.sdm_means;  -- over a switching period
    probes(17) <= sources.adc.sdm_sampled(1);   -- the output current's, at the modulator's pulses
    probes(18 to 21) <= sources.observer_probes;   -- 256 counts an ampere, 64 a volt
    probes(22 to 23) <= sources.control_probes;    -- 256 counts an ampere, 64 a volt
    probes(24) <= sources.adc.sdm_midpoint;     -- the output current at the middles of its rise and fall
    probes(25) <= sources.input_probe;
    probes(26 to 28) <= sources.adc.sdm_stream;  -- the sigma-delta channels' filtered values at every bit, 20 MS/s
    probes(29) <= sources.adc.sec_sync;          -- vfilt_out converted 8 us after the output bridge's edge
    probes(34) <= sources.adc.sec_link_sync;     -- vdc_out the same way (the secondary ADC's second sync)
    probes(33) <= sources.adc.pri_sync;          -- vdc_in converted at a set place of the DHB's period (link_sync)
    probes(30 to 32) <= sources.adc.sdm_mids;    -- the filtered currents at the middle of its period's longer part      -- lane 0 running, 1 the switch on, 2 stopped at the overvoltage

    u_scope : entity work.scope_capture
    generic map(g_base_address => scope_base, g_depth => 4096, g_deep_records => 2**25,
                g_probes => probe_count, g_probe_table => probe_table)
    port map(
        clock            => clock,
        bus_in           => bus_in,
        bus_out          => bus_from_capture,
        probes           => probes,
        read_address     => 0,
        read_data        => open,
        capture_reset    => capture_reset,
        capture_write    => capture_write,
        capture_data     => capture_data,
        capture_flush    => capture_flush,
        capture_is_full  => capture_is_full,
        capture_is_ready => capture_is_ready,
        capture_written  => capture_written
    );

    bus_out <= bus_from_capture and bus_from_ring;

    -- the ring's place and state
    process(clock)
    begin
        if rising_edge(clock) then
            init_bus(bus_from_ring);
            connect_data_to_address(bus_in, bus_from_ring, ring_base + 0, ring_address);
            connect_data_to_address(bus_in, bus_from_ring, ring_base + 1, ring_records);
            connect_read_only_data_to_address(bus_in, bus_from_ring, ring_base + 2, ring_status);
            connect_read_only_data_to_address(bus_in, bus_from_ring, ring_base + 3, std_logic_vector(ring_out.written));
        end if;
    end process;
    ring_status <= std_logic_vector(ring_out.errors) & (15 downto 2 => '0')
                 & to_std_logic(ring_out.refused) & to_std_logic(ring_out.is_ready);

    -- a record as the memory holds it: 16 bit word c is channel c (little endian), which the capture has in
    -- bits 127 - 16 c downto 112 - 16 c
    memory_order : for c in 0 to 7 generate
        in_memory(16*c + 15 downto 16*c) <= capture_data(127 - 16*c downto 112 - 16*c);
    end generate;

    -- the capture's reset at an arm starts the ring again at its place
    ring_in <= (restart => capture_reset, base => ring_address, records => unsigned(ring_records),
                write => capture_write, data => in_memory);
    capture_is_full  <= ring_out.is_full;
    capture_is_ready <= ring_out.is_ready;
    capture_written  <= ring_out.written;

    u_ring_writer : entity work.ring_writer
    generic map(g_first_address => g_first_address, g_last_address => g_last_address)
    port map(
        clock     => clock,
        ring_in   => ring_in,
        ring_out  => ring_out,
        axi_clock => axi_clock,
        axi_reset => axi_reset,
        axi_out   => axi_out,
        axi_in    => axi_in
    );

end architecture rtl;
