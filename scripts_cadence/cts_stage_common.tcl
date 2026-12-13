# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# Shared clock ownership, optional pre-CTS receive roots and CCOpt setup.

proc cts_owner_tier {} {
  if {[info exists ::env(CTS_LAYER)] && $::env(CTS_LAYER) ne ""} {
    set tier [string tolower $::env(CTS_LAYER)]
    if {$tier ni {upper bottom}} {
      error "CTS_LAYER must be upper or bottom, got '$tier'"
    }
    return $tier
  }
  return "bottom"
}

proc cts_receive_tier {} {
  if {[cts_owner_tier] eq "upper"} {
    return "bottom"
  }
  return "upper"
}

proc cts_mode {} {
  if {[info exists ::env(F2F_CTS_MODE)] && $::env(F2F_CTS_MODE) ne ""} {
    return $::env(F2F_CTS_MODE)
  }
  return "single_trunk_handoff"
}

proc cts_handoffs_per_domain {} {
  if {[info exists ::env(F2F_CTS_HANDOFFS_PER_DOMAIN)] && $::env(F2F_CTS_HANDOFFS_PER_DOMAIN) ne ""} {
    return $::env(F2F_CTS_HANDOFFS_PER_DOMAIN)
  }
  return 1
}

# Apply CCOpt routing settings and keep placed macros fixed during repair.
proc cts_apply_common_ccopt_setup {} {
  cds::log_cmd set_ccopt_property post_conditioning_enable_routing_eco 1
  cds::log_cmd set_ccopt_property -cts_def_lock_clock_sinks_after_routing true
  cds::log_cmd setOptMode -unfixClkInstForOpt false
  foreach tier {upper bottom} {
    cds::log_cmd pmu::set_tier_macro_status $tier fixed
  }
}

proc cts_write_handoff_manifest {path label} {
  set fh [open $path w]
  puts $fh "# Staged 3D CTS handoff manifest"
  puts $fh "label=$label"
  puts $fh "mode=[cts_mode]"
  puts $fh "owner_tier=[cts_owner_tier]"
  puts $fh "receive_tier=[cts_receive_tier]"
  puts $fh "handoffs_per_domain=[cts_handoffs_per_domain]"
  puts $fh "clocks=[join [_report_clock_names] { }]"
  close $fh
}

# Optional pre-CTS topology for flat port clocks. The case supplies a Tcl
# dictionary of source net -> non-inverting buffer master on the receive die.
proc cts_receive_roots {} {
  set roots [cds_args CDS_CTS_RECEIVE_ROOTS]
  if {[llength $roots] % 2 || 2 * [dict size $roots] != [llength $roots]} {
    error "CDS_CTS_RECEIVE_ROOTS expects unique source_net buffer_master pairs"
  }
  dict for {net master} $roots {
    if {$net eq "" || ![string match "*_[cts_receive_tier]" $master]} {
      error "Invalid receive clock root $net $master for [cts_receive_tier]"
    }
  }
  return $roots
}

# Check the input DEF before optDesign creates early global route estimates.
# No receiver ECO should disturb a routed clock imported from another stage.
proc cts_check_receive_clocks {roots} {
  set clocks [cds::clock_source_names]
  foreach name [dict keys $roots] {
    set source [dbGet -e -p top.nets.name $name]
    if {$name ni $clocks || [llength $source] != 1 || [dbGet $source.name] ne $name
        || [dbGet -e $source.terms.isInput] ne "1"} {
      error "Expected an SDC clock with one input port, got $name (sources=$clocks)"
    }
    if {[llength [dbGet -e $source.wires]] || [llength [dbGet -e $source.vias]]} {
      error "Clock $name is already routed. Start from 3_legalize"
    }
  }
}

# Only split a direct port clock shared by both dies. A gated or buffered
# tree needs its own sink grouping. Never unlock an existing clock route.
proc cts_insert_receive_root {name master tier index} {
  set source [dbGet -e -p top.nets.name $name]
  set cell [dbGet -e -p head.libCells.name $master]
  if {[llength $cell] != 1 || [dbGet $cell.name] ne $master || ![dbGet $cell.isBuffer]} {
    error "Expected a receive buffer master, got $master"
  }
  if {[llength $source] != 1 || "fixed" in [dbGet -e -u $source.wires.status]
      || "fixed" in [dbGet -e -u $source.vias.status]} {
    error "Clock $name is missing or locked after preCTS"
  }
  set root CTS_RECEIVER_$index
  set branch CTS_RECEIVER_NET_$index
  if {[llength [dbGet -e -p top.insts.name $root]] || [llength [dbGet -e -p top.nets.name $branch]]} {
    error "Clock root name collision on $root or $branch"
  }

  set pins {}
  set xs {}
  set ys {}
  set owner_sinks 0
  set owner [cts_owner_tier]
  foreach term [dbGet -e $source.instTerms] {
    set inst [dbGet $term.inst]
    if {![dbGet $term.isInput] || ![dbGet $term.cellTerm.isClk]} {
      error "$name has a non-clock or indirect load [dbGet $term.name]"
    }
    set type [dbGet $inst.cell.name]
    if {[string match "*_$owner" $type]} {
      incr owner_sinks
      continue
    }
    set pin [lindex [dbGet $term.name] 0]
    if {![string match "*_$tier" $type] || [regexp {\s} $pin]} {
      error "Cannot assign $pin ($type) to the receive tier"
    }
    lappend pins $pin
    lappend xs [dbGet $inst.pt_x]
    lappend ys [dbGet $inst.pt_y]
  }
  if {!$owner_sinks || ![llength $pins]} { error "Clock $name must have sinks on both dies" }

  # Seed near the median of the receiving sinks. Innovus legalizes the cell.
  # The legacy -term parser expects space-separated names, including bus bits.
  set mid [expr {[llength $pins] / 2}]
  set loc [list [lindex [lsort -real $xs] $mid] [lindex [lsort -real $ys] $mid]]
  cds::log_cmd ecoAddRepeater -term [join $pins " "] -cell $master -loc $loc \
    -name $root -newNetName $branch
  set net [dbGet -e -p top.nets.name $branch]
  set sinks {}
  if {[llength $net] == 1} {
    foreach term [dbGet -e $net.instTerms] {
      if {[dbGet $term.isInput]} { lappend sinks [lindex [dbGet $term.name] 0] }
    }
  }
  if {[lsort $sinks] ne [lsort $pins]} { error "Incorrect receive sinks on $branch" }
  puts "INFO(CDS): Clock $name owner_sinks=$owner_sinks receive_sinks=[llength $pins] root=$root tier=$tier"
}
