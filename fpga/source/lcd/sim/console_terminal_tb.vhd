library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library vunit_lib;
    context vunit_lib.vunit_context;

-- console_terminal fed bytes on a UART line (8N1, a bit 20 clocks here), its writes kept in a
-- model of the text: the characters where the cursor puts them, CR and LF, a line wrapped at the
-- row's end, backspace, ANSI sequences skipped, scrolling (top on a row, the new last line
-- cleared), a byte with a broken stop bit dropped, restart clearing everything.
entity console_terminal_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of console_terminal_tb is

    constant cols : natural := 8;
    constant rows : natural := 4;
    constant bit_clocks : natural := 20;

    signal clock   : std_logic := '0';
    signal rx      : std_logic := '1';
    signal restart : boolean := false;
    signal write_enable : boolean;
    signal write_address : natural range 0 to cols * rows - 1;
    signal write_data : std_logic_vector(7 downto 0);
    signal top     : natural range 0 to rows - 1;
    signal changed : boolean;

    type text_array is array (0 to cols * rows - 1) of character;
    signal text : text_array := (others => '?');

begin

    clock <= not clock after 4 ns;

    dut : entity work.console_terminal
    generic map(g_clocks_a_bit => bit_clocks, g_cols => cols, g_rows => rows)
    port map(clock, rx, restart, write_enable, write_address, write_data, top, changed);

    -- the text as the display's RAM would keep it
    keep : process(clock)
    begin
        if rising_edge(clock) and write_enable then
            text(write_address) <= character'val(to_integer(unsigned(write_data)));
        end if;
    end process;

    main : process
        procedure send(b : natural; stop : std_logic := '1') is
            variable v : std_logic_vector(7 downto 0) := std_logic_vector(to_unsigned(b, 8));
        begin
            rx <= '0';
            for n in 1 to bit_clocks loop wait until rising_edge(clock); end loop;
            for i in 0 to 7 loop
                rx <= v(i);
                for n in 1 to bit_clocks loop wait until rising_edge(clock); end loop;
            end loop;
            rx <= stop;
            for n in 1 to bit_clocks loop wait until rising_edge(clock); end loop;
            rx <= '1';
            for n in 1 to 2 * bit_clocks loop wait until rising_edge(clock); end loop;
        end procedure;

        procedure send(s : string) is
        begin
            for i in s'range loop
                send(character'pos(s(i)));
            end loop;
        end procedure;

        constant cr : natural := 13;
        constant lf : natural := 10;

        -- the screen's row r as a string
        impure function screen(r : natural) return string is
            variable s : string(1 to cols);
            variable phys : natural := (top + r) mod rows;
        begin
            for c in 0 to cols - 1 loop
                s(c + 1) := text(phys * cols + c);
            end loop;
            return s;
        end function;
    begin
        test_runner_setup(runner, runner_cfg);
        -- the clearing at power up
        wait for 2 us;

        while test_suite loop
            if run("writes_lines_wraps_and_scrolls") then
                check(screen(0) = "        ", "cleared at power up");
                send("ab"); send(cr); send(lf);
                send("cd"); send(8); send("X"); send(cr); send(lf);
                check(screen(0) = "ab      ", "the first line: " & screen(0));
                check(screen(1) = "cX      ", "a backspace overwritten: " & screen(1));
                check_equal(top, 0, "no scroll yet");
                -- a line longer than a row wraps
                send("0123456789");
                check(screen(2) = "01234567", "a full row: " & screen(2));
                check(screen(3) = "89      ", "the wrapped rest: " & screen(3));
                check_equal(top, 0, "four lines: no scroll yet");
                -- a fifth line: scrolled, the first line gone, the new last cleared
                send(cr); send(lf); send("e");
                check_equal(top, 1, "scrolled a row");
                check(screen(0) = "cX      ", "the old second line first: " & screen(0));
                check(screen(3) = "e       ", "the new last line: " & screen(3));
                send(cr); send(lf); send("f"); send(cr); send(lf); send("g");
                check_equal(top, 3, "scrolled three rows");
                check(screen(1) = "e       ", "e: " & screen(1));
                check(screen(2) = "f       ", "f: " & screen(2));
                check(screen(3) = "g       ", "g: " & screen(3));

            elsif run("skips_escape_sequences_and_bad_bytes") then
                -- ESC [ 1 ; 3 2 m (a colour), then text; a broken stop bit dropped
                send(16#1B#); send("[1;32m"); send("ok"); send(16#1B#); send("[0m");
                send(character'pos('!'), stop => '0');
                send("?");
                check(screen(0) = "ok?     ", "the sequence skipped, the bad byte dropped: " & screen(0));

            elsif run("restart_clears_everything") then
                send("abc"); send(cr); send(lf); send("def");
                wait until rising_edge(clock);
                restart <= true;
                wait until rising_edge(clock);
                restart <= false;
                wait for 1 us;
                for r in 0 to rows - 1 loop
                    check(screen(r) = "        ", "cleared: " & screen(r));
                end loop;
                send("x");
                check(screen(0) = "x       ", "from the start again: " & screen(0));
                check_equal(top, 0, "top at the start");
            end if;
        end loop;

        test_runner_cleanup(runner);
        wait;
    end process;

    test_runner_watchdog(runner, 10 ms);

end vunit_simulation;
