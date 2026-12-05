library ieee;
    use ieee.std_logic_1164.all;

-- async_fifo's ports: the write side's records in the write clock's domain, the read side's in the read clock's.
-- The data's width is the user's (constrain the records: write_in(data(w-1 downto 0))).
package async_fifo_pkg is

    type fifo_write_in_record is record
        write : boolean;
        data  : std_logic_vector;
    end record;

    type fifo_write_out_record is record
        is_full : boolean;
    end record;

    type fifo_read_in_record is record
        read : boolean;
    end record;

    type fifo_read_out_record is record
        data     : std_logic_vector;
        is_empty : boolean;
        count    : natural;      -- words to read, may lag behind
    end record;

end package async_fifo_pkg;
