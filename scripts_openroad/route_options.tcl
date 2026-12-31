# Shared routing option helpers. Sourcing this file defines procedures only;
# it does not load a design, inspect stage directories, or execute EDA commands.

proc pin3d_parse_drt_options {route_args} {
  sta::parse_key_args "DETAILED_ROUTE_ARGS" route_args opts \
    {-output_maze -output_drc -output_guide_coverage -db_process_node \
     -droute_end_iter -via_in_pin_bottom_layer -via_in_pin_top_layer \
     -via_access_layer -or_seed -or_k -bottom_routing_layer \
     -top_routing_layer -verbose -remote_host -remote_port -shared_volume \
     -cloud_size -min_access_points -repair_pdn_vias -drc_report_iter_step} \
    flags {-disable_via_gen -distributed -clean_patches -no_pin_access \
           -single_step_dr -save_guide_updates}
  sta::check_argc_eq0 "DETAILED_ROUTE_ARGS" $route_args
  return [dict create opts [array get opts] flags [array get flags]]
}

proc pin3d_route_options_to_list {parsed} {
  set result {}
  foreach key [lsort [dict keys [dict get $parsed opts]]] {
    lappend result $key [dict get $parsed opts $key]
  }
  return [concat $result [lsort [dict keys [dict get $parsed flags]]]]
}

# DETAILED_ROUTE_ARGS replaces generated defaults exactly as in the native
# stage. A nonempty explicit iteration override is applied after either source.
# The F3DGR wrapper uses this only for F3DGR_DRT_ITERATIONS; native passes no override.
proc pin3d_drt_route_options {{iteration_override ""}} {
  set route_args {}
  if {[info exists ::env(DETAILED_ROUTE_ARGS)]} {
    set route_args $::env(DETAILED_ROUTE_ARGS)
  }
  if {[catch {llength $route_args}]} {
    error "DETAILED_ROUTE_ARGS must be a Tcl list of command arguments"
  }
  if {[llength $route_args] == 0} {
    foreach {variable option} {DB_PROCESS_NODE -db_process_node OR_K -or_k} {
      if {[info exists ::env($variable)] && $::env($variable) ne ""} {
        lappend route_args $option $::env($variable)
      }
    }
    set iterations 20
    if {[info exists ::env(DETAILED_ROUTE_END_ITERATION)] && $::env(DETAILED_ROUTE_END_ITERATION) ne ""} {
      set iterations $::env(DETAILED_ROUTE_END_ITERATION)
    }
    lappend route_args -droute_end_iter $iterations -verbose 1 -drc_report_iter_step 5
  }
  if {$iteration_override ne ""} {
    if {![string is integer -strict $iteration_override] || $iteration_override < 0} {
      error "Detailed-route iteration override must be a non-negative integer"
    }
    set parsed [pin3d_parse_drt_options $route_args]
    dict set parsed opts -droute_end_iter $iteration_override
    set route_args [pin3d_route_options_to_list $parsed]
  }
  return $route_args
}

proc pin3d_drt_access_from_options {parsed} {
  set opts [dict get $parsed opts]
  set flags [dict get $parsed flags]
  foreach key {-output_drc -output_maze} {
    if {[dict exists $opts $key]} {
      error "DETAILED_ROUTE_ARGS cannot override the stage's $key path"
    }
  }
  set access_args {}
  if {[dict exists $flags -distributed]} {
    lappend access_args -distributed
  }
  foreach key {-db_process_node -via_access_layer -via_in_pin_bottom_layer \
               -via_in_pin_top_layer -min_access_points -verbose \
               -remote_host -remote_port -shared_volume -cloud_size} {
    if {[dict exists $opts $key]} {
      lappend access_args $key [dict get $opts $key]
    }
  }
  return [dict create skip [dict exists $flags -no_pin_access] args $access_args]
}

proc pin3d_drt_access_options {route_args} {
  return [pin3d_drt_access_from_options [pin3d_parse_drt_options $route_args]]
}

# Kept unchanged for the native stage: pin access sees the signal range and
# guide reconstruction may additionally require the mirrored terminal plane.
proc pin3d_drt_refresh_access {signal_range reload_range access_args} {
  log_cmd set_routing_layers -signal $signal_range
  log_cmd pin_access {*}$access_args
  log_cmd set_routing_layers -signal $reload_range
}
