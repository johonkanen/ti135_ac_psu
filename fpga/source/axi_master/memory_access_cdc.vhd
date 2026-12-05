library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;

-- axi_master_pkg's memory accesses from a user's clock to the memory port's and back: the same two records on
-- both sides. A request's address and data are held here, and a toggle tells the other side of it; the response
-- comes back the same way. Each side waits for the other, so the two clocks can be anything.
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

    -- the user's side
    signal held_address, held_data : std_logic_vector(31 downto 0) := (others => '0');
    signal held_write    : boolean := false;
    signal pending       : boolean := false;
    signal request_toggle : std_logic := '0';
    signal response_sync : std_logic_vector(2 downto 0) := "000";
    signal response      : memory_response_record := init_memory_response;

    -- the memory port's side
    signal request_sync  : std_logic_vector(2 downto 0) := "000";
    signal to_memory     : memory_request_record := init_memory_request;
    signal result_data   : std_logic_vector(31 downto 0) := (others => '0');
    signal result_failed : boolean := false;
    signal response_toggle : std_logic := '0';

    attribute async_reg : boolean;
    attribute async_reg of response_sync : signal is true;
    attribute async_reg of request_sync  : signal is true;

begin

    user_response  <= response;
    memory_request <= to_memory;

    user_side : process(user_clock)
    begin
        if rising_edge(user_clock) then
            response_sync       <= response_sync(1 downto 0) & response_toggle;
            response.write_done <= false;
            response.read_ready <= false;

            if not pending then
                if user_request.write_requested or user_request.read_requested then
                    held_address   <= user_request.address;
                    held_data      <= user_request.data;
                    held_write     <= user_request.write_requested;
                    request_toggle <= not request_toggle;
                    pending        <= true;
                    response.busy  <= true;
                end if;
            elsif response_sync(2) /= response_sync(1) then
                -- the result has been steady since before the toggle
                response.data       <= result_data;
                response.failed     <= result_failed;
                response.write_done <= held_write;
                response.read_ready <= not held_write;
                response.busy       <= false;
                pending             <= false;
            end if;
        end if;
    end process;

    memory_side : process(memory_clock)
    begin
        if rising_edge(memory_clock) then
            request_sync <= request_sync(1 downto 0) & request_toggle;
            to_memory.write_requested <= false;
            to_memory.read_requested  <= false;

            if request_sync(2) /= request_sync(1) then
                -- the held request has been steady since before the toggle
                to_memory.address         <= held_address;
                to_memory.data            <= held_data;
                to_memory.write_requested <= held_write;
                to_memory.read_requested  <= not held_write;
            end if;

            if memory_response.write_done or memory_response.read_ready then
                result_data     <= memory_response.data;
                result_failed   <= memory_response.failed;
                response_toggle <= not response_toggle;
            end if;
        end if;
    end process;

end architecture rtl;
