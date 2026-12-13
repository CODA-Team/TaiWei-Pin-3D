# tier_classification.tcl
# Classify instance, terminal and net tiers from physical masters and routing layers.

proc _or_inst_tier {inst} {
  set master [$inst getMaster]
  set mname [$master getName]
  if {[string match -nocase "*_upper" $mname]} {
    return "upper"
  }
  if {[string match -nocase "*_bottom" $mname] || [string match -nocase "*_lower" $mname]} {
    return "bottom"
  }
  return "unknown"
}

proc _net_tier_presence {net_ptr} {
  set upper_count 0
  set bottom_count 0
  set unknown_count 0

  foreach it [$net_ptr getITerms] {
    set mt [$it getMTerm]
    if {[catch {set st [$mt getSigType]}]} {
      set st "SIGNAL"
    }
    if {$st eq "POWER" || $st eq "GROUND"} {
      continue
    }

    set tier [_or_inst_tier [$it getInst]]
    switch -- $tier {
      upper   { incr upper_count }
      bottom  { incr bottom_count }
      default { incr unknown_count }
    }
  }

  return [list $upper_count $bottom_count $unknown_count]
}

proc _or_layer_to_tier {layer_name} {
  set layer_name [string trim $layer_name]
  if {$layer_name eq ""} {
    return "unknown"
  }

  set lname [string tolower $layer_name]
  if {$lname in {hb_layer v_hb_b v_hb_t}} {
    return "unknown"
  }
  if {[string match "via*" $lname]} {
    return "unknown"
  }
  if {$lname eq "hbm_t" || [string match "*_m" $lname]} {
    return "upper"
  }
  return "bottom"
}

proc _or_bterm_routing_layers {bterm_ptr} {
  set layers {}
  if {$bterm_ptr eq ""} {
    return $layers
  }

  if {[catch {set bpins [$bterm_ptr getBPins]}]} {
    return $layers
  }
  foreach bpin $bpins {
    if {[catch {set boxes [$bpin getBoxes]}]} {
      continue
    }
    foreach box $boxes {
      if {[catch {set layer [$box getTechLayer]}]} {
        continue
      }
      if {$layer eq "" || $layer eq "NULL"} {
        continue
      }
      if {[catch {set layer_name [$layer getName]}]} {
        continue
      }
      if {$layer_name eq ""} {
        continue
      }
      lappend layers $layer_name
    }
  }
  return [lsort -unique $layers]
}

proc _or_bterm_tier {bterm_ptr} {
  set has_upper 0
  set has_bottom 0
  foreach layer [_or_bterm_routing_layers $bterm_ptr] {
    switch -- [_or_layer_to_tier $layer] {
      upper {
        set has_upper 1
      }
      bottom {
        set has_bottom 1
      }
      default {
      }
    }
  }

  if {$has_upper && !$has_bottom} {
    return "upper"
  }
  if {$has_bottom && !$has_upper} {
    return "bottom"
  }
  return "unknown"
}

proc tier_net_structural_presence_detail_counts {net_ptr} {
  set upper_count 0
  set bottom_count 0
  set io_count 0
  set unknown_count 0

  foreach it [$net_ptr getITerms] {
    set mt [$it getMTerm]
    if {[catch {set st [$mt getSigType]}]} {
      set st "SIGNAL"
    }
    if {$st eq "POWER" || $st eq "GROUND"} {
      continue
    }

    set inst [$it getInst]
    set tier [_or_inst_tier $inst]
    switch -- $tier {
      upper   { incr upper_count }
      bottom  { incr bottom_count }
      default { incr unknown_count }
    }
  }

  if {![catch {set bterms [$net_ptr getBTerms]}]} {
    foreach bterm $bterms {
      if {[catch {set st [$bterm getSigType]}]} {
        set st "SIGNAL"
      }
      if {$st eq "POWER" || $st eq "GROUND"} {
        continue
      }
      incr io_count
      switch -- [_or_bterm_tier $bterm] {
        upper {
          incr upper_count
        }
        bottom {
          incr bottom_count
        }
        default {
          incr unknown_count
        }
      }
    }
  }

  return [list $upper_count $bottom_count $io_count $unknown_count]
}

proc tier_net_presence_detail_counts {net_ptr} {
  set upper_count 0
  set bottom_count 0
  set io_count 0
  set unknown_count 0

  foreach it [$net_ptr getITerms] {
    set mt [$it getMTerm]
    if {[catch {set st [$mt getSigType]}]} {
      set st "SIGNAL"
    }
    if {$st eq "POWER" || $st eq "GROUND"} {
      continue
    }

    set tier [_or_inst_tier [$it getInst]]
    switch -- $tier {
      upper   { incr upper_count }
      bottom  { incr bottom_count }
      default { incr unknown_count }
    }
  }

  if {![catch {set bterms [$net_ptr getBTerms]}]} {
    foreach bterm $bterms {
      if {[catch {set st [$bterm getSigType]}]} {
        set st "SIGNAL"
      }
      if {$st eq "POWER" || $st eq "GROUND"} {
        continue
      }
      incr io_count
      switch -- [_or_bterm_tier $bterm] {
        upper {
          incr upper_count
        }
        bottom {
          incr bottom_count
        }
        default {
          incr unknown_count
        }
      }
    }
  }

  return [list $upper_count $bottom_count $io_count $unknown_count]
}

proc tier_net_mixed_fanout_detail_counts {net_ptr} {
  set upper_count 0
  set bottom_count 0
  set io_count 0
  set unknown_count 0

  foreach it [$net_ptr getITerms] {
    set mt [$it getMTerm]
    if {[catch {set st [$mt getSigType]}]} {
      set st "SIGNAL"
    }
    if {$st eq "POWER" || $st eq "GROUND"} {
      continue
    }
    if {[catch {set io_type [$mt getIoType]}]} {
      set io_type ""
    }
    if {$io_type ne "INPUT"} {
      continue
    }

    set tier [_or_inst_tier [$it getInst]]
    switch -- $tier {
      upper   { incr upper_count }
      bottom  { incr bottom_count }
      default { incr unknown_count }
    }
  }

  if {![catch {set bterms [$net_ptr getBTerms]}]} {
    foreach bterm $bterms {
      if {[catch {set st [$bterm getSigType]}]} {
        set st "SIGNAL"
      }
      if {$st eq "POWER" || $st eq "GROUND"} {
        continue
      }
      if {[catch {set io_type [$bterm getIoType]}]} {
        set io_type ""
      }
      if {$io_type ne "OUTPUT"} {
        continue
      }

      incr io_count
      switch -- [_or_bterm_tier $bterm] {
        upper {
          incr upper_count
        }
        bottom {
          incr bottom_count
        }
        default {
          incr unknown_count
        }
      }
    }
  }

  return [list $upper_count $bottom_count $io_count $unknown_count]
}

proc _net_optimization_class {net_ptr} {
  lassign [tier_net_presence_detail_counts $net_ptr] upper_count bottom_count io_count unknown_count
  set has_upper [expr {$upper_count > 0}]
  set has_bottom [expr {$bottom_count > 0}]
  set has_unknown [expr {$unknown_count > 0}]

  if {$has_unknown} {
    return "unknown"
  }
  if {$has_upper && $has_bottom} {
    return "mixed"
  }
  if {$has_upper} {
    return "upper_only"
  }
  if {$has_bottom} {
    return "bottom_only"
  }
  if {$io_count > 0} {
    return "ignore"
  }
  return "ignore"
}
