# Keep the STA sample in memory until the stage has written its handoff.
# The auxiliary GRT reference SDC must not change the sampled clocks.
set ::pin3d_stage_start [clock milliseconds]
proc pin3d_capture_metrics {} {
  if {![info exists ::env(PIN3D_RECORD_TARGET)] || ![env_var_equals WRITE_STAGE_METRICS 1]} { return }
  set values [dict create]
  foreach {check sense} {setup max hold min} {
    dict set values ${check}_ws [sta::worst_slack -$sense]
    dict set values ${check}_tns [sta::total_negative_slack -$sense]
    dict set values ${check}_count [sta::endpoint_violation_count $sense]
  }
  dict set values max_slew [sta::max_slew_violation_count]
  dict set values max_cap [sta::max_capacitance_violation_count]
  dict set values max_fanout [sta::max_fanout_violation_count]
  dict set values power_w $::pin3d_power_w
  set ::pin3d_sample $values
}

proc pin3d_record_stage {design rc {seed ""}} {
  if {![info exists ::env(PIN3D_RECORD_TARGET)]} { return }
  set manifest [env_var_equals WRITE_CHECKPOINT_MANIFEST 1]
  set metrics [expr {[env_var_equals WRITE_STAGE_METRICS 1] && ![env_var_equals SKIP_REPORT_METRICS 1]}]
  if {!$manifest && !$metrics} { return }
  set stem [file rootname [file tail $::SDC_OUT]]
  set fields [list stage $stem target $::env(PIN3D_RECORD_TARGET) time_unit [sta::unit_scale_suffix time] \
      rc $rc elapsed_ms [expr {[clock milliseconds] - $::pin3d_stage_start}]]
  if {$metrics} {
    lappend fields {*}$::pin3d_sample
    if {$stem eq "5_route"} { lappend fields drc $::drc_count }
  }
  if {$manifest} {
    set version [string trim [ord::openroad_version]]
    if {$version eq ""} { set version [string trim [ord::openroad_git_describe]] }
    lappend fields openroad $version executable [info nameofexecutable] \
        input [file tail $design] input_sdc [file tail $::SDC_IN]
    if {$seed ne ""} { lappend fields seed [file normalize $seed] }
    foreach clk [all_clocks] { lappend fields clock [get_name $clk] period [get_property $clk period] }
    # Tcl, not Python whitespace splitting, resolves the ordered LEF/Liberty lists.
    foreach key {LEF_FILES SC_LEF SC_LIB_UPPER SC_LIB_BOTTOM ADDITIONAL_LEFS ADDITIONAL_LIBS} {
      foreach path [_get $key] { lappend fields $key [file normalize $path] }
    }
    foreach key {TECH_LEF SET_RC_TCL RCX_RULES} {
      if {[_get $key] ne ""} { lappend fields $key [file normalize [_get $key]] }
    }
    if {[info exists ::env(CORNERS)]} {
      foreach corner $::env(CORNERS) {
        lappend fields corner $corner
        foreach lib $::env(LIB_FILES_[string toupper $corner]) {
          lappend fields lib:$corner [file normalize $lib]
        }
      }
    } else {
      foreach lib $::env(LIB_FILES) { lappend fields LIB_FILES [file normalize $lib] }
    }
  }
  # A private NUL-delimited transport preserves literal paths and clock names.
  # Make publishes JSON only after OpenROAD and its log have both succeeded.
  set stream [open [file join $::env(OBJECTS_DIR) .$stem.record] {WRONLY CREAT EXCL}]
  try {
    fconfigure $stream -translation lf -encoding utf-8
    puts -nonewline $stream [join $fields \0]
  } finally { close $stream }
}
