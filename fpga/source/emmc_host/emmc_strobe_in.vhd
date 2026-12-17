library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.emmc_host_pkg.all;
    use work.async_fifo_pkg.all;

-- The card's lines as its data strobe clocked them in (HS400), brought to the host's clock as samples: one for
-- each rising edge of the strobe, which is one for each clock in which the card sends.
--
-- The pins' DDIO registers run on the strobe (strobe_clock: the strobe as the registers get it, about a quarter
-- period after the lines). After the strobe's rising edge k they hold what that edge found (dat_hi, cmd) and
-- what the falling edge before it found (dat_lo): a sample's dat and dat_late. The strobe's next rising edge
-- writes them into a two-clock FIFO, and the host's side takes them out as they come.
--
-- The strobe stops when the card has sent its last bit, so the last sample of a burst has no edge to write it:
-- it stays in the pins' registers. When the FIFO has been empty for a while after a sample, the registers are
-- read as they stand (they stand still) and given as the burst's last sample. The strobe's next edge, whenever
-- it comes, then writes that same sample into the FIFO: it is dropped. The registers are read first and given
-- only if the FIFO is still empty some clocks later, so an edge that comes while they are read (the card's clock
-- let go again, a next block two clocks after the last) leaves the sample to the FIFO, where it is whole.
--
-- Nothing here knows of blocks or answers, and the card's clock may be held at any period.
--
-- On the card the pins' registers have one clock, which a clock multiplexer makes the strobe only while the
-- strobe is to be used. enable goes with it, some clocks after the multiplexer has been turned to the strobe
-- (what the other clock wrote is out of the FIFO by then, and a short pulse of the turning has passed).
entity emmc_strobe_in is
    generic(
        g_quiet_clocks  : positive := 2;   -- with the FIFO empty, before the pins' registers are read
        g_settle_clocks : positive := 6    -- and from there to the sample given: more than the FIFO's crossing takes
    );
    port(
        clock        : in std_logic;
        enable       : in boolean;                    -- false: what comes is thrown away and nothing is owed: the
                                                      -- clock here is then not the strobe
        strobe_clock : in std_logic;
        strobe_pins  : in emmc_strobe_pins_record;    -- in the strobe's clock domain
        samples      : out emmc_samples_record
    );
end entity emmc_strobe_in;

architecture rtl of emmc_strobe_in is

    constant width : positive := 17;
    signal fifo_write_in  : fifo_write_in_record(data(width-1 downto 0));
    signal fifo_write_out : fifo_write_out_record;
    signal fifo_read_in   : fifo_read_in_record;
    signal fifo_read_out  : fifo_read_out_record(data(width-1 downto 0));

    signal taken      : boolean := false;   -- the FIFO's output is a sample taken out on the clock before
    signal drop_next  : boolean := true;    -- the FIFO's next sample has been given already (or is the reset's)
    signal tail_owed  : boolean := false;   -- samples have come since the pins' registers were last read out
    signal quiet      : natural range 0 to g_quiet_clocks + g_settle_clocks := 0;
    signal held       : std_logic_vector(width-1 downto 0) := (others => '1');

    attribute async_reg : boolean;
    attribute async_reg of held : signal is true;

    signal samples_r : emmc_samples_record := emmc_samples_init;

    function to_samples(word : std_logic_vector(width-1 downto 0)) return emmc_samples_record is
    begin
        return (valid => true, cmd => word(16), dat => word(15 downto 8), dat_late => word(7 downto 0));
    end function;

    signal pins_word : std_logic_vector(width-1 downto 0);

begin

    samples <= samples_r;

    pins_word <= strobe_pins.cmd & strobe_pins.dat_hi & strobe_pins.dat_lo;

    -- every rising edge of the strobe writes what the edge before left in the pins' registers
    fifo_write_in <= (write => true, data => pins_word);
    fifo_read_in  <= (read => true);

    u_fifo : entity work.async_fifo
    generic map(g_width => width, g_address_bits => 4)
    port map(write_clock => strobe_clock, write_in => fifo_write_in, write_out => fifo_write_out,
             read_clock => clock, read_in => fifo_read_in, read_out => fifo_read_out);

    process(clock)
    begin
        if rising_edge(clock) then
            samples_r.valid <= false;
            taken <= not fifo_read_out.is_empty;      -- read is always asked for: a sample comes out when one is there

            if not enable then
                -- whatever the other clock writes is taken out and dropped; the strobe's first edge will write
                -- what the registers held before it
                drop_next <= true;
                tail_owed <= false;
                quiet     <= 0;
            elsif taken then
                if drop_next then
                    drop_next <= false;
                else
                    samples_r <= to_samples(fifo_read_out.data);
                end if;
                tail_owed <= true;
                quiet     <= 0;
            elsif tail_owed and fifo_read_out.is_empty then
                -- no edges: the last sample waits in the pins' registers
                if quiet = g_quiet_clocks then
                    held <= pins_word;
                end if;
                if quiet < g_quiet_clocks + g_settle_clocks then
                    quiet <= quiet + 1;
                else
                    samples_r <= to_samples(held);
                    drop_next <= true;
                    tail_owed <= false;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
