if {[llength $argv]!=1} {error "Pass repository-relative ELF path"}
set root [file normalize [file join [file dirname [info script]] ../..]]
set elf [file normalize [file join $root [lindex $argv 0]]]
if {![file isfile $elf]} {error "ELF missing: $elf"}
connect
configparams force-mem-accesses 1
targets -set -filter {name =~ "ARM Cortex-A9 MPCore #0"}
catch {stop}
dow $elf
con
after 200
puts "PROGRAMMED_ELF $elf"
puts "MMU_SECTION_400 [mrd 0x00109000]"
exit
