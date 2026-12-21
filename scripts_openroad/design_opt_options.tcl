# Resolve pre-CTS options without loading a design. Make supplies the 3D defaults.
# The launcher preflight, ord-show-config and the OpenROAD stage share this path.
proc pin3d_design_opt_number {name value {kind nonnegative}} {
  if {[catch {expr {double($value)}} number] || abs($number) == Inf} {
    error "$name must be a finite number, got '$value'"
  }
  # RSZ accepts signed absolute slack margins. Electrical margins reserve
  # a fraction of the limit, while recovery and TNS select up to 100% of paths.
  if {$kind eq "electrical" && ($number < 0 || $number >= 100)} {
    error "$name must be >= 0 and < 100, got '$value'"
  }
  if {$kind eq "percent" && ($number < 0 || $number > 100)} {
    error "$name must be between 0 and 100, got '$value'"
  }
  if {$kind eq "nonnegative" && $number < 0} {
    error "$name must be nonnegative, got '$value'"
  }
  return $value
}

# OpenSTA takes the last value, including abbreviated keys such as -c and -slew.
# Keep unrelated arguments intact and emit each electrical margin exactly once.
proc pin3d_design_opt_repair {recover} {
  set base {}
  set overrides {}
  foreach {source options} [list "" [repair_design_args] REPAIR_DESIGN_ARGS [get_env_args REPAIR_DESIGN_ARGS]] {
    for {set i 0} {$i < [llength $options]} {incr i} {
      set arg [lindex $options $i]
      if {[string match -c* $arg] && [string first $arg -cap_margin] == 0} {
        set key CAP_MARGIN
      } elseif {[string match -s* $arg] && [string first $arg -slew_margin] == 0} {
        set key SLEW_MARGIN
      } else {
        lappend base $arg
        continue
      }
      set from $source
      if {$from eq ""} { set from $key }
      set value [lindex $options [incr i]]
      pin3d_design_opt_number "$from ($arg)" $value electrical
      dict set overrides $key [list $value $from]
    }
  }

  set passes {DESIGN_OPT_}
  if {$recover} { set passes {DESIGN_OPT_INIT_ DESIGN_OPT_} }
  set margins {}
  set commands {}
  foreach prefix $passes {
    set command $base
    foreach key {CAP_MARGIN SLEW_MARGIN} {
      set name $prefix$key
      set value [_get $name]
      set source $name
      if {[dict exists $overrides $key]} {
        lassign [dict get $overrides $key] value source
      }
      dict set margins $name [list $value $source]
      lappend command -[string tolower $key] $value
    }
    lappend commands $command
  }
  return [dict create margins $margins init_repair_args [lindex $commands 0] post_repair_args [lindex $commands end]]
}

proc pin3d_design_opt_options {} {
  lassign [resolve_repair_switch SKIP_DESIGN_OPT_REPAIR 0] skip_repair
  lassign [resolve_repair_switch SKIP_DESIGN_OPT_REPAIR_DESIGN $skip_repair] skip_design
  lassign [resolve_repair_switch SKIP_DESIGN_OPT_REPAIR_TIMING $skip_repair] skip_timing
  lassign [resolve_repair_switch SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT $skip_repair] skip_ties

  # Port trees are independent of RSZ repair. Internal async branches
  # require both local trees and the electrical repair pass.
  set local_trees [legacy_repair_flag PIN3D_LOCAL_TREE_ENABLE 1]
  set port_trees [legacy_repair_flag PIN3D_PORT_TREE_ENABLE 1]

  # Validate both tiers before the launcher invalidates a checkpoint.
  set extra [get_env_args DESIGN_OPT_DPL_ARGS]
  set dpl_args {}
  foreach tier {upper bottom} {
    set key PIN3D_DPL_MAX_DISPLACEMENT_[string toupper $tier]
    set limits [pin3d_detailed_placement_args [_get $key] $key]
    dict set dpl_args $tier [list {*}$limits {*}$extra]
  }

  set remove [_get DESIGN_OPT_REMOVE_BUFFERS]
  if {$remove ni {0 1}} { error "DESIGN_OPT_REMOVE_BUFFERS must be 0 or 1, got '$remove'" }
  foreach name {DESIGN_OPT_CAP_MARGIN DESIGN_OPT_SLEW_MARGIN DESIGN_OPT_INIT_CAP_MARGIN DESIGN_OPT_INIT_SLEW_MARGIN} {
    pin3d_design_opt_number $name [_get $name] electrical
  }
  set iters [_get DESIGN_OPT_RECOVER_POWER_ITERS]
  if {![string is integer -strict $iters] || $iters < 1} {
    error "DESIGN_OPT_RECOVER_POWER_ITERS must be a positive integer, got '$iters'"
  }
  set power [pin3d_design_opt_number DESIGN_OPT_RECOVER_POWER [_get DESIGN_OPT_RECOVER_POWER] percent]
  if {$skip_timing} { set power 0 }
  pin3d_design_opt_number TNS_END_PERCENT [_get TNS_END_PERCENT] percent
  if {[_get SETUP_SLACK_MARGIN] ne ""} {
    pin3d_design_opt_number SETUP_SLACK_MARGIN [_get SETUP_SLACK_MARGIN] absolute
    # repair_timing_helper already emits the caller's absolute value.
    set setup ""
    set post ""
  } else {
    set setup [pin3d_design_opt_number DESIGN_OPT_SETUP_MARGIN_PCT [_get DESIGN_OPT_SETUP_MARGIN_PCT]]
    set post [pin3d_design_opt_number DESIGN_OPT_POST_SETUP_MARGIN_PCT [_get DESIGN_OPT_POST_SETUP_MARGIN_PCT]]
  }

  set repair [pin3d_design_opt_repair [expr {$power > 0}]]
  return [dict merge $repair [dict create \
    improve_args [get_env_args DESIGN_OPT_IMPROVE_ARGS] dpl_args $dpl_args \
    local_trees $local_trees port_trees $port_trees \
    async_trees [expr {$local_trees && !$skip_design}] \
    skip_repair $skip_repair skip_design $skip_design skip_timing $skip_timing skip_ties $skip_ties \
    remove_buffers [expr {!$skip_design && $remove}] recover_power $power recover_power_iters $iters \
    setup_margin_pct $setup post_setup_margin_pct $post]]
}

proc pin3d_log_design_opt_options {options} {
  dict with options {
    puts "INFO(OR): SKIP_DESIGN_OPT_REPAIR=$skip_repair (effective)"
    puts "INFO(OR): SKIP_DESIGN_OPT_REPAIR_DESIGN=$skip_design (effective)"
    puts "INFO(OR): SKIP_DESIGN_OPT_REPAIR_TIMING=$skip_timing (effective)"
    puts "INFO(OR): SKIP_DESIGN_OPT_REPAIR_TIE_FANOUT=$skip_ties (effective)"
    set summary "remove_buffers=$remove_buffers"
    append summary " port_trees=[expr {$local_trees && $port_trees}] async_trees=$async_trees"
    if {!$skip_design} { append summary " repair_design={$init_repair_args}" }
    if {!$skip_timing} {
      append summary " tns_end_percent=[_get TNS_END_PERCENT]"
      if {$setup_margin_pct eq ""} {
        append summary " setup_margin=[_get SETUP_SLACK_MARGIN]"
      } else {
        append summary " setup=$setup_margin_pct%"
      }
      append summary " recover_power=$recover_power%"
      if {$recover_power > 0} {
        append summary " iters=$recover_power_iters"
        if {!$skip_design} { append summary " post_repair_design={$post_repair_args}" }
        if {$post_setup_margin_pct ne ""} { append summary " post_setup=$post_setup_margin_pct%" }
      }
    }
    puts "INFO(OR): design_opt effective $summary"
  }
}
