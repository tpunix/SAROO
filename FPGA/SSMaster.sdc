#**************************************************************
# Time Information
#**************************************************************
set_time_format -unit ns -decimal_places 3


#**************************************************************
# Create Clock
#**************************************************************
# 1. 板载 50 MHz 主时钟
create_clock -name {CLK_50M} -period 20.000 -waveform {0.000 10.000} [get_ports {CLK_50M}]

# 2. 推导 mainpll 生成时钟:
#    - _mpll|altpll_component|auto_generated|pll1|clk[0] : 100 MHz, 0 deg   (mclk)
#    - _mpll|altpll_component|auto_generated|pll1|clk[1] : 100 MHz, 252 deg (sdclk -> SD_CLK, 7000ps)
derive_pll_clocks

# 3. STM32 FSMC 地址锁存脉冲 (与板载 50MHz 完全异步)
#    10 ns 周期仅用于最小脉宽检查，跨时钟域同步检查由下方例外约束处理
create_clock -name {ST_ALE} -period 10.000 -waveform {0.000 5.000} [get_ports {ST_ALE}]

# 4. 输出给外部 SDRAM 颗粒的时钟
create_generated_clock -name {SD_CLK_OUT} \
    -source [get_pins {_mpll|altpll_component|auto_generated|pll1|clk[1]}] \
    [get_ports {SD_CLK}]


#**************************************************************
# Create Clock Uncertainty
#**************************************************************
# 自动计算 Cyclone IV E PLL 抖动与时钟不确定度
derive_clock_uncertainty


#**************************************************************
# SDRAM I/O Timing Constraints (MT48LC32M16A2-75 @ 100MHz, CL=2)
#**************************************************************
# 板上走线估算 (FPGA 与 SDRAM 紧邻布局):
#   t_clk_board : 0.100 ~ 0.200 ns
#   t_dat_board : 0.100 ~ 0.200 ns
# 颗粒规格 (MT48LC32M16A2-75, CL=2):
#   输出到颗粒: tSU = 1.500 ns, tH = 0.800 ns
#   颗粒读返回: tAC(CL=2) max = 6.000 ns, tOH min = 2.700 ns

set sdram_tSU        1.500
set sdram_tH         0.800
set sdram_tAC_max    6.000
set sdram_tOH_min    2.700
set sdram_brd_max    0.200
set sdram_brd_min    0.100
set sdram_clk_max    0.200
set sdram_clk_min    0.100

set sdram_out_max [expr {$sdram_tSU + $sdram_brd_max - $sdram_clk_min}]
set sdram_out_min [expr {-$sdram_tH + $sdram_brd_min - $sdram_clk_max}]

set sdram_in_max  [expr {$sdram_tAC_max + $sdram_clk_max + $sdram_brd_max}]
set sdram_in_min  [expr {$sdram_tOH_min + $sdram_clk_min + $sdram_brd_min}]

set sdram_out_ports [get_ports {SD_CKE SD_CS SD_RAS SD_CAS SD_WE SD_ADDR[*] SD_BA[*] SD_DQM[*] SD_DQ[*]}]

set_output_delay -clock {SD_CLK_OUT} -max $sdram_out_max $sdram_out_ports
set_output_delay -clock {SD_CLK_OUT} -min $sdram_out_min $sdram_out_ports

set_input_delay  -clock {SD_CLK_OUT} -max $sdram_in_max [get_ports {SD_DQ[*]}]
set_input_delay  -clock {SD_CLK_OUT} -min $sdram_in_min [get_ports {SD_DQ[*]}]

# 读路径多周期约束:
#   SD_CLK_OUT (252 deg = 7ns) 在 T1 沿推出数据，经 tAC (~6ns) 后到达 FPGA，
#   由下一拍 mclk (clk[0] = 20ns) 的 IOE 输入寄存器 cmd_dout 采样:
#     - Setup: Launch 7ns -> Latch 20ns (Relationship = 13.000ns)
#     - Hold (默认 0): Launch 17ns (T2 沿 + tOH) -> Latch 20ns (Relationship = +3.000ns)
set_multicycle_path -setup -end 2 \
    -from [get_clocks {SD_CLK_OUT}] \
    -to [get_clocks {_mpll|altpll_component|auto_generated|pll1|clk[0]}]


#**************************************************************
# Set Clock Groups / CDC Exceptions
#**************************************************************
# 1. 仅切断异步握手控制路径 (ale_ack 异步清零 ale_set，以及 ale_set -> ale_sync 两级同步第一级采样)
set_false_path -from [get_registers {ale_ack}] -to [get_registers {ale_set}]
set_false_path -from [get_registers {ale_set}] -to [get_registers {ale_sync}]

# 2. ST_ALE -> mclk 的地址/片选数据通道：不做同步 Hold 检查，但限制最大延迟防止跑输 ale_pulse
#    注：两级同步后有效窗口 >= 20 ns；TimeQuest 会计入约 -2.88 ns 时钟偏斜，15.0 ns 约束留足 ~5 ns 安全裕量
set_false_path -hold -from [get_clocks {ST_ALE}] \
    -to [get_clocks {_mpll|altpll_component|auto_generated|pll1|clk[0]}]
set_max_delay 15.000 -from [get_clocks {ST_ALE}] \
    -to [get_clocks {_mpll|altpll_component|auto_generated|pll1|clk[0]}]


#**************************************************************
# Set False Path (纯异步复位、静态配置及调试引脚)
#**************************************************************
# NRESET = ST_GPIO0，异步复位输入
set_false_path -from [get_ports {ST_GPIO0}]

# 调试 LED 与固定拉高的 PSRAM_CS
set_false_path -to [get_ports {LED0 LED1 PSRAM_CS}]
