# Source the destination stack's calibration in the unpartitioned 2D database.
# Only the base metal/via stack exists before partitioning. Let OpenROAD reject
# any unexpected missing base layers, rather than silently losing their RC.
if {$::env(PLATFORM) ne "nangate45" || $::env(WORK_PLATFORM) ne "nangate45_3D"} {
  error "The Nangate45 stack RC adapter requires a Nangate45 2D front end and 3D target"
}
namespace eval ::designopt_stack_rc {
  proc set_layer_rc {kind layer args} {
    if {$layer eq "hb_layer" || [string match *_m $layer]} { return }
    ::set_layer_rc $kind $layer {*}$args
  }
  proc set_wire_rc {args} {
    puts "INFO(DesignOpt): 2D using $::env(WORK_PLATFORM) set_wire_rc $args"
    ::set_wire_rc {*}$args
  }
  source [file join $::env(3D_PLATFORM_DIR) setRC.tcl]
}
namespace delete ::designopt_stack_rc
