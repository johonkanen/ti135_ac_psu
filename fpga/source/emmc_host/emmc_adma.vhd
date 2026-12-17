library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;
    use work.axi_master_pkg.all;

-- ADMA2 with 32 bit addresses: the host's data moved between its buffer and the system's memory as the
-- software's descriptor table tells, on an AXI4 master port of 128 bit beats (axi_master_pkg's records).
--
-- A descriptor is 8 bytes: bit 0 valid, bit 1 end (the table's last), bits 5..4 what it is (2: data, 3: a link to
-- another table, else nothing), bits 31..16 the data's length in bytes (0: 65536), bits 63..32 the data's or the
-- next table's address. They are read one at a time, each as one beat.
--
-- A descriptor's data goes in bursts that end at the 4 kB pages' ends. To the memory the buffer's words are put
-- in a beat's four places from the address's own (the beat's strobes mark them), from the memory they are
-- taken from them; so an address or a length that is not a multiple of 4 is not served, nor a table that is not
-- at a multiple of 8: those end the transfer as a descriptor that is not valid does (done with failed).
--
-- stop gives up at any time: a burst under way is ended as AXI wants it (a write's beats sent without strobes,
-- a read's taken and dropped), then is_busy falls. No done comes.
entity emmc_adma is
    port(
        clock    : in std_logic;

        -- emmc_host_pkg's records
        adma_in  : in emmc_adma_in_record := emmc_adma_in_init;
        adma_out : out emmc_adma_out_record;
        -- axi_master_pkg's
        axi_out  : out axi_master_out_record;
        axi_in   : in axi_master_in_record
    );
end entity emmc_adma;

architecture rtl of emmc_adma is

    type states is (idle, fetch_address, fetch_data, decode, plan, write_address, collect, send, write_response,
                    read_address, read_wait, unload, next_burst, next_descriptor);
    signal state : states := idle;

    signal axi : axi_master_out_record := init_axi_master_out;

    signal to_memory : boolean := false;
    signal stopping  : boolean := false;
    signal table     : unsigned(31 downto 0) := (others => '0');
    signal descriptor : std_logic_vector(63 downto 0) := (others => '0');
    signal is_last   : boolean := false;                        -- the descriptor under way has the end bit
    signal address   : unsigned(31 downto 0) := (others => '0');
    signal remaining : unsigned(16 downto 0) := (others => '0');   -- bytes of the descriptor
    signal burst_left : unsigned(12 downto 0) := (others => '0');  -- bytes of the burst
    signal beats_left : natural range 0 to 256 := 0;
    signal lane      : natural range 0 to 3 := 0;
    signal beat      : std_logic_vector(127 downto 0) := (others => '0');   -- a read's beat being unloaded
    signal beat_is_last : boolean := false;
    signal memory_error : boolean := false;

    signal done, failed : boolean := false;
    signal error_state  : std_logic_vector(1 downto 0) := "00";

    signal word_in_ready, word_out_valid : boolean;
    signal word_out : std_logic_vector(31 downto 0);

    constant state_descriptor : std_logic_vector(1 downto 0) := "01";
    constant state_data       : std_logic_vector(1 downto 0) := "11";

begin

    axi_out <= axi;

    -- a word is taken for the beat being filled, and given from the beat being unloaded
    word_in_ready  <= state = collect and not stopping;
    word_out_valid <= state = unload and not stopping and adma_in.word_out_ready;

    adma_out <= (is_busy => state /= idle, done => done, failed => failed, error_state => error_state,
                 table_address => std_logic_vector(table), word_in_ready => word_in_ready,
                 word_out => word_out, word_out_valid => word_out_valid);

    with lane select word_out <=
        beat(31 downto 0)   when 0,
        beat(63 downto 32)  when 1,
        beat(95 downto 64)  when 2,
        beat(127 downto 96) when 3;

    process(clock)
        variable bytes  : unsigned(12 downto 0);
        variable to_end : unsigned(12 downto 0);
        variable spans  : unsigned(12 downto 0);
        variable length : unsigned(16 downto 0);
        variable taken  : boolean;

        procedure fail(at : std_logic_vector(1 downto 0)) is
        begin
            done        <= true;
            failed      <= true;
            error_state <= at;
            state       <= idle;
        end procedure;

        -- a word of the burst is through: the place and the count move on; true when the beat is through with it
        procedure advance(variable beat_ends : out boolean) is
        begin
            burst_left <= burst_left - 4;
            beat_ends  := lane = 3 or burst_left = 4;
            if lane /= 3 then
                lane <= lane + 1;
            end if;
        end procedure;

        variable beat_ends : boolean;
    begin
        if rising_edge(clock) then
            done <= false;
            -- the bursts' kind, assigned and not left to the signal's first value (Efinity: "no driver")
            axi.awsize  <= axi_full_width;
            axi.awburst <= axi_incr;
            axi.arsize  <= axi_full_width;
            axi.arburst <= axi_incr;
            if adma_in.stop and state /= idle then
                stopping <= true;
            end if;

            CASE state is
                WHEN idle =>
                    stopping <= false;
                    if adma_in.start then
                        to_memory    <= adma_in.to_memory;
                        table        <= unsigned(adma_in.table_address);
                        failed       <= false;
                        error_state  <= "00";
                        memory_error <= false;
                        state        <= fetch_address;
                    end if;

                ------------------------------------------------------------
                -- a descriptor: the beat it lies in
                WHEN fetch_address =>
                    if stopping and axi.arvalid = '0' then
                        state <= idle;
                    elsif table(2 downto 0) /= "000" then
                        fail(state_descriptor);
                    else
                        axi.araddr  <= std_logic_vector(table(31 downto 4)) & "0000";
                        axi.arlen   <= (others => '0');
                        axi.arvalid <= '1';
                        if axi.arvalid = '1' and axi_in.arready = '1' then
                            axi.arvalid <= '0';
                            axi.rready  <= '1';
                            state       <= fetch_data;
                        end if;
                    end if;

                WHEN fetch_data =>
                    if axi_in.rvalid = '1' then
                        axi.rready <= '0';
                        if table(3) = '1' then
                            descriptor <= axi_in.rdata(127 downto 64);
                        else
                            descriptor <= axi_in.rdata(63 downto 0);
                        end if;
                        memory_error <= axi_in.rresp(1) = '1';
                        state        <= decode;
                    end if;

                WHEN decode =>
                    is_last <= descriptor(1) = '1';
                    length  := '0' & unsigned(descriptor(31 downto 16));
                    if length = 0 then
                        length := to_unsigned(65536, 17);
                    end if;
                    if stopping then
                        state <= idle;
                    elsif memory_error or descriptor(0) = '0' then
                        fail(state_descriptor);
                    elsif descriptor(5 downto 4) = "11" then
                        -- a link: the table goes on elsewhere
                        if descriptor(1) = '1' then
                            done  <= true;
                            state <= idle;
                        else
                            table <= unsigned(descriptor(63 downto 32));
                            state <= fetch_address;
                        end if;
                    elsif descriptor(5 downto 4) = "10" then
                        if descriptor(33 downto 32) /= "00" or length(1 downto 0) /= "00" then
                            fail(state_descriptor);
                        else
                            address   <= unsigned(descriptor(63 downto 32));
                            remaining <= length;
                            state     <= plan;
                        end if;
                    else
                        state <= next_descriptor;
                    end if;

                ------------------------------------------------------------
                -- a burst: as much of the descriptor's data as its page holds
                WHEN plan =>
                    to_end := to_unsigned(4096, 13) - resize(address(11 downto 0), 13);
                    if remaining < to_end then
                        bytes := remaining(12 downto 0);
                    else
                        bytes := to_end;
                    end if;
                    spans      := resize(address(3 downto 0), 13) + bytes + 15;
                    burst_left <= bytes;
                    beats_left <= to_integer(spans(12 downto 4));
                    lane       <= to_integer(address(3 downto 2));
                    address    <= address + bytes;
                    remaining  <= remaining - bytes;
                    if stopping then
                        state <= idle;
                    elsif to_memory then
                        axi.awaddr  <= std_logic_vector(address(31 downto 4)) & "0000";
                        axi.awlen   <= std_logic_vector(resize(spans(12 downto 4) - 1, 8));
                        axi.awvalid <= '1';
                        axi.wstrb   <= (others => '0');
                        state       <= write_address;
                    else
                        axi.araddr  <= std_logic_vector(address(31 downto 4)) & "0000";
                        axi.arlen   <= std_logic_vector(resize(spans(12 downto 4) - 1, 8));
                        axi.arvalid <= '1';
                        state       <= read_address;
                    end if;

                ------------------------------------------------------------
                -- to the memory
                WHEN write_address =>
                    if axi_in.awready = '1' then
                        axi.awvalid <= '0';
                        state       <= collect;
                    end if;

                WHEN collect =>
                    -- the buffer's words into the beat's places; given up, the beats go without strobes
                    if stopping or burst_left = 0 then
                        state <= send;
                    elsif adma_in.word_in_valid then
                        for i in 0 to 3 loop
                            if i = lane then
                                axi.wdata(32*i+31 downto 32*i) <= adma_in.word_in;
                                axi.wstrb(4*i+3 downto 4*i)    <= "1111";
                            end if;
                        end loop;
                        advance(beat_ends);
                        if beat_ends then
                            state <= send;
                        end if;
                    end if;

                WHEN send =>
                    axi.wvalid <= '1';
                    if beats_left = 1 then
                        axi.wlast <= '1';
                    else
                        axi.wlast <= '0';
                    end if;
                    if axi.wvalid = '1' and axi_in.wready = '1' then
                        axi.wvalid <= '0';
                        axi.wstrb  <= (others => '0');
                        lane       <= 0;
                        beats_left <= beats_left - 1;
                        if beats_left = 1 then
                            axi.bready <= '1';
                            state      <= write_response;
                        else
                            state <= collect;
                        end if;
                    end if;

                WHEN write_response =>
                    if axi_in.bvalid = '1' then
                        axi.bready   <= '0';
                        memory_error <= axi_in.bresp(1) = '1';
                        state        <= next_burst;
                    end if;

                ------------------------------------------------------------
                -- from the memory
                WHEN read_address =>
                    if axi_in.arready = '1' then
                        axi.arvalid <= '0';
                        axi.rready  <= '1';
                        state       <= read_wait;
                    end if;

                WHEN read_wait =>
                    if axi_in.rvalid = '1' then
                        axi.rready   <= '0';
                        beat         <= axi_in.rdata;
                        beat_is_last <= beats_left = 1;
                        beats_left   <= beats_left - 1;
                        if axi_in.rresp(1) = '1' then
                            memory_error <= true;
                        end if;
                        state <= unload;
                    end if;

                WHEN unload =>
                    -- the beat's words to the buffer; given up, the beats are dropped
                    taken := word_out_valid;
                    beat_ends := stopping or burst_left = 0;
                    if taken then
                        advance(beat_ends);
                    end if;
                    if beat_ends then
                        lane <= 0;
                        if beat_is_last then
                            state <= next_burst;
                        else
                            axi.rready <= '1';
                            state      <= read_wait;
                        end if;
                    end if;

                ------------------------------------------------------------
                WHEN next_burst =>
                    if stopping then
                        state <= idle;
                    elsif memory_error then
                        fail(state_data);
                    elsif remaining /= 0 then
                        state <= plan;
                    elsif is_last then
                        done  <= true;
                        state <= idle;
                    else
                        state <= next_descriptor;
                    end if;

                WHEN next_descriptor =>
                    if is_last then
                        done  <= true;
                        state <= idle;
                    else
                        table <= table + 8;
                        state <= fetch_address;
                    end if;
            end CASE;
        end if;
    end process;

end architecture rtl;
