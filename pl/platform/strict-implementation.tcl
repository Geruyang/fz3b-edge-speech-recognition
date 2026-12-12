if {[version -short] ne "2026.1"} {error "Vivado release mismatch"}
set out [file normalize [pwd]]
source $out/platform-inputs.tcl
source $out/native_kernel.tcl
if {$native_identity ne "0x3417ed0431c2fb2c95d9cd0d"} {error "Platform identity mismatch"}
puts "VFLOW_STRICT_IMPLEMENTATION $native_identity"
set_param general.maxThreads 8
# Sourced by build.tcl. Hardware export is gated by the routed measurements.
proc report_text {path} {
    set f [open $path]
    set value [read $f]
    close $f
    return $value
}
proc check_budget {report {enforce 1}} {
    set util [report_text $report]
    foreach {label cap} {{CLB LUTs\*?} 62000 {CLB Registers} 110000 {Block RAM Tile} 180 {DSPs} 320} {
        set pattern [format {\| %s\s+\|\s*([0-9.]+)\s*\|} $label]
        if {![regexp $pattern $util -> actual]} {error "Missing resource $label ($report)"}
        if {$actual > $cap && $enforce} {
            error "Platform outside budget: $label $actual vs $cap ($report)"
        }
        puts "RESOURCE $label $actual of $cap"
    }
}
proc check_drc {report} {
    set f [open $report w]
    set blocking {}
    foreach violation [get_drc_violations -quiet] {
        set severity [get_property SEVERITY $violation]
        puts $f "$severity\t$violation"
        if {$severity in {"Error" "Critical Warning"}} {lappend blocking $violation}
    }
    close $f
    if {[llength $blocking]} {error "Blocking design rules. See $report"}
}
set routed $out/r
file mkdir $routed
open_checkpoint $out/platform.dcp
set mmcm [get_cells -hier -filter {REF_NAME == MMCME4_ADV}]
if {[llength $mmcm] != 1} {error "Expected exactly one D4 MMCM"}
set_property LOC MMCM_X0Y2 $mmcm
opt_design
report_utilization -file $routed/opt-utilization.rpt
check_budget $routed/opt-utilization.rpt 0
write_checkpoint -force $routed/opt.dcp
place_design -directive WLDrivenBlockPlacement
write_checkpoint -force $routed/placed.dcp
phys_opt_design -directive AggressiveExplore
write_checkpoint -force $routed/physopt.dcp
route_design -directive NoTimingRelaxation -tns_cleanup
write_checkpoint -force $routed/routed.dcp
close_design
open_checkpoint $routed/routed.dcp
if {[llength [get_clocks -quiet sanm_native_kernel_ooc]]} {error "OOC clock leaked into implementation"}
native_audit $routed/hierarchy-inventory.tsv $native_job_sha
report_utilization -cells [get_cells platform_i/kernel] -file $routed/kernel-utilization.rpt
report_route_status -file $routed/route.rpt
report_utilization -file $routed/utilization.rpt
report_utilization -hierarchical -file $routed/hierarchy.rpt
report_timing_summary -delay_type min_max -report_unconstrained -file $routed/timing.rpt
report_clock_interaction -file $routed/interactions.rpt
report_cdc -details -file $routed/cdc.rpt
report_drc -no_waivers -file $routed/drc.rpt
set blocked [catch {check_drc $routed/default-findings.tsv} default_drc]
report_methodology -file $routed/methodology.rpt
check_timing -verbose -file $routed/check.rpt
report_clocks -file $routed/clocks.rpt
report_exceptions -file $routed/exceptions.rpt
report_drc -ruledeck bitstream_checks -no_waivers -file $routed/bitstream-checks.rpt
set bit_blocked [catch {check_drc $routed/bitstream-findings.tsv} bit_drc]
foreach {label delay} {setup max hold min} {
    report_timing -delay_type $delay -nworst 1 -max_paths 50 -path_type full_clock_expanded -file $routed/$label.rpt
}
if {$blocked || $bit_blocked} {error "$default_drc $bit_drc"}
check_budget $routed/utilization.rpt

foreach {clk period} {ref_d4 40 mmcm_core 5 mmcm_ctrl 10} {
    set source_clock [get_clocks -quiet $clk]
    if {[llength $source_clock] != 1 || abs([get_property PERIOD $source_clock] - $period) > 0.001} {
        error "Unexpected physical clock $clk"
    }
}
set check [report_text $routed/check.rpt]
foreach rule {no_clock constant_clock pulse_width_clock unconstrained_internal_endpoints no_input_delay no_output_delay
              multiple_clock generated_clocks loops partial_input_delay partial_output_delay latch_loops} {
    if {![regexp [format {checking %s \(0\)} $rule] $check]} {
        error "Unresolved timing check $rule"
    }
}
set route [report_text $routed/route.rpt]
if {![regexp {# of routable nets\.+\s*:\s*(\d+)} $route -> routable] ||
    ![regexp {# of fully routed nets\.+\s*:\s*(\d+)} $route -> complete] ||
    ![regexp {# of nets with routing errors\.+\s*:\s*0\s*:} $route] ||
    $routable != $complete} {
    error "Incomplete route"
}
set timing [report_text $routed/timing.rpt]
if {![string match {*All user specified timing constraints are met.*} $timing] ||
    ![regexp {WPWS\(ns\)[^\n]*\n[^\n]*\n\s*([-.0-9]+)\s+[-.0-9]+\s+0\s+\d+\s+([-.0-9]+)\s+[-.0-9]+\s+0\s+\d+\s+([-.0-9]+)\s+[-.0-9]+\s+0\s+\d+} $timing -> wns whs wpws] ||
    $wns < 0 || $whs < 0 || $wpws < 0} {
    error "200 MHz setup, hold, or pulse-width gate failed"
}
puts "SANM_ROUTE_TIMING setup $wns hold $whs pulse $wpws"
if {[regexp -nocase {CDC-[0-9]+\s+Critical} [report_text $routed/cdc.rpt]]} {
    error "Critical CDC findings require review"
}

puts "SANM_NATIVE_PHYSICAL_REPORTS_COMPLETE"
