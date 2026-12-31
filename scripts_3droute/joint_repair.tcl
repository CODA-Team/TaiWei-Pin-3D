# Optimize both tiers, or run one legalize-and-checkpoint step between GR updates.
# Read this only after the joint command has injected real passive networks.
foreach utility {util placement_utils detailed_placement_utils placement_opt_utils global_route_utils} {
  source [file join $::env(OPENROAD_SCRIPTS_DIR) $utility.tcl]
}

# Compare the explicit input constraints only. Mixed nets are ordinary
# repair candidates and the second GR pass rebuilds their HBT mappings.
proc pin3d_joint_locked_pins {locks} {
  set block [ord::get_db_block]
  set result {}
  dict for {name locked} [dict get $locks nets] {
    set net [$block findNet $name]
    set pins {}
    foreach it [$net getITerms] {
      lappend pins [list [[$it getInst] getName] [[$it getMTerm] getName]]
    }
    foreach bt [$net getBTerms] { lappend pins [list [$bt getName]] }
    lappend result [list net $name [lsort $pins]]
  }
  dict for {name locked} [dict get $locks instances] {
    set inst [$block findInst $name]
    set pins {}
    foreach it [$inst getITerms] {
      set net [$it getNet]
      if {$net ni {"" NULL}} { lappend pins [list [[$it getMTerm] getName] [$net getName]] }
    }
    lappend result [list inst $name [[$inst getMaster] getName] [lsort $pins]]
  }
  return $result
}

# Reapply the native tier policy, then check the original user locks.
proc pin3d_joint_masks {allow_net tier locks} {
  pin3d_apply_route_masks $allow_net $tier $locks
  set block [ord::get_db_block]
  foreach {kind finder label} {nets findNet net instances findInst instance} {
    dict for {name locked} [dict get $locks $kind] {
      set object [$block $finder $name]
      if {$object in {"" NULL} || ![$object isDoNotTouch]} {
        error "Lost protected $label $name during joint repair of $tier"
      }
    }
  }
  puts "PIN3D_JOINT_MASK tier=$tier protected_nets=[dict size [dict get $locks nets]] allow_net=$allow_net"
}

proc pin3d_joint_verify_cells {before path} {
  set block [ord::get_db_block]
  set rows {}
  set input_nets {}
  set buffers 0
  set resized 0
  set clones 0
  foreach inst [$block getInsts] {
    set name [$inst getName]
    set new [[$inst getMaster] getName]
    set tier [_or_inst_tier $inst]
    if {$tier ni {upper bottom}} { error "Unclassified physical tier for $name" }
    if {[$inst getPlacementStatus] ni {PLACED FIRM LOCKED COVER}} {
      error "Unplaced cell after joint repair: $name"
    }
    set added [expr {![dict exists $before $name]}]
    if {!$added} {
      lassign [dict get $before $name] old old_tier
      dict unset before $name
      if {$tier ne $old_tier} { error "Repair moved $name between dies" }
      if {$old eq $new} { continue }
      set original [sta::find_liberty_cell $old]
      set cell [sta::find_liberty_cell $new]
      if {$original in {"" NULL} || $cell in {"" NULL} || ![sta::equiv_cells $original $cell]} {
        error "Unverified replacement of $name from $old to $new"
      }
      lappend rows [list resize $name $old $new]
      incr resized
    } else {
      set cell [sta::find_liberty_cell $new]
      if {$cell in {"" NULL}} { error "Unknown inserted Liberty cell: $name ($new)" }
      set is_buffer [sta::LibertyCell_is_buffer $cell]
    }
    set inputs {}
    set outputs {}
    foreach terminal [$inst getITerms] {
      set pin [$terminal getMTerm]
      set kind [$pin getSigType]
      set net [$terminal getNet]
      if {$kind in {POWER GROUND}} {
        set domain [expr {$tier eq "upper" ? "TOP" : "BOT"}]
        set supply [expr {$kind eq "POWER" ? "VDD" : "VSS"}]
        if {$net in {"" NULL} || [$net getName] ne "${domain}_$supply" || [$net getSigType] ne $kind} {
          error "Invalid PG connection at $name/[$pin getName]"
        }
        lappend rows [list pg $name [$pin getName] [$net getName]]
      } elseif {$added} {
        if {$net in {"" NULL}} { error "Floating inserted pin at $name/[$pin getName]" }
        switch -- [$pin getIoType] {
          INPUT {
            lappend inputs [$pin getName]
            if {$is_buffer} { dict set input_nets $net 1 }
          }
          OUTPUT { lappend outputs [$pin getName] }
          default { error "Invalid inserted pin at $name/[$pin getName]" }
        }
      }
    }
    if {$added} {
      if {![llength $inputs] || [llength $outputs] != 1} {
        error "Inserted cell must have inputs and one output: $name"
      }
      if {$is_buffer} {
        if {[llength $inputs] != 1} { error "Inserted buffer must have one input: $name" }
        lappend rows [list buffer $name $new [lindex $inputs 0] [lindex $outputs 0]]
        incr buffers
      } else {
        # A candidate clone still needs an equivalent source gate and
        # matching input functions in the independent checkpoint check.
        lappend rows [list clone $name $new]
        incr clones
      }
    }
  }
  # The deleted dbInst no longer exists. Resolve its original master and
  # record the pins needed to contract the buffer in the input checkpoint.
  dict for {name original} $before {
    lassign $original old tier
    set cell [sta::find_liberty_cell $old]
    set master [[ord::get_db] findMaster $old]
    if {$tier ni {upper bottom} || $master in {"" NULL} || $cell in {"" NULL}
        || ![sta::LibertyCell_is_buffer $cell]} {
      error "Removal of non-buffer or unknown instance: $name ($old)"
    }
    lassign [_pin3d_master_signal_io_summary $master] ni no input output
    if {$ni != 1 || $no != 1} { error "Invalid removed buffer pins at $name" }
    lappend rows [list remove $name $old $input $output]
  }
  # Store the unique upstream terminal of each inserted buffer's input net
  # so structural verification can check direction, including buffer chains.
  foreach net [dict keys $input_nets] {
    set drivers {}
    foreach it [$net getITerms] {
      if {[[$it getMTerm] getIoType] eq "OUTPUT"} {
        lappend drivers [list driver [[$it getInst] getName] [[$it getMTerm] getName]]
      }
    }
    foreach bt [$net getBTerms] {
      if {[$bt getIoType] eq "INPUT"} { lappend drivers [list driver PIN [$bt getName]] }
    }
    if {[llength $drivers] != 1} { error "Ambiguous driver of buffer input net [$net getName]" }
    lappend rows [lindex $drivers 0]
  }
  set stream [open $path {WRONLY CREAT EXCL}]
  try {
    foreach row $rows {
      foreach value $row {
        if {[regexp {[\r\n\t]} $value]} { error "Invalid repair manifest token" }
      }
      puts $stream [join $row "\t"]
    }
  } finally { close $stream }
  puts "PIN3D_JOINT_CELLS buffers=$buffers resized=$resized removed=[dict size $before] clones=$clones"
}

proc pin3d_joint_repair {dir} {
  if {[design_is_routed] || [grt::have_routes] || ![est::have_estimated_parasitics]} {
    error "Joint repair requires the unsplit CTS graph with injected RC and no FastRoute routes"
  }
  set skip [stage_skip_repair SKIP_GRT_REPAIR]
  set skip_design [repair_step_skipped SKIP_GRT_REPAIR_DESIGN $skip]
  set skip_timing [repair_step_skipped SKIP_GRT_REPAIR_TIMING $skip]
  set skip_setup [repair_step_skipped SKIP_GRT_REPAIR_SETUP $skip_timing]
  set skip_hold [repair_step_skipped SKIP_GRT_REPAIR_HOLD $skip_timing]
  if {$skip_design && $skip_setup && $skip_hold} { error "Joint repair requested but all repair steps are disabled" }
  if {![_pin3d_boolean_env PIN3D_INACTIVE_TIER_DONT_TOUCH 1]} {
    error "Joint repair requires inactive-tier instance protection"
  }
  set tiers {upper bottom}
  if {[info exists ::env(PIN3D_JOINT_REPAIR_STEP)]} {
    # A new process reads the previous legalized checkpoint and receives
    # route-bound RC before the next phase. Never silently skip a boundary.
    set step $::env(PIN3D_JOINT_REPAIR_STEP)
    if {$step ni {upper_design upper_timing bottom_design bottom_timing}} {
      error "Invalid PIN3D_JOINT_REPAIR_STEP '$step'"
    }
    lassign [split $step _] tiers phase
    if {$phase eq "design"} {
      if {$skip_design} { error "Requested repair step $step is disabled" }
      set skip_setup 1
      set skip_hold 1
    } else {
      if {$skip_setup && $skip_hold} { error "Requested repair step $step is disabled" }
      set skip_design 1
    }
    puts "PIN3D_JOINT_REPAIR_STEP step=$step"
  }
  file mkdir $dir
  foreach file {4_cts.def 4_cts.sdc 4_cts.v repair_cells.tsv} {
    if {[file exists [file join $dir $file]]} { error "Refusing to overwrite $dir/$file" }
  }
  # Route all optional diagnostic checkpoints to this private work directory.
  set ::env(RESULTS_DIR) $dir
  set ::stage_name joint_repair
  set locks [pin3d_capture_placement_locks]
  set locked_pins [pin3d_joint_locked_pins $locks]
  set before {}
  foreach inst [[ord::get_db_block] getInsts] {
    dict set before [$inst getName] [list [[$inst getMaster] getName] [_or_inst_tier $inst]]
  }
  set padding [_get CELL_PAD_IN_SITES_DETAIL_PLACEMENT 0]
  set_placement_padding -global -left $padding -right $padding
  if {[env_var_exists_and_non_empty DONT_USE_CELLS]} {
    set_dont_use $::env(DONT_USE_CELLS)
  }
  puts "PIN3D_JOINT_REPAIR policy=native initial_rc=f3dgr incremental_rc=placement"
  # Keep the two native DPL boundaries. Refresh setup before hold can read
  # its new loads, and include moves from each legalization in the same update.
  set phases {}
  if {!$skip_design} { lappend phases design }
  if {!$skip_setup} { lappend phases setup }
  if {!$skip_hold} { lappend phases hold }
  foreach tier $tiers {
    set allow_net [pin3d_resolve_allow_net $tier]
    pin3d_with_tier_view $tier {
      apply_tier_policy $tier -fixlib 1 -netlist_mask 0 -rebuild_rows 1
    }
    pin3d_joint_masks $allow_net $tier $locks
    foreach phase $phases {
      set changed [pin3d_with_repair_rc {
        if {$phase eq "design"} {
          log_cmd repair_design {*}[repair_design_args] {*}[get_env_args REPAIR_DESIGN_ARGS]
        } else {
          repair_timing_helper -$phase
        }
        pin3d_joint_masks $allow_net $tier $locks
        if {$phase eq "design"} {
          pin3d_detailed_placement_for_tier $tier [_get PIN3D_POST_DESIGN_DPL_MAX_DISPLACEMENT]
          pin3d_joint_masks $allow_net $tier $locks
        } elseif {$phase eq "hold" || $skip_hold} {
          pin3d_detailed_placement_for_tier $tier [_get PIN3D_POST_TIMING_DPL_MAX_DISPLACEMENT]
        }
      }]
      puts "PIN3D_JOINT_REPAIR_RC tier=$tier phase=$phase changed_nets=$changed model=placement"
    }
    pin3d_with_tier_view $tier { check_placement -verbose }
    pin3d_joint_sta_report repair_$tier
  }
  pin3d_joint_masks all release $locks
  pin3d_clear_macro_halos
  pin3d_connect_existing_stdcell_pg
  if {[pin3d_joint_locked_pins $locks] ne $locked_pins} { error "Joint repair changed protected terminals" }
  pin3d_joint_verify_cells $before [file join $dir repair_cells.tsv]
  write_verilog [file join $dir 4_cts.v]
  write_def [file join $dir 4_cts.def]
  file copy -- $::env(PIN3D_JOINT_SDC) [file join $dir 4_cts.sdc]
  puts "PIN3D_JOINT_REPAIR_COMPLETE dir=$dir"
}
