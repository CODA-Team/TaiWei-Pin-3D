# ============================================================
# OpenROAD Tcl
# File: split_net.tcl
# One destination-tier buffer per crossing signal net.
# Mixed and pure-crossing nets share the same topology. The original net
# retains source-tier loads and drives the destination buffer input; the new
# branch net contains only destination-tier loads.
# ============================================================

if {![llength [info commands _or_bterm_tier]]} {
  source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
}

namespace eval ::tier_split_or2 {
  variable CFG
  variable NAME_SET
  variable MASTER_LOOKUP
  variable BUFFER_MASTER_CHOICES
  variable INST_TIER_CACHE
  variable ITERM_TIER_CACHE
  variable BTERM_TIER_CACHE
  variable TIER_UTILIZATION
  array set CFG {
    split_y_um               0.0
    use_bbox_split           1
    dry_run                  1
    report_file              tier_split_buffer_openroad.rpt
    manifest_file            {}
    dump_cell_tier           0
    dump_pin_tier            0
    log_skip_details         1

    upper_inst_re            {}
    lower_inst_re            {}
    upper_pin_re             {}
    lower_pin_re             {}

    upper_master_re          {_upper$}
    lower_master_re          {_bottom$|_lower$}

    buffer_master_upper_re   {}
    buffer_master_lower_re   {}

    buffer_inst_suffix       __SPLITBUF__
    source_buffer_suffix     __SPLITBUF__SRC
    destination_buffer_suffix __SPLITBUF__DST
    bridge_net_suffix        __BRIDGE
    branch_net_suffix        __BRANCH

    require_both_sink_tiers  0
    skip_port_driven_nets    1
    skip_clock_nets          1
    util_safe                0.60
    util_alpha               12.0
    util_weight              1.0
    hbt_weight               2.5
    area_weight              400.0
    high_util_forbid         0.8
    near_tie_ratio           0.05
  }
  array set NAME_SET {}
  array set MASTER_LOOKUP {}
  array set BUFFER_MASTER_CHOICES {}
  array set INST_TIER_CACHE {}
  array set ITERM_TIER_CACHE {}
  array set BTERM_TIER_CACHE {}
  set TIER_UTILIZATION {}
}


if {![llength [info commands ::tier_split_or2::run]]} {
  source $::env(OPENROAD_SCRIPTS_DIR)/split_net_impl.tcl
}
source $::env(OPENROAD_SCRIPTS_DIR)/single_destination_split_impl.tcl
