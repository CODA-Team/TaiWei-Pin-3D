# placement_utils.tcl
# Physical placement helpers for both tiers. Algorithm options belong in each stage.

source [file join [file dirname [info script]] placement_rows.tcl]
source [file join [file dirname [info script]] tier_netlist_utils.tcl]
source [file join [file dirname [info script]] .. util tier_options.tcl]
source [file join [file dirname [info script]] tier_classification.tcl]
source [file join [file dirname [info script]] clock_net_utils.tcl]
source [file join [file dirname [info script]] tier_metrics.tcl]
source [file join [file dirname [info script]] tier_masks.tcl]
source [file join [file dirname [info script]] tier_policy.tcl]

# Optional native 3D CTS fixes standard cells on one die at a time.
# Macros have no placement site and must keep their incoming status.
proc mark_insts_by_master {{pattern ""} {status "FIRM"}} {
  if {$pattern eq ""} { return 0 }
  if {$status ni {UNPLACED PLACED FIRM LOCKED FIXED}} {
    puts "WARN(OR): Unknown placement status $status. Using FIRM."
    set status FIRM
  }
  set count 0
  foreach inst [[ord::get_db_block] getInsts] {
    set master [$inst getMaster]
    if {![string match -nocase $pattern [$master getName]] || ![master_has_site $master]} { continue }
    if {[catch {$inst setPlacementStatus $status} why]} {
      puts "WARN(OR): Cannot set $status on [$inst getName]: $why"
    } else {
      incr count
    }
  }
  puts "INFO(OR): Set $count instances matching $pattern to $status"
  return $count
}

# Blend the active site's lower bound with the remaining whitespace. Keep
# the existing 0.01 offset and limits. A failed GPL query uses the base.
proc calculate_placement_density {} {
  set base [_get PLACE_DENSITY 0.60]
  set addon [_get PLACE_DENSITY_LB_ADDON]
  if {$addon eq ""} { return $base }

  set pad [_get CELL_PAD_IN_SITES_GLOBAL_PLACEMENT 0]
  if {![string is integer -strict $pad]} { set pad 0 }
  if {[catch {
    set lb [gpl::get_global_placement_uniform_density -pad_left $pad -pad_right $pad]
  } why]} {
    puts "WARN(OR): Cannot query density lower bound. Using PLACE_DENSITY=$base. $why"
    return $base
  }

  if {$addon < 0.0} { set addon 0.0 }
  if {$addon > 1.0} { set addon 1.0 }
  set density [expr {$lb + ((1.0 - $lb) * $addon) + 0.01}]
  if {$density <= 0.0} { set density 0.10 }
  if {$density >= 1.0} { set density 0.98 }
  puts "INFO(OR): PLACE_DENSITY_LB=$lb ADDON=$addon density=$density pad=$pad"
  return $density
}

# A failed platform script must stop placement before the router uses
# partially configured layers or capacities.
proc fastroute_setup {} {
  if {[env_var_exists_and_non_empty FASTROUTE_TCL]} {
    log_cmd source $::env(FASTROUTE_TCL)
    return
  }

  set layers [_get MIN_ROUTING_LAYER met1]-[_get MAX_ROUTING_LAYER met5]
  log_cmd set_routing_layers -signal $layers
  log_cmd set_global_routing_layer_adjustment $layers 0.5
}
