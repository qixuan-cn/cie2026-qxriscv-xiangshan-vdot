# PotatoPie V4.3 时钟约束：板载 10 MHz 晶振（P11）
create_clock -name clk -period 100 -waveform {0 50} [get_ports {clk}]
