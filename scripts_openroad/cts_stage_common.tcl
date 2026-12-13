# ============================================================
# cts_stage_common.tcl
# Shared helpers for staged OpenROAD CTS:
#   ord-cts      -> owner-tree construction
#   ord-cts-post -> receive-tier post-CTS optimization
# Stage entrypoints declare their own paths; these helpers do not schedule CTS.
# ============================================================

if {![llength [info commands or_cts_owner_tier]] || ![llength [info commands apply_tier_policy]]} {
  source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
}

proc or_cts_receive_tier {} {
  return [or_cts_fix_tier]
}

# The next stage reads DEF + SDC. Neither write_def nor OpenSTA write_sdc
# includes OpenROAD's dont_touch flags. Export the surviving input and hook
# locks only after the caller has removed all temporary optimization masks.
proc pin3d_append_cts_locks {sdc_path} {
  set locks [pin3d_capture_placement_locks]
  set file [open $sdc_path a]
  try {
    foreach {kind command} {instances get_cells nets get_nets} {
      set names [lsort [dict keys [dict get $locks $kind]]]
      if {![llength $names]} { continue }
      # Quote each name once. Passing a nested Tcl list through OpenSTA's
      # pattern parser doubles the backslashes in escaped bus indices.
      foreach name $names {
        puts $file [format {set_dont_touch [%s %s]} $command [list $name]]
      }
      puts "INFO(OR): preserved [llength $names] locked $kind in $sdc_path"
    }
  } finally {
    close $file
  }
}

# Fix only movable cells on the inactive die. DEF FIXED cells, macros and
# COVER cells must retain their input status even when the stage fails.
proc or_cts_freeze_tier {tier} {
  if {$tier ni {upper bottom}} { error "Unsupported CTS tier '$tier'" }
  set pattern "*_$tier"
  set saved {}
  foreach inst [[ord::get_db_block] getInsts] {
    set master [$inst getMaster]
    if {![string match -nocase $pattern [$master getName]] ||
        [$master getType] in {BLOCK COVER} || ![master_has_site $master]} {
      continue
    }
    set status [$inst getPlacementStatus]
    if {$status in {FIRM LOCKED COVER}} { continue }
    dict set saved [$inst getName] $status
    $inst setPlacementStatus FIRM
  }
  puts "INFO(OR): CTS temporarily fixed [dict size $saved] cells on $tier"
  return $saved
}

proc or_cts_restore_tier {saved} {
  set block [ord::get_db_block]
  dict for {name status} $saved {
    set inst [$block findInst $name]
    if {$inst ni {"" NULL}} { $inst setPlacementStatus $status }
  }
}

proc or_cts_report_stage_banner {stage_label active_tier fixed_tier allow_net} {
  puts "INFO(OR): staged CTS stage='$stage_label' owner_tier=[or_cts_owner_tier] receive_tier=[or_cts_receive_tier] active_tier=$active_tier fixed_tier=$fixed_tier allow_net=$allow_net"
}

# Save a failure checkpoint at the caller's explicit prefix.
# Called after leaving the tier view, so both real master sets are present.
proc or_cts_save_failure_checkpoint {prefix} {
  puts "INFO(OR): Saving CTS failure checkpoint ${prefix}.odb / ${prefix}.sdc"
  write_db ${prefix}.odb
  write_sdc -no_timestamp ${prefix}.sdc
}
