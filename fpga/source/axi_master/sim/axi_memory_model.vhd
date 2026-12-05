library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;

-- For testbenches: the memory port with g_beats beats of memory from g_first_address, every handshake stalled at
-- random; writes (after their address) and reads, one of each at a time. A burst outside the memory or across a
-- 4 kB page fails the simulation. peek_data is beat peek_beat.
entity axi_memory_model is
    generic(
        g_first_address : unsigned(31 downto 0);
        g_beats         : positive
    );
    port(
        clock     : in std_logic;
        axi_out   : in axi_master_out_record;
        axi_in    : out axi_master_in_record;
        peek_beat : in natural;
        peek_data : out std_logic_vector(127 downto 0);
        beats_written : out natural
    );
end entity axi_memory_model;

architecture sim of axi_memory_model is
    type memory_array is array (0 to g_beats-1) of std_logic_vector(127 downto 0);
    signal memory : memory_array := (others => (others => '1'));
    signal answer : axi_master_in_record := (awready => '0', wready => '0', bvalid => '0', bresp => "00",
                                             arready => '0', rvalid => '0', rdata => (others => '0'),
                                             rresp => "00", rlast => '0');
    signal count  : natural := 0;
begin
    axi_in        <= answer;
    peek_data     <= memory(peek_beat) when peek_beat < g_beats else (others => 'X');
    beats_written <= count;

    process(clock)
        variable seed : unsigned(31 downto 0) := x"9e3779b9";
        impure function chance return boolean is
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
            return seed(4 downto 3) /= "00";
        end function;
        variable have_address, all_in : boolean := false;
        variable address : unsigned(31 downto 0);
        variable beats, beat, slot : natural;
        variable have_read : boolean := false;
        variable read_address : unsigned(31 downto 0);
        variable read_beats, read_beat : natural := 0;
    begin
        if rising_edge(clock) then
            if axi_out.awvalid = '1' and answer.awready = '1' then
                address := unsigned(axi_out.awaddr);
                beats   := to_integer(unsigned(axi_out.awlen)) + 1;
                assert address >= g_first_address and to_integer(address - g_first_address) / 16 + beats <= g_beats
                    report "a burst outside the model's memory" severity failure;
                assert to_integer(address(11 downto 0)) + 16 * beats <= 4096 report "a burst over a 4 kB boundary" severity failure;
                have_address := true;  all_in := false;  beat := 0;
            end if;
            if axi_out.wvalid = '1' and answer.wready = '1' then
                assert (axi_out.wlast = '1') = (beat = beats - 1) report "wlast" severity failure;
                slot := to_integer(address - g_first_address) / 16 + beat;
                for b in 0 to 15 loop
                    if axi_out.wstrb(b) = '1' then
                        memory(slot)(8*b+7 downto 8*b) <= axi_out.wdata(8*b+7 downto 8*b);
                    end if;
                end loop;
                count  <= count + 1;
                beat   := beat + 1;
                all_in := beat = beats;
            end if;
            if answer.bvalid = '1' and axi_out.bready = '1' then
                answer.bvalid <= '0';
                have_address := false;  all_in := false;
            elsif have_address and all_in and answer.bvalid = '0' and chance then
                answer.bvalid <= '1';
            end if;

            if axi_out.arvalid = '1' and answer.arready = '1' then
                read_address := unsigned(axi_out.araddr);
                read_beats   := to_integer(unsigned(axi_out.arlen)) + 1;
                read_beat    := 0;
                assert read_address >= g_first_address
                    and to_integer(read_address - g_first_address) / 16 + read_beats <= g_beats
                    report "a read burst outside the model's memory" severity failure;
                assert to_integer(read_address(11 downto 0)) + 16 * read_beats <= 4096
                    report "a read burst over a 4 kB boundary" severity failure;
                have_read := true;
            end if;
            if answer.rvalid = '1' and axi_out.rready = '1' then
                answer.rvalid <= '0';
                read_beat := read_beat + 1;
                have_read := read_beat < read_beats;
            end if;
            if have_read and (answer.rvalid = '0' or axi_out.rready = '1') and read_beat < read_beats and chance then
                answer.rdata  <= memory(to_integer(read_address - g_first_address) / 16 + read_beat);
                answer.rresp  <= "00";
                answer.rlast  <= '1' when read_beat = read_beats - 1 else '0';
                answer.rvalid <= '1';
            end if;

            answer.awready <= '1' when chance and not have_address else '0';
            answer.wready  <= '1' when chance and have_address and not all_in else '0';
            answer.arready <= '1' when chance and not have_read else '0';
        end if;
    end process;
end architecture sim;
