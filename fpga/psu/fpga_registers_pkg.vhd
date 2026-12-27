-- The register bus's address map: every block of registers the CPU reaches (word addresses on
-- the APB bridge, the CPU's 0xe8100000 + 4 * address), its first address and how many it takes.
-- The single place to look an address up or find a free one: psu_core takes its blocks'
-- base addresses from here, and fpga_registers_tb checks that no two blocks overlap. Each
-- block's register map is in the comment of the file named.
--
--   address      registers  block                       its register map
--   600..622        23      the scope                   fpga_scope/source/scope_capture.vhd
--   700..719        20      board ADC, secondary side   source/adc/board_adc.vhd
--   720..739        20      board ADC, primary side     source/adc/board_adc.vhd
--   740..759        20      sigma-delta currents        source/adc/sdm_adc.vhd
--   760..765         6      gate driver supplies        psu/gate_power.vhd
--   780..789        10      the DHB's bursts and runs   psu/dhb_test.vhd
--   800..803         4      remote update               psu/remote_update/remote_update.vhd
--   900..995        96      measurement scaler          source/measurements/measurement_scaler.vhd
--   1100..1111      12      DHB voltage control         source/control/dhb_voltage_controller.vhd
--   1120..1126       7      DHB protection              source/control/dhb_protection.vhd
--   1140..1156      17      output bridge               psu/output_bridge_test.vhd
--   1160..1177      18      output observer             source/control/output_control_processor.vhd
--   1180..1198      19      output voltage control      source/control/output_control_processor.vhd
--   1200..1207       8      output waveform             source/inverter/waveform_player.vhd
--   1220..1235      16      control programs' loader    source/control/output_control_processor.vhd
--   1260..1279      20      input boost                 source/control/input_boost_control.vhd
--   1300..1315      16      LCD (button 0: STOP)        source/lcd/lcd_display.vhd
--   1320..1331      12      touch screen                source/lcd/touch_reader.vhd
--   1335..1336       2      version, capabilities       psu/psu_core.vhd
--   1340..1348       9      supply sequencer            psu/supply_sequencer.vhd
--   1350..1352       3      the output relay's guard    psu/relay_guard.vhd
--   1360..1371      12      LCD buttons 1 and 2         source/lcd/lcd_display.vhd
--   1380..1389      10      memory access (AXI master)  psu/memory_access_test.vhd
--   1390..1393       4      the scope's ring in memory  psu/scope/scope_subsystem.vhd
--   1400..1407       8      the measurement log         source/measurements/measurement_logger.vhd
--   1420..1429      10      the links' sync sampling    psu/link_sync.vhd
--
-- The PSU daemon has the same numbers (daemon/src/fpga.rs, capture.rs, programs.rs, update.rs).
package fpga_registers_pkg is

    type register_block is record
        base  : natural;
        count : natural;
    end record;
    type register_block_array is array (natural range <>) of register_block;

    constant scope_registers            : register_block := (600, 23);
    constant secondary_adc_registers    : register_block := (700, 20);
    constant primary_adc_registers      : register_block := (720, 20);
    constant sdm_adc_registers          : register_block := (740, 20);
    constant gate_power_registers       : register_block := (760, 6);
    constant dhb_test_registers         : register_block := (780, 10);
    constant remote_update_registers    : register_block := (800, 4);
    constant scaler_registers           : register_block := (900, 96);
    constant dhb_control_registers      : register_block := (1100, 12);
    constant dhb_protection_registers   : register_block := (1120, 7);
    constant output_bridge_registers    : register_block := (1140, 17);
    constant observer_registers         : register_block := (1160, 18);
    constant output_control_registers   : register_block := (1180, 19);
    constant waveform_registers         : register_block := (1200, 8);
    constant program_loader_registers   : register_block := (1220, 16);
    constant input_boost_registers      : register_block := (1260, 20);
    constant lcd_registers              : register_block := (1300, 16);
    constant touch_registers            : register_block := (1320, 12);
    constant version_registers          : register_block := (1335, 2);
    constant sequencer_registers        : register_block := (1340, 9);
    constant relay_guard_registers      : register_block := (1350, 3);
    constant lcd_button_registers       : register_block := (1360, 12);
    constant memory_access_registers    : register_block := (1380, 10);
    constant scope_ring_registers       : register_block := (1390, 4);
    constant measurement_log_registers  : register_block := (1400, 8);
    constant link_sync_registers        : register_block := (1420, 10);

    -- the version block's: the image's commit (psu_core), and the image's capabilities, read by psud: bit 0 the
    -- Ethernet transmit checksum inserter (Linux then leaves the checksums to the FPGA), bit 1 the TCP segmenter
    -- (TSO), bit 2 the control programs' loader (program_loader_registers), bit 3 the scope's DMA with linked
    -- lists (a ring past 64 MB), bit 4 the logic's memory access (memory_access_registers), bit 5 the scope writes its
    -- ring itself (scope_ring_registers; no DMA), bit 6 the measurement log (measurement_log_registers), bit 7
    -- the secondary link's discharge (the sequencer's). Older images read 0 here.
    constant version_register          : natural := version_registers.base;
    constant capability_register       : natural := version_registers.base + 1;

    constant all_register_blocks : register_block_array := (
        scope_registers, secondary_adc_registers, primary_adc_registers, sdm_adc_registers,
        gate_power_registers, dhb_test_registers, remote_update_registers, scaler_registers,
        dhb_control_registers, dhb_protection_registers, output_bridge_registers,
        observer_registers, output_control_registers, waveform_registers, program_loader_registers, input_boost_registers,
        lcd_registers, touch_registers, version_registers, sequencer_registers,
        lcd_button_registers, memory_access_registers, scope_ring_registers, measurement_log_registers,
        link_sync_registers, relay_guard_registers);

    -- the blocks' names, in all_register_blocks' order, for messages
    function register_block_name(index : natural) return string;

end package fpga_registers_pkg;

package body fpga_registers_pkg is

    function register_block_name(index : natural) return string is
    begin
        case index is
            when 0  => return "scope";
            when 1  => return "secondary ADC";
            when 2  => return "primary ADC";
            when 3  => return "sigma-delta ADC";
            when 4  => return "gate power";
            when 5  => return "DHB test";
            when 6  => return "remote update";
            when 7  => return "measurement scaler";
            when 8  => return "DHB voltage control";
            when 9  => return "DHB protection";
            when 10 => return "output bridge";
            when 11 => return "output observer";
            when 12 => return "output control";
            when 13 => return "output waveform";
            when 14 => return "program loader";
            when 15 => return "input boost";
            when 16 => return "LCD";
            when 17 => return "touch screen";
            when 18 => return "version";
            when 19 => return "supply sequencer";
            when 20 => return "LCD buttons";
            when 21 => return "memory access";
            when 22 => return "scope ring";
            when 23 => return "measurement log";
            when 24 => return "link sync";
            when 25 => return "relay guard";
            when others => return "block " & integer'image(index);
        end case;
    end function;

end package body fpga_registers_pkg;
