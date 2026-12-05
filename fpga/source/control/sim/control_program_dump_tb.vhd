library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use std.textio.all;

library vunit_lib;
context vunit_lib.vunit_context;

    use work.output_control_program_pkg.all;
    use work.output_observer_pkg.all;
    use work.output_voltage_control_pkg.all;
    use work.output_bridge_pkg.all;

-- Writes the control programs of this source (output_control_program_pkg: the program image, the data it
-- starts from, where the programs start) to g_file, in the form the PSU daemon loads into the FPGA through
-- output_control_processor's loader (daemon/src/programs.rs): a control law changed in the package reaches the
-- card with the daemon, without a bitstream. One item a line:
--   width W / program_words N / data_words N    the processor the programs are for
--   nop WORD                                    the program word everywhere else
--   start NAME ADDRESS                          observer, disabled, control, reset, boost, boost_reset
--   program ADDRESS WORD                        a program word, hexadecimal (the words that are not nop)
--   data ADDRESS WORD                           a data word, hexadecimal (those not zero)
-- The data's coefficients are output_control_processor's defaults; the daemon writes its settings' after loading.
entity control_program_dump_tb is
  generic (
      runner_cfg : string;
      g_file     : string := "control.prog"
  );
end;

architecture vunit_simulation of control_program_dump_tb is
begin

    main : process
        constant program : work.dual_port_ram_pkg.ram_array := control_program;
        constant data    : work.dual_port_ram_pkg.ram_array := control_data(
            observer_coefficients(observer_design(0.83e-3, 18.0e-6, 0.51, output_step, 1000.0, 100.0)),
            voltage_control_design(output_period, 0.83e-3, 18.0e-6, 0.51, 3000.0, 1000.0, 5.0, 60.0, 0.95 * 94.0, 1.0,
                                   20.0, voltage_zero => 0.1, prefilter_hz => 1000.0));
        constant nop : std_logic_vector := program(program'high);   -- the image's last word: nothing placed there
        file output : text;
        variable l : line;
        variable words : natural := 0;

        procedure item(name : string; value : natural) is
        begin
            write(l, name & " " & integer'image(value));
            writeline(output, l);
        end procedure;
    begin
        test_runner_setup(runner, runner_cfg);
        while test_suite loop
            if run("the_programs_written_to_the_file") then
                file_open(output, g_file, write_mode);
                write(l, string'("# the Ti135 AC PSU's control programs: fpga/source/control/output_control_program_pkg.vhd,"));
                writeline(output, l);
                write(l, string'("# written by control_program_dump_tb (python3 vunit_run.py '*control_program_dump*')"));
                writeline(output, l);
                item("width", program_config.instruction_width);
                item("program_words", program_words);
                item("data_words", data_words);
                write(l, "nop " & to_hstring(nop));
                writeline(output, l);
                item("start observer", observer_start);
                item("start disabled", disabled_start);
                item("start control", control_start);
                item("start reset", reset_start);
                item("start boost", boost_start);
                item("start boost_reset", boost_reset_start);
                for n in program'range loop
                    if program(n) /= nop then
                        write(l, "program " & integer'image(n) & " " & to_hstring(program(n)));
                        writeline(output, l);
                        words := words + 1;
                    end if;
                end loop;
                for n in data'range loop
                    if unsigned(data(n)) /= 0 then
                        write(l, "data " & integer'image(n) & " " & to_hstring(data(n)));
                        writeline(output, l);
                    end if;
                end loop;
                file_close(output);
                info(integer'image(words) & " program words to " & g_file);
                check(words > 100, "the programs are in the image");
                check(program'length = program_words and data'length = data_words, "the images' sizes");
            end if;
        end loop;
        test_runner_cleanup(runner);
        wait;
    end process;

end vunit_simulation;
