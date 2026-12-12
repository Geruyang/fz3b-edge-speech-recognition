# The processing shell is reused. The compute IP is packaged from text RTL for each variant.
proc native_pack {out part} {
    global native_sources native_includes
    create_project native_kernel $out/kernel_project -part $part
    set_property target_language Verilog [current_project]
    set_property include_dirs $native_includes [current_fileset]
    add_files -norecurse $native_sources
    set_property top sanm_native_kernel [current_fileset]
    update_compile_order -fileset sources_1
    ipx::package_project -root_dir $out/kernel_ip -vendor edgespeech.local -library rtl \
        -taxonomy /UserIP -import_files -set_current true
    set core [ipx::current_core]
    set_property -dict {NAME sanm_native_kernel VERSION 1.0} $core
    set s [ipx::get_bus_interfaces s_axi_control -of_objects $core]
    if {[llength $s] != 1} {error "Native AXI-Lite interface was not inferred"}
    set map [ipx::add_memory_map s_axi_control $core]
    set reg [ipx::add_address_block Reg $map]
    set_property -dict {RANGE 256 WIDTH 32 USAGE register} $reg
    set_property slave_memory_map_ref s_axi_control $s
    foreach name {activations weights parameters workspace filter_work packed_r accumulator} {
        set port m_axi_$name
        set m [ipx::get_bus_interfaces $port -of_objects $core]
        if {[llength $m] != 1} {error "Native master port $port was not inferred"}
        set ref [get_property master_address_space_ref $m]
        if {$ref eq ""} {
            set ref Data_$port
            set space [ipx::add_address_space $ref $core]
            set_property -dict {RANGE 4294967296 WIDTH 32} $space
            set_property master_address_space_ref $ref $m
        }
    }
    ipx::save_core $core
    ipx::unload_core $core
    close_project
}

proc native_space {port} {
    set spaces [get_bd_addr_spaces -quiet -of_objects [get_bd_intf_pins kernel/$port]]
    if {[llength $spaces] != 1} {error "Expected one native address space for $port"}
    return $spaces
}

proc native_audit {out job_sha} {
    if {$job_sha ne "5f384a20809f3002bc96a734321c408d4432e1ddd852ac742528cde242984a3f"} {
        error "The hand-written job source has no signed register-name proof"
    }
    set design [current_design]
    if {[llength [get_cells -quiet -hier -filter {IS_BLACKBOX == 1}]]} {
        error "Unresolved cell in complete native platform"
    }
    set inventory [open $out w]
    set native_engines 0
    set native_wrappers 0
    puts $inventory "instance\treference\toriginal_reference"
    foreach cell [get_cells -hier] {
        set ref [get_property REF_NAME $cell]
        set original [get_property -quiet ORIG_REF_NAME $cell]
        if {[regexp -nocase {hls|sanm_layer|ap_autopilot} "$ref/$original"]} {
            error "HLS module reference in native platform: $cell $ref $original"
        }
        if {[regexp -nocase {hls|sanm_layer|ap_autopilot} $cell]} {
            # fz_sanm_job.sv has one 32-bit hls_result register preserving the
            # existing accelerator status interface. Permit only its primitives.
            if {![regexp {^platform_i/job/inst/hls_result(_reg)?(\[([0-9]+)\])?(_i_[0-9]+)?(_replica(_[0-9]+)?)?$} $cell -> suffix index bit]
                || ($bit ne "" && $bit >= 32)
                || ![get_property IS_PRIMITIVE $cell]
                || ![regexp {^(LUT[1-6](_2)?|FDRE|FDSE|FDCE|FDPE|MUXF[789])$} $ref]
                || $ref ne $original} {
                error "Unexplained HLS instance name in native platform: $cell $ref $original"
            }
        }
        if {[regexp {(^|/)platform_i/kernel(/|$)} $cell]} {
            if {$ref eq "sanm_native_engine" || $original eq "sanm_native_engine"} {incr native_engines}
            if {$ref eq "sanm_native_kernel" || $original eq "sanm_native_kernel"} {incr native_wrappers}
            puts $inventory "$cell\t$ref\t$original"
        }
    }
    close $inventory
    if {$native_engines != 1 || $native_wrappers != 1} {
        error "Incomplete native compute hierarchy in $design: $native_wrappers wrapper(s), $native_engines engine(s)"
    }
}
