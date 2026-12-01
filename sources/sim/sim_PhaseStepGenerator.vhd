library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library mylib;
use mylib.defPhase.all;

entity sim_PhaseStepGenerator is
end entity;

architecture behavior of sim_PhaseStepGenerator is
  -- DUT parameters
  constant kPeriodClockPs  : integer := 8000;
  constant kBitDelayPerTap : integer := 16;    -- same as kBitDelayPerTap in defCDCM
  constant kHysPsStage     : integer := 10;
  constant kDelayPerTap    : integer := 78;     -- delayPerTap of MikumariBlock (7-series, 200 MHz refclk)

  constant kClkPeriod      : time    := 8 ns;   -- 125 MHz
  constant kDivWaitClk     : integer := 100;    -- > divider latency (QI+QF+3 clocks)

  -- DUT ports
  signal clk           : std_logic := '0';
  signal rst           : std_logic := '1';
  signal clear         : std_logic := '0';
  signal stepPsStage   : std_logic_vector(kBitDelayPerTap-1 downto 0) := std_logic_vector(to_unsigned(kDelayPerTap, kBitDelayPerTap));
  signal validAvgPhase : std_logic := '0';
  signal dataAvgPhase  : std_logic_vector(kWidthPhaseAverage-1 downto 0) := (others => '0');
  signal plus          : std_logic;
  signal minus         : std_logic;

  -- ps -> dataAvgPhase (1 period = 2^kWidthFracPhaseAverage, wraps around)
  function ps_to_data(ps : real) return std_logic_vector is
    constant kScale : real := real(2**kWidthFracPhaseAverage);
    variable v      : integer;
  begin
    v := integer(round(ps * kScale / real(kPeriodClockPs)));
    return std_logic_vector(to_unsigned(v mod 2**kWidthFracPhaseAverage, kWidthPhaseAverage));
  end function;

begin

  clk <= not clk after kClkPeriod/2;

  -- DUT --------------------------------------------------------------------
  u_dut : entity mylib.PhaseStepGenerator
    generic map(
      kPeriodClockPs  => kPeriodClockPs,
      kBitDelayPerTap => kBitDelayPerTap,
      kHysPsStage     => kHysPsStage,
      enDebug         => false
    )
    port map(
      stepPsStage   => stepPsStage,
      clear         => clear,
      validAvgPhase => validAvgPhase,
      dataAvgPhase  => dataAvgPhase,
      plus          => plus,
      minus         => minus,
      clk           => clk,
      rst           => rst
    );

  -- stimulus ---------------------------------------------------------------
  -- Stimulus only: inspect plus/minus on the waveform.
  -- The comments show the accumulated phase (ps) and the expected output.
  u_stim : process
    -- Send one average phase sample (1-clock valid pulse) followed by idle cycles.
    procedure send_phase(ps : real) is
    begin
      wait until rising_edge(clk);
      validAvgPhase <= '1';
      dataAvgPhase  <= ps_to_data(ps);
      wait until rising_edge(clk);
      validAvgPhase <= '0';
      for i in 1 to 3 loop
        wait until rising_edge(clk);
      end loop;
    end procedure;

    procedure pulse_clear is
    begin
      wait until rising_edge(clk);
      clear <= '1';
      wait until rising_edge(clk);
      clear <= '0';
    end procedure;

    -- Change stepPsStage and wait for the divider result
    procedure set_step(ps : natural) is
    begin
      stepPsStage <= std_logic_vector(to_unsigned(ps, kBitDelayPerTap));
      for i in 1 to kDivWaitClk loop
        wait until rising_edge(clk);
      end loop;
    end procedure;

  begin
    -- reset
    for i in 1 to 5 loop
      wait until rising_edge(clk);
    end loop;
    rst <= '0';

    -- Just after reset: divider not ready -> no step
    send_phase(  0.0);                            -- base
    send_phase(500.0);                            -- large change, but step disabled
    for i in 1 to kDivWaitClk loop
      wait until rising_edge(clk);
    end loop;
    pulse_clear;

    -- Basic plus / minus (step=78ps, threshold=88ps)
    send_phase(  0.0);                            -- 0 (first sample = base)
    send_phase( 60.0);                            -- 60
    send_phase( 90.0);                            -- 90  -> plus  -> 12
    send_phase( 50.0);                            -- -28
    send_phase(  5.0);                            -- -73
    send_phase(-15.0);                            -- -93 -> minus -> -15

    -- Wrap-around across the phase boundary (7990ps = -10ps)
    send_phase(7990.0);                           -- -10

    -- Large jump -> one step per sample
    send_phase(300.0);                            -- 300 -> plus -> 232
    send_phase(300.0);                            -- 232 -> plus -> 154
    send_phase(300.0);                            -- 154 -> plus -> 76
    send_phase(300.0);                            -- 76

    -- Clear (accumulator reset, next sample = new base)
    pulse_clear;
    send_phase(1000.0);                           -- 0 (new base)
    send_phase(1080.0);                           -- 80
    send_phase(1090.0);                           -- 90 -> plus -> 12

    -- Change step to 156ps (threshold=166ps)
    set_step(156);
    pulse_clear;
    send_phase(  0.0);                            -- 0 (new base)
    send_phase(160.0);                            -- 160
    send_phase(170.0);                            -- 170 -> plus -> 14
    send_phase(  0.0);                            -- -156
    send_phase(-10.0);                            -- -166 -> minus -> -10

    -- step=0 (disabled, accumulator held at 0)
    set_step(0);
    send_phase(  0.0);
    send_phase(200.0);                            -- disabled: no step, acc=0
    set_step(kDelayPerTap);
    send_phase(300.0);                            -- diff 100 -> plus -> 22
    send_phase(300.0);                            -- 22 (200ps during disable is not accumulated)

    -- Slow drift +1ps/sample x 780
    -- plus at 88, 166, 244, ..., 712 (= 88 + 78*8) -> 9 times
    pulse_clear;
    for i in 0 to 780 loop
      wait until rising_edge(clk);
      validAvgPhase <= '1';
      dataAvgPhase  <= ps_to_data(real(i));
      wait until rising_edge(clk);
      validAvgPhase <= '0';
      wait until rising_edge(clk);
    end loop;

    wait;
  end process;

end architecture;
