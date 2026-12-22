############################################################
# Heterogeneous 3D PDN upper pass
# Upper: ASAP7-style
############################################################

puts "INFO: Start hetero upper PDN..."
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

proc derive_mesh_pitch_offset {span_um stripe_width_um requested_pitch_um requested_offset_um} {
  set mfg_grid 0.005
  set span   [expr {double($span_um)}]
  set width  [expr {double($stripe_width_um)}]
  set pitch  [expr {double($requested_pitch_um)}]
  set offset [expr {double($requested_offset_um)}]
  if {$span <= 0.0 || $width <= 0.0} { return [list $pitch $offset] }
  if {$span <= (2.0 * $offset + 2.0 * $width)} {
    set safe_offset 0.0
    set safe_pitch  [expr {round((($span + $width + $mfg_grid) / $mfg_grid)) * $mfg_grid}]
    puts "INFO: Small-core PDN fallback span=$span width=$width requested_pitch=$pitch requested_offset=$offset -> pitch=$safe_pitch offset=$safe_offset"
    return [list $safe_pitch $safe_offset]
  }
  return [list $pitch $offset]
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

set core_area_bbox [[odb::get_block] getCoreArea]
set core_width  [ord::dbu_to_microns [expr {[$core_area_bbox xMax] - [$core_area_bbox xMin]}]]
set core_height [ord::dbu_to_microns [expr {[$core_area_bbox yMax] - [$core_area_bbox yMin]}]]
set top_rail_pitch [get_row_height_um 0.27]
set shared [expr {[info exists ::env(PDN_3D_ENABLE)] && $::env(PDN_3D_ENABLE)}]
set top_nets [expr {$shared ? {BOT_VDD BOT_VSS} : {TOP_VDD TOP_VSS}}]
set mesh_snap [expr {$shared ? "-snap_to_grid" : ""}]
if {$shared} {
  lassign [pin3d_pdn::mesh M3_m $top_rail_pitch 0] w3 p3
  lassign [pin3d_pdn::mesh M6_m $top_rail_pitch 1] w6 p6
} else {
  lassign {0.234 5.4 0.288 5.4} w3 p3 w6 p6
}
lassign [derive_mesh_pitch_offset $core_width $w3 $p3 0.300] top_m3_pitch top_m3_offset
lassign [derive_mesh_pitch_offset $core_height $w6 $p6 0.513] top_m6_pitch top_m6_offset

# The PDN stage has prepared the active tier rows.
puts "INFO: Using hetero upper followpins pitch = $top_rail_pitch um"

clear_global_connect
add_global_connection -net {BOT_VDD} -inst_pattern {.*_bottom} -pin_pattern {^VDD$} -power
add_global_connection -net {BOT_VDD} -inst_pattern {.*_bottom} -pin_pattern {^VDDPE$}
add_global_connection -net {BOT_VDD} -inst_pattern {.*_bottom} -pin_pattern {^VDDCE$}
add_global_connection -net {BOT_VSS} -inst_pattern {.*_bottom} -pin_pattern {^VSS$} -ground
add_global_connection -net {BOT_VSS} -inst_pattern {.*_bottom} -pin_pattern {^VSSE$}
add_global_connection -net [lindex $top_nets 0] -inst_pattern {.*_upper} -pin_pattern {^VDD$} -power
add_global_connection -net [lindex $top_nets 0] -inst_pattern {.*_upper} -pin_pattern {^VDDPE$}
add_global_connection -net [lindex $top_nets 0] -inst_pattern {.*_upper} -pin_pattern {^VDDCE$}
add_global_connection -net [lindex $top_nets 1] -inst_pattern {.*_upper} -pin_pattern {^VSS$} -ground
add_global_connection -net [lindex $top_nets 1] -inst_pattern {.*_upper} -pin_pattern {^VSSE$}
pin3d_add_macro_global_connections bottom BOT_VDD BOT_VSS
pin3d_add_macro_global_connections upper {*}$top_nets
global_connect

set_voltage_domain -name {Core} -power [lindex $top_nets 0] -ground [lindex $top_nets 1]
report_voltage_domains

define_pdn_grid -name {TOP} -voltage_domains {Core}
add_pdn_stripe -grid {TOP} -layer {M1_m} -width {0.018} -pitch $top_rail_pitch -offset {0} -followpins -nets $top_nets
add_pdn_stripe -grid {TOP} -layer {M2_m} -width {0.018} -pitch $top_rail_pitch -offset {0} -followpins -nets $top_nets
add_pdn_stripe -grid {TOP} -layer {M3_m} -width $w3 -spacing {0.072} -pitch $top_m3_pitch -offset $top_m3_offset -nets $top_nets {*}$mesh_snap
add_pdn_stripe -grid {TOP} -layer {M6_m} -width $w6 -spacing {0.096} -pitch $top_m6_pitch -offset $top_m6_offset -nets $top_nets {*}$mesh_snap
add_pdn_connect -grid {TOP} -layers {M1_m M2_m}
add_pdn_connect -grid {TOP} -layers {M2_m M3_m}
add_pdn_connect -grid {TOP} -layers {M3_m M6_m}

# pin3d_add_macro_grids \
#   -tier upper \
#   -grid_prefix TOP \
#   -voltage_domain Core \
#   -nets $top_nets \
#   -grid_mode pg_pins \
#   -macro_layers {} \
#   -stripe_widths {} \
#   -stripe_pitches {} \
#   -stripe_offsets {} \
#   -stripe_spacings {} \
#   -connect_layers {{M4_m M6_m}}

# pdngen
puts "INFO: Done hetero upper PDN."
