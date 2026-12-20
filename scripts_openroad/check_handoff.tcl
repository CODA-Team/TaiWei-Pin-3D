# Read-only native validation of the connected DEF with trusted constraints.
# Inspect raw PG connections before load_design could fill missing terminals.
source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/read_liberty.tcl
foreach lef $::env(LEF_FILES) { read_lef $lef }
read_def $::env(DEF_IN)
set block [ord::get_db_block]
if {[$block getName] ne $::env(DESIGN_NAME)} {
  error "Expected $::env(DESIGN_NAME), read [$block getName]"
}
read_sdc $::env(SDC_IN)
if {![llength [all_clocks]]} { error "No clocks found in the input SDC" }

# Resolve the trusted SDC against both DEF views. Byte-identical constraints
# alone cannot detect a deleted/renamed object or a rewire under a lock.
set lock_mode [_get HANDOFF_LOCK_MODE off]
if {$lock_mode in {source candidate}} {
  foreach inst [$block getInsts] {
    if {![$inst isDoNotTouch]} { continue }
    set pins {}
    foreach term [$inst getITerms] {
      set net [$term getNet]
      if {$net ni {NULL ""}} { lappend pins [list [[$term getMTerm] getName] [$net getName]] }
    }
    puts [list HANDOFF_LOCK inst [$inst getName] [[$inst getMaster] getName] [$inst getLocation] [$inst getOrient] [lsort $pins]]
  }
  foreach net [$block getNets] {
    if {![$net isDoNotTouch]} { continue }
    set pins {}
    foreach term [$net getITerms] { lappend pins [list [[$term getInst] getName] [[$term getMTerm] getName]] }
    foreach port [$net getBTerms] { lappend pins [list [$port getName]] }
    puts [list HANDOFF_LOCK net [$net getName] [lsort $pins]]
  }
  if {$lock_mode eq "source"} {
    puts "HANDOFF_CHECK_COMPLETE"
    exit
  }
}

set stage $::env(HANDOFF_STAGE)
set before_pdn [expr {$stage in {io-place macro-upper macro-bottom macro-place}}]
foreach inst [$block getInsts] {
  set tier [_or_inst_tier $inst]
  if {$tier eq "unknown"} { error "Unknown tier for [$inst getName]" }
  if {$stage ne "io-place" && ($stage ne "macro-upper" || $tier eq "upper")
      && [[$inst getMaster] getType] eq "BLOCK"
      && [$inst getPlacementStatus] ni {FIRM LOCKED PLACED COVER}} {
    error "Unplaced macro [$inst getName]"
  }
  set domain [expr {$tier eq "upper" ? "TOP" : "BOT"}]
  foreach term [$inst getITerms] {
    set pin [$term getMTerm]
    set kind [$pin getSigType]
    set net [$term getNet]
    if {$kind in {POWER GROUND}} {
      if {$before_pdn} { continue }
      set supply [expr {$kind eq "POWER" ? "VDD" : "VSS"}]
      if {$net in {"" NULL} || [$net getName] ne "${domain}_$supply" ||
          [$net getSigType] ne $kind} {
        error "Expected ${domain}_$supply at [_pin3d_iterm_full_name $term]"
      }
    } elseif {[$pin getIoType] eq "INPUT" && $net in {"" NULL}} {
      error "Floating input [_pin3d_iterm_full_name $term]"
    }
  }
}

# Ordinary digital signals need a single driver. Bidirectional buses require
# technology-specific checking, so do not guess their effective direction.
foreach net [$block getNets] {
  if {[$net getSigType] in {POWER GROUND}} { continue }
  set bidir 0
  set drivers 0
  set sinks 0
  foreach pin [$net getBTerms] {
    switch -- [$pin getIoType] {
      INPUT { incr drivers }
      OUTPUT { incr sinks }
      INOUT { set bidir 1 }
    }
  }
  foreach term [$net getITerms] {
    switch -- [[$term getMTerm] getIoType] {
      OUTPUT { incr drivers }
      INPUT { incr sinks }
      INOUT { set bidir 1 }
    }
  }
  if {!$bidir && ($drivers > 1 || ($sinks > 0 && !$drivers))} {
    error "Net [$net getName] has $drivers drivers for $sinks sinks"
  }
}

if {$stage eq "route"} {
  if {![design_is_routed]} { error "OpenROAD found unrouted nets" }
  source $::env(OPENROAD_SCRIPTS_DIR)/final_util.tcl
  source $::env(OPENROAD_SCRIPTS_DIR)/check_bonds.tcl
  pin3d_check_routed_bonds
}
# Raw global placement is explicitly allowed to contain overlaps.
if {!$before_pdn && $stage ni {pdn global-place}} {
  foreach tier {upper bottom} {
    pin3d_with_tier_view $tier {
      apply_tier_policy $tier -netlist_mask 0 -rebuild_rows 1
      check_placement -verbose
    }
  }
}
puts "HANDOFF_CHECK_COMPLETE"
exit
