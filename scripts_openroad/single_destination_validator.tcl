# Validate the current single-buffer boundary. Historical endpoint names may
# change during normal same-tier optimization; the protected buffer is stable.

proc _pin3d_single_term_tier {iterm} {
  set inst [$iterm getInst]
  set tier [_or_inst_tier $inst]
  if {$tier eq "split_buffer"} {
    set tier [_or_split_buffer_physical_tier $inst]
  }
  return $tier
}

proc _pin3d_validate_single_destination_entry {record} {
  foreach key {split_inst buffer_master source_tier destination_tier driver_kind driver_pin} {
    if {![dict exists $record $key]} {
      return [dict create status violated reason "single_manifest_missing_$key"]
    }
  }
  set source_tier [dict get $record source_tier]
  set dest_tier [dict get $record destination_tier]
  if {$source_tier ni {upper bottom} || $dest_tier ni {upper bottom} ||
      $source_tier eq $dest_tier} {
    return [dict create status violated reason invalid_record_tiers]
  }
  set inst [_pin3d_find_inst_by_name [dict get $record split_inst]]
  if {$inst eq "" || $inst eq "NULL"} {
    return [dict create status violated reason split_buffer_missing]
  }
  set info [_pin3d_buffer_inst_io $inst 1]
  if {$info eq ""} {
    return [dict create status violated reason split_buffer_invalid]
  }
  if {[_or_split_buffer_physical_tier $inst] ne $dest_tier} {
    return [dict create status violated reason split_buffer_tier_changed]
  }
  if {[[$inst getMaster] getName] ne [dict get $record buffer_master]} {
    return [dict create status violated reason split_buffer_master_changed]
  }
  set input [dict get $info input]
  set output [dict get $info output]
  set source_net [_pin3d_iterm_net $input]
  set branch_net [_pin3d_iterm_net $output]
  if {$source_net eq "" || $source_net eq "NULL" ||
      $branch_net eq "" || $branch_net eq "NULL" ||
      $source_net eq $branch_net} {
    return [dict create status violated reason split_buffer_connection_invalid]
  }

  set source_drivers 0
  foreach iterm [$source_net getITerms] {
    if {$iterm eq $input} { continue }
    set direction [string toupper [[$iterm getMTerm] getIoType]]
    if {$direction eq "OUTPUT"} {
      incr source_drivers
      if {[_pin3d_single_term_tier $iterm] ne $source_tier} {
        return [dict create status violated reason source_driver_wrong_tier]
      }
    } elseif {$direction eq "INPUT" &&
              [_pin3d_single_term_tier $iterm] ne $source_tier} {
      return [dict create status violated reason source_sink_wrong_tier]
    }
  }
  foreach bterm [$source_net getBTerms] {
    set direction [string toupper [$bterm getIoType]]
    if {$direction eq "INPUT"} {
      incr source_drivers
    }
    if {[_or_bterm_tier $bterm] ne $source_tier} {
      return [dict create status violated reason source_bterm_wrong_tier]
    }
  }
  if {$source_drivers != 1} {
    return [dict create status violated reason "source_driver_count_$source_drivers"]
  }

  set branch_drivers 0
  foreach iterm [$branch_net getITerms] {
    if {$iterm eq $output} {
      incr branch_drivers
      continue
    }
    set direction [string toupper [[$iterm getMTerm] getIoType]]
    if {$direction eq "OUTPUT"} {
      return [dict create status violated reason branch_has_other_driver]
    }
    if {$direction eq "INPUT" &&
        [_pin3d_single_term_tier $iterm] ne $dest_tier} {
      return [dict create status violated reason branch_sink_wrong_tier]
    }
  }
  foreach bterm [$branch_net getBTerms] {
    if {[string toupper [$bterm getIoType]] eq "INPUT"} {
      return [dict create status violated reason branch_has_input_bterm]
    }
    if {[_or_bterm_tier $bterm] ne $dest_tier} {
      return [dict create status violated reason branch_bterm_wrong_tier]
    }
  }
  if {$branch_drivers != 1} {
    return [dict create status violated reason branch_driver_invalid]
  }
  return [dict create status valid reason single_destination_boundary_preserved \
    source_net [$source_net getName] branch_net [$branch_net getName]]
}

if {[llength [info commands _pin3d_validate_split_entry]] &&
    ![llength [info commands _pin3d_validate_legacy_split_entry]]} {
  rename _pin3d_validate_split_entry _pin3d_validate_legacy_split_entry
  proc _pin3d_validate_split_entry {record} {
    if {[dict exists $record record_type] &&
        [dict get $record record_type] eq "single_destination"} {
      return [_pin3d_validate_single_destination_entry $record]
    }
    return [_pin3d_validate_legacy_split_entry $record]
  }
}

if {[llength [info commands _pin3d_repair_split_entry]] &&
    ![llength [info commands _pin3d_repair_legacy_split_entry]]} {
  rename _pin3d_repair_split_entry _pin3d_repair_legacy_split_entry
  proc _pin3d_repair_split_entry {record {quiet 0}} {
    if {[dict exists $record record_type] &&
        [dict get $record record_type] eq "single_destination"} {
      return [dict create repaired 0 reason single_destination_auto_repair_disabled]
    }
    return [_pin3d_repair_legacy_split_entry $record $quiet]
  }
}
