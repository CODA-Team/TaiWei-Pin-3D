# ============================================================
# global_route_utils.tcl
# Incremental routing options, tier masks and the native DPL callback.
# The stage script owns the order of electrical and timing repair.
# ============================================================

# Keep algorithm options on both incremental calls. The native Tcl command
# reapplies router settings before dispatching either incremental mode.
# Parse with its option names so initial-only report/guide paths can be
# removed without dropping or misreading an abbreviated algorithm option.
proc pin3d_incremental_route_args {args_list} {
  sta::parse_key_args "GLOBAL_ROUTE_ARGS" args_list opts \
    {-guide_file -congestion_iterations -congestion_report_file -grid_origin \
     -gcell_size -critical_nets_percentage -congestion_report_iter_step \
     -skip_large_fanout_nets} flags \
    {-allow_congestion -resistance_aware -infinite_cap -verbose -start_incremental \
     -end_incremental -use_cugr}
  sta::check_argc_eq0 "GLOBAL_ROUTE_ARGS" $args_list
  if {[info exists flags(-start_incremental)] || [info exists flags(-end_incremental)]} {
    error "GLOBAL_ROUTE_ARGS cannot select an incremental boundary"
  }
  unset -nocomplain opts(-guide_file) opts(-congestion_report_file)
  set incremental_args {}
  foreach key [lsort [array names opts]] {
    lappend incremental_args $key $opts($key)
  }
  return [concat $incremental_args [lsort [array names flags]]]
}

# The mask builder may clear user dont_touch attributes. Restore locks
# from the PRE_GLOBAL_ROUTE_TCL hook after every router/resizer boundary.
proc pin3d_apply_route_masks {net_class tier input_locks} {
  pin3d_apply_netlist_masks $net_class $tier
  pin3d_restore_placement_locks $input_locks
}

# OpenROAD's incremental congestion-recovery path can call this Tcl hook.
# apply_tier_policy records the active tier; use the same tier-aware DPL
# instead of running 2D DPL on both tiers' overlapping XY coordinates.
proc ::grt::pin3d_incremental_dpl {} {
  set limits {}
  if {[info exists ::pin3d_grt_dpl_limits]} {
    set limits $::pin3d_grt_dpl_limits
  }
  pin3d_detailed_placement_for_tier $::pin3d_active_placement_tier $limits
}
