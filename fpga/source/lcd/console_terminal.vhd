library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- The SoC's console on the face panel while it starts: a UART receiver on the console's transmit
-- line (8N1, g_clocks_a_bit clocks a bit: 1085 at 125 MHz for 115200 baud) and a terminal of
-- g_cols x g_rows characters whose text lcd_display keeps and draws.
--
-- The receiver: the line through two flip-flops; a start bit's falling edge, its middle checked
-- low, then each data bit's middle, least significant first, and the stop bit's (high, else the
-- byte is dropped).
--
-- The terminal: a printable byte (0x20..0x7E) at the cursor, which moves on and wraps to the next
-- line at the end of a row; CR to the row's start; LF to the next line's start (the kernel, U-Boot
-- and OpenSBI send CR LF); backspace a column back; a tab a space; ESC and what follows it skipped
-- (ANSI sequences: ESC [ up to a byte 0x40..0x7E, else ESC and one byte); other bytes ignored. A
-- new line past the last row scrolls: top, the text's row shown first, moves on a row and that row
-- (the new last line) is cleared, a space a clock. The text's rows are physical, top the first
-- shown: the screen's row r is the text's (top + r) mod g_rows, at ((top + r) mod g_rows) * g_cols.
-- restart clears the whole text and puts the cursor and top at the start; a byte coming while the
-- text is cleared waits (one byte: the clearing takes g_cols x g_rows clocks, a byte 10 bits).
--
--   in   rx            - the console's transmit line (idle high)
--   in   restart       - a clock's pulse: everything cleared
--   out  write_enable, write_address, write_data - a character into the text
--   out  top           - the text's row shown first
--   out  changed       - a clock's pulse when the text or top changed (a redraw due)
entity console_terminal is
    generic(
        g_clocks_a_bit : positive := 1085;
        g_cols         : positive := 48;
        g_rows         : positive := 20
    );
    port(
        clock         : in std_logic;
        rx            : in std_logic;
        restart       : in boolean;
        write_enable  : out boolean;
        write_address : out natural range 0 to g_cols * g_rows - 1;
        write_data    : out std_logic_vector(7 downto 0);
        top           : out natural range 0 to g_rows - 1;
        changed       : out boolean
    );
end entity console_terminal;

architecture rtl of console_terminal is

    -- the receiver
    signal rx_sync     : std_logic_vector(1 downto 0) := "11";
    signal rx_previous : std_logic := '1';
    type rx_state_type is (rx_idle, rx_start, rx_data, rx_stop);
    signal rx_state    : rx_state_type := rx_idle;
    signal rx_count    : natural range 0 to g_clocks_a_bit := 0;
    signal rx_bits     : natural range 0 to 8 := 0;
    signal rx_shift    : std_logic_vector(7 downto 0) := (others => '0');
    signal byte_ready  : boolean := false;     -- a byte waiting for the terminal
    signal byte        : std_logic_vector(7 downto 0) := (others => '0');

    -- the terminal
    type escape_type is (e_none, e_escape, e_sequence);
    signal escape      : escape_type := e_none;
    signal col         : natural range 0 to g_cols - 1 := 0;
    signal phys_row    : natural range 0 to g_rows - 1 := 0;   -- the cursor's row in the text
    signal screen_row  : natural range 0 to g_rows - 1 := 0;   -- and on the screen
    signal top_r       : natural range 0 to g_rows - 1 := 0;
    -- clearing: from clear_at, clear_left characters
    signal clear_at    : natural range 0 to g_cols * g_rows - 1 := 0;
    signal clear_left  : natural range 0 to g_cols * g_rows := g_cols * g_rows;   -- all at power up

    function next_row(r : natural) return natural is
    begin
        if r < g_rows - 1 then
            return r + 1;
        end if;
        return 0;
    end function;

begin

    top <= top_r;

    process(clock)
        variable code : natural range 0 to 255;
        variable new_line : boolean;
        variable new_phys : natural range 0 to g_rows - 1;
    begin
        if rising_edge(clock) then
            write_enable <= false;
            changed      <= false;

            ------------------------------------------------------------
            -- the receiver
            rx_sync     <= rx_sync(0) & rx;
            rx_previous <= rx_sync(1);
            case rx_state is
                when rx_idle =>
                    if rx_previous = '1' and rx_sync(1) = '0' then
                        rx_count <= 0;
                        rx_state <= rx_start;
                    end if;
                when rx_start =>
                    -- the start bit's middle: still low, else a glitch
                    if rx_count < g_clocks_a_bit / 2 then
                        rx_count <= rx_count + 1;
                    elsif rx_sync(1) = '0' then
                        rx_count <= 0;
                        rx_bits  <= 0;
                        rx_state <= rx_data;
                    else
                        rx_state <= rx_idle;
                    end if;
                when rx_data =>
                    if rx_count < g_clocks_a_bit - 1 then
                        rx_count <= rx_count + 1;
                    else
                        rx_count <= 0;
                        rx_shift <= rx_sync(1) & rx_shift(7 downto 1);
                        if rx_bits < 7 then
                            rx_bits <= rx_bits + 1;
                        else
                            rx_state <= rx_stop;
                        end if;
                    end if;
                when rx_stop =>
                    if rx_count < g_clocks_a_bit - 1 then
                        rx_count <= rx_count + 1;
                    else
                        if rx_sync(1) = '1' then
                            byte       <= rx_shift;
                            byte_ready <= true;
                        end if;
                        rx_state <= rx_idle;
                    end if;
            end case;

            ------------------------------------------------------------
            -- the terminal: clearing first, then a byte
            if clear_left > 0 then
                write_enable  <= true;
                write_address <= clear_at;
                write_data    <= x"20";
                changed       <= true;
                clear_left    <= clear_left - 1;
                if clear_at < g_cols * g_rows - 1 then
                    clear_at <= clear_at + 1;
                else
                    clear_at <= 0;
                end if;
            elsif byte_ready then
                byte_ready <= false;
                code := to_integer(unsigned(byte));
                new_line := false;
                case escape is
                    when e_escape =>
                        if code = 16#5B# then        -- '['
                            escape <= e_sequence;
                        else
                            escape <= e_none;
                        end if;
                    when e_sequence =>
                        if code >= 16#40# and code <= 16#7E# then
                            escape <= e_none;
                        end if;
                    when e_none =>
                        if code = 16#1B# then
                            escape <= e_escape;
                        elsif code = 16#0D# then
                            col <= 0;
                        elsif code = 16#0A# then
                            new_line := true;
                        elsif code = 16#08# then
                            if col > 0 then
                                col <= col - 1;
                            end if;
                        elsif (code >= 16#20# and code <= 16#7E#) or code = 16#09# then
                            write_enable  <= true;
                            write_address <= phys_row * g_cols + col;
                            if code = 16#09# then
                                write_data <= x"20";
                            else
                                write_data <= byte;
                            end if;
                            changed <= true;
                            if col < g_cols - 1 then
                                col <= col + 1;
                            else
                                new_line := true;
                            end if;
                        end if;
                end case;
                if new_line then
                    col      <= 0;
                    new_phys := next_row(phys_row);
                    phys_row <= new_phys;
                    if screen_row < g_rows - 1 then
                        screen_row <= screen_row + 1;
                    else
                        -- scrolled: the old top row is the new last line, cleared
                        top_r      <= next_row(top_r);
                        clear_at   <= new_phys * g_cols;
                        clear_left <= g_cols;
                        changed    <= true;
                    end if;
                end if;
            end if;

            if restart then
                col        <= 0;
                phys_row   <= 0;
                screen_row <= 0;
                top_r      <= 0;
                escape     <= e_none;
                byte_ready <= false;
                clear_at   <= 0;
                clear_left <= g_cols * g_rows;
            end if;
        end if;
    end process;

end architecture rtl;
