# ============================================================================
# build_2x8x32.tcl — THz_2X8X32(2×(8×32) Digital Twin)一键构建(Vivado 2025.2 batch)
#
# 用法(任一 shell,建议从仓库根目录):
#   "E:/vivado/2025.2/Vivado/bin/vivado.bat" -mode batch \
#       -source fpga_ax7020/scripts/build_2x8x32.tcl -nolog -nojournal
#
# 产出:
#   fpga_ax7020/vivado/THz_2X8X32/THz_2X8X32.runs/impl_1/*.bit
#   fpga_ax7020/vivado/THz_2X8X32/hardware_export/THz_2X8X32.xsa
#   fpga_ax7020/vivado/reports/utilization_and_timing.rpt
#
# 结构:PS7(ALINX AX7020 模板 + 已验证 FCLK=102.222MHz)
#       + module reference thz_board_top(含原样复用的 thz_imaging_top 管线)
#       + proc_sys_reset。PL 零用户引脚,无需板级 XDC(与已验证触觉识别工程一致)。
# ============================================================================

set script_dir  [file dirname [file normalize [info script]]]   ;# fpga_ax7020/scripts
set board_dir   [file normalize [file join $script_dir ..]]      ;# fpga_ax7020
set repo_root   [file normalize [file join $board_dir ..]]       ;# 仓库根
set proj_dir    [file join $board_dir vivado THz_2X8X32]
set part        "xc7z020clg400-2"

puts ">> repo_root = $repo_root"

# ----------------------------------------------------------------------------
# 1. 工程与源文件
# ----------------------------------------------------------------------------
create_project -force THz_2X8X32 $proj_dir -part $part

# 板级 RTL(2x8x32 顶层 + ROM + 行窗口寄存器 + 行扫描 wrapper)+ 零修改管线(7 个)
add_files -norecurse [list \
    [file join $board_dir rtl thz_board_top_2x8x32.sv] \
    [file join $board_dir rtl thz_pattern_rom.sv] \
    [file join $board_dir rtl thz_axi_regs_rowwin.sv] \
    [file join $repo_root  rtl thz_row_scanner.sv] \
    [file join $repo_root  rtl thz_input_adapter.sv] \
    [file join $repo_root  rtl thz_offset_calibrator.sv] \
    [file join $repo_root  rtl thz_gain_calibrator.sv] \
    [file join $repo_root  rtl thz_temporal_averager.sv] \
    [file join $repo_root  rtl thz_frame_mapper.sv] \
    [file join $repo_root  rtl thz_frame_buffer.sv] \
    [file join $repo_root  rtl thz_imaging_top.sv] \
]

# $readmemh 初始化文件(demo2x8x32 数字样机专用表,V4-Demo 位级配套)
add_files -norecurse [list \
    [file join $board_dir mem2 pattern_tju_2x8x32.hex] \
    [file join $board_dir mem2 dark32.hex] \
    [file join $board_dir mem2 gain32.hex] \
    [file join $board_dir mem2 cmap32.hex] \
]
set_property file_type {Memory File} [get_files *.hex]

# module reference 要求顶层文件为 Verilog 类型(本文件本身兼容 Verilog-2001)
set_property file_type {Verilog} [get_files thz_board_top_2x8x32.sv]

update_compile_order -fileset sources_1

# ----------------------------------------------------------------------------
# 2. Block Design:PS7 + proc_sys_reset + thz_board_top(module reference)
# ----------------------------------------------------------------------------
create_bd_design "thz_system"

create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 processing_system7_0
source [file join $board_dir ip ps_config_alinx.tcl]
set_ps_config processing_system7_0
# 与已验证工程(触觉识别 fc_lif_system)一致:FCLK_CLK0 = 102.222222 MHz,
# 并启用 M_AXI_GP0、关闭用不到的 HP0(ALINX 模板默认 HP0=1 供 DDR 读演示用)
set_property -dict [list \
    CONFIG.PCW_CLK0_FREQ {102222221} \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_USE_M_AXI_GP1 {0} \
    CONFIG.PCW_USE_S_AXI_HP0 {0} \
] [get_bd_cells processing_system7_0]

create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset proc_sys_reset_0
# 无 MMCM:dcm_locked 用常量 1(此前误接 peripheral_aresetn 自身,
# 复位期间 0 -> locked 0 -> 复位永不释放,PL 死锁,AXI 从机不应答)
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant xlconstant_locked
set_property -dict [list CONFIG.CONST_VAL {1} CONFIG.CONST_WIDTH {1}] \
    [get_bd_cells xlconstant_locked]

# 手写 RTL 以 module reference 方式进入 BD(S_AXI_* / ACLK / ARESETN 命名
# 触发 AXI4-Lite slave 接口推断)
create_bd_cell -type module -reference thz_board_top_2x8x32 thz_board_top_0

# 时钟 / 复位
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0]       [get_bd_pins thz_board_top_0/ACLK]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0]       [get_bd_pins processing_system7_0/M_AXI_GP0_ACLK]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0]       [get_bd_pins proc_sys_reset_0/slowest_sync_clk]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N]   [get_bd_pins proc_sys_reset_0/ext_reset_in]
connect_bd_net [get_bd_pins proc_sys_reset_0/peripheral_aresetn]  [get_bd_pins thz_board_top_0/ARESETN]
connect_bd_net [get_bd_pins xlconstant_locked/dout]               [get_bd_pins proc_sys_reset_0/dcm_locked]

# AXI4-Lite:PS M_AXI_GP0(AXI3)-> 协议转换 -> thz_board_top S_AXI(AXI4LITE)
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter axi_protocol_converter_0
connect_bd_intf_net [get_bd_intf_pins axi_protocol_converter_0/S_AXI] \
    [get_bd_intf_pins processing_system7_0/M_AXI_GP0]
connect_bd_intf_net [get_bd_intf_pins thz_board_top_0/S_AXI] \
    [get_bd_intf_pins axi_protocol_converter_0/M_AXI]
connect_bd_net [get_bd_pins axi_protocol_converter_0/aclk]    [get_bd_pins processing_system7_0/FCLK_CLK0]
connect_bd_net [get_bd_pins axi_protocol_converter_0/aresetn] [get_bd_pins proc_sys_reset_0/peripheral_aresetn]

assign_bd_address
validate_bd_design
save_bd_design

make_wrapper -files [get_files thz_system.bd] -top
set wrapper [file join $proj_dir THz_2X8X32.gen sources_1 bd thz_system \
                 hdl thz_system_wrapper.v]
add_files -norecurse -fileset sources_1 [list $wrapper]
set_property top thz_system_wrapper [current_fileset]
update_compile_order -fileset sources_1

# ----------------------------------------------------------------------------
# 3. 综合 / 实现 / Bitstream
# ----------------------------------------------------------------------------
set_property strategy Performance_Explore [get_runs impl_1]
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "ERROR: synth_1 failed"
}
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "ERROR: impl_1 failed"
}

# ----------------------------------------------------------------------------
# 4. 报告与硬件导出
# ----------------------------------------------------------------------------
open_run impl_1
set rpt_dir [file join $board_dir vivado reports]
file mkdir $rpt_dir
report_utilization -file [file join $rpt_dir utilization_and_timing.rpt]
report_timing_summary -delay_type max -file [file join $rpt_dir timing_summary.rpt] -append
close_design

set hw_dir [file join $proj_dir hardware_export]
file mkdir $hw_dir
write_hw_platform -fixed -include_bit -force \
    [file join $hw_dir THz_2X8X32.xsa]

puts ">> BUILD DONE"
puts ">> bit: [glob [file join $proj_dir THz_2X8X32.runs impl_1 *.bit]]"
puts ">> xsa: [file join $hw_dir THz_2X8X32.xsa]"
