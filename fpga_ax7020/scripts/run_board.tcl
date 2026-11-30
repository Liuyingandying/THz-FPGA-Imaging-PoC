# ============================================================================
# run_board.tcl — AX7020 板级下载(xsct batch)
#
# 流程 = Vitis GUI 调试 standalone 应用的标准动作(UG1165 JTAG boot):
#   JTAG 连接 -> 烧写 PL bit -> 复位处理器 -> ps7_init(时钟/DDR/MIO/UART)
#   -> 下载 thz_uart_app.elf -> 运行
#
# 不经过 FSBL:FSBL con 后会寻找 QSPI boot 镜像,板上若有旧演示镜像会
# 劫持流程(2026-09-17 调试实录,见 docs/BOARD_DEBUG_LOG.md)。
#
# 用法:
#   "E:/vivado/2025.2/Vitis/bin/xsct.bat" fpga_ax7020/scripts/run_board.tcl
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]
set board_dir  [file normalize [file join $script_dir ..]]
set ws         [file join $board_dir sw workspace]
set bit        [glob -nocomplain [file join $board_dir vivado THz_FPGA_AX7020 \
                   THz_FPGA_AX7020.runs impl_1 *.bit]]

if {[llength $bit] == 0} { error "ERROR: bitstream not found (build first)" }
set bit [lindex $bit 0]

proc find_elf {app} {
    set board_dir [file normalize [file join [file dirname [info script]] ..]]
    set cands [list \
        [file join $board_dir sw $app.elf]]
    foreach ws [list [file join $board_dir sw workspace]] {
        lappend cands [file join $ws $app build $app.elf] \
                      [file join $ws $app Debug $app.elf] \
                      [file join $ws $app _ide Debug $app.elf]
    }
    foreach c $cands {
        if {[file exists $c]} { return $c }
    }
    error "ERROR: elf for $app not found (tried: $cands)"
}

set ps7_init [file join $ws thz_ax7020_plat hw ps7_init.tcl]
set app_elf  [find_elf thz_uart_app]

puts ">> bit      : $bit"
puts ">> ps7_init : $ps7_init"
puts ">> app      : $app_elf"

connect
targets -set -filter {name =~ "ARM Cortex-A9 MPCore #0"}

# 2) 先复位处理器:断电后 BootROM 可能已从 QSPI 启动旧镜像,必须让核先进
#    复位态(无任何软件在跑),随后的 PL 烧写(内含 PS7 块的 SLCR 重写)
#    才不会踩在旧程序的未完成总线事务上 —— 旧顺序曾三次把 DAP 拖死
#    (docs/BOARD_DEBUG_LOG.md)。
rst -processor
after 500
puts ">> processor reset"

# 1) PL:JTAG 烧写 bitstream
fpga $bit
after 2000
puts ">> FPGA bitstream programmed"

# 3) PS 配置:ps7_init(时钟/DDR/MIO/UART,与 Vitis 调试器一致)
source $ps7_init
ps7_init
ps7_post_config
puts ">> ps7_init applied"

# 4) 下载并运行应用(此时 UART 横幅应立即出现在 COM5)
dow $app_elf
con
puts ">> thz_uart_app running."
puts ">> IMMEDIATELY: python tools/serial_frame_logger.py --port COM5 --seconds 8 --verify"
puts ">> NOTE: 禁止对 0x40000000(PL AXI)做 stop+mrd —— FCLK/PL 未就绪时该事务"
puts ">>       永久停等并把 DAP 拖死(需断电重启恢复),详见 docs/BOARD_DEBUG_LOG.md。"
