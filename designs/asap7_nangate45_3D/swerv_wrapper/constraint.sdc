current_design swerv_wrapper

# SweRV EH1 debug transport requires f_core >= 2 * f_tck. Exercise the
# fastest supported ratio without assuming a fixed phase between clocks.
set clk_name core_clock
set clk_port_name clk
set clk_period 1.95
set clk_io_pct 0.2
set tck_period [expr {2.0 * $clk_period}]

create_clock -name $clk_name -period $clk_period [get_ports $clk_port_name]
create_clock -name jtag_clock -period $tck_period [get_ports jtag_tck]
set_clock_groups -asynchronous -group [get_clocks $clk_name] -group [get_clocks jtag_clock]

# Keep the core budget off the TAP, including its ID straps and reset.
set tap_inputs [get_ports {jtag_tms jtag_tdi jtag_trst_n jtag_id*}]
set tap_outputs [get_ports jtag_tdo]
if {[llength [info commands remove_from_collection]]} {
  set core_inputs [remove_from_collection [all_inputs -no_clocks] $tap_inputs]
  set core_outputs [remove_from_collection [all_outputs] $tap_outputs]
} else {
  set core_inputs [get_ports -filter {name !~ jtag_*} [all_inputs -no_clocks]]
  set core_outputs [get_ports -filter {name !~ jtag_*} [all_outputs]]
}
set_input_delay [expr {$clk_period * $clk_io_pct}] -clock $clk_name $core_inputs
set_output_delay [expr {$clk_period * $clk_io_pct}] -clock $clk_name $core_outputs

# Benchmark assumption: drive TAP inputs on falling TCK, sample TDO on
# rising TCK. Reserve 20% of TCK for external delay, with zero minimum.
set tap_delay [expr {$tck_period * $clk_io_pct}]
set_input_delay -clock jtag_clock -clock_fall -min 0 $tap_inputs
set_input_delay -clock jtag_clock -clock_fall -max $tap_delay $tap_inputs
set_output_delay -clock jtag_clock -min 0 $tap_outputs
set_output_delay -clock jtag_clock -max $tap_delay $tap_outputs
