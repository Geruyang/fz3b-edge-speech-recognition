# Open only the checkpoint accepted by the routed-report and source audit.
if {[version -short] ne "2026.1" || $argc != 3} {error "Expected Vivado 2026.1 and release, checkpoint, ID"}
lassign $argv release checkpoint expected
set_param general.maxThreads 8
set out [file normalize $release]
set destination [file normalize [pwd]]
source $out/platform-inputs.tcl
source $out/native_kernel.tcl
if {$native_identity ne $expected} {error "Unexpected bitstream identity"}
open_checkpoint $checkpoint
native_audit $destination/export-hierarchy.tsv $native_job_sha
foreach {name period} {ref_d4 40.000 mmcm_core 5.000 mmcm_ctrl 10.000} {
    set clk [get_clocks -quiet $name]
    if {[llength $clk] != 1 || abs([get_property PERIOD $clk] - $period) > 0.0005} {
        error "Unexpected clock $name during export"
    }
}
foreach delay {max min} {
    set path [get_timing_paths -delay_type $delay -max_paths 1 -sort_by slack]
    if {[llength $path] != 1 || [llength [get_timing_paths -quiet -delay_type $delay -max_paths 1 -slack_lesser_than 0]]} {
        error "Missing or failing $delay timing paths"
    }
    puts "VFLOW_EXPORT_SLACK $delay [get_property SLACK $path]"
    report_timing -delay_type $delay -nworst 1 -max_paths 10 -significant_digits 3 -file $destination/$delay.rpt
}
report_drc -ruledeck bitstream_checks -no_waivers -file $destination/bitstream-checks.rpt
foreach violation [get_drc_violations -quiet] {
    if {[get_property SEVERITY $violation] in {"Critical Warning" "Error"}} {
        error "Bitstream rule check failed at $violation"
    }
}
report_power -file $destination/power.rpt
write_bitstream $destination/sanm.bit
write_hw_platform -fixed -include_bit -file $destination/sanm.xsa
puts "VFLOW_EXPORT_COMPLETE [string range $native_identity 2 end]"
