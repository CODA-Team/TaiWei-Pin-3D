###############################################################
#  Design:            DigitalTop
###############################################################
set_units -time ps -capacitance fF -resistance kOhm -voltage V -current mA -power pW
current_design DigitalTop
set_clock_gating_check -rise -setup 0
set_clock_gating_check -fall -setup 0
set clk_name core_clock
set clk_port_name auto_chipyard_prcictrl_domain_reset_setter_clock_in_member_allClocks_uncore_clock
set clk_period 3400.000000
set clk_io_pct 0.2
set clk_port [get_ports $clk_port_name]
if {[llength $clk_port] != 1} { error "Expected one clock port: $clk_port_name" }
create_clock -name $clk_name -period $clk_period $clk_port

# The import specifies only the uncore period. Use the same period for the
# other domains as a benchmark stress case, with all crossings still timed.
set debug_period  $clk_period
set tck_period    $clk_period
set serial_period $clk_period
create_clock -name debug_clock -period $debug_period  [get_ports debug_clock]
create_clock -name jtag_tck    -period $tck_period    [get_ports debug_systemjtag_jtag_TCK]
create_clock -name serial_tl   -period $serial_period [get_ports serial_tl_0_clock_in]

# The per-interface delays below replace the uncore defaults (no -add_delay).
set_input_delay  [expr {$clk_period * $clk_io_pct}] -clock $clk_name [all_inputs -no_clocks]
set_output_delay [expr {$clk_period * $clk_io_pct}] -clock $clk_name [all_outputs]

# Budget up to 20% of each interface cycle externally, with zero minimum.
set debug_inputs [get_ports {debug_reset resetctrl_hartIsInReset_0}]
set_input_delay -clock debug_clock -min 0 $debug_inputs
set_input_delay -clock debug_clock -max [expr {$debug_period * $clk_io_pct}] $debug_inputs

# Assume a falling-edge TMS/TDI launch and rising-edge TDO sample.
# JtagTapController launches TDO on falling TCK. The DMI handshake uses TCK.
set tap_inputs [get_ports {debug_systemjtag_jtag_TMS debug_systemjtag_jtag_TDI}]
set dmi_inputs [get_ports {debug_systemjtag_reset debug_dmactiveAck}]
set tck_outputs [get_ports {debug_systemjtag_jtag_TDO_data debug_dmactive}]
set tck_delay [expr {$tck_period * $clk_io_pct}]
set_input_delay  -clock jtag_tck -clock_fall -min 0 $tap_inputs
set_input_delay  -clock jtag_tck -clock_fall -max $tck_delay $tap_inputs
set_input_delay  -clock jtag_tck -min 0 $dmi_inputs
set_input_delay  -clock jtag_tck -max $tck_delay $dmi_inputs
set_output_delay -clock jtag_tck -min 0 $tck_outputs
set_output_delay -clock jtag_tck -max $tck_delay $tck_outputs

set serial_inputs [get_ports {serial_tl_0_in_valid serial_tl_0_in_bits_phit* serial_tl_0_out_ready}]
set serial_outputs [get_ports {serial_tl_0_in_ready serial_tl_0_out_valid serial_tl_0_out_bits_phit*}]
set_input_delay  -clock serial_tl -min 0 $serial_inputs
set_input_delay  -clock serial_tl -max [expr {$serial_period * $clk_io_pct}] $serial_inputs
set_output_delay -clock serial_tl -min 0 $serial_outputs
set_output_delay -clock serial_tl -max [expr {$serial_period * $clk_io_pct}] $serial_outputs
