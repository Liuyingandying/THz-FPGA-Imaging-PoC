# ============================================================================
# build_sw.tcl — ARM 侧应用构建(Vitis 2025.2 Unified IDE, xsct batch)
#
# 前置:Vivado 已导出 XSA
#   fpga_ax7020/vivado/THz_FPGA_AX7020/hardware_export/THz_FPGA_AX7020.xsa
#
# 用法:
#   "E:/vivado/2025.2/Vitis/bin/xsct.bat" fpga_ax7020/sw/build_sw.tcl
#
# 产出:
#   fpga_ax7020/sw/workspace/thz_uart_app/build|Debug/thz_uart_app.elf
#   fpga_ax7020/sw/workspace/thz_fsbl/...         (JTAG 启动用 FSBL)
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]     ;# fpga_ax7020/sw
set board_dir  [file normalize [file join $script_dir ..]]
set xsa        [file join $board_dir vivado THz_FPGA_AX7020 \
                    hardware_export THz_FPGA_AX7020.xsa]
set ws         [file join $script_dir workspace]

if {![file exists $xsa]} {
    error "ERROR: XSA not found: $xsa (run build_thz_ax7020.tcl first)"
}

file mkdir $ws
setws $ws
platform create -name thz_ax7020_plat -hw $xsa -proc ps7_cortexa9_0 -os standalone
platform generate
# 平台自带 FSBL(JTAG 启动用):
#   <ws>/thz_ax7020_plat/export/thz_ax7020_plat/sw/thz_ax7020_plat/boot/fsbl.elf

# --- 主应用:空模板 + 直接覆盖 main.c(确定性,不依赖 importsources 行为) ---
app create -name thz_uart_app -platform thz_ax7020_plat -domain standalone_domain \
    -template "Empty Application(C)"
file copy -force [file join $script_dir main.c] \
    [file join $ws thz_uart_app src main.c]
app build -name thz_uart_app

# --- 报告 ELF 位置 ---
puts ">> SW BUILD DONE, ELFs:"
puts "   fsbl: [file join $ws thz_ax7020_plat export thz_ax7020_plat sw thz_ax7020_plat boot fsbl.elf]"
set elves [glob -nocomplain [file join $ws * build *.elf] \
                           [file join $ws * Debug *.elf]]
foreach e $elves { puts "   $e" }
