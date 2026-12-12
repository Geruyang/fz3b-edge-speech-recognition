set diagnostic_dir [file dirname [file normalize [info script]]]
set clock [get_clocks -quiet sanm_native_kernel_ooc]
if {[llength $clock] != 1 || abs([get_property PERIOD $clock] - 5.000) > 0.0005} {
    error "Native kernel OOC ap_clk was not constrained to 5 ns"
}
puts "SANM_NATIVE_KERNEL_OOC_CLOCK ap_clk [format %.3f [get_property PERIOD $clock]] ns"
report_clocks -file [file join $diagnostic_dir kernel-ooc-clocks.rpt]
set endpoints [all_registers -clock $clock]
if {[llength $endpoints] == 0} {error "No registers on the native OOC clock"}
report_timing -from $endpoints -to $endpoints -delay_type max -sort_by slack -nworst 1 -unique_pins -max_paths 16 -path_type full_clock_expanded -input_pins -file [file join $diagnostic_dir kernel-ooc-timing.rpt]
report_utilization -hierarchical -hierarchical_depth 8 -file [file join $diagnostic_dir kernel-ooc-hierarchy.rpt]
