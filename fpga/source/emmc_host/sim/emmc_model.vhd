library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;
    use work.emmc_model_pkg.all;
    use work.emmc_model_memory_pkg.all;

-- A behavioural eMMC for the host's testbenches: the commands of an initialisation and of block reads and
-- writes, with the CRCs checked and made, busy, and the bus's timing in each mode.
--
-- Commands: 0, 1, 2, 3, 9, 7, 8, 6, 13, 16, 23, 17, 18, 21, 24, 25, 12. A command with a wrong CRC, one not
-- known or one not allowed in the card's state is not answered (and counted). The memory is
-- emmc_model_memory_pkg's emmc_memory, addressed by sectors.
--
-- Timing, by EXT_CSD's HS_TIMING (185) as the host has set it:
--   0 legacy      the card's lines change g_legacy_delay after the clock's falling edge
--   1 high speed  g_hs_delay after the rising edge (the standard: 2.5 to 13.7 ns)
--   2 HS200       g_hs200_delay after the rising edge (the standard: anything up to two periods, constant),
--                 and not valid ('X') for g_hs200_invalid from there: the window a tuning has to find
--   3 HS400       what the card sends with the strobe leaves g_hs400_delay after the clock's edges, DS and the
--                 lines together, the lines not valid within g_hs400_skew of DS's edges (the standard: 0.4 ns).
--                 With the strobe: read blocks and the CRC status of written ones, and with the enhanced strobe
--                 (bit 7 of the bus width written to EXT_CSD 183) the answers. Without it, as HS200: answers
--                 otherwise, busy always.
-- Two bytes a clock (bus widths 5 and 6 in EXT_CSD 183, HS400's 6): a block's first byte on the rising edge and
-- its second on the falling one, two CRC16s a line (of its rising edge bits and of its falling edge bits, a bit
-- of each a clock), the start and end bits and the CRC status a clock long. (From memory of JESD84-B51: to be
-- held against the standard and a card.)
--
-- The host's bits are read on the clock's rising edges, and with two bytes a clock a block's on both; one that
-- changes within the setup time before an edge or the hold time after it is counted in status.timing_errors
-- (g_setup, g_hold; a block's two bytes a clock: g_ddr_setup, g_ddr_hold).
--
-- Not here: commands during busy (the model is deaf from an answer with busy to the busy's end).
entity emmc_model is
    generic(
        g_ncr          : positive := 5;      -- clocks from a command's end bit to its answer's start bit
        g_nac          : positive := 60;     -- from a read command's end bit to the data's start bit
        g_block_gap    : positive := 2;      -- from a read block's end bit to the next start bit
        g_write_busy   : natural  := 20;     -- clocks of busy after a written block's CRC status
        g_switch_busy  : natural  := 80;     -- clocks of busy from a switch command's (6) end
        g_stop_busy    : natural  := 4;      -- and from a stop command's (12)
        g_cmd1_busy    : natural  := 2;      -- CMD1s answered "not ready" after a reset
        g_legacy_delay : time := 5 ns;
        g_hs_delay     : time := 8 ns;
        g_hs200_delay  : time := 3 ns;
        g_hs200_invalid : time := 2 ns;      -- of each bit's period in HS200 (the standard: up to 0.425 of it)
        g_hs400_delay  : time := 1.5 ns;
        g_hs400_skew   : time := 0.4 ns;
        g_setup        : time := 1.4 ns;
        g_hold         : time := 0.8 ns;
        g_ddr_setup    : time := 0.4 ns;
        g_ddr_hold     : time := 0.4 ns
    );
    port(
        clk     : in std_logic;
        cmd     : inout std_logic;
        dat     : inout std_logic_vector(7 downto 0);
        ds      : out std_logic;
        control : in emmc_model_control_record := emmc_model_control_init;
        status  : out emmc_model_status_record
    );
end entity emmc_model;

architecture behavioural of emmc_model is

    type read_kinds is (memory_blocks_kind, ext_csd_kind, tuning_kind);

    signal timing : natural range 0 to 3 := 0;
    signal lines  : natural range 1 to 8 := 1;
    signal ddr    : boolean := false;
    signal enhanced : boolean := false;
    signal is_selected : boolean := false;

    -- requests between the processes: a count that moves is a request
    signal read_request, write_request, stop_request : natural := 0;
    signal read_kind    : read_kinds := memory_blocks_kind;
    signal data_sector  : natural := 0;
    signal data_blocks  : natural := 0;          -- 0: until stopped
    signal busy_request, busy_done : natural := 0;
    signal busy_clocks  : natural := 0;
    signal read_active, write_active : boolean := false;

    signal cmd_receiving, dat_receiving : boolean := false;
    signal last_rise, last_fall : time := 0 ns;

    signal commands, command_crc_errors, illegal_commands : natural := 0;
    signal blocks_read, blocks_written, data_crc_errors : natural := 0;
    signal cmd_timing_errors, dat_timing_errors, hold_errors : natural := 0;

    -- the strobe as each process drives it
    signal ds_cmd, ds_read, ds_write : std_logic := '0';

    type ext_csd_type is array (0 to 511) of natural range 0 to 255;
    signal ext_csd : ext_csd_type;

    -- what goes without the strobe
    impure function out_delay return time is
    begin
        case timing is
            when 0 => return g_legacy_delay;
            when 1 => return g_hs_delay;
            when others => return g_hs200_delay;
        end case;
    end function;

    impure function strobed return boolean is
    begin
        return timing = 3;
    end function;

    -- the clock edge the card's next bit leaves on
    procedure launch_edge(signal clk : in std_logic; signal timing : in natural) is
    begin
        if timing = 0 then
            wait until falling_edge(clk);
        else
            wait until rising_edge(clk);
        end if;
    end procedure;

begin

    status <= (commands => commands, command_crc_errors => command_crc_errors, illegal_commands => illegal_commands,
               blocks_read => blocks_read, blocks_written => blocks_written, data_crc_errors => data_crc_errors,
               timing_errors => cmd_timing_errors + dat_timing_errors + hold_errors, timing => timing,
               lines => lines, is_selected => is_selected);

    ds <= ds_cmd or ds_read or ds_write;

    ------------------------------------------------------------------------
    -- commands and answers
    command_p : process
        type card_states is (idle_state, ready_state, ident_state, stby_state, tran_state);
        variable state    : card_states := idle_state;
        variable bits     : std_logic_vector(47 downto 0);
        variable index    : natural;
        variable argument : std_logic_vector(31 downto 0);
        variable rca      : natural := 0;
        variable cmd1s    : natural := 0;
        variable set_count : natural := 0;
        variable illegal  : boolean := false;
        variable switch_index, switch_value : natural;
        variable switch_pending : boolean;

        function r1_status(state : card_states; illegal, reading, writing : boolean) return std_logic_vector is
            variable s : std_logic_vector(31 downto 0) := (others => '0');
            variable current : natural;
        begin
            case state is
                when idle_state  => current := 0;
                when ready_state => current := 1;
                when ident_state => current := 2;
                when stby_state  => current := 3;
                when tran_state  => current := 4;
            end case;
            if reading then current := 5; end if;
            if writing then current := 6; end if;
            s(12 downto 9) := std_logic_vector(to_unsigned(current, 4));
            s(8) := '1';                            -- ready for data
            if illegal then s(22) := '1'; end if;   -- the command before was illegal
            return s;
        end function;

        -- the answer's next bit (or the line let go) on the clock's next launching edge
        procedure put(v : std_logic) is
        begin
            if strobed and enhanced then
                wait until rising_edge(clk);
                ds_cmd <= transport '1' after g_hs400_delay;
                cmd    <= transport 'X' after g_hs400_delay - g_hs400_skew, v after g_hs400_delay + g_hs400_skew;
                wait until falling_edge(clk);
                ds_cmd <= transport '0' after g_hs400_delay;
            else
                launch_edge(clk, timing);
                if timing >= 2 then
                    cmd <= transport 'X' after out_delay, v after out_delay + g_hs200_invalid;
                else
                    cmd <= transport v after out_delay;
                end if;
            end if;
        end procedure;

        procedure send(bits : std_logic_vector) is
            variable v : std_logic_vector(bits'length-1 downto 0) := bits;
        begin
            if control.no_response then
                return;
            end if;
            for i in 1 to g_ncr - 1 loop
                wait until rising_edge(clk);
            end loop;
            if control.wrong_response_crc then
                v(3) := not v(3);
            end if;
            for i in v'range loop
                put(v(i));
            end loop;
            -- let go a clock after the end bit; without a strobe for it
            launch_edge(clk, timing);
            if strobed and enhanced then
                cmd <= transport 'Z' after g_hs400_delay + g_hs400_skew;
            else
                cmd <= transport 'Z' after out_delay;
            end if;
        end procedure;

        -- an answer of 48 bits with the command's index and a CRC
        procedure send_r1(index : natural; payload : std_logic_vector(31 downto 0)) is
            variable v : std_logic_vector(47 downto 0);
        begin
            v(47 downto 8) := "00" & std_logic_vector(to_unsigned(index, 6)) & payload;
            v(7 downto 1)  := crc7_of(v(47 downto 8));
            v(0)           := '1';
            send(v);
        end procedure;

        procedure send_r1(index : natural) is
        begin
            send_r1(index, r1_status(state, illegal, read_active, write_active));
            illegal := false;
        end procedure;

        -- an answer of 136 bits: the CID or the CSD and its CRC
        procedure send_r2(content : std_logic_vector(119 downto 0)) is
            variable v : std_logic_vector(135 downto 0);
        begin
            v(135 downto 128) := "00111111";
            v(127 downto 8)   := content;
            v(7 downto 1)     := crc7_of(content);
            v(0)              := '1';
            send(v);
        end procedure;

        procedure start_busy(clocks : natural) is
        begin
            busy_clocks  <= clocks;
            busy_request <= busy_request + 1;
        end procedure;

        procedure wait_busy is
        begin
            wait for 0 ns;
            if busy_done /= busy_request then
                wait until busy_done = busy_request;
            end if;
        end procedure;

        procedure refuse is
        begin
            illegal := true;
            illegal_commands <= illegal_commands + 1;
        end procedure;

        procedure start_read(kind : read_kinds; sector, blocks : natural) is
        begin
            read_kind    <= kind;
            data_sector  <= sector;
            data_blocks  <= blocks;
            read_request <= read_request + 1;
        end procedure;
    begin
        cmd <= 'Z';
        for i in ext_csd'range loop
            ext_csd(i) <= ext_csd_reset(i);
        end loop;
        loop
            wait until rising_edge(clk);
            if to_x01(cmd) = '0' then
                bits(47) := '0';
                cmd_receiving <= true;
                for i in 46 downto 0 loop
                    wait until rising_edge(clk);
                    bits(i) := to_x01(cmd);
                    if cmd'last_event < g_setup then
                        cmd_timing_errors <= cmd_timing_errors + 1;
                    end if;
                end loop;
                wait for g_hold;
                cmd_receiving <= false;

                index    := to_integer(unsigned(bits(45 downto 40)));
                argument := bits(39 downto 8);
                if bits(46) /= '1' or bits(0) /= '1' or crc7_of(bits(47 downto 8)) /= bits(7 downto 1) then
                    command_crc_errors <= command_crc_errors + 1;
                    report "emmc_model: a command with a wrong CRC or frame: " & to_hstring(bits);
                else
                    commands <= commands + 1;
                    case index is
                        when 0 =>
                            state  := idle_state;
                            cmd1s  := 0;
                            timing <= 0;
                            lines  <= 1;
                            ddr    <= false;
                            enhanced <= false;
                            is_selected  <= false;
                            stop_request <= stop_request + 1;
                            for i in ext_csd'range loop
                                ext_csd(i) <= ext_csd_reset(i);
                            end loop;

                        when 1 =>
                            if state = idle_state or state = ready_state then
                                if cmd1s < g_cmd1_busy then
                                    cmd1s := cmd1s + 1;
                                    send("00111111" & '0' & model_ocr(30 downto 0) & "11111111");
                                else
                                    state := ready_state;
                                    send("00111111" & model_ocr & "11111111");
                                end if;
                            else
                                refuse;
                            end if;

                        when 2 =>
                            if state = ready_state then
                                state := ident_state;
                                send_r2(model_cid);
                            else
                                refuse;
                            end if;

                        when 3 =>
                            if state = ident_state then
                                rca := to_integer(unsigned(argument(31 downto 16)));
                                send_r1(index);
                                state := stby_state;
                            else
                                refuse;
                            end if;

                        when 9 =>
                            if state = stby_state and to_integer(unsigned(argument(31 downto 16))) = rca then
                                send_r2(model_csd);
                            else
                                refuse;
                            end if;

                        when 7 =>
                            if to_integer(unsigned(argument(31 downto 16))) /= rca then
                                if state = tran_state then
                                    state := stby_state;
                                    is_selected <= false;
                                end if;
                            elsif state = stby_state then
                                send_r1(index);
                                state := tran_state;
                                is_selected <= true;
                            else
                                refuse;
                            end if;

                        when 13 =>
                            if (state = stby_state or state = tran_state)
                               and to_integer(unsigned(argument(31 downto 16))) = rca then
                                send_r1(index);
                            else
                                refuse;
                            end if;

                        when 12 =>
                            if state = tran_state then
                                stop_request <= stop_request + 1;
                                start_busy(g_stop_busy);
                                send_r1(index);
                                wait_busy;
                            else
                                refuse;
                            end if;

                        when 6 | 8 | 16 | 17 | 18 | 21 | 23 | 24 | 25 =>
                            if state /= tran_state or read_active or write_active
                               or (index = 21 and timing /= 2) then
                                refuse;
                            else
                                case index is
                                    when 6 =>
                                        -- SWITCH: a byte of EXT_CSD written (access 3); it counts when the busy ends
                                        switch_pending := argument(25 downto 24) = "11";
                                        switch_index   := to_integer(unsigned(argument(23 downto 16)));
                                        switch_value   := to_integer(unsigned(argument(15 downto 8)));
                                        start_busy(g_switch_busy);
                                        send_r1(index);
                                        wait_busy;
                                        if switch_pending then
                                            ext_csd(switch_index) <= switch_value;
                                            if switch_index = 185 then
                                                timing <= switch_value mod 16;
                                            elsif switch_index = 183 then
                                                case switch_value mod 16 is
                                                    when 1 | 5  => lines <= 4;
                                                    when 2 | 6  => lines <= 8;
                                                    when others => lines <= 1;
                                                end case;
                                                ddr      <= switch_value mod 16 >= 5;
                                                enhanced <= switch_value >= 128;
                                            end if;
                                        end if;
                                    when 8 =>
                                        start_read(ext_csd_kind, 0, 1);
                                        send_r1(index);
                                    when 16 =>
                                        if to_integer(unsigned(argument)) /= 512 then
                                            refuse;
                                        else
                                            send_r1(index);
                                        end if;
                                    when 23 =>
                                        set_count := to_integer(unsigned(argument(15 downto 0)));
                                        send_r1(index);
                                    when 17 =>
                                        start_read(memory_blocks_kind, to_integer(unsigned(argument(30 downto 0))), 1);
                                        send_r1(index);
                                    when 18 =>
                                        start_read(memory_blocks_kind, to_integer(unsigned(argument(30 downto 0))),
                                                   set_count);
                                        set_count := 0;
                                        send_r1(index);
                                    when 21 =>
                                        start_read(tuning_kind, 0, 1);
                                        send_r1(index);
                                    when others =>   -- 24, 25
                                        data_sector <= to_integer(unsigned(argument(30 downto 0)));
                                        if index = 24 then
                                            data_blocks <= 1;
                                        else
                                            data_blocks <= set_count;
                                            set_count := 0;
                                        end if;
                                        send_r1(index);
                                        write_request <= write_request + 1;
                                end case;
                            end if;

                        when others =>
                            refuse;
                    end case;
                end if;
            end if;
        end loop;
    end process;

    ------------------------------------------------------------------------
    -- an answer's busy on DAT0: from two clocks after the command, without the strobe
    busy_p : process
        procedure put0(v : std_logic) is
        begin
            launch_edge(clk, timing);
            if timing >= 2 then
                dat(0) <= transport 'X' after out_delay, v after out_delay + g_hs200_invalid;
            else
                dat(0) <= transport v after out_delay;
            end if;
        end procedure;
    begin
        dat(0) <= 'Z';
        loop
            wait on busy_request;
            wait until rising_edge(clk);
            wait until rising_edge(clk);
            if busy_clocks > 0 then
                put0('0');
                for i in 1 to busy_clocks loop
                    wait until rising_edge(clk);
                end loop;
                put0('1');
                busy_done <= busy_request;      -- the card hears commands again as DAT0 rises
                put0('Z');
            end if;
            busy_done <= busy_request;
        end loop;
    end process;

    ------------------------------------------------------------------------
    -- blocks to the host
    read_p : process
        variable stops   : natural;
        variable sector  : natural;
        variable left    : natural;
        variable forever : boolean;
        variable length  : natural;
        variable byte, second : std_logic_vector(7 downto 0);
        variable crcs, crcs_late : crc16_array;
        variable stopped : boolean;
        variable n       : natural;

        impure function is_stopped return boolean is
        begin
            return stop_request /= stops;
        end function;

        impure function data_byte(n : natural) return std_logic_vector is
        begin
            case read_kind is
                when memory_blocks_kind => return std_logic_vector(to_unsigned(emmc_memory.read(sector * 512 + n), 8));
                when ext_csd_kind       => return std_logic_vector(to_unsigned(ext_csd(n), 8));
                when tuning_kind        => return std_logic_vector(to_unsigned(tuning_byte(lines, n), 8));
            end case;
        end function;

        -- the lines' next values, on the clock's next launching edge
        procedure put(v : std_logic_vector(7 downto 0)) is
        begin
            launch_edge(clk, timing);
            for i in 0 to lines - 1 loop
                if timing >= 2 then
                    dat(i) <= transport 'X' after out_delay, v(i) after out_delay + g_hs200_invalid;
                else
                    dat(i) <= transport v(i) after out_delay;
                end if;
            end loop;
        end procedure;

        procedure put_data(v : std_logic_vector(7 downto 0)) is
        begin
            put(v);
            for i in 0 to 7 loop
                crcs(i) := crc16_next(crcs(i), v(i));
            end loop;
        end procedure;

        -- a clock of HS400: the strobe, and the lines with its two edges
        procedure put_strobed(first, second : std_logic_vector(7 downto 0)) is
        begin
            wait until rising_edge(clk);
            ds_read <= transport '1' after g_hs400_delay;
            dat     <= transport "XXXXXXXX" after g_hs400_delay - g_hs400_skew, first after g_hs400_delay + g_hs400_skew;
            wait until falling_edge(clk);
            ds_read <= transport '0' after g_hs400_delay;
            dat     <= transport "XXXXXXXX" after g_hs400_delay - g_hs400_skew, second after g_hs400_delay + g_hs400_skew;
        end procedure;
    begin
        dat <= (others => 'Z');
        loop
            wait on read_request;
            read_active <= true;
            stops   := stop_request;
            sector  := data_sector;
            left    := data_blocks;
            forever := data_blocks = 0;
            for i in 1 to g_nac - 1 loop
                wait until rising_edge(clk);
            end loop;
            blocks : loop
                exit when is_stopped;
                if read_kind = tuning_kind then
                    length := 16 * lines;
                else
                    length := 512;
                end if;
                crcs      := (others => crc16_init);
                crcs_late := (others => crc16_init);
                stopped   := false;
                if strobed then
                    put_strobed(x"00", x"00");
                    n := 0;
                    while n < length loop
                        byte   := data_byte(n);
                        second := data_byte(n + 1);
                        put_strobed(byte, second);
                        for i in 0 to 7 loop
                            crcs(i)      := crc16_next(crcs(i), byte(i));
                            crcs_late(i) := crc16_next(crcs_late(i), second(i));
                        end loop;
                        n := n + 2;
                        if is_stopped then
                            stopped := true;
                            exit;
                        end if;
                    end loop;
                    if not stopped then
                        if control.wrong_data_crc then
                            crcs_late(0)(7) := not crcs_late(0)(7);
                        end if;
                        for b in 15 downto 0 loop
                            for i in 0 to 7 loop
                                byte(i)   := crcs(i)(b);
                                second(i) := crcs_late(i)(b);
                            end loop;
                            put_strobed(byte, second);
                        end loop;
                        put_strobed(x"FF", x"FF");
                        blocks_read <= blocks_read + 1;
                    end if;
                    wait until rising_edge(clk);
                    dat <= transport "ZZZZZZZZ" after g_hs400_delay + g_hs400_skew;
                else
                    put(x"00");
                    for n in 0 to length - 1 loop
                        byte := data_byte(n);
                        case lines is
                            when 8 =>
                                put_data(byte);
                            when 4 =>
                                put_data("0000" & byte(7 downto 4));
                                put_data("0000" & byte(3 downto 0));
                            when others =>
                                for b in 7 downto 0 loop
                                    put_data("0000000" & byte(b));
                                end loop;
                        end case;
                        if is_stopped then
                            stopped := true;
                            exit;
                        end if;
                    end loop;
                    if not stopped then
                        if control.wrong_data_crc then
                            crcs(0)(7) := not crcs(0)(7);
                        end if;
                        for b in 15 downto 0 loop
                            for i in 0 to 7 loop
                                byte(i) := crcs(i)(b);
                            end loop;
                            put(byte);
                        end loop;
                        put(x"FF");
                        blocks_read <= blocks_read + 1;
                    end if;
                    -- the lines let go a clock after the end bit, or at once when stopped
                    launch_edge(clk, timing);
                    if timing >= 2 then
                        dat <= transport "XXXXXXXX" after out_delay, "ZZZZZZZZ" after out_delay + g_hs200_invalid;
                    else
                        dat <= transport "ZZZZZZZZ" after out_delay;
                    end if;
                end if;
                exit when stopped;
                sector := sector + 1;
                if not forever then
                    left := left - 1;
                    exit when left = 0;
                end if;
                for i in 1 to g_block_gap - 2 loop
                    wait until rising_edge(clk);
                end loop;
            end loop;
            read_active <= false;
        end loop;
    end process;

    ------------------------------------------------------------------------
    -- blocks from the host, their CRC status and the busy after it
    write_p : process
        variable stops   : natural;
        variable sector  : natural;
        variable left    : natural;
        variable forever : boolean;
        type block_bytes is array (0 to 511) of natural range 0 to 255;
        variable bytes   : block_bytes;
        variable byte    : std_logic_vector(7 downto 0);
        variable crcs, crcs_late : crc16_array;
        variable v       : std_logic_vector(7 downto 0);
        variable good    : boolean;
        variable token   : std_logic_vector(2 downto 0);
        variable started : boolean;

        -- the lines at the clock's next rising edge (or, late, its falling one)
        procedure take(v : out std_logic_vector(7 downto 0); late : boolean := false) is
            variable setup : time := g_setup;
        begin
            if late then
                wait until falling_edge(clk);
            else
                wait until rising_edge(clk);
            end if;
            v := to_x01(dat);
            if ddr then
                setup := g_ddr_setup;
            end if;
            if dat'last_event < setup then
                dat_timing_errors <= dat_timing_errors + 1;
            end if;
        end procedure;

        procedure take_data(v : out std_logic_vector(7 downto 0); late : boolean := false) is
            variable t : std_logic_vector(7 downto 0);
        begin
            take(t, late);
            for i in 0 to 7 loop
                if late then
                    crcs_late(i) := crc16_next(crcs_late(i), t(i));
                else
                    crcs(i) := crc16_next(crcs(i), t(i));
                end if;
            end loop;
            v := t;
        end procedure;

        -- DAT0's next value: with the strobe (the CRC status in HS400) or without
        procedure put0(v : std_logic; with_strobe : boolean := false) is
        begin
            if with_strobe then
                wait until rising_edge(clk);
                ds_write <= transport '1' after g_hs400_delay;
                dat(0)   <= transport 'X' after g_hs400_delay - g_hs400_skew, v after g_hs400_delay + g_hs400_skew;
                wait until falling_edge(clk);
                ds_write <= transport '0' after g_hs400_delay;
            else
                launch_edge(clk, timing);
                if timing >= 2 then
                    dat(0) <= transport 'X' after out_delay, v after out_delay + g_hs200_invalid;
                else
                    dat(0) <= transport v after out_delay;
                end if;
            end if;
        end procedure;
    begin
        dat <= (others => 'Z');
        loop
            wait on write_request;
            write_active <= true;
            stops   := stop_request;
            sector  := data_sector;
            left    := data_blocks;
            forever := data_blocks = 0;
            blocks : loop
                -- the start bit
                started := false;
                while not started loop
                    wait until rising_edge(clk) or stop_request /= stops;
                    exit blocks when stop_request /= stops;
                    started := to_x01(dat(0)) = '0';
                end loop;
                dat_receiving <= true;
                crcs      := (others => crc16_init);
                crcs_late := (others => crc16_init);
                if ddr then
                    take(v, true);                         -- the start bit's second half
                    for n in 0 to 255 loop
                        take_data(byte);
                        bytes(2 * n) := to_integer(unsigned(byte));
                        take_data(byte, true);
                        bytes(2 * n + 1) := to_integer(unsigned(byte));
                    end loop;
                    for b in 15 downto 0 loop
                        take_data(v);
                        take_data(v, true);
                    end loop;
                else
                    for n in 0 to 511 loop
                        case lines is
                            when 8 =>
                                take_data(byte);
                            when 4 =>
                                take_data(v);
                                byte(7 downto 4) := v(3 downto 0);
                                take_data(v);
                                byte(3 downto 0) := v(3 downto 0);
                            when others =>
                                for b in 7 downto 0 loop
                                    take_data(v);
                                    byte(b) := v(0);
                                end loop;
                        end case;
                        bytes(n) := to_integer(unsigned(byte));
                    end loop;
                    for b in 15 downto 0 loop
                        take_data(v);
                    end loop;
                end if;
                good := true;
                for i in 0 to lines - 1 loop
                    if crcs(i) /= crc16_init or (ddr and crcs_late(i) /= crc16_init) then
                        good := false;
                    end if;
                end loop;
                take(v);                                   -- the end bit
                if ddr then
                    wait for g_ddr_hold;
                else
                    wait for g_hold;
                end if;
                dat_receiving <= false;

                if good then
                    for n in 0 to 511 loop
                        emmc_memory.write(sector * 512 + n, bytes(n));
                    end loop;
                    blocks_written <= blocks_written + 1;
                    token := "010";
                else
                    data_crc_errors <= data_crc_errors + 1;
                    report "emmc_model: a block with a wrong CRC, first bytes " & integer'image(bytes(0)) & " " &
                           integer'image(bytes(1)) & " " & integer'image(bytes(2)) & " " & integer'image(bytes(3));
                    token := "101";
                end if;
                if control.force_crc_status then
                    token := control.crc_status;
                end if;
                -- the CRC status two clocks after the end bit, then busy
                if not control.no_crc_status then
                    wait until rising_edge(clk);
                    put0('0', strobed);
                    for i in 2 downto 0 loop
                        put0(token(i), strobed);
                    end loop;
                    put0('1', strobed);
                    if good and g_write_busy > 0 then
                        put0('0');
                        for i in 1 to g_write_busy - 1 loop
                            wait until rising_edge(clk);
                        end loop;
                        put0('1');
                    end if;
                    put0('Z');
                end if;
                sector := sector + 1;
                if not forever then
                    left := left - 1;
                    exit when left = 0;
                end if;
            end loop;
            dat_receiving <= false;
            write_active  <= false;
        end loop;
    end process;

    ------------------------------------------------------------------------
    -- the host's bits must stay for the hold time after each edge that reads them
    process(clk)
    begin
        if rising_edge(clk) then
            last_rise <= now;
        elsif falling_edge(clk) then
            last_fall <= now;
        end if;
    end process;

    hold_check : process(cmd, dat)
        variable violated : boolean;
    begin
        violated := false;
        if cmd'event and cmd_receiving and now - last_rise < g_hold and now > last_rise then
            violated := true;
        end if;
        if dat'event and dat_receiving then
            if ddr then
                if (now - last_rise < g_ddr_hold and now > last_rise)
                   or (now - last_fall < g_ddr_hold and now > last_fall) then
                    violated := true;
                end if;
            elsif now - last_rise < g_hold and now > last_rise then
                violated := true;
            end if;
        end if;
        if violated then
            hold_errors <= hold_errors + 1;
        end if;
    end process;

end architecture behavioural;
