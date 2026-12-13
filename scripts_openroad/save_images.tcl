# Final report views use interactive GUI controls and selection functions.
# In batch mode execute the same rendering script in an offscreen GUI and
# return to the flow when the images are finished.
if {![gui::enabled]} {
  set image_script [file normalize [info script]]
  set render_script [format {try {source %s} on error {message} {
    puts stderr "WARN(OR): failed to write final images: $message"
  } finally { gui::hide }} [list $image_script]]
  gui::show $render_script false
  return
}

# Use the same stage-specific profiles for the final layout, rather than
# copying the GUI visibility setup into another script.
set report_dir $::env(REPORTS_DIR)
pin3d_save_stage_image [file join $report_dir final_routing.webp] routing
pin3d_save_stage_image [file join $report_dir final_placement.webp] placement
pin3d_save_stage_image [file join $report_dir final_clocks.webp] clock
pin3d_save_stage_image [file join $report_dir final_congestion.webp] congestion

# Configured supply voltages do not mean that a PDNSim solution exists.
# Export an IR-drop map only when actual solved data is available.
if {[info exists ::env(PWR_NETS_VOLTAGES)] && [info exists ::env(IR_DROP_LAYER)]} {
  gui::set_heatmap IRDrop Layer $::env(IR_DROP_LAYER)
  gui::set_heatmap IRDrop rebuild
  if {[gui::get_heatmap_bool IRDrop has_data]} {
    gui::set_heatmap IRDrop ShowLegend 1
    pin3d_save_stage_image [file join $report_dir final_ir_drop.webp] ir_drop
  } else {
    puts "INFO(OR): skip IR-drop image; no solved IR-drop data"
  }
}

# The resizer view: all instances created by the resizer grouped
gui::clear_selections
select -name "hold*" -type Inst -highlight 0       ;# green
select -name "input*" -type Inst -highlight 1      ;# yellow
select -name "output*" -type Inst -highlight 1
select -name "repeater*" -type Inst -highlight 3   ;# magenta
select -name "fanout*" -type Inst -highlight 3
select -name "load_slew*" -type Inst -highlight 3
select -name "max_cap*" -type Inst -highlight 3
select -name "max_length*" -type Inst -highlight 3
select -name "wire*" -type Inst -highlight 3
select -name "rebuffer*" -type Inst -highlight 4   ;# red
select -name "split*" -type Inst -highlight 5      ;# dark green

pin3d_save_stage_image [file join $report_dir final_resizer.webp] resizer
for {set i 0} {$i <= 5} {incr i} {
    gui::clear_highlights $i
}
gui::clear_selections

foreach clock [get_clocks *] {
  if { [llength [get_property $clock sources]] > 0 } {
    set clock_name [get_name $clock]
    gui::save_clocktree_image $::env(REPORTS_DIR)/cts_$clock_name.webp $clock_name
  }
}
