# Current BIT stays loaded. Isolated ELF validates P9/P10/P11 ordering.
set root [file normalize [file join [file dirname [info script]] ../..]]
set out [file join $root results full_audit order_probe]
file mkdir $out
connect
configparams force-mem-accesses 1
targets -set -filter {name =~ "ARM Cortex-A9 MPCore #0"}
catch {stop}
dow [file join $root results full_audit arm checkpoint_5.elf]
con
after 1000
stop
puts "AUDIT_DONE [mrd 0x00105548]"
foreach {name addr count} {arm_image 0x00105148 256 packets 0x00104cc8 288} {
    set f [open [file join $out ${name}_words.txt] w]
    foreach value [mrd -value $addr $count] { puts $f $value }
    close $f
}
set f [open [file join $out axi_window.csv] w]
puts $f "direction,row,col,value"
foreach direction {forward reverse} {
    for {set ri 0} {$ri < 16} {incr ri} {
        set row [expr {$direction eq "forward" ? $ri : 15-$ri}]
        mwr 0x4000000c $row
        puts "ROWSEL [mrd 0x4000000c]"
        for {set col 0} {$col < 32} {incr col} {
            set value [mrd -value [expr {0x40000020+4*$col}]]
            puts $f "$direction,$row,$col,$value"
        }
    }
}
close $f
# Restore the exact pre-audit release ELF; no Flash write.
dow [file join $root fpga_ax7020 sw thz_uart_2x8x32.elf]
con
puts "ORIGINAL_ELF_RESTORED"
exit
