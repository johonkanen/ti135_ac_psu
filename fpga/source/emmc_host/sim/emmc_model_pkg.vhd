library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- emmc_model's ports for a testbench, its memory and the contents it starts with. The memory itself is
-- emmc_model_memory_pkg's emmc_memory, at the end of this file.
package emmc_model_pkg is

    -- what a testbench asks of the model, for as long as it is set
    type emmc_model_control_record is record
        no_response        : boolean;                        -- commands are not answered
        wrong_response_crc : boolean;                        -- answers with a wrong CRC7
        wrong_data_crc     : boolean;                        -- read blocks with a wrong CRC16 on DAT0
        no_crc_status      : boolean;                        -- written blocks get no CRC status
        force_crc_status   : boolean;                        -- written blocks get crc_status whatever their CRC
        crc_status         : std_logic_vector(2 downto 0);
    end record;

    constant emmc_model_control_init : emmc_model_control_record :=
        (no_response => false, wrong_response_crc => false, wrong_data_crc => false, no_crc_status => false,
         force_crc_status => false, crc_status => "010");

    type emmc_model_status_record is record
        commands           : natural;   -- taken with a right CRC
        command_crc_errors : natural;
        illegal_commands   : natural;   -- not known, or not allowed in the card's state
        blocks_read        : natural;   -- sent whole
        blocks_written     : natural;   -- received with right CRCs
        data_crc_errors    : natural;   -- received with a wrong one
        timing_errors      : natural;   -- the host's bits changed within the setup or hold time of a rising edge
        timing             : natural;   -- EXT_CSD's HS_TIMING: 0 legacy, 1 high speed, 2 HS200, 3 HS400
        lines              : natural;   -- 1, 4 or 8
        is_selected        : boolean;   -- in the transfer state
    end record;

    -- the memory: the first memory_blocks blocks of 512 bytes; a byte never written reads as emmc_pattern
    constant memory_blocks : positive := 256;
    function emmc_pattern(address : natural) return natural;

    type emmc_memory_type is protected
        procedure write(address : natural; value : natural);
        impure function read(address : natural) return natural;
        procedure clear;
    end protected;

    type byte_array is array (natural range <>) of natural range 0 to 255;

    -- HS200's tuning block on four lines (64 bytes); on eight lines each half byte of it is a byte (128).
    -- From memory of Linux's tuning_blk_pattern_4bit: to be compared when Linux's own check of it matters.
    constant tuning_block_4 : byte_array(0 to 63) := (
        16#ff#, 16#0f#, 16#ff#, 16#00#, 16#ff#, 16#cc#, 16#c3#, 16#cc#, 16#c3#, 16#3c#, 16#cc#, 16#ff#, 16#fe#, 16#ff#,
        16#fe#, 16#ef#, 16#ff#, 16#df#, 16#ff#, 16#dd#, 16#ff#, 16#fb#, 16#ff#, 16#fb#, 16#bf#, 16#ff#, 16#7f#, 16#ff#,
        16#77#, 16#f7#, 16#bd#, 16#ef#, 16#ff#, 16#f0#, 16#ff#, 16#f0#, 16#0f#, 16#fc#, 16#cc#, 16#3c#, 16#cc#, 16#33#,
        16#cc#, 16#cf#, 16#ff#, 16#ef#, 16#ff#, 16#ee#, 16#ff#, 16#fd#, 16#ff#, 16#fd#, 16#df#, 16#ff#, 16#bf#, 16#ff#,
        16#bb#, 16#ff#, 16#f7#, 16#ff#, 16#f7#, 16#7f#, 16#7b#, 16#de#);
    function tuning_byte(lines : natural; n : natural) return natural;

    -- EXT_CSD as the model starts with it
    function ext_csd_reset(n : natural) return natural;

    constant model_ocr : std_logic_vector(31 downto 0) := x"C0FF8080";   -- ready, sector addresses, 1.8 and 3.3 V
    constant model_cid : std_logic_vector(119 downto 0) := x"110100303136473031" & x"A1" & x"12345678" & x"B6";
    constant model_csd : std_logic_vector(119 downto 0) := x"D02701320F5903FFFFFFFFEF8A4040";

end package emmc_model_pkg;

package body emmc_model_pkg is

    function emmc_pattern(address : natural) return natural is
    begin
        return (address * 167 + (address / 256) * 59 + (address / 512) * 101 + 11) mod 256;
    end function;

    type emmc_memory_type is protected body
        type store is array (0 to memory_blocks * 512 - 1) of integer range -1 to 255;
        variable bytes : store := (others => -1);

        procedure write(address : natural; value : natural) is
        begin
            assert address <= store'high report "emmc_memory: a write past the model's memory" severity failure;
            bytes(address) := value;
        end procedure;

        impure function read(address : natural) return natural is
        begin
            if address > store'high or bytes(address) < 0 then
                return emmc_pattern(address);
            end if;
            return bytes(address);
        end function;

        procedure clear is
        begin
            bytes := (others => -1);
        end procedure;
    end protected body;

    function tuning_byte(lines : natural; n : natural) return natural is
        variable half : natural;
    begin
        if lines = 8 then
            half := tuning_block_4(n / 2);
            if n mod 2 = 0 then half := half / 16; else half := half mod 16; end if;
            return half * 17;
        end if;
        return tuning_block_4(n);
    end function;

    function ext_csd_reset(n : natural) return natural is
    begin
        case n is
            when 184 => return 1;        -- STROBE_SUPPORT
            when 192 => return 8;        -- EXT_CSD_REV: 5.1
            when 196 => return 16#57#;   -- DEVICE_TYPE: 26, 52 MHz, HS200 and HS400 at 1.8 V
            when 212 => return 16#00#;   -- SEC_COUNT, 14.5 GiB
            when 213 => return 16#00#;
            when 214 => return 16#D0#;
            when 215 => return 16#01#;
            when others => return 0;
        end case;
    end function;

end package body emmc_model_pkg;

-- the model's memory, which a testbench reads and writes beside the model
package emmc_model_memory_pkg is
    shared variable emmc_memory : work.emmc_model_pkg.emmc_memory_type;
end package emmc_model_memory_pkg;
