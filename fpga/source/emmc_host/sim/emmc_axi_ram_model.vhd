library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- The system's memory for the eMMC host's testbenches: bytes from ram_base, which a testbench reads and writes
-- beside emmc_axi_ram_model. A byte never written reads as ram_fill.
package emmc_axi_ram_pkg is

    constant ram_base  : natural := 16#01000000#;
    constant ram_bytes : positive := 2**19;
    constant ram_fill  : natural := 16#EE#;

    type host_memory_type is protected
        procedure write(address : natural; value : natural);
        impure function read(address : natural) return natural;
        procedure write32(address : natural; value : std_logic_vector(31 downto 0));
        procedure clear;
    end protected;

end package emmc_axi_ram_pkg;

package body emmc_axi_ram_pkg is

    type host_memory_type is protected body
        type store is array (0 to ram_bytes - 1) of integer range 0 to 255;
        variable bytes : store := (others => ram_fill);

        procedure write(address : natural; value : natural) is
        begin
            assert address >= ram_base and address < ram_base + ram_bytes
                report "host_memory: a write outside the model's memory" severity failure;
            bytes(address - ram_base) := value;
        end procedure;

        impure function read(address : natural) return natural is
        begin
            assert address >= ram_base and address < ram_base + ram_bytes
                report "host_memory: a read outside the model's memory" severity failure;
            return bytes(address - ram_base);
        end function;

        procedure write32(address : natural; value : std_logic_vector(31 downto 0)) is
        begin
            for b in 0 to 3 loop
                write(address + b, to_integer(unsigned(value(8*b+7 downto 8*b))));
            end loop;
        end procedure;

        procedure clear is
        begin
            bytes := (others => ram_fill);
        end procedure;
    end protected body;

end package body emmc_axi_ram_pkg;

package emmc_axi_ram_memory_pkg is
    shared variable host_memory : work.emmc_axi_ram_pkg.host_memory_type;
end package emmc_axi_ram_memory_pkg;

library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

    use work.axi_master_pkg.all;
    use work.emmc_axi_ram_pkg.all;
    use work.emmc_axi_ram_memory_pkg.all;

-- An AXI4 slave of 128 bit beats over emmc_axi_ram_memory_pkg's host_memory: write bursts (the address first) and
-- read bursts, one of each at a time, every handshake stalled at random: about one clock in four, or with slow
-- set 31 in 32. A write's strobes pick its bytes. A burst across a 4 kB page, a wrong wlast or an address
-- that is not a beat's fail the simulation.
entity emmc_axi_ram_model is
    port(
        clock        : in std_logic;
        slow         : in boolean := false;
        axi_out      : in axi_master_out_record;
        axi_in       : out axi_master_in_record;
        write_bursts : out natural;
        read_bursts  : out natural
    );
end entity emmc_axi_ram_model;

architecture sim of emmc_axi_ram_model is
    signal answer : axi_master_in_record := (awready => '0', wready => '0', bvalid => '0', bresp => "00",
                                             arready => '0', rvalid => '0', rdata => (others => '0'),
                                             rresp => "00", rlast => '0');
    signal writes, reads : natural := 0;
begin
    axi_in       <= answer;
    write_bursts <= writes;
    read_bursts  <= reads;

    process(clock)
        variable seed : natural := 4711;
        variable write_address, read_address : natural := 0;
        variable write_beats, read_beats : natural := 0;
        variable write_beat, read_beat : natural := 0;
        variable writing, responding, reading : boolean := false;

        impure function go return boolean is
        begin
            seed := (seed * 1021 + 12345) mod 2**20;
            if slow then
                return (seed / 32) mod 32 = 0;
            end if;
            return (seed / 32) mod 4 /= 0;
        end function;

        procedure check_burst(address, beats : natural) is
        begin
            assert address mod 16 = 0 report "emmc_axi_ram_model: an address that is not a beat's" severity failure;
            assert address mod 4096 + 16 * beats <= 4096
                report "emmc_axi_ram_model: a burst across a 4 kB page" severity failure;
        end procedure;

        impure function read_beat_data(address : natural) return std_logic_vector is
            variable v : std_logic_vector(127 downto 0);
        begin
            for b in 0 to 15 loop
                v(8*b+7 downto 8*b) := std_logic_vector(to_unsigned(host_memory.read(address + b), 8));
            end loop;
            return v;
        end function;
    begin
        if rising_edge(clock) then
            -- writes
            if answer.awready = '1' and axi_out.awvalid = '1' then
                write_address := to_integer(unsigned(axi_out.awaddr));
                write_beats   := to_integer(unsigned(axi_out.awlen)) + 1;
                write_beat    := 0;
                writing       := true;
                check_burst(write_address, write_beats);
            end if;
            if answer.wready = '1' and axi_out.wvalid = '1' then
                assert (axi_out.wlast = '1') = (write_beat = write_beats - 1)
                    report "emmc_axi_ram_model: wlast" severity failure;
                for b in 0 to 15 loop
                    if axi_out.wstrb(b) = '1' then
                        host_memory.write(write_address + 16 * write_beat + b,
                                          to_integer(unsigned(axi_out.wdata(8*b+7 downto 8*b))));
                    end if;
                end loop;
                write_beat := write_beat + 1;
                if write_beat = write_beats then
                    writing    := false;
                    responding := true;
                end if;
            end if;
            if answer.bvalid = '1' and axi_out.bready = '1' then
                responding := false;
                writes <= writes + 1;
            end if;
            answer.awready <= '0';
            answer.wready  <= '0';
            answer.bvalid  <= '0';
            if responding then
                if answer.bvalid = '1' or go then
                    answer.bvalid <= '1';       -- held until taken
                end if;
            elsif writing then
                if go then answer.wready <= '1'; end if;
            elsif go then
                answer.awready <= '1';
            end if;
            if answer.bvalid = '1' and axi_out.bready = '1' then
                answer.bvalid <= '0';
            end if;

            -- reads
            if answer.arready = '1' and axi_out.arvalid = '1' then
                read_address := to_integer(unsigned(axi_out.araddr));
                read_beats   := to_integer(unsigned(axi_out.arlen)) + 1;
                read_beat    := 0;
                reading      := true;
                check_burst(read_address, read_beats);
            end if;
            if answer.rvalid = '1' and axi_out.rready = '1' then
                answer.rvalid <= '0';
                read_beat := read_beat + 1;
                if read_beat = read_beats then
                    reading := false;
                    reads <= reads + 1;
                end if;
            end if;
            answer.arready <= '0';
            if reading then
                if (answer.rvalid = '0' or axi_out.rready = '1') and read_beat < read_beats and go then
                    answer.rvalid <= '1';
                    answer.rdata  <= read_beat_data(read_address + 16 * read_beat);
                    if read_beat = read_beats - 1 then
                        answer.rlast <= '1';
                    else
                        answer.rlast <= '0';
                    end if;
                end if;
            elsif go then
                answer.arready <= '1';
            end if;
        end if;
    end process;
end architecture sim;
