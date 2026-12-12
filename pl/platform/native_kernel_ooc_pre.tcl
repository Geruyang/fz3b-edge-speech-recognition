set basedir [file dirname [file normalize [info script]]]
source [file join $basedir native_synth_one.tcl]
read_xdc -mode out_of_context [file join $basedir native_kernel_ooc.xdc]
