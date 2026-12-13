# tier_netlist_utils.tcl
# Shared OpenDB queries for placement, clock tracing and port buffering.

proc master_has_site {m} {
  # Return 1 if master is bound to a SITE (typical stdcell), else 0.
  if {![catch {set s [::odb::dbMaster_getSite $m]}]} {
    if {$s ne "" && $s ne "NULL"} { return 1 }
  }
  return 0
}

proc _pin3d_iterm_full_name {iterm} {
  return "[[$iterm getInst] getName]/[[$iterm getMTerm] getName]"
}

proc _pin3d_iterm_net {iterm} {
  if {$iterm eq "" || $iterm eq "NULL"} {
    return ""
  }
  if {[catch {set net [$iterm getNet]}]} {
    return ""
  }
  if {$net eq "" || $net eq "NULL"} {
    return ""
  }
  return $net
}

proc _pin3d_safe_sigtype_from_mterm {mterm} {
  if {[catch {set sig_type [$mterm getSigType]}]} {
    return "SIGNAL"
  }
  return $sig_type
}

proc _pin3d_safe_iotype_from_mterm {mterm} {
  if {[catch {set io_type [$mterm getIoType]}]} {
    return ""
  }
  return $io_type
}

proc _pin3d_master_signal_io_summary {master} {
  set input_name ""
  set output_name ""
  set input_count 0
  set output_count 0
  foreach mterm [$master getMTerms] {
    set sig_type [_pin3d_safe_sigtype_from_mterm $mterm]
    if {$sig_type eq "POWER" || $sig_type eq "GROUND"} {
      continue
    }
    switch -- [_pin3d_safe_iotype_from_mterm $mterm] {
      INPUT {
        incr input_count
        set input_name [$mterm getName]
      }
      OUTPUT {
        incr output_count
        set output_name [$mterm getName]
      }
      INOUT {
        return [list -1 -1 "" ""]
      }
    }
  }
  return [list $input_count $output_count $input_name $output_name]
}
