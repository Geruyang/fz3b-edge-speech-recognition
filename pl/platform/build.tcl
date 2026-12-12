set src [file dirname [file normalize [info script]]]
if {[version -short] ne "2026.1" || $argc ni {2 3}} {
    error "Usage: Vivado 2026.1 -source build.tcl -tclargs output_directory 0x<96-bit-build-id> ?generate|synth|route|resume-synth|kernel|resume-all?"
}
set out [file normalize [lindex $argv 0]]
set identity [lindex $argv 1]
set stage [lindex $argv 2]
if {![regexp {^0x[0-9a-fA-F]{24}$} $identity] || $stage ni {{} generate synth route resume-synth kernel resume-all}} {
    error "Invalid identity or stage"
}
file mkdir $out
cd $out
set_param general.maxThreads 8
set part xazu3eg-sfvc784-1-i
set d4 $src
source $out/platform-inputs.tcl
if {$identity ne $native_identity} {error "Requested build ID differs from frozen source manifest"}
source $out/native_kernel.tcl
set xpr $out/p/top.xpr

proc ip {type name} { return [create_bd_cell -type ip -vlnv $type $name] }
proc pin {name} {
    set p [get_bd_pins -quiet $name]
    if {[llength $p] != 1} {error "Missing or ambiguous pin $name"}
    return $p
}
proc wire {a b} { connect_bd_net [pin $a] [pin $b] }
proc bus {a b} { connect_bd_intf_net [get_bd_intf_pins $a] [get_bd_intf_pins $b] }
proc mapseg {master slave addr size} {
    set m [get_bd_addr_spaces $master]
    set s [get_bd_addr_segs $slave]
    if {[llength $m] != 1 || [llength $s] != 1} {
        error "Invalid address map $master -> $slave ($m -> $s)"
    }
    assign_bd_address -target_address_space $m -offset $addr -range $size $s -force
}

if {$stage in {resume-synth resume-all}} {
    open_project $xpr
} elseif {$stage ne "route"} {
    native_pack $out $part
    create_project job $out/j/p -part $part -force
    add_files -norecurse [file join $out rtl_snapshot shell fz_sanm_job.sv]
    set_property top fz_sanm_job [current_fileset]
    update_compile_order -fileset sources_1
    ipx::package_project -root_dir $out/j/ip -vendor edgespeech.local -library rtl -taxonomy /UserIP -import_files -set_current true
    set job_core [ipx::current_core]
    set_property -dict {NAME fz_sanm_job VERSION 1.0} $job_core
    set regmap [ipx::add_memory_map registers $job_core]
    set region [ipx::add_address_block aperture $regmap]
    set_property -dict {RANGE 65536 WIDTH 32 USAGE register} $region
    set_property slave_memory_map_ref registers [ipx::get_bus_interfaces S_AXI -of_objects $job_core]
    ipx::save_core $job_core
    ipx::unload_core $job_core
    close_project
    create_project top $out/p -part $part -force
    set_property target_language Verilog [current_project]
    set_property ip_repo_paths [list $out/kernel_ip $out/j/ip] [current_project]
    config_ip_cache -use_cache_location $out/project-ip-cache
    update_ip_catalog
    add_files -norecurse [list $d4/clocking.sv $d4/capability.sv $d4/snapshot_counter.sv $src/fz_sanm_dma_watch.sv]
    add_files -fileset constrs_1 -norecurse $d4/d4.xdc
    create_bd_design platform

    # Reuse the trained PS DDR, MIO, GIC, and four-HP-port configuration.
    source [file join $src ps.tcl]
    set_property -dict {CONFIG.PSU__GPIO_EMIO__PERIPHERAL__ENABLE 1 CONFIG.PSU__NUM_FABRIC_RESETS 2 CONFIG.PSU__GPIO_EMIO_WIDTH 94} $ps
    if {[get_property CONFIG.PSU__SAXIGP2__DATA_WIDTH $ps] != 128} {
        error "Unexpected stock HP0 width"
    }

    create_bd_cell -type module -reference fz_dsp2x_d4_clocking clocks
    set ref_port [create_bd_port -dir I -type clk -freq_hz 25000000 ref_d4]
    connect_bd_net $ref_port [pin clocks/ref_d4]
    foreach domain {ctrl core} {
        ip xilinx.com:ip:proc_sys_reset:5.0 reset_$domain
        wire clocks/clk_$domain reset_$domain/slowest_sync_clk
        wire clocks/${domain}_ready reset_$domain/dcm_locked
    }
    set_property CONFIG.C_AUX_RESET_HIGH 0 [get_bd_cells reset_core]
    wire ps/pl_resetn1 reset_ctrl/ext_reset_in
    wire ps/pl_resetn0 reset_core/ext_reset_in
    wire ps/pl_resetn1 reset_core/aux_reset_in

    create_bd_cell -type module -reference fz_d4_capability capability
    set_property -dict [list CONFIG.PROFILE_ID 18 CONFIG.BUILD_ID $identity] [get_bd_cells capability]
    foreach {source destination} {
        clocks/clk_ref capability/clk_ref
        clocks/clk_core capability/clk_core
        clocks/clk_ctrl capability/clk_ctrl
        clocks/clk_core capability/clk_dsp
        clocks/locked capability/locked
        clocks/core_ready capability/provider_core_ready
        clocks/ctrl_ready capability/provider_ctrl_ready
        clocks/reset_asserted capability/provider_reset_asserted
        clocks/fault_epoch capability/fault_epoch
        ps/pl_resetn0 capability/ps_core_reset_n
        ps/pl_resetn1 capability/ps_ctrl_reset_n
        reset_core/peripheral_aresetn capability/core_peripheral_reset_n
        reset_ctrl/peripheral_aresetn capability/ctrl_peripheral_reset_n
        reset_ctrl/interconnect_aresetn capability/ctrl_interconnect_reset_n
        ps/emio_gpio_o capability/gpio_o
        ps/emio_gpio_t capability/gpio_t
        capability/gpio_i ps/emio_gpio_i
    } {wire $source $destination}
    ip xilinx.com:ip:xlconstant:1.1 lo
    ip xilinx.com:ip:xlconstant:1.1 lo2
    set_property -dict {CONFIG.CONST_VAL 0 CONFIG.CONST_WIDTH 1} [get_bd_cells lo]
    set_property -dict {CONFIG.CONST_VAL 0 CONFIG.CONST_WIDTH 2} [get_bd_cells lo2]
    wire lo/dout capability/lane1_ready
    wire reset_core/peripheral_aresetn capability/lane0_ready

    ip edgespeech.local:rtl:sanm_native_kernel:1.0 kernel
    set_property CONFIG.VARIANT $native_variant [get_bd_cells kernel]
    if {[get_property CONFIG.VARIANT [get_bd_cells kernel]] ne $native_variant} {
        error "The Vivado kernel parameter differs from the frozen variant"
    }
    ip edgespeech.local:rtl:fz_sanm_job:1.0 job
    set_property CONFIG.BUILD_ID $identity [get_bd_cells job]
    ip xilinx.com:ip:smartconnect:1.0 control
    set_property -dict {CONFIG.NUM_SI 1 CONFIG.NUM_MI 1} [get_bd_cells control]
    bus ps/M_AXI_HPM0_FPD control/S00_AXI
    bus control/M00_AXI job/S_AXI
    bus job/M_AXI kernel/s_axi_control
    wire clocks/clk_ctrl ps/maxihpm0_fpd_aclk
    wire clocks/clk_ctrl control/aclk
    wire reset_ctrl/interconnect_aresetn control/aresetn
    wire clocks/clk_ctrl job/ctrl_clk
    wire reset_ctrl/peripheral_aresetn job/ctrl_rst_n
    wire clocks/clk_core job/core_clk
    wire reset_core/peripheral_aresetn job/core_rst_n
    wire clocks/clk_core kernel/ap_clk
    wire reset_core/peripheral_aresetn kernel/ap_rst_n
    wire kernel/interrupt job/kernel_irq
    wire job/irq ps/pl_ps_irq0
    mapseg ps/Data job/registers/aperture 0xA0010000 64K
    mapseg job/M_AXI kernel/s_axi_control/Reg 0 256

    # Single physical 128-bit HP0 matches the installed D4 AFI arrangement.
    # Monitor on the HLS side observes both DDR and fabric error responses.
    ip xilinx.com:ip:smartconnect:1.0 ddr
    set_property -dict {CONFIG.NUM_SI 7 CONFIG.NUM_MI 1} [get_bd_cells ddr]
    wire clocks/clk_core ddr/aclk
    wire reset_core/interconnect_aresetn ddr/aresetn
    foreach port {0 1 2 3} {wire clocks/clk_core ps/saxihp${port}_fpd_aclk}
    bus ddr/M00_AXI ps/S_AXI_HP0_FPD
    foreach group {idle error unknown} {
        ip xilinx.com:ip:xlconcat:2.1 dma_$group
        set_property CONFIG.NUM_PORTS 7 [get_bd_cells dma_$group]
        wire dma_$group/dout job/dma_$group
    }
    set endpoints [open $out/axi-endpoints.tsv w]
    puts $endpoints "interface\taddr_bits\tdata_bits\tmode\tfabric\tddr_base\tddr_bytes"
    set i 0
    foreach name {activations weights parameters workspace filter_work packed_r accumulator} {
        set prefix m_axi_$name
        set iface [get_bd_intf_pins kernel/$prefix]
        set mode [get_property CONFIG.READ_WRITE_MODE $iface]
        set addr_width [get_property CONFIG.ADDR_WIDTH $iface]
        # Validate both the interface properties and the native HDL pin widths.
        set bits [expr {1 + [get_property LEFT [pin kernel/${prefix}_RDATA]] -
                            [get_property RIGHT [pin kernel/${prefix}_RDATA]]}]
        set actual_addr [expr {1 + [get_property LEFT [pin kernel/${prefix}_ARADDR]] -
                                   [get_property RIGHT [pin kernel/${prefix}_ARADDR]]}]
        lassign [dict get $native_ports $name] expected_bits expected_mode
        if {$mode ne $expected_mode || $addr_width != 32 || $actual_addr != 32 || $bits != $expected_bits} {
            error "Native AXI contract mismatch: $name ($addr_width/$actual_addr/$bits/$mode)"
        }
        set si [format {ddr/S%02d_AXI} $i]
        puts $endpoints "$name\t$addr_width\t$bits\t$mode\t$si -> HP0\t0x00000000\t1073741824"
        bus kernel/$prefix $si
        mapseg [native_space $prefix] ps/SAXIGP2/HP0_DDR_LOW 0 1G
        set mon watch$i
        create_bd_cell -type module -reference fz_sanm_dma_watch $mon
        wire clocks/clk_core $mon/clk
        wire reset_core/peripheral_aresetn $mon/rst_n
        set tap {arvalid arready rvalid rready rlast rresp}
        if {$mode ne "READ_ONLY"} {
            lappend tap awvalid awready wvalid bvalid bready bresp
        }
        # Explicitly attach both AXI endpoints so the monitor cannot replace a
        # member of the BD interface with an unconnected scalar input.
        foreach p $tap {
            connect_bd_net [pin kernel/${prefix}_[string toupper $p]] [pin ${si}_$p] [pin $mon/$p]
        }
        if {$mode eq "READ_ONLY"} {
            foreach p {awvalid awready wvalid bvalid bready bresp} {
                wire [expr {$p eq "bresp" ? "lo2/dout" : "lo/dout"}] $mon/$p
            }
        }
        wire $mon/idle dma_idle/In$i
        wire $mon/error_seen dma_error/In$i
        wire $mon/ownership_unknown dma_unknown/In$i
        incr i
    }
    close $endpoints
    validate_bd_design
    foreach unit {capability job} {
        set actual [get_property CONFIG.BUILD_ID [get_bd_cells $unit]]
        if {[string tolower $actual] ne [string tolower $identity]} {error "ID mismatch: $unit = $actual"}
        puts "INTEGRATED_BD_ID $unit $actual"
    }
    save_bd_design
    write_bd_tcl -force $out/topology.tcl
    set bd [get_files platform.bd]
    generate_target all $bd
    # BD interface pins need explicit taps from the driving end. Check that
    # emitted RTL really shares both ends of every observed channel signal.
    set wrapper_file "$out/p/top.gen/sources_1/bd/platform/synth/platform.v"
    set f [open $wrapper_file]
    set wrapper [read $f]
    close $f
    proc instance_body {hdl inst} {
        if {![regexp [format {(?s)\splatform_\w+\s+%s\s*\((.*?)\);\s} $inst] "$hdl " -> body]} {
            error "Missing generated instance $inst"
        }
        return $body
    }
    proc binding {body port} {
        if {![regexp [format {\.%s\(([^()]+)\)} $port] $body -> net]} {
            error "Missing generated port $port"
        }
        return $net
    }
    set kernel_hdl [instance_body $wrapper kernel]
    set ddr_hdl [instance_body $wrapper ddr]
    set i 0
    foreach name {activations weights parameters workspace filter_work packed_r accumulator} {
        set signals {arvalid arready rvalid rready rlast rresp}
        if {[lindex [dict get $native_ports $name] 1] eq "READ_WRITE"} {
            lappend signals awvalid awready wvalid bvalid bready bresp
        }
        set watch_hdl [instance_body $wrapper watch$i]
        foreach signal $signals {
            set net [binding $watch_hdl $signal]
            if {$net ne [binding $kernel_hdl m_axi_${name}_[string toupper $signal]] ||
                $net ne [binding $ddr_hdl [format {S%02d_AXI_%s} $i $signal]]} {
                error "Broken monitor connection $name.$signal ($net)"
            }
        }
        incr i
    }
    puts "SANM_AXI_TAPS_GENERATED_VERIFIED"
    puts [exec $::env(FZ_PYTHON) -I -B [file join $out audit_packed.py] $out]
    add_files -norecurse [make_wrapper -files $bd -top]
    set_property top platform_wrapper [current_fileset]

    if {$stage eq "generate"} {return}
}

if {$stage ne "route"} {
    set one $out/native_synth_one.tcl
    source $one
    if {![llength [get_runs -quiet platform_kernel_0_synth_1]]} {create_ip_run [get_files platform.bd]}
    foreach run [get_runs -filter {IS_SYNTHESIS == 1}] {
        if {[string match -nocase {*error*} [get_property STATUS $run]]} {reset_run $run}
        if {[string match {*synth_design Complete!*} [get_property STATUS $run]]} {continue}
        set_property STEPS.SYNTH_DESIGN.TCL.PRE $one $run
        set actual [get_property STEPS.SYNTH_DESIGN.TCL.PRE $run]
        if {[file normalize $actual] ne [file normalize $one]} {error "Missing one-worker PRE for $run"}
    }
    set kernel_run [get_runs -quiet platform_kernel_0_synth_1]
    if {[llength $kernel_run] != 1} {error "Cannot identify the native kernel OOC run"}
    set_property STEPS.SYNTH_DESIGN.TCL.PRE $out/native_kernel_ooc_pre.tcl $kernel_run
    set_property STEPS.SYNTH_DESIGN.TCL.POST $out/native_kernel_ooc_post.tcl $kernel_run
    if {[file normalize [get_property STEPS.SYNTH_DESIGN.TCL.PRE $kernel_run]] ne
        [file normalize $out/native_kernel_ooc_pre.tcl] ||
        [file normalize [get_property STEPS.SYNTH_DESIGN.TCL.POST $kernel_run]] ne
        [file normalize $out/native_kernel_ooc_post.tcl]} {error "Kernel OOC clock hooks failed to bind"}
    set report [open $out/synth-pre-bindings.tsv w]
    foreach run [get_runs -filter {IS_SYNTHESIS == 1}] {
        puts $report "$run	[get_property STEPS.SYNTH_DESIGN.TCL.PRE $run]"
    }
    close $report
    if {$stage eq "kernel"} {
        launch_runs $kernel_run -jobs 1
        wait_on_run $kernel_run
        if {![string match {*synth_design Complete!*} [get_property STATUS $kernel_run]]} {
            error "Kernel screening failed"
        }
        puts "INTEGRATED_KERNEL_SCREEN_COMPLETE $identity"
        return
    }
    set pending {}
    foreach run [get_runs -filter {IS_SYNTHESIS == 1 && NAME != synth_1}] {
        if {[string match {*synth_design Complete!*} [get_property STATUS $run]]} {continue}
        if {$run eq $kernel_run} {
            set pending [linsert $pending 0 $run]
        } else {
            lappend pending $run
        }
    }
    if {[llength $pending]} {
        launch_runs $pending -jobs 2
        foreach run $pending {
            wait_on_run $run
            if {![string match {*synth_design Complete!*} [get_property STATUS $run]]} {
                error "Platform IP synthesis failed: $run"
            }
        }
    }
    if {![string match {*synth_design Complete!*} [get_property STATUS [get_runs synth_1]]]} {
        launch_runs synth_1 -jobs 1
        wait_on_run synth_1
    }
    if {![string match {*synth_design Complete!*} [get_property STATUS [get_runs synth_1]]]} {
        error "Platform synthesis incomplete"
    }
    open_run synth_1
    if {[llength [get_cells -quiet -hier -filter {IS_BLACKBOX == 1}]]} {
        error "Unresolved platform logic"
    }
    native_audit $out/synth-hierarchy-inventory.tsv $native_job_sha
    if {[llength [get_clocks -quiet sanm_native_kernel_ooc]]} {error "OOC clock leaked into platform synthesis"}
    report_utilization -cells [get_cells platform_i/kernel] -file $out/synth-kernel-utilization.rpt
    report_utilization -file $out/synth-utilization.rpt
    report_utilization -hierarchical -file $out/synth-hierarchy.rpt
    report_timing_summary -file $out/synth-timing.rpt
    write_checkpoint -force $out/platform.dcp
    puts "SANM_PLATFORM_SYNTH_COMPLETE"
    if {$stage in {synth resume-synth}} {return}
    close_project
}
source $out/strict-implementation.tcl
