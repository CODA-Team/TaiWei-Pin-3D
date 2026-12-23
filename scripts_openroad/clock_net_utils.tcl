# clock_net_utils.tcl
# Select the clock owner and identify clock nets for placement, masks and reports.

proc or_cts_owner_tier {} {
  set cts_layer "bottom"
  if {[info exists ::env(CTS_LAYER)] && $::env(CTS_LAYER) ne ""} {
    set cts_layer [string tolower $::env(CTS_LAYER)]
  }
  if {$cts_layer ne "upper" && $cts_layer ne "bottom"} {
    error "CTS_LAYER must be upper or bottom, got '$cts_layer'"
  }
  return $cts_layer
}

proc or_cts_fix_tier {} {
  if {[or_cts_owner_tier] eq "upper"} {
    return "bottom"
  }
  return "upper"
}

# Resolve each SDC source on the current block. A port can drive a net
# with a different name and a generated clock can start on an instance pin.
# The port-tree pass checks IDs directly. Masks and reports expand the names.
proc _sdc_clock_source_nets {} {
  set sources {}
  foreach clock [all_clocks] {
    foreach pin [$clock sources] {
      if {[$pin is_top_level_port]} {
        set term [sta::sta_to_db_port [$pin port]]
      } else {
        set term [sta::sta_to_db_pin $pin]
      }
      if {$term in {"" NULL}} { continue }
      set net [$term getNet]
      if {$net ni {"" NULL}} {
        dict set sources [$net getId] [$net getName]
      }
    }
  }
  return $sources
}

# Keep optional port hints for masks and reports that run with partial SDC.
proc _clock_port_name_candidates {{sdc_path ""}} {
  set names {}
  if {[info exists ::clk_port_name]} { lappend names $::clk_port_name }
  foreach key {CLOCK_PORT CLK_PORT_NAME CLK_PORT} {
    if {[info exists ::env($key)]} { lappend names {*}$::env($key) }
  }
  if {$sdc_path ne "" && [file exists $sdc_path]} {
    set fp [open $sdc_path r]
    try {
      while {[gets $fp line] >= 0} {
        if {[regexp {^\s*set\s+clk_port_name\s+([^\s#;]+)} $line -> name]
            || [regexp {create_clock.*\[get_ports\s+([^\]\s]+)\]} $line -> name]} {
          if {[string index $name 0] ne "$"} { lappend names $name }
        }
      }
    } finally {
      close $fp
    }
  }
  return [lsort -unique $names]
}

proc _collect_db_clock_net_names {} {
  array set clock_names {}
  set block [ord::get_db_block]
  foreach net [$block getNets] {
    if {[catch {set sig_type [$net getSigType]}]} {
      set sig_type "SIGNAL"
    }
    if {$sig_type eq "CLOCK"} {
      set clock_names([$net getName]) 1
    }
  }
  return [array names clock_names]
}

proc _pin3d_clock_propagation_graph_cache_key {} {
  if {![info exists ::pin3d_metric_snapshot_epoch]} {
    set ::pin3d_metric_snapshot_epoch 0
  }
  return $::pin3d_metric_snapshot_epoch
}

proc _pin3d_is_seq_like_master_name {master_name} {
  return [expr {[regexp -nocase -- {(^|_)(async_dff|dff|sdff|dlh|dll|tlat|sdf|latch|sdlatch)} $master_name]}]
}

proc _pin3d_inst_signal_output_iterms {inst} {
  set outputs {}
  foreach iterm [$inst getITerms] {
    set mterm [$iterm getMTerm]
    set sig_type [_pin3d_safe_sigtype_from_mterm $mterm]
    if {$sig_type eq "POWER" || $sig_type eq "GROUND"} {
      continue
    }
    if {[_pin3d_safe_iotype_from_mterm $mterm] eq "OUTPUT"} {
      lappend outputs $iterm
    }
  }
  return $outputs
}

proc _pin3d_is_clock_propagation_inst {inst} {
  if {$inst eq "" || $inst eq "NULL"} {
    return 0
  }

  set master [$inst getMaster]
  if {$master eq "" || $master eq "NULL"} {
    return 0
  }
  set master_name [$master getName]
  if {[_pin3d_is_seq_like_master_name $master_name]} {
    return 0
  }

  lassign [_pin3d_master_signal_io_summary $master] input_count output_count input_name output_name
  if {$input_count < 1 || $output_count < 1} {
    return 0
  }
  return 1
}

proc _pin3d_clock_propagation_graph {} {
  set cache_key [_pin3d_clock_propagation_graph_cache_key]
  if {[info exists ::pin3d_clock_propagation_graph_cache($cache_key)]} {
    return $::pin3d_clock_propagation_graph_cache($cache_key)
  }

  set graph [dict create]
  set block [ord::get_db_block]
  foreach inst [$block getInsts] {
    if {![_pin3d_is_clock_propagation_inst $inst]} {
      continue
    }

    set input_net_names {}
    set output_net_names {}
    foreach iterm [$inst getITerms] {
      set mterm [$iterm getMTerm]
      set sig_type [_pin3d_safe_sigtype_from_mterm $mterm]
      if {$sig_type eq "POWER" || $sig_type eq "GROUND"} {
        continue
      }
      set net [_pin3d_iterm_net $iterm]
      if {$net eq "" || $net eq "NULL"} {
        continue
      }
      set net_name [$net getName]
      if {$net_name eq ""} {
        continue
      }
      switch -- [_pin3d_safe_iotype_from_mterm $mterm] {
        INPUT {
          lappend input_net_names $net_name
        }
        OUTPUT {
          lappend output_net_names $net_name
        }
      }
    }

    if {[llength $input_net_names] == 0 || [llength $output_net_names] == 0} {
      continue
    }

    set input_net_names [lsort -unique $input_net_names]
    set output_net_names [lsort -unique $output_net_names]
    foreach input_net_name $input_net_names {
      foreach output_net_name $output_net_names {
        if {$input_net_name eq $output_net_name} {
          continue
        }
        dict lappend graph $input_net_name $output_net_name
      }
    }
  }

  foreach input_net_name [dict keys $graph] {
    dict set graph $input_net_name [lsort -unique [dict get $graph $input_net_name]]
  }

  set ::pin3d_clock_propagation_graph_cache($cache_key) $graph
  return $graph
}

proc _expand_clock_nets_via_propagation_graph {seed_clock_names} {
  array set known {}
  set queue {}
  foreach net_name $seed_clock_names {
    if {$net_name eq "" || [info exists known($net_name)]} {
      continue
    }
    set known($net_name) 1
    lappend queue $net_name
  }

  set graph [_pin3d_clock_propagation_graph]
  while {[llength $queue] > 0} {
    set net_name [lindex $queue 0]
    set queue [lrange $queue 1 end]
    if {![dict exists $graph $net_name]} {
      continue
    }
    foreach out_net_name [dict get $graph $net_name] {
      if {$out_net_name eq "" || [info exists known($out_net_name)]} {
        continue
      }
      set known($out_net_name) 1
      lappend queue $out_net_name
    }
  }

  return [array names known]
}

# Clock propagation and tier masks use ODB names, including escaped bus bits.
proc _pin3d_clock_db_name {sta_net} {
  set net [sta::sta_to_db_net $sta_net]
  if {$net in {"" NULL}} { return "" }
  return [$net getName]
}

proc _clock_net_name_set {{sdc_path ""}} {
  set cache_key [_pin3d_metric_snapshot_cache_key 2 $sdc_path]
  if {[info exists ::pin3d_clock_net_name_cache($cache_key)]} {
    return $::pin3d_clock_net_name_cache($cache_key)
  }

  # A DEF can mark some clocks as CLOCK and leave others as SIGNAL.
  set seeds [concat [_collect_db_clock_net_names] [dict values [_sdc_clock_source_nets]]]
  set block [ord::get_db_block]
  foreach name [_clock_port_name_candidates $sdc_path] {
    if {$name in {"" NULL}} { continue }
    set port [$block findBTerm $name]
    if {$port ni {"" NULL}} {
      set net [$port getNet]
      if {$net ni {"" NULL}} { lappend seeds [$net getName] }
    } else {
      # Older configurations also supply net names or patterns.
      foreach net [get_nets -quiet $name] { lappend seeds [_pin3d_clock_db_name $net] }
    }
  }

  set clock_net_names [_expand_clock_nets_via_propagation_graph $seeds]
  set ::pin3d_clock_net_name_cache($cache_key) $clock_net_names
  return $clock_net_names
}
