############################################################
# ASAP7 3D PDN upper pass
############################################################

puts "INFO: Start ASAP7 upper PDN..."
source $::env(OPENROAD_SCRIPTS_DIR)/pdn_macro_utils.tcl

proc get_row_height_um {{fallback 0.27}} {
  if {[catch {set block [ord::get_db_block]}]} { return $fallback }
  set rows [$block getRows]
  if {[llength $rows] == 0} { return $fallback }
  set row [lindex $rows 0]
  if {[catch {set site [$row getSite]}]} { return $fallback }
  if {$site eq "" || $site eq "NULL"} { return $fallback }
  if {[catch {set h_dbu [$site getHeight]}]} { return $fallback }
  if {$h_dbu <= 0} { return $fallback }
  return [ord::dbu_to_microns $h_dbu]
}

proc is_upper_master {master_name} { expr {[string match "*_upper"  $master_name] ? 1 : 0} }
proc is_bottom_master {master_name} { expr {[string match "*_bottom" $master_name] ? 1 : 0} }

proc rename_upper_bottom_insts {} {
  set block [ord::get_db_block]
  foreach inst [$block getInsts] {
    set inst_name [$inst getName]
    set master_name [[$inst getMaster] getName]
    set is_upper  [is_upper_master $master_name]
    set is_bottom [is_bottom_master $master_name]
    if {!$is_upper && !$is_bottom} { continue }
    if {[string match "*_upper" $inst_name] || [string match "*_bottom" $inst_name]} { continue }
    set new_name [expr {$is_upper ? "${inst_name}_upper" : "${inst_name}_bottom"}]
    if {[$block findInst $new_name] ne "NULL"} { continue }
    $inst rename $new_name
  }
}

# rename_upper_bottom_insts
# The PDN stage has prepared the active tier rows.

set rail_pitch [get_row_height_um 0.27]
puts "INFO: Using ASAP7 upper followpins pitch = $rail_pitch um"

clear_global_connect
pin3d_connect_stdcell_pg [dict create bottom {BOT_VDD BOT_VSS}]
set top_nets {TOP_VDD TOP_VSS}
if {[info exists ::env(PDN_3D_ENABLE)] && $::env(PDN_3D_ENABLE)} {
  set top_nets {BOT_VDD BOT_VSS}
}
pin3d_connect_stdcell_pg [dict create upper $top_nets]
pin3d_add_macro_global_connections bottom BOT_VDD BOT_VSS
pin3d_add_macro_global_connections upper {*}$top_nets
global_connect

set_voltage_domain -name {Core} -power [lindex $top_nets 0] -ground [lindex $top_nets 1]
report_voltage_domains

define_pdn_grid -name {TOP} -voltage_domains {Core}
add_pdn_stripe -grid {TOP} -layer {M1_m} -width {0.018} -pitch $rail_pitch -offset {0} -followpins -nets $top_nets
add_pdn_stripe -grid {TOP} -layer {M2_m} -width {0.018} -pitch $rail_pitch -offset {0} -followpins -nets $top_nets
set mesh_snap {}
if {[info exists ::env(PDN_3D_ENABLE)] && $::env(PDN_3D_ENABLE)} {
  set mesh_snap -snap_to_grid
  lassign [pin3d_pdn::mesh M3_m $rail_pitch 0] w3 p3
  lassign [pin3d_pdn::mesh M6_m $rail_pitch 1] w6 p6
} else {
  lassign {0.234 5.4 0.288 5.4} w3 p3 w6 p6
}
add_pdn_stripe -grid {TOP} -layer {M3_m} -width $w3 -spacing {0.072} -pitch $p3 -offset {0.300} -nets $top_nets {*}$mesh_snap
add_pdn_stripe -grid {TOP} -layer {M6_m} -width $w6 -spacing {0.096} -pitch $p6 -offset {0.513} -nets $top_nets {*}$mesh_snap
add_pdn_connect -grid {TOP} -layers {M1_m M2_m}
add_pdn_connect -grid {TOP} -layers {M2_m M3_m}
add_pdn_connect -grid {TOP} -layers {M3_m M6_m}

# pin3d_add_macro_grids \
#   -tier upper \
#   -grid_prefix TOP \
#   -voltage_domain Core \
#   -nets {TOP_VDD TOP_VSS} \
#   -grid_mode pg_pins \
#   -macro_layers {} \
#   -stripe_widths {} \
#   -stripe_pitches {} \
#   -stripe_offsets {} \
#   -stripe_spacings {} \
#   -connect_layers {{M4_m M6_m}}

# pdngen
puts "INFO: Done ASAP7 upper PDN."
