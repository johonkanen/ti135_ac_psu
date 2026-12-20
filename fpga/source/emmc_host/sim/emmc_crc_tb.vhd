LIBRARY ieee  ;
    USE ieee.NUMERIC_STD.all  ;
    USE ieee.std_logic_1164.all  ;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.emmc_host_pkg.all;

-- The bus's CRCs a bit a clock, as the host's parts run them, against values known from the standard's examples:
-- CMD0 and CMD17 with argument 0, the answer to CMD17 with status 0x900, a block of 512 bytes of FF. Each
-- message is then followed by its CRC, which must leave the register at 0 (how the parts check what they receive).
entity emmc_crc_tb is
  generic (runner_cfg : string);
end;

architecture vunit_simulation of emmc_crc_tb is

    constant clock_period      : time    := 1 ns;
    constant simtime_in_clocks : integer := 4200;

    signal simulator_clock     : std_logic := '0';
    signal simulation_counter  : natural   := 0;
    -----------------------------------
    -- simulation specific signals ----
    type message_array is array (0 to 2) of std_logic_vector(46 downto 0);   -- 40 bits and their CRC7
    constant messages : message_array := (x"4000000000" & "1001010",          -- CMD0: ... 95
                                          x"5100000000" & "0101010",          -- CMD17: ... 55
                                          x"1100000900" & "0110011");         -- its answer: ... 67
    type crc7_array is array (0 to 2) of crc7_type;
    signal crc7s : crc7_array := (others => crc7_init);
    signal crc16 : crc16_type := crc16_init;

    signal crc7_checked, crc7_residue_checked, crc16_checked, crc16_residue_checked : boolean := false;

begin

------------------------------------------------------------------------
    simtime : process
    begin
        test_runner_setup(runner, runner_cfg);
        wait for simtime_in_clocks*clock_period;
        check(crc7_checked, "the CRC7s were checked");
        check(crc7_residue_checked, "the CRC7s over the messages and their CRCs were checked");
        check(crc16_checked, "the CRC16 was checked");
        check(crc16_residue_checked, "the CRC16 over the block and its CRC was checked");
        test_runner_cleanup(runner); -- Simulation ends here
        wait;
    end process simtime;

    simulator_clock <= not simulator_clock after clock_period/2.0;

------------------------------------------------------------------------

    stimulus : process(simulator_clock)
        constant block_crc : crc16_type := x"7FA1";
    begin
        if rising_edge(simulator_clock) then
            simulation_counter <= simulation_counter + 1;

            -- the commands' bits, the first on clock 0, then their CRCs' bits
            if simulation_counter < 47 then
                for i in messages'range loop
                    crc7s(i) <= crc7_next(crc7s(i), messages(i)(46 - simulation_counter));
                end loop;
            end if;
            if simulation_counter = 40 then
                for i in messages'range loop
                    check_equal(crc7s(i), messages(i)(6 downto 0), "the CRC7 of message " & integer'image(i));
                end loop;
                crc7_checked <= true;
            end if;
            if simulation_counter = 47 then
                for i in messages'range loop
                    check_equal(crc7s(i), crc7_init, "message " & integer'image(i) & " and its CRC7 leave nothing");
                end loop;
                crc7_residue_checked <= true;
            end if;

            -- a data line of a block of ones, then its CRC
            if simulation_counter < 4096 then
                crc16 <= crc16_next(crc16, '1');
            elsif simulation_counter < 4112 then
                crc16 <= crc16_next(crc16, block_crc(4111 - simulation_counter));
            end if;
            if simulation_counter = 4096 then
                check_equal(crc16, block_crc, "the CRC16 of 4096 ones");
                crc16_checked <= true;
            end if;
            if simulation_counter = 4112 then
                check_equal(crc16, crc16_init, "the block and its CRC16 leave nothing");
                crc16_residue_checked <= true;
            end if;

        end if; -- rising_edge
    end process stimulus;
------------------------------------------------------------------------
end vunit_simulation;
