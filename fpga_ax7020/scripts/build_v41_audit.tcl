# Isolated V4.1 audit build. Never overwrites the historical THz_2X8X32 project.
# vivado -mode batch -source fpga_ax7020/scripts/build_v41_audit.tcl -tclargs \
#   <source_map|tju|metal_defect|moving_target> <fresh_outputdir> <memdir> \
#   <source_manifest> [pl|board] [python_path] [audit_enable] [minimum_ram_gb]
#
# PL: existing board top without PS7; funcsim top is v41_pl_debug_top.
# Board: existing PS7 configuration copied without clock changes. Metadata says
# 102.222 MHz while PS7 generated constraint/register settings imply 153.333 MHz;
# preserve both for the discriminating experiment and report the discrepancy.

proc require_file {path} {
    if {![file isfile $path]} { error "Required file missing: $path" }
}
proc checked_run {run_name} {
    wait_on_run $run_name
    set progress [get_property PROGRESS [get_runs $run_name]]
    set status [get_property STATUS [get_runs $run_name]]
    if {$progress ne "100%" || ![string match "*Complete*" $status]} {
        error "$run_name failed: progress=$progress status=$status"
    }
}
proc audit_build {} {
    global argv
    if {[llength $argv] < 4 || [llength $argv] > 8} {
        error "Usage: scene fresh_outputdir memdir source_manifest ?pl|board? ?python? ?audit_enable? ?minimum_ram_gb?"
    }
    set scene [lindex $argv 0]
    if {$scene ni {source_map tju metal_defect moving_target}} { error "Unsupported scene: $scene" }
    set out [file normalize [lindex $argv 1]]
    set memdir [file normalize [lindex $argv 2]]
    set source_manifest [file normalize [lindex $argv 3]]
    set mode [expr {[llength $argv] > 4 ? [lindex $argv 4] : "pl"}]
    if {$mode ni {pl board}} { error "Unsupported mode: $mode" }
    set python [expr {[llength $argv] > 5 ? [lindex $argv 5] : "E:/conda/python.exe"}]
    set audit_enable [expr {[llength $argv] > 6 ? [lindex $argv 6] : 0}]
    if {$audit_enable ni {0 1}} { error "audit_enable must be 0 or 1" }
    set minimum_ram [expr {[llength $argv] > 7 ? [lindex $argv 7] : 3.0}]
    if {![string is double -strict $minimum_ram] || $minimum_ram <= 0} { error "Invalid minimum_ram_gb" }
    if {[file exists $out]} { error "Output directory must be new; preserving existing evidence: $out" }
    set script [file normalize [info script]]
    # info script is empty inside a proc on some Tcl runtimes; assigned globally.
    global audit_script_path
    set script $audit_script_path
    set board_dir [file normalize [file join [file dirname $script] ..]]
    set root [file normalize [file join $board_dir ..]]
    set manifest_tool [file join $root tools audit_manifest.py]
    set top [expr {$mode eq "pl" ? "thz_board_top_2x8x32" : "thz_system_wrapper"}]
    set pattern_name [expr {$scene eq "source_map" ? "pattern_source_map.hex" : "pattern_${scene}_2x8x32.hex"}]
    set pattern [file join $memdir $pattern_name]
    set dark [file join $memdir dark32.hex]
    set gain [file join $memdir gain32.hex]
    set cmap [file join $memdir cmap32.hex]
    foreach path [list $python $manifest_tool $source_manifest $pattern $dark $gain $cmap] { require_file $path }
    set rtl [list \
        [file join $board_dir rtl thz_board_top_2x8x32.sv] \
        [file join $board_dir rtl thz_pattern_rom.sv] \
        [file join $board_dir rtl thz_axi_regs_rowwin.sv]]
    foreach name {thz_row_scanner thz_input_adapter thz_offset_calibrator thz_gain_calibrator thz_temporal_averager thz_frame_mapper thz_frame_buffer thz_imaging_top} {
        lappend rtl [file join $root rtl ${name}.sv]
    }
    set verify_command [list $python $manifest_tool verify $source_manifest --require-top $top --require-param AUDIT_ENABLE=$audit_enable]
    foreach path [concat $rtl [list $script $pattern $dark $gain $cmap]] {
        require_file $path
        lappend verify_command --require-file $path
    }
    puts [exec {*}$verify_command 2>@1]
    # The preflight records actual RAM threshold, input hashes, version, locks,
    # and process inventory. Run it before creating a Vivado project.
    set preflight [list powershell.exe -NoProfile -ExecutionPolicy Bypass -File \
        [file join $root scripts preflight_vivado.ps1] -RepoRoot $root \
        -BuildScript $script -ExpectedTop $top -ExpectedModule thz_board_top_2x8x32 \
        -MemoryDirectory $memdir -PatternFile $pattern_name -OutputDirectory $out \
        -SourceManifest $source_manifest -PythonPath $python \
        -MinimumAvailableRamGB $minimum_ram -ReportPath [file join $out preflight.json] \
        -ParentBuildProcessId [pid]]
    puts [exec {*}$preflight 2>@1]
    set project_dir [file join $out project]
    create_project THz_V41_AUDIT $project_dir -part xc7z020clg400-2
    set_param general.maxThreads 1
    add_files -norecurse $rtl
    add_files -norecurse [list $pattern $dark $gain $cmap]
    set_property file_type {Memory File} [get_files *.hex]
    set_property top $top [current_fileset]
    update_compile_order -fileset sources_1
    set n_images [expr {$scene eq "moving_target" ? 4 : 1}]
    set generics [list "PATTERN_FILE=\"$pattern\"" "DARK_FILE=\"$dark\"" \
                       "GAIN_FILE=\"$gain\"" "MAP_FILE=\"$cmap\"" \
                       "AUDIT_ENABLE=$audit_enable" "N_IMAGES=$n_images"]
    if {$mode eq "pl"} {
        # Original top and original data path; only the exported module is renamed.
        set_property top thz_board_top_2x8x32 [current_fileset]
        synth_design -top thz_board_top_2x8x32 -part xc7z020clg400-2 -mode out_of_context -generic $generics
        report_utilization -hierarchical -file [file join $out utilization_synth.rpt]
        write_checkpoint [file join $out pl_synth.dcp]
        write_verilog -mode funcsim -rename_top v41_pl_debug_top [file join $out v41_pl_debug_top.v]
        set artifacts [list --file [file join $out pl_synth.dcp] --file [file join $out v41_pl_debug_top.v] --file [file join $out utilization_synth.rpt]]
    } else {
        set_property file_type {Verilog} [get_files thz_board_top_2x8x32.sv]
        create_bd_design thz_system
        create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 processing_system7_0
        source [file join $board_dir ip ps_config_alinx.tcl]
        set_ps_config processing_system7_0
        # Preserve current clock-generation AND metadata for this experiment.
        set_property -dict [list CONFIG.PCW_CLK0_FREQ {102222221} CONFIG.PCW_USE_M_AXI_GP0 {1} \
            CONFIG.PCW_USE_M_AXI_GP1 {0} CONFIG.PCW_USE_S_AXI_HP0 {0}] [get_bd_cells processing_system7_0]
        create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset proc_sys_reset_0
        create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant xlconstant_locked
        set_property -dict [list CONFIG.CONST_VAL {1} CONFIG.CONST_WIDTH {1}] [get_bd_cells xlconstant_locked]
        create_bd_cell -type module -reference thz_board_top_2x8x32 thz_board_top_0
        set n_images [expr {$scene eq "moving_target" ? 4 : 1}]
        set_property -dict [list CONFIG.PATTERN_FILE $pattern CONFIG.DARK_FILE $dark \
            CONFIG.GAIN_FILE $gain CONFIG.MAP_FILE $cmap CONFIG.AUDIT_ENABLE $audit_enable \
            CONFIG.N_IMAGES $n_images] [get_bd_cells thz_board_top_0]
        foreach pin {thz_board_top_0/ACLK processing_system7_0/M_AXI_GP0_ACLK proc_sys_reset_0/slowest_sync_clk} {
            connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] [get_bd_pins $pin]
        }
        connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N] [get_bd_pins proc_sys_reset_0/ext_reset_in]
        connect_bd_net [get_bd_pins proc_sys_reset_0/peripheral_aresetn] [get_bd_pins thz_board_top_0/ARESETN]
        connect_bd_net [get_bd_pins xlconstant_locked/dout] [get_bd_pins proc_sys_reset_0/dcm_locked]
        create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter axi_protocol_converter_0
        connect_bd_intf_net [get_bd_intf_pins axi_protocol_converter_0/S_AXI] [get_bd_intf_pins processing_system7_0/M_AXI_GP0]
        connect_bd_intf_net [get_bd_intf_pins thz_board_top_0/S_AXI] [get_bd_intf_pins axi_protocol_converter_0/M_AXI]
        connect_bd_net [get_bd_pins axi_protocol_converter_0/aclk] [get_bd_pins processing_system7_0/FCLK_CLK0]
        connect_bd_net [get_bd_pins axi_protocol_converter_0/aresetn] [get_bd_pins proc_sys_reset_0/peripheral_aresetn]
        assign_bd_address
        validate_bd_design
        save_bd_design
        make_wrapper -files [get_files thz_system.bd] -top
        set wrapper [file join $project_dir THz_V41_AUDIT.gen sources_1 bd thz_system hdl thz_system_wrapper.v]
        if {![file isfile $wrapper]} { error "wrapper not generated: $wrapper" }
        add_files -norecurse -fileset sources_1 [list $wrapper]
        set_property top thz_system_wrapper [current_fileset]
        update_compile_order -fileset sources_1
        set_property strategy Performance_Explore [get_runs impl_1]
        launch_runs synth_1 -jobs 1
        checked_run synth_1
        launch_runs impl_1 -to_step write_bitstream -jobs 1
        checked_run impl_1
        open_run impl_1
        report_utilization -hierarchical -file [file join $out utilization_routed.rpt]
        report_timing_summary -delay_type min_max -report_unconstrained -file [file join $out timing_routed.rpt]
        report_clocks -file [file join $out clocks_routed.rpt]
        write_checkpoint [file join $out routed.dcp]
        write_hw_platform -fixed -include_bit [file join $out THz_V41_AUDIT.xsa]
        set bits [glob -nocomplain [file join $project_dir THz_V41_AUDIT.runs impl_1 *.bit]]
        if {[llength $bits] != 1} { error "Expected one bitstream, found [llength $bits]" }
        set psinit [file join $project_dir THz_V41_AUDIT.gen sources_1 bd thz_system ip thz_system_processing_system7_0_0 ps7_init.tcl]
        require_file $psinit
        set artifacts [list --bit [lindex $bits 0] --file [file join $out THz_V41_AUDIT.xsa] \
            --file $psinit --file [file join $out timing_routed.rpt] --file [file join $out clocks_routed.rpt]]
        puts "CLOCK AUDIT: configured metadata=102222221 Hz; preserve FPGA0 peripheral=150 MHz request, ARM PLL FBDIV46/DIV0=10/DIV1=1; inspect clocks_routed.rpt and generated ps7_init.tcl."
    }
    set manifest_command [concat [list $python $manifest_tool create --kind build --root $root \
        --top $top --tool-version [version -short] --parent $source_manifest \
        --output [file join $out build_manifest.json]] $artifacts]
    puts [exec {*}$manifest_command 2>@1]
    puts "BUILD PASS: scene=$scene mode=$mode audit_enable=$audit_enable output=$out minimum_ram_gb=$minimum_ram"
}
set audit_script_path [file normalize [info script]]
if {[catch {audit_build} message options]} {
    puts stderr "BUILD FAIL: $message"
    if {[dict exists $options -errorinfo]} { puts stderr [dict get $options -errorinfo] }
    exit 1
}
exit 0
