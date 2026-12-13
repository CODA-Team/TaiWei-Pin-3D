# Place 2D pins on the platform's horizontal and vertical routing layers.
# Called by ord-io, 2D physical synthesis and legacy single-die flows.
source $::env(OPENROAD_SCRIPTS_DIR)/util.tcl
source $::env(OPENROAD_SCRIPTS_DIR)/io_place_helpers.tcl

set pins_all [io_signal_ports]
if {![llength $pins_all]} {
  puts "IO-INFO: no signal pins to place."
  return
}

set hor_layer $::env(IO_PLACER_H)
set ver_layer $::env(IO_PLACER_V)
set min_tracks 2
set corner_margin [io_corner_margin $hor_layer $ver_layer $min_tracks]
io_report_capacity all $pins_all $hor_layer $ver_layer $corner_margin $min_tracks
log_cmd clear_io_pin_constraints
log_cmd place_pins -hor_layers $hor_layer -ver_layers $ver_layer \
  -corner_avoidance $corner_margin -min_distance $min_tracks -min_distance_in_tracks \
  -write_pin_placement [file join $::env(LOG_DIR) io_pin_placement_2d.txt]
