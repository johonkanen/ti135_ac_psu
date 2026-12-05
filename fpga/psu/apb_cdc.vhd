library ieee;
    use ieee.std_logic_1164.all;

    use work.apb_pkg.all;

-- An APB access from one clock domain to another: the slave side (the SoC's APB slave, s_clock) takes an
-- access and holds pready low, the access crosses as a toggled request and is made on the master side (m_clock)
-- as an APB transfer, its result crosses back as a toggled acknowledge. The address, data and direction are
-- held steady while a request is out, so only the toggles are synchronised (two registers each).
-- One access at a time, a few clocks of each domain; for a register bus, not for throughput.
entity apb_cdc is
    port (
        -- apb_pkg's records: the slave side in s_clock's domain, the master side in m_clock's
        s_clock  : in std_logic
        ;s_reset : in std_logic
        ;s_in    : in apb_in_record
        ;s_out   : out apb_out_record

        ;m_clock : in std_logic
        ;m_out   : out apb_in_record
        ;m_in    : in apb_out_record
    );
end entity apb_cdc;

architecture rtl of apb_cdc is
    -- slave side
    type s_states is (s_idle, s_waiting, s_done);
    signal s_state   : s_states := s_idle;
    signal request   : std_logic := '0';
    signal ack_sync  : std_logic_vector(2 downto 0) := (others => '0');
    signal held_addr  : std_logic_vector(15 downto 0) := (others => '0');
    signal held_wdata : std_logic_vector(31 downto 0) := (others => '0');
    signal held_write : std_logic := '0';
    signal ready      : std_logic := '0';

    -- master side
    type m_states is (m_idle, m_setup, m_access);
    signal m_state   : m_states := m_idle;
    signal req_sync  : std_logic_vector(2 downto 0) := (others => '0');
    signal ack       : std_logic := '0';
    signal result     : std_logic_vector(31 downto 0) := (others => '0');
    signal result_err : std_logic := '0';

    attribute async_reg : boolean;
    attribute async_reg of ack_sync : signal is true;
    attribute async_reg of req_sync : signal is true;

begin

    -- ------------------------------------------------------------- slave side
    s_out.pready    <= ready;
    s_out.prdata    <= result;      -- steady since the acknowledge
    s_out.pslverror <= result_err and ready;

    process(s_clock)
    begin
        if rising_edge(s_clock) then
            ack_sync <= ack_sync(1 downto 0) & ack;
            ready    <= '0';
            if s_reset = '1' then
                s_state <= s_idle;
            else
                case s_state is
                    when s_idle =>
                        if s_in.psel = '1' and s_in.penable = '0' then   -- the setup phase
                            held_addr  <= s_in.paddr;
                            held_wdata <= s_in.pwdata;
                            held_write <= s_in.pwrite;
                            request    <= not request;
                            s_state    <= s_waiting;
                        end if;
                    when s_waiting =>
                        if ack_sync(2) = request then             -- the master side's acknowledge, crossed
                            ready   <= '1';
                            s_state <= s_done;
                        end if;
                    when s_done =>                                  -- the access phase ends with this ready
                        s_state <= s_idle;
                end case;
            end if;
        end if;
    end process;

    -- ------------------------------------------------------------- master side
    m_out.paddr   <= held_addr;      -- steady while the request is out
    m_out.pwdata  <= held_wdata;
    m_out.pwrite  <= held_write;
    m_out.psel    <= '1' when m_state /= m_idle else '0';
    m_out.penable <= '1' when m_state = m_access else '0';

    process(m_clock)
    begin
        if rising_edge(m_clock) then
            req_sync <= req_sync(1 downto 0) & request;
            case m_state is
                when m_idle =>
                    if req_sync(2) /= ack then
                        m_state <= m_setup;
                    end if;
                when m_setup =>
                    m_state <= m_access;
                when m_access =>
                    if m_in.pready = '1' then
                        result     <= m_in.prdata;
                        result_err <= m_in.pslverror;
                        ack        <= not ack;
                        m_state    <= m_idle;
                    end if;
            end case;
        end if;
    end process;

end architecture rtl;
