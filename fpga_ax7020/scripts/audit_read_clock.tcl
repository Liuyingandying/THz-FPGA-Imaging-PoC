connect
puts [targets]
targets -set -filter {name =~ "ARM Cortex-A9 MPCore #0"}
puts "ARM_PLL [mrd 0xF8000100]"
puts "FPGA0_CLK [mrd 0xF8000170]"
exit
