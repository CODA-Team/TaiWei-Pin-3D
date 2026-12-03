# One destination-tier buffer per direct crossing net.

proc ::tier_split_or2::single_cleanup {original_net moved_terms buffer_name branch_name} {
  set problems {}
  foreach term $moved_terms {
    if {[catch {$term connect $original_net} problem] ||
        [$term getNet] ne $original_net} {
      lappend problems "restore_sink:[$term getName]:$problem"
    }
  }
  if {$buffer_name ne ""} {
    if {[catch {delete_instance $buffer_name} problem]} {
      lappend problems "delete_buffer:$buffer_name:$problem"
    }
  }
  if {$branch_name ne ""} {
    set branch [_pin3d_find_net_by_name $branch_name]
    if {$branch ne "" && $branch ne "NULL"} {
      if {[catch {odb::dbNet_destroy $branch} problem]} {
        lappend problems "delete_branch:$branch_name:$problem"
      }
    }
  }
  return $problems
}

proc ::tier_split_or2::single_term_names {terms} {
  set names {}
  foreach term $terms {
    lappend names [$term getName]
  }
  return [lsort -unique $names]
}

proc ::tier_split_or2::split_net_single_destination {block net driver_info sinks_by_tier fp} {
  variable CFG
  lassign $driver_info driver_kind driver_obj
  set source_tier [::tier_split_or2::driver_tier $driver_kind $driver_obj]
  set dest_tier [::tier_split_or2::opposite_tier $source_tier]
  if {$dest_tier ni {upper bottom}} {
    return [list 0 driver_tier_unknown ""]
  }
  set moved_inst [dict get $sinks_by_tier [format "%s_inst" $dest_tier]]
  set moved_bterm [dict get $sinks_by_tier [format "%s_term" $dest_tier]]
  set local_inst [dict get $sinks_by_tier [format "%s_inst" $source_tier]]
  set local_bterm [dict get $sinks_by_tier [format "%s_term" $source_tier]]
  set moved [concat $moved_inst $moved_bterm]
  if {[llength [dict get $sinks_by_tier unknown]]} {
    return [list 0 unknown_sink_tier ""]
  }
  if {![llength $moved]} {
    return [list 0 no_destination_sink ""]
  }

  set buffer_info [::tier_split_or2::choose_buffer_master $dest_tier [llength $moved]]
  if {$buffer_info eq ""} {
    return [list 0 no_destination_buffer_master ""]
  }
  lassign $buffer_info master_name input_pin output_pin _ chosen_drive required_drive
  set master [::tier_split_or2::find_master_by_name $master_name]
  if {$master eq "" || $master eq "NULL"} {
    return [list 0 destination_buffer_master_lookup_failed ""]
  }

  set net_name [$net getName]
  set safe_name [::tier_split_or2::sanitize_name_component $net_name]
  set buffer_name [::tier_split_or2::ensure_unique_name $block \
    [format "%s%s_%s" $safe_name $CFG(buffer_inst_suffix) $dest_tier]]
  set branch_name [::tier_split_or2::ensure_unique_name $block \
    [format "%s%s_%s" $safe_name $CFG(branch_net_suffix) $dest_tier]]
  set record [dict create \
    record_type single_destination \
    original_net $net_name \
    branch_net $branch_name \
    split_inst $buffer_name \
    buffer_master $master_name \
    driver_kind $driver_kind \
    driver_pin [::tier_split_or2::object_label $driver_kind $driver_obj] \
    source_tier $source_tier \
    destination_tier $dest_tier \
    driver_tier $source_tier \
    buffer_tier $dest_tier \
    retained_tier $source_tier \
    moved_sinks [::tier_split_or2::iterm_name_list $moved_inst] \
    retained_sinks [::tier_split_or2::iterm_name_list $local_inst] \
    moved_bterms [::tier_split_or2::single_term_names $moved_bterm] \
    retained_bterms [::tier_split_or2::single_term_names $local_bterm]]

  puts $fp "ACTION_SINGLE net=$net_name source_tier=$source_tier destination_tier=$dest_tier driver=[::tier_split_or2::object_label $driver_kind $driver_obj] local_inst=[llength $local_inst] local_bterm=[llength $local_bterm] moved_inst=[llength $moved_inst] moved_bterm=[llength $moved_bterm] buffer=$buffer_name master=$master_name branch=$branch_name"
  if {$CFG(dry_run)} {
    return [list 1 "" $record]
  }

  set status [catch {
    set inst [odb::dbInst_create $block $master $buffer_name]
    if {$inst eq "" || $inst eq "NULL"} {
      error "cannot create destination buffer $buffer_name"
    }
    if {[llength $moved_inst]} {
      set anchor [[lindex $moved_inst 0] getInst]
      lassign [$anchor getLocation] x y
      $inst setLocation $x $y
      catch {$inst setOrient [$anchor getOrient]}
      catch {$inst setPlacementStatus [$anchor getPlacementStatus]}
    } else {
      lassign [ord::get_die_area] lx ly ux uy
      set dbu [::tier_split_or2::dbu_per_um]
      set x [expr {round(($lx + $ux) * 0.5 * $dbu)}]
      if {$dest_tier eq "upper"} {
        set y [expr {round(($CFG(split_y_um) + $uy) * 0.5 * $dbu)}]
      } else {
        set y [expr {round(($ly + $CFG(split_y_um)) * 0.5 * $dbu)}]
      }
      $inst setLocation $x $y
      $inst setPlacementStatus PLACED
    }
    set branch [odb::dbNet_create $block $branch_name]
    if {$branch eq "" || $branch eq "NULL"} {
      error "cannot create destination net $branch_name"
    }
    set input [$inst findITerm $input_pin]
    set output [$inst findITerm $output_pin]
    if {$input eq "" || $input eq "NULL" || $output eq "" || $output eq "NULL"} {
      error "missing input/output pins on $buffer_name"
    }
    $input connect $net
    $output connect $branch
    foreach sink $moved {
      $sink connect $branch
    }
    ::tier_split_or2::remember_created_split_objects \
      $inst $branch $input $output $moved_inst

    if {[::tier_split_or2::driver_net $driver_obj] ne $net ||
        [_pin3d_iterm_net $input] ne $net ||
        [_pin3d_iterm_net $output] ne $branch} {
      error "driver or split-buffer pins changed unexpectedly on $net_name"
    }
    foreach sink $moved {
      if {[$sink getNet] ne $branch} {
        error "destination sink not moved to $branch_name"
      }
    }
    foreach sink [concat $local_inst $local_bterm] {
      if {[$sink getNet] ne $net} {
        error "source-tier sink moved from $net_name"
      }
    }
  } problem problem_options]
  if {$status} {
    set cleanup_problems [::tier_split_or2::single_cleanup \
      $net $moved $buffer_name $branch_name]
    if {[llength $cleanup_problems]} {
      error "Split of $net_name failed: $problem; rollback failed: $cleanup_problems"
    }
    return -options $problem_options $problem
  }
  puts $fp "  VERIFY_OK status=valid topology=single_destination"
  return [list 1 "" $record]
}
