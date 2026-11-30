library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

library xpm;
use xpm.vcomponents.all;

library mylib;
use mylib.defPhase.all;

entity PhaseStepGenerator is
  generic(
    -- Clock period
    kPeriodClockPs  : positive := 8000;

    -- phase stage
    kBitDelayPerTap : positive := 16;   -- width of stepPsStage (= kBitDelayPerTap in defCDCM)
    kHysPsStage     : natural  := 10;
    
    -- DEBUG --
    enDebug         : boolean  := false
  );
  port
  (
    -- Phase step size (unit: ps, connect to delayPerTap of MikumariBlock)
    stepPsStage   : in  std_logic_vector(kBitDelayPerTap-1 downto 0);

    -- Accumulator clear
    clear         : in  std_logic;
    
    -- Detected average phase input
    validAvgPhase : in  std_logic;
    dataAvgPhase  : in  std_logic_vector(kWidthPhaseAverage-1 downto 0);

    -- Detected accumulated phase shift
    plus          : out std_logic;
    minus         : out std_logic;

    -- Clock and reset
    clk           : in  std_logic;
    rst           : in  std_logic
  );
end PhaseStepGenerator;

architecture RTL of PhaseStepGenerator is
  signal reg_clear      : std_logic;
  signal reg_valid_phase: std_logic;
  
  signal phase_base     : signed(kWidthPhaseAverage+1 downto 0);

  signal acc_ready      : std_logic := '0';
  signal acc_phase      : signed(phase_base'range)  := (others=>'0');

  constant phase_base_range_1by2 : signed(phase_base'range) :=
    shift_left(to_signed(1, phase_base'length), kWidthFracPhaseAverage-1);
  constant phase_base_range      : signed(phase_base'range) :=
    shift_left(to_signed(1, phase_base'length), kWidthFracPhaseAverage);
  
  -- ps -> phase conversion by divider: phase = ps / kPeriodClockPs (fixed point, 2^kWidthFracPhaseAverage = 1 period)
  constant kWidthDivData    : natural := kBitDelayPerTap+1;          -- dividend/divisor width (+1 bit for step+hys)
  constant kWidthDivQuoInt  : natural := kWidthDivData;              -- integer bits of quotient (must be equal to DW)
  constant kWidthDivQuoFrac : natural := kWidthFracPhaseAverage+1;   -- fractional bits of quotient (+1 bit for rounding)

  component UdivFixedSeq is
    generic(
      DW : integer;
      QI : integer;
      QF : integer
    );
    port(
      clk                : in  std_logic;
      rst                : in  std_logic;
      s_axis_tvalid      : in  std_logic;
      s_axis_tready      : out std_logic;
      s_axis_dividend    : in  std_logic_vector(DW-1 downto 0);
      s_axis_divisor     : in  std_logic_vector(DW-1 downto 0);
      m_axis_tvalid      : out std_logic;
      m_axis_tready      : in  std_logic;
      m_axis_div_by_zero : out std_logic;
      m_axis_q_int       : out std_logic_vector(QI-1 downto 0);
      m_axis_q_frac      : out std_logic_vector(QF-1 downto 0);
      m_axis_remainder   : out std_logic_vector(DW-1 downto 0)
    );
  end component;

  signal div_divisor        : std_logic_vector(kWidthDivData-1 downto 0);
  signal div_dividend_step  : std_logic_vector(kWidthDivData-1 downto 0);
  signal div_dividend_hys   : std_logic_vector(kWidthDivData-1 downto 0);
  signal quo_int_step       : std_logic_vector(kWidthDivQuoInt-1 downto 0);
  signal quo_frac_step      : std_logic_vector(kWidthDivQuoFrac-1 downto 0);
  signal quo_int_hys        : std_logic_vector(kWidthDivQuoInt-1 downto 0);
  signal quo_frac_hys       : std_logic_vector(kWidthDivQuoFrac-1 downto 0);

  signal stage_range          : signed(phase_base'range);
  signal stage_range_with_hys : signed(phase_base'range);
  signal step_enable          : std_logic;
  
  -- debug --
  attribute mark_debug : boolean;
  attribute mark_debug  of phase_base       : signal is enDebug;
  attribute mark_debug  of acc_ready        : signal is enDebug;
  attribute mark_debug  of acc_phase        : signal is enDebug;
  
  signal reg_phase_diff : signed(phase_base'range);
  signal reg_phase_acc  : signed(phase_base'range);

begin

  -- step size (ps -> phase) -------------------------------------------------
  div_divisor       <= std_logic_vector(to_unsigned(kPeriodClockPs, kWidthDivData));
  div_dividend_step <= std_logic_vector(resize(unsigned(stepPsStage), kWidthDivData));
  div_dividend_hys  <= std_logic_vector(resize(unsigned(stepPsStage), kWidthDivData) + kHysPsStage);

  u_div_step : UdivFixedSeq
    generic map(
      DW => kWidthDivData,
      QI => kWidthDivQuoInt,
      QF => kWidthDivQuoFrac
    )
    port map(
      clk                => clk,
      rst                => rst,
      s_axis_tvalid      => '1',
      s_axis_tready      => open,
      s_axis_dividend    => div_dividend_step,
      s_axis_divisor     => div_divisor,
      m_axis_tvalid      => open,
      m_axis_tready      => '1',
      m_axis_div_by_zero => open,
      m_axis_q_int       => quo_int_step,
      m_axis_q_frac      => quo_frac_step,
      m_axis_remainder   => open
    );

  u_div_hys : UdivFixedSeq
    generic map(
      DW => kWidthDivData,
      QI => kWidthDivQuoInt,
      QF => kWidthDivQuoFrac
    )
    port map(
      clk                => clk,
      rst                => rst,
      s_axis_tvalid      => '1',
      s_axis_tready      => open,
      s_axis_dividend    => div_dividend_hys,
      s_axis_divisor     => div_divisor,
      m_axis_tvalid      => open,
      m_axis_tready      => '1',
      m_axis_div_by_zero => open,
      m_axis_q_int       => quo_int_hys,
      m_axis_q_frac      => quo_frac_hys,
      m_axis_remainder   => open
    );

  -- round off the extra fractional bit
  stage_range          <= signed(resize(shift_right(unsigned(quo_int_step & quo_frac_step) + 1, 1), phase_base'length));
  stage_range_with_hys <= signed(resize(shift_right(unsigned(quo_int_hys  & quo_frac_hys ) + 1, 1), phase_base'length));
  -- disable step output until the step size becomes valid (after reset, delayPerTap=0)
  step_enable          <= '0' when stage_range = 0 else '1';

  -- reg
  u_reg_process : process(clk)
  begin
    if rising_edge(clk) then
      reg_valid_phase <= validAvgPhase;
      reg_clear       <= clear;
    end if;
  end process;
  
  -- acc
  u_acc_process : process(clk)
    variable phase_diff : signed(phase_base'range);
    variable phase_acc  : signed(phase_base'range);
  begin
    if rising_edge(clk) then
      if (rst='1' or (clear='1' and reg_clear='0')) then
        acc_ready   <= '0';
        acc_phase   <= (others=>'0');
        plus        <='0';
        minus       <='0';
      elsif (validAvgPhase='1' and reg_valid_phase='0') then
        acc_ready   <= '1';
        phase_base  <= signed("00" & dataAvgPhase);
        -- calculate phase_diff
        if (acc_ready='0') then
          phase_diff  := (others=>'0'); 
        else
          phase_diff  := signed("00" & dataAvgPhase) - phase_base; 
        end if;
        -- modulate phase_diff
        if (phase_diff > phase_base_range_1by2) then
          phase_diff  := phase_diff - phase_base_range;
        elsif (phase_diff < -phase_base_range_1by2) then
          phase_diff  := phase_diff + phase_base_range;
        end if;
        phase_acc := acc_phase+phase_diff;
        -- check stage
        if (step_enable='0') then
          acc_phase <= (others=>'0');
          plus  <='0';
          minus <='0';
        elsif (phase_acc >= stage_range_with_hys) then
          acc_phase <= phase_acc-stage_range;
          plus  <='1';
          minus <='0';
        elsif (phase_acc <= -stage_range_with_hys) then
          acc_phase <= phase_acc+stage_range;
          plus  <='0';
          minus <='1';
        else
          acc_phase <= phase_acc;
          plus  <='0';
          minus <='0';
        end if;
        reg_phase_diff <= phase_diff;
        reg_phase_acc  <= phase_acc;
      else
        plus  <='0';
        minus <='0';
      end if;
    end if;
  end process;
  
end RTL;
