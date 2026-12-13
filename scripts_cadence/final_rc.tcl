# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# final_rc.tcl | Reporting helpers shared by cds-final and cds-restore.
# The main scripts own the checkpoint, RC selection and tool commands.
# ============================================================

# A merged DEF carries the row grid of the last active die. timeDesign
# queries every cell's site. Add the missing grid only in the reporting
# session, without placing cells or writing the database back.
proc cds_prepare_report_rows {} {
  set upper [_get UPPER_SITE]
  set bottom [_get BOTTOM_SITE]
  if {$upper eq "" || $bottom eq "" || $upper eq $bottom} { return }
  set sites [dbGet -e -u top.fPlan.rows.site.name]
  set core [lindex [dbGet top.fPlan.coreBox] 0]
  foreach site [list $upper $bottom] {
    if {$site ni $sites} {
      cds::log_cmd createRow -noCheck -site $site -area $core
    }
  }
}

# Check both sources before loading either SPEF corner.
proc cds_validate_final_spef {spef def netlist} {
  if {![file isfile $spef]} { error "Final SPEF is missing: $spef" }
  foreach input [list $def $netlist] {
    if {[file mtime $spef] < [file mtime $input]} {
      error "Final SPEF predates routed input $input. Regenerate it before evaluation."
    }
  }
}

proc cds_write_extraction_config {path mode corners si_aware {spef ""}} {
  set fh [open $path w]
  try {
    puts $fh "final_rc_mode=$mode"
    puts $fh "corner_initialization=$corners"
    puts $fh "physical_process=[cds_physical_process]"
    puts $fh "runtime_process=[cds_process_node]"
    puts $fh "drc_mode=[cds_drc_mode]"
    puts $fh "si_aware=$si_aware"
    puts $fh "qrc_file=[_get QRC_FILE]"
    if {$mode eq "spef"} { puts $fh "spef=$spef" }
    puts $fh "model_scope=research; physical 3D calibration is not certified"
  } finally {
    close $fh
  }
  puts "INFO(RC): final_rc_mode=$mode si_aware=$si_aware"
}
