library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;
    use work.async_fifo_pkg.all;

-- axi_master_pkg's memory accesses from a user's clock to the memory port's and back: the same two records on
-- both sides. A request's address, data and length are held here, and a toggle tells the other side of it; the
-- response comes back the same way. Each side waits for the other, so the two clocks can be anything.
--
-- A block's beats go through a FIFO each way, each deep enough for a whole block, so neither side ever waits
-- for room: a write's beats are asked from the user one a clock as soon as the request is taken, and the
-- request goes on to the memory port's side only when all of them are in the FIFO (the burst then goes out at
-- the port's pace, without holding the interconnect for the user); a read's beats go into their FIFO as the
-- master passes them on and out to the user one a clock. A block is done on the user's side when the memory's
-- answer has come back and the user has had every beat the master passed on.
entity memory_access_cdc is
    port(
        user_clock      : in std_logic;
        user_request    : in memory_request_record;
        user_response   : out memory_response_record;

        memory_clock    : in std_logic;
        memory_request  : out memory_request_record;
        memory_response : in memory_response_record
    );
end entity memory_access_cdc;

architecture rtl of memory_access_cdc is

    constant fifo_address_bits : positive := 8;   -- 256 beats, max_block_beats
    constant beat_bits         : positive := 8*axi_data_bytes;

    type kinds is (word_write, word_read, block_write, block_read);

    -- the user's side
    signal held_address, held_data : std_logic_vector(31 downto 0) := (others => '0');
    signal held_kind     : kinds := word_write;
    signal held_beats    : block_beats_range := 0;
    signal pending       : boolean := false;
    signal answered      : boolean := false;   -- the memory's answer has come, a read's beats may still be due
    signal request_toggle : std_logic := '0';
    signal response_sync : std_logic_vector(2 downto 0) := "000";
    signal response      : memory_response_record := init_memory_response;
    signal wants_left    : block_beats_range := 0;
    signal delivered     : block_beats_range := 0;

    -- the memory port's side
    signal request_sync  : std_logic_vector(2 downto 0) := "000";
    signal to_memory     : memory_request_record := init_memory_request;
    signal waiting_for_beats : boolean := false;
    signal result_data   : std_logic_vector(31 downto 0) := (others => '0');
    signal result_failed : boolean := false;
    signal result_beats  : block_beats_range := 0;   -- a read's beats into the FIFO
    signal pushed        : block_beats_range := 0;
    signal response_toggle : std_logic := '0';

    -- the block's beats: the user's to the memory port's side, and back
    signal write_fifo_in   : fifo_write_in_record(data(beat_bits-1 downto 0));
    signal write_fifo_full : fifo_write_out_record;
    signal write_fifo_read : fifo_read_in_record;
    signal write_fifo_out  : fifo_read_out_record(data(beat_bits-1 downto 0));
    signal read_fifo_in    : fifo_write_in_record(data(beat_bits-1 downto 0));
    signal read_fifo_full  : fifo_write_out_record;
    signal read_fifo_read  : fifo_read_in_record;
    signal read_fifo_out   : fifo_read_out_record(data(beat_bits-1 downto 0));

    attribute async_reg : boolean;
    attribute async_reg of response_sync : signal is true;
    attribute async_reg of request_sync  : signal is true;

begin

    u_write_fifo : entity work.async_fifo
    generic map(g_width => beat_bits, g_address_bits => fifo_address_bits)
    port map(write_clock => user_clock, write_in => write_fifo_in, write_out => write_fifo_full,
             read_clock => memory_clock, read_in => write_fifo_read, read_out => write_fifo_out);

    u_read_fifo : entity work.async_fifo
    generic map(g_width => beat_bits, g_address_bits => fifo_address_bits)
    port map(write_clock => memory_clock, write_in => read_fifo_in, write_out => read_fifo_full,
             read_clock => user_clock, read_in => read_fifo_read, read_out => read_fifo_out);

    ------------------------------------------------------------------------ the user's side
    -- the user's beats answer the wants; a read's beats leave the FIFO as soon as they are in it, and reach the
    -- user from the FIFO's own output register the clock after
    write_fifo_in  <= (write => user_request.block_data_written, data => user_request.block_data);
    read_fifo_read <= (read => not read_fifo_out.is_empty);

    user_response <= (busy => response.busy, write_done => response.write_done, read_ready => response.read_ready,
                      block_done => response.block_done, failed => response.failed, data => response.data,
                      block_data_wanted => response.block_data_wanted,
                      block_data_ready => response.block_data_ready, block_data => read_fifo_out.data);

    user_side : process(user_clock)
        variable now_delivered : block_beats_range;
        variable now_answered  : boolean;
    begin
        if rising_edge(user_clock) then
            response_sync <= response_sync(1 downto 0) & response_toggle;
            response.write_done        <= false;
            response.read_ready        <= false;
            response.block_done        <= false;
            response.block_data_wanted <= false;
            response.block_data_ready  <= not read_fifo_out.is_empty;

            now_delivered := delivered;
            if not read_fifo_out.is_empty then
                now_delivered := delivered + 1;
            end if;
            delivered <= now_delivered;

            if wants_left > 0 then
                response.block_data_wanted <= true;
                wants_left <= wants_left - 1;
            end if;

            if not pending then
                if user_request.write_requested or user_request.read_requested
                    or user_request.block_write_requested or user_request.block_read_requested
                then
                    held_address <= user_request.address;
                    held_data    <= user_request.data;
                    held_beats   <= user_request.beats;
                    if user_request.block_write_requested then
                        held_kind  <= block_write;
                        wants_left <= user_request.beats;
                    elsif user_request.block_read_requested then
                        held_kind <= block_read;
                    elsif user_request.write_requested then
                        held_kind <= word_write;
                    else
                        held_kind <= word_read;
                    end if;
                    delivered      <= 0;
                    answered       <= false;
                    request_toggle <= not request_toggle;
                    pending        <= true;
                    response.busy  <= true;
                end if;
            else
                now_answered := answered;
                if response_sync(2) /= response_sync(1) then
                    -- the result has been steady since before the toggle
                    now_answered    := true;
                    response.data   <= result_data;
                    response.failed <= result_failed;
                end if;
                answered <= now_answered;
                if now_answered and (held_kind /= block_read or now_delivered = result_beats) then
                    response.write_done <= held_kind = word_write;
                    response.read_ready <= held_kind = word_read;
                    response.block_done <= held_kind = block_write or held_kind = block_read;
                    response.busy       <= false;
                    pending             <= false;
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------------ the memory port's side
    -- the master's wants take beats out of the FIFO, which has them the clock after; the master's read beats go
    -- straight into the other one
    write_fifo_read <= (read => memory_response.block_data_wanted);
    read_fifo_in    <= (write => memory_response.block_data_ready, data => memory_response.block_data);

    memory_request <= (write_requested => to_memory.write_requested, read_requested => to_memory.read_requested,
                       block_write_requested => to_memory.block_write_requested,
                       block_read_requested => to_memory.block_read_requested, address => to_memory.address,
                       data => to_memory.data, beats => to_memory.beats,
                       block_data_written => to_memory.block_data_written, block_data => write_fifo_out.data);

    memory_side : process(memory_clock)
        variable now_pushed : block_beats_range;
    begin
        if rising_edge(memory_clock) then
            request_sync <= request_sync(1 downto 0) & request_toggle;
            to_memory.write_requested       <= false;
            to_memory.read_requested        <= false;
            to_memory.block_write_requested <= false;
            to_memory.block_read_requested  <= false;
            to_memory.block_data_written    <= memory_response.block_data_wanted;

            if request_sync(2) /= request_sync(1) then
                -- the held request has been steady since before the toggle
                to_memory.address <= held_address;
                to_memory.data    <= held_data;
                to_memory.beats   <= held_beats;
                CASE held_kind is
                    WHEN word_write  => to_memory.write_requested      <= true;
                    WHEN word_read   => to_memory.read_requested       <= true;
                    WHEN block_read  => to_memory.block_read_requested <= true;
                    WHEN block_write => waiting_for_beats              <= true;
                end CASE;
            end if;

            -- a write's burst once all its beats are here (the FIFO's count may lag, never lead)
            if waiting_for_beats and write_fifo_out.count >= to_memory.beats then
                waiting_for_beats <= false;
                to_memory.block_write_requested <= true;
            end if;

            -- a read's beats into the FIFO, counted from the request on (none come before it is passed on)
            now_pushed := pushed;
            if request_sync(2) /= request_sync(1) then
                now_pushed := 0;
            end if;
            if memory_response.block_data_ready then
                now_pushed := now_pushed + 1;
            end if;
            pushed <= now_pushed;

            if memory_response.write_done or memory_response.read_ready or memory_response.block_done then
                result_data     <= memory_response.data;
                result_failed   <= memory_response.failed;
                result_beats    <= now_pushed;
                response_toggle <= not response_toggle;
            end if;
        end if;
    end process;

end architecture rtl;
