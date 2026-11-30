connect
configparams force-mem-accesses 1
targets -set -filter {name =~ "ARM Cortex-A9 MPCore #0"}
puts "LIVE_MMU_SECTION_400 [mrd 0x00109000]"
exit
