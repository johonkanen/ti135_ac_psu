library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.async_fifo_pkg.all;

-- One channel of an AXI port between two clocks: what is offered by valid and ready on the one side is offered
-- by valid and ready on the other, in order, through a two-clock FIFO.
entity emmc_axi_channel is
    generic(
        g_width : positive
    );
    port(
        in_clock  : in std_logic;
        in_valid  : in std_logic;
        in_ready  : out std_logic;
        in_data   : in std_logic_vector(g_width-1 downto 0);
        out_clock : in std_logic;
        out_valid : out std_logic;
        out_ready : in std_logic;
        out_data  : out std_logic_vector(g_width-1 downto 0)
    );
end entity emmc_axi_channel;

architecture rtl of emmc_axi_channel is

    signal write_in  : fifo_write_in_record(data(g_width-1 downto 0));
    signal write_out : fifo_write_out_record;
    signal read_in   : fifo_read_in_record;
    signal read_out  : fifo_read_out_record(data(g_width-1 downto 0));

    signal valid   : std_logic := '0';     -- the FIFO's output is one to offer
    signal reading : boolean;

begin

    in_ready  <= '0' when write_out.is_full else '1';
    write_in  <= (write => in_valid = '1' and not write_out.is_full, data => in_data);

    -- the next is read when none is offered or the one offered is taken on this clock
    reading   <= not read_out.is_empty and (valid = '0' or out_ready = '1');
    read_in   <= (read => reading);
    out_valid <= valid;
    out_data  <= read_out.data;

    u_fifo : entity work.async_fifo
    generic map(g_width => g_width, g_address_bits => 4)
    port map(write_clock => in_clock, write_in => write_in, write_out => write_out,
             read_clock => out_clock, read_in => read_in, read_out => read_out);

    process(out_clock)
    begin
        if rising_edge(out_clock) then
            if reading then
                valid <= '1';
            elsif out_ready = '1' then
                valid <= '0';
            end if;
        end if;
    end process;

end architecture rtl;

library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;

-- The host's AXI4 master port (axi_master_pkg's records, in the host's clock) on the memory port's clock: each of
-- the five channels through its own two-clock FIFO (emmc_axi_channel). The bursts' sizes and kinds are the
-- port's own constants (full width beats, incrementing).
entity emmc_axi_bridge is
    port(
        clock        : in std_logic;                    -- the host's
        axi_out      : in axi_master_out_record;        -- from the host
        axi_in       : out axi_master_in_record;        -- to it
        memory_clock : in std_logic;
        memory_out   : out axi_master_out_record;       -- to the memory port
        memory_in    : in axi_master_in_record
    );
end entity emmc_axi_bridge;

architecture rtl of emmc_axi_bridge is

    signal aw_in, aw_out : std_logic_vector(39 downto 0);
    signal w_in, w_out   : std_logic_vector(144 downto 0);
    signal b_in, b_out   : std_logic_vector(1 downto 0);
    signal ar_in, ar_out : std_logic_vector(39 downto 0);
    signal r_in, r_out   : std_logic_vector(130 downto 0);

    signal awready, wready, bvalid, arready, rvalid : std_logic;
    signal awvalid, wvalid, bready, arvalid, rready : std_logic;

begin

    aw_in <= axi_out.awlen & axi_out.awaddr;
    w_in  <= axi_out.wlast & axi_out.wstrb & axi_out.wdata;
    ar_in <= axi_out.arlen & axi_out.araddr;
    b_in  <= memory_in.bresp;
    r_in  <= memory_in.rlast & memory_in.rresp & memory_in.rdata;

    u_aw : entity work.emmc_axi_channel
    generic map(g_width => 40)
    port map(in_clock => clock, in_valid => axi_out.awvalid, in_ready => awready, in_data => aw_in,
             out_clock => memory_clock, out_valid => awvalid, out_ready => memory_in.awready, out_data => aw_out);

    u_w : entity work.emmc_axi_channel
    generic map(g_width => 145)
    port map(in_clock => clock, in_valid => axi_out.wvalid, in_ready => wready, in_data => w_in,
             out_clock => memory_clock, out_valid => wvalid, out_ready => memory_in.wready, out_data => w_out);

    u_b : entity work.emmc_axi_channel
    generic map(g_width => 2)
    port map(in_clock => memory_clock, in_valid => memory_in.bvalid, in_ready => bready, in_data => b_in,
             out_clock => clock, out_valid => bvalid, out_ready => axi_out.bready, out_data => b_out);

    u_ar : entity work.emmc_axi_channel
    generic map(g_width => 40)
    port map(in_clock => clock, in_valid => axi_out.arvalid, in_ready => arready, in_data => ar_in,
             out_clock => memory_clock, out_valid => arvalid, out_ready => memory_in.arready, out_data => ar_out);

    u_r : entity work.emmc_axi_channel
    generic map(g_width => 131)
    port map(in_clock => memory_clock, in_valid => memory_in.rvalid, in_ready => rready, in_data => r_in,
             out_clock => clock, out_valid => rvalid, out_ready => axi_out.rready, out_data => r_out);

    axi_in <= (awready => awready, wready => wready, bvalid => bvalid, bresp => b_out, arready => arready,
               rvalid => rvalid, rdata => r_out(127 downto 0), rresp => r_out(129 downto 128), rlast => r_out(130));

    memory_out <= (awvalid => awvalid, awaddr => aw_out(31 downto 0), awlen => aw_out(39 downto 32),
                   awsize => axi_full_width, awburst => axi_incr,
                   wvalid => wvalid, wdata => w_out(127 downto 0), wstrb => w_out(143 downto 128),
                   wlast => w_out(144), bready => bready,
                   arvalid => arvalid, araddr => ar_out(31 downto 0), arlen => ar_out(39 downto 32),
                   arsize => axi_full_width, arburst => axi_incr, rready => rready);

end architecture rtl;
