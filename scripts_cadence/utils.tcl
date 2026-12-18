# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ==========================================
# util.tcl  — common helpers for Tcl scripts
# ==========================================
proc _get {name {def ""}} {
  if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
  return $def
}

# PROCESS describes the physical stack, including library units and DRC.
# CDS_PROCESS_NODE selects the runtime extraction model, including LEF RC.
proc cds_physical_process {} {
  set process [_get PROCESS]
  if {![string is integer -strict $process] || $process <= 0} {
    error "Expected a positive physical PROCESS, got '$process'"
  }
  return $process
}

proc cds_process_node {} {
  set default [cds_physical_process]
  if {[string equal -nocase [_get CDS_RC_MODE qrc] lef]} { set default 45 }
  set process [_get CDS_PROCESS_NODE $default]
  if {![string is integer -strict $process] || $process <= 0} {
    error "Expected a positive CDS_PROCESS_NODE, got '$process'"
  }
  return $process
}

proc cds_drc_mode {} {
  set process [cds_physical_process]
  set node [_get CDS_DRC_NODE [expr {$process == 7 ? "N7" : "unspecified"}]]
  return [list -process $process -node $node]
}

# ENC restore can overwrite the process selected during library setup.
proc cds_set_runtime_process {} {
  cds::log_cmd setDesignMode -process [cds_process_node] -node unspecified
}

# Use the real stack for every check, including both Layer-Flip passes.
# ECO routing, extraction and saved databases must see the runtime mode.
proc cds_verify_drc {args} {
  set mode [cds_drc_mode]
  # Innovus keeps -node N7 across a change to -process 45. Save both.
  set previous [list -process [getDesignMode -process] -node [getDesignMode -node]]
  try {
    cds::log_cmd setDesignMode {*}$mode
    cds::log_cmd verify_drc {*}$args
  } finally {
    cds::log_cmd setDesignMode {*}$previous
  }
}

# de-dup list utility
proc _uniq {lst} {
  array set seen {}
  set out {}
  foreach x $lst { if {![info exists seen($x)]} { set seen($x) 1; lappend out $x } }
  return $out
}

proc _common_setup {} {
  # --- Threading and Analysis ---
  cds::log_cmd setMultiCpuUsage -localCpu [_get NUM_CORES 16]
  cds::log_cmd set_power_analysis_mode -leakage_power_view WC_VIEW -dynamic_power_view WC_VIEW
  cds::log_cmd set_interactive_constraint_modes {CON}
  cds::log_cmd setAnalysisMode -reset
  cds::log_cmd setAnalysisMode -analysisType onChipVariation -cppr both
  cds::log_cmd setOptMode -powerEffort low -leakageToDynamicRatio 0.5
  # Save the auto mode with the ENC. Fixed-only inter-tier via pairs
  # have no GENERATE rule and must also skip generation on restore.
  set generate [cds_boolean CDS_GENERATE_VIAS 1]
  cds::log_cmd setGenerateViaMode -auto [expr {$generate ? "true" : "false"}]
  if {$generate} { cds::log_cmd generateVias }
  # basic path groups
  cds::log_cmd createBasicPathGroups -expanded
}

namespace eval ::cds {}

# Print the exact Tcl list and execute it in the caller's scope.
proc ::cds::log_cmd {command args} {
  puts "CMD(CDS): [list $command {*}$args]"
  return [uplevel 1 [list $command {*}$args]]
}

proc ::cds::require_outputs {paths} {
  foreach path $paths {
    if {![file isfile $path] || ![file size $path]} {
      error "Missing or empty stage output: $path"
    }
    puts "INFO(CDS): Wrote $path"
  }
}

proc cds_args {name} {
  set value [_get $name]
  if {[catch {llength $value}]} {
    error "$name must be a Tcl list, got '$value'"
  }
  return $value
}

# These switches define the stage itself. Keep a single source for each.
proc cds_opt_args {name} {
  set args [cds_args $name]
  foreach flag {-incr -preCTS -postCTS -postRoute} {
    if {$flag in $args} {
      error "$name cannot override $flag"
    }
  }
  return $args
}

proc cds_boolean {name {default 0}} {
  set value [_get $name $default]
  if {$value ni {0 1}} {
    error "$name must be 0 or 1, got '$value'"
  }
  return $value
}

proc cds_skip {name} {
  set value [cds_boolean $name]
  if {$value} {
    puts "INFO(CDS): $name=1, skipping its optional operation"
  }
  return $value
}

# floorPlan -r and -s use left, bottom, right, top order.
proc cds_core_margins {margins} {
  if {[llength $margins] == 1} { set margins [lrepeat 4 $margins] }
  if {[llength $margins] != 4} { error "Expected one or four CORE_MARGIN values" }
  foreach margin $margins {
    if {![string is double -strict $margin] || !($margin >= 0 && $margin < Inf)} {
      error "Expected non-negative, finite CORE_MARGIN values"
    }
  }
  return $margins
}

# OpenROAD make_rows snaps against the absolute site grid, independently
# for each die. Work in integer DBU and admit only complete sites/rows.
proc cds::row_box_dbu {die margins pitch} {
  lassign $die x0 y0 x1 y1
  lassign $margins left bottom right top
  lassign $pitch dx dy
  if {$dx <= 0 || $dy <= 0} { error "Invalid site pitch $pitch" }
  set lx [expr {(($x0 + $left + $dx - 1) / $dx) * $dx}]
  set ly [expr {(($y0 + $bottom + $dy - 1) / $dy) * $dy}]
  set ux [expr {(($x1 - $right) / $dx) * $dx}]
  set uy [expr {(($y1 - $top) / $dy) * $dy}]
  if {$ux <= $lx || $uy <= $ly} {
    error "No rows fit die=$die margins=$margins site=$pitch (DBU)"
  }
  return [list $lx $ly $ux $uy]
}

proc cds::row_box {site die_dbu margins} {
  set dbu [dbGet head.dbUnits]
  set site_ptr [lindex [dbGet -e -p head.sites.name $site] 0]
  if {$site_ptr eq ""} { error "Unknown placement site $site" }
  set pitch [lindex [dbGet -d $site_ptr.size] 0]
  set margins_dbu [lmap m [cds_core_margins $margins] {expr {round($m * $dbu)}}]
  set box [cds::row_box_dbu $die_dbu $margins_dbu $pitch]
  puts "INFO(CDS): site=$site pitch=$pitch die=$die_dbu row_box=$box (DBU)"
  return [lmap x $box {expr {double($x) / $dbu}}]
}

# Apply manufacturing-grid rounding to the die only. The difference between
# the usable site grid and the target area remains in the outer margins.
proc cds::floorplan_geometry {site width height margins} {
  set dbu [dbGet head.dbUnits]
  set grid [expr {max(1, [dbGet -d head.mfgGrid])}]
  lassign [cds_core_margins $margins] left bottom right top
  set die_dbu {0 0}
  foreach um [list [expr {$width + $left + $right}] [expr {$height + $bottom + $top}]] {
    set value [expr {round($um * $dbu)}]
    lappend die_dbu [expr {round(double($value) / $grid) * $grid}]
  }
  lassign $die_dbu _ _ dx dy
  set die_w [expr {double($dx) / $dbu}]
  set die_h [expr {double($dy) / $dbu}]
  set box [cds::row_box $site $die_dbu $margins]
  lassign $box lx ly ux uy
  set outline [list $die_w $die_h $lx $ly [expr {$die_w - $ux}] [expr {$die_h - $uy}]]
  return [list $outline $box]
}

proc cds_pause_for_visualization {} {
  if {[_get VISUALIZE_FINAL 0] ne "1"} { return }
  puts "INFO(CDS): Type 'resume' to continue after inspecting the final design."
  win
  suspend
}

# Retain compatibility with the GUI launcher. Paths are provided by each stage.
proc cds_write_stage_manifest {results stage label record} {
  cds_write_manifest_file [file join $results handoffs $stage.tcl] $stage $label $record
}

proc cds_write_manifest_file {path stage label record} {
  file mkdir [file dirname $path]
  dict set record stage $stage
  dict set record stage_label $label
  dict set record design $::DESIGN
  set fh [open $path w]
  puts $fh "namespace eval ::handoff {}"
  puts $fh "set ::handoff::record [list $record]"
  close $fh
}
