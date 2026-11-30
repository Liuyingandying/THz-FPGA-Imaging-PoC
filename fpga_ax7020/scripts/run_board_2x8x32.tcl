# ============================================================================
# run_board_2x8x32.tcl — 2×(8×32) Digital Twin 板级下载(xsct batch, V4.1)
#
# 与 run_board.tcl 相同的 v3 流程(rst-processor → fpga → ps7_init → dow → con),
# 仅指向新工程的 bitstream 与新 ARM 应用:
#   bit: fpga_ax7020/vivado/THz_2X8X32/THz_2X8X32.runs/impl_1/*.bit
#   elf: fpga_ax7020/sw/thz_uart_2x8x32.elf
# ps7_init 复用既有平台(PS 配置未变)。
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]
set board_dir  [file normalize [file join $script_dir ..]]
set bit        [glob -nocomplain [file join $board_dir vivado THz_2X8X32 \
                   THz_2X8X32.runs impl_1 *.bit]]
if {[llength $bit] == 0} { error "ERROR: THz_2X8X32 bitstream not found" }
set bit [lindex $bit 0]
set app_elf [file join $board_dir sw thz_uart_2x8x32.elf]
if {![file exists $app_elf]} { error "ERROR: thz_uart_2x8x32.elf not found" }
set ws [file join $board_dir sw workspace]
set ps7_init [file join $ws thz_ax7020_plat hw ps7_init.tcl]

puts ">> bit      : $bit"
puts ">> ps7_init : $ps7_init"
puts ">> app      : $app_elf"

connect
targets -set -filter {name =~ "ARM Cortex-A9 MPCore #0"}
rst -processor
after 500
puts ">> processor reset"

fpga $bit
after 2000
puts ">> FPGA bitstream programmed (THz_2X8X32)"

source $ps7_init
ps7_init
ps7_post_config
puts ">> ps7_init applied"

dow $app_elf
con
puts ">> thz_uart_2x8x32 running."
puts ">> NEXT: python tools/board_2x8x32_loop.py --port COM14 --gate 100"
