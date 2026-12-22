############################################################
# ASAP7 3D PDN bottom pass
############################################################

puts "INFO: Start ASAP7 bottom PDN..."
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
puts "INFO: Using ASAP7 bottom followpins pitch = $rail_pitch um"

clear_global_connect
pin3d_connect_stdcell_pg [dict create bottom {BOT_VDD BOT_VSS}]
pin3d_add_macro_global_connections bottom BOT_VDD BOT_VSS
global_connect

set_voltage_domain -name {Core} -power {BOT_VDD} -ground {BOT_VSS}
report_voltage_domains

define_pdn_grid -name {BOT} -voltage_domains {Core}
add_pdn_stripe -grid {BOT} -layer {M1} -width {0.018} -pitch $rail_pitch -offset {0} -followpins -nets {BOT_VDD BOT_VSS}
add_pdn_stripe -grid {BOT} -layer {M2} -width {0.018} -pitch $rail_pitch -offset {0} -followpins -nets {BOT_VDD BOT_VSS}
set mesh_snap {}
if {[info exists ::env(PDN_3D_ENABLE)] && $::env(PDN_3D_ENABLE)} {
  set mesh_snap -snap_to_grid
  lassign [pin3d_pdn::mesh M3 $rail_pitch 0] w3 p3
  lassign [pin3d_pdn::mesh M6 $rail_pitch 1] w6 p6
} else {
  lassign {0.234 5.4 0.288 5.4} w3 p3 w6 p6
}
add_pdn_stripe -grid {BOT} -layer {M3} -width $w3 -spacing {0.072} -pitch $p3 -offset {0.300} -nets {BOT_VDD BOT_VSS} {*}$mesh_snap
add_pdn_stripe -grid {BOT} -layer {M6} -width $w6 -spacing {0.096} -pitch $p6 -offset {0.513} -nets {BOT_VDD BOT_VSS} {*}$mesh_snap
add_pdn_connect -grid {BOT} -layers {M1 M2}
add_pdn_connect -grid {BOT} -layers {M2 M3}
add_pdn_connect -grid {BOT} -layers {M3 M6}

# pin3d_add_macro_grids \
#   -tier bottom \
#   -grid_prefix BOT \
#   -voltage_domain Core \
#   -nets {BOT_VDD BOT_VSS} \
#   -grid_mode pg_pins \
#   -macro_layers {} \
#   -stripe_widths {} \
#   -stripe_pitches {} \
#   -stripe_offsets {} \
#   -stripe_spacings {} \
#   -connect_layers {{M4 M6}}

# pdngen
puts "INFO: Done ASAP7 bottom PDN."
