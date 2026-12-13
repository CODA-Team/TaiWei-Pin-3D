# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# Innovus signal routing options and cross-tier reports, shared across route stages.

proc route_propagate_clocks {} {
  cds::log_cmd set_interactive_constraint_modes [all_constraint_modes -active]
  cds::log_cmd set_propagated_clock [all_clocks]
  cds::log_cmd set_clock_propagation propagated
}

# CTS checks each die on its own rows. A 2D check on a merged database
# treats legal overlaps between dies as violations. Honor explicit overrides.
proc cds_route_args {name} {
  set options [cds_args $name]
  if {"-placementCheck" ni $options && "-noPlacementCheck" ni $options} {
    lappend options -noPlacementCheck
  }
  return $options
}

# A zero end iteration is reserved for the access pass. Full routing
# always uses the normal positive iteration limit and design settings.
proc route_apply_router_setup {iterations {mode full}} {
  if {$mode ni {full -harvest}} { error "Unknown routing mode '$mode'" }
  set minimum [expr {$mode eq "-harvest" ? 0 : 1}]
  if {![string is integer -strict $iterations] || $iterations < $minimum} {
    error "Routing iteration count must be at least $minimum, got '$iterations'"
  }
  cds::log_cmd setNanoRouteMode -grouteExpWithTimingDriven false
  cds::log_cmd setNanoRouteMode -drouteEndIteration $iterations
  cds::log_cmd setNanoRouteMode -drouteVerboseViolationSummary 1
  if {$mode eq "-harvest" && $iterations == 0} {
    cds::log_cmd setNanoRouteMode -routeWithSiDriven false
    cds::log_cmd setNanoRouteMode -routeWithTimingDriven false
  } else {
    set si [cds_boolean CDS_ROUTE_SI_DRIVEN 1]
    set timing [cds_boolean CDS_ROUTE_TIMING_DRIVEN 1]
    cds::log_cmd setNanoRouteMode -routeWithSiDriven [expr {$si ? "true" : "false"}]
    cds::log_cmd setNanoRouteMode -routeWithTimingDriven [expr {$timing ? "true" : "false"}]
  }
  set auto_via [cds_boolean CDS_ROUTE_USE_AUTO_VIA 1]
  cds::log_cmd setNanoRouteMode -routeUseAutoVia [expr {$auto_via ? "true" : "false"}]
  cds::log_cmd setNanoRouteMode -routeWithViaInPin "1:1"
  cds::log_cmd setNanoRouteMode -routeWithViaOnlyForStandardCellPin "1:1"
  cds::log_cmd setNanoRouteMode -drouteOnGridOnly "via 1:1"
  cds::log_cmd setNanoRouteMode -drouteAutoStop false
  cds::log_cmd setNanoRouteMode -drouteExpAdvancedMarFix true
  cds::log_cmd setNanoRouteMode -routeExpAdvancedTechnology true
}

proc route_report_nets {log_dir prefix phase} {
  cds_stage_metrics [file join $log_dir "$prefix.$phase.nets"]
  cds_stage_metrics [file join $log_dir "$prefix.clock.$phase.nets"] -clock_only 1
}
