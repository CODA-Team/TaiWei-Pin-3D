# ============================================================
# pdn_3d.tcl
# Generate bottom, then upper PDN using one full-stack database.
# Input:  2_5_place_macro_bottom.def/.sdc.
# Output: 2_floorplan.def/.v/.sdc; one image after each die.
# PDN_ONLY_TIER selects both (default), bottom, or upper. Standalone bottom
# writes 2_6_floorplan_pdn_bottom.def/.v as the standalone upper input.
# PDN_ARGS extends pdngen. Check, report, reset and ripup modes cannot
# produce this stage's checkpoint. Platforms supply the grid geometry.
# ============================================================

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/placement_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/floorplan_utils.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/tier_view.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/stage_image_utils.tcl

if {[_get PDN_STEP] eq "measure"} {
  pin3d_pdn::measure $::env(OBJECTS_DIR) [gets stdin]
  exit
}

# Reopen the validated pre-placement grid. Only the bond subset can change.
if {[_get PDN_STEP] eq "finish"} {
  set layout $::env(RESULTS_DIR)/2_floorplan
  load_design $layout.def $layout.sdc "Selected 3D PDN"
  set keep [gets stdin]
  if {$keep ne ""} { pin3d_pdn::retain_bonds $keep }
  pin3d_pdn::validate [pin3d_pdn::tsvs]
  foreach tier {bottom upper} {
    pin3d_with_tier_view $tier {
      pin3d_save_stage_image $::env(REPORTS_DIR)/images/2_6_floorplan_pdn_${tier}.webp pdn $tier
    }
  }
  if {$keep ne ""} { write_def $::env(OBJECTS_DIR)/2_floorplan.def }
  exit
}

# Use the same option parser as pdngen, including unambiguous prefixes.
proc validate_pdn_args {args} {
  sta::parse_key_args "PDN_ARGS" args keys {-failed_via_report} \
    flags {-skip_trim -dont_add_pins -reset -ripup -report_only -verbose -check_only}
  sta::check_argc_eq0 "PDN_ARGS" $args
  if {[_get PDN_3D_ENABLE 0] && [info exists keys(-failed_via_report)]} {
    error "PDN_3D_ENABLE already writes a separate failed via report for each tier"
  }
  foreach mode {-reset -ripup -report_only -check_only} {
    if {[info exists flags($mode)]} {
      error "PDN_ARGS cannot include $mode when generating the power grid"
    }
  }
}

# 2. Define stage files and the requested die sequence.
# In the normal flow no intermediate DEF/Verilog is needed between dies.
set RESULTS_DIR [_get RESULTS_DIR]
set IMAGES_DIR  [file join [_get REPORTS_DIR] images]
set DEF_IN      [file join $RESULTS_DIR 2_5_place_macro_bottom.def]
set SDC_IN      [pin3d_checkpoint_sdc $DEF_IN]
set DEF_OUT     [file join $RESULTS_DIR 2_floorplan.def]
set V_OUT       [file join $RESULTS_DIR 2_floorplan.v]
set SDC_OUT     [file join $RESULTS_DIR 2_floorplan.sdc]
set pdn_args    [get_env_args PDN_ARGS]
validate_pdn_args {*}$pdn_args
set pdn_tiers   {bottom upper}
switch -- [_get PDN_ONLY_TIER both] {
  both {}
  bottom {
    set pdn_tiers {bottom}
    set DEF_OUT [file join $RESULTS_DIR 2_6_floorplan_pdn_bottom.def]
    set V_OUT   [file join $RESULTS_DIR 2_6_floorplan_pdn_bottom.v]
    set SDC_OUT [file rootname $DEF_OUT].sdc
  }
  upper {
    set pdn_tiers {upper}
    set DEF_IN [file join $RESULTS_DIR 2_6_floorplan_pdn_bottom.def]
    set SDC_IN [pin3d_checkpoint_sdc $DEF_IN]
  }
  default { error "PDN_ONLY_TIER must be both, bottom or upper" }
}

load_design $DEF_IN $SDC_IN "Starting 3D PDN generation"
set full_pdn [_get PDN_3D_ENABLE 0]
if {[_get PDN_SEARCH 0] && !$full_pdn} { error "PDN_SEARCH requires PDN_3D_ENABLE" }
if {$full_pdn} {
  if {$pdn_tiers ne {bottom upper}} { error "3D supply requires both tiers" }
  file delete -force [file join $::env(REPORTS_DIR) pdn_3d.summary.rpt]
  set pdn_sites [pin3d_pdn::candidate_sites]
  if {[_get PDN_STEP] eq "trial"} {
    lassign [gets stdin] pdn_ids ::pin3d_pdn::trims
    set pdn_taps [lmap id $pdn_ids {lindex $pdn_sites $id}]
  } else {
    set pdn_dir [file normalize $::env(OBJECTS_DIR)/pdn_search_[clock microseconds]]
    pin3d_pdn::search $pdn_dir $pdn_sites [pin3d_pdn::seed_sites $pdn_sites]
    exit
  }
}

foreach active_tier $pdn_tiers {
  set stage_name pdn-${active_tier}
  puts "\n===== PDN tier: $active_tier ====="
  pin3d_with_tier_view $active_tier {
    # Select the site and construct rows once, before the platform defines
    # the grid and any tapcells. PDN does not optimize the signal netlist.
    log_cmd apply_tier_policy $active_tier -fixlib 1 -netlist_mask 0 -rebuild_rows 0
    log_cmd or_rebuild_rows_for_site $::env(PLACE_SITE) $active_tier
    set pdn_script [_get PDN_TCL_[string toupper $active_tier]]
    if {$pdn_script eq "" || ![file isfile $pdn_script]} {
      error "Missing PDN_TCL_[string toupper $active_tier]: $pdn_script"
    }
    if {$full_pdn && $active_tier eq "bottom"} {
      set pdn_tsvs [pin3d_pdn::insert_tsvs $pdn_taps]
    }
    log_cmd source $pdn_script
    if {$full_pdn} {
      pin3d_pdn::prepare $active_tier $pdn_tsvs
      pin3d_pdn::generate $active_tier $pdn_tsvs {*}$pdn_args
    } else {
      log_cmd cut_rows
      log_cmd pdngen {*}$pdn_args
    }
    if {$active_tier eq "upper" && [env_var_exists_and_non_empty POST_PDN_TCL]} {
      log_cmd source $::env(POST_PDN_TCL)
    }
    if {$full_pdn} {
      pin3d_pdn::fit_vias $active_tier $pdn_tsvs
      if {$active_tier eq "bottom"} {
        pin3d_pdn::check_floating_stripes bottom
      } else {
        pin3d_pdn::validate $pdn_tsvs 1
      }
    }
    pin3d_save_stage_image \
      [file join $IMAGES_DIR "2_6_floorplan_pdn_${active_tier}.webp"] pdn $active_tier
  }
  # Clear the generator's domains/grids before the next die. -reset does
  # not rip up the special wires already written into the database.
  if {$active_tier eq "bottom" && [llength $pdn_tiers] == 2} {
    log_cmd pdngen -reset
  }
}

# 4. Publish the complete floorplan after restoring the full master view.
pin3d_clear_macro_halos
log_cmd write_def $DEF_OUT
log_cmd write_verilog $V_OUT
if {$SDC_OUT ne $SDC_IN} { file copy -force $SDC_IN $SDC_OUT }
exit
