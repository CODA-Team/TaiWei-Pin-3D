###############################################################
#  Design:            CoupledL2
###############################################################
set_units -time ps -capacitance fF -resistance kOhm -voltage V -current mA -power pW
current_design CoupledL2
set_clock_gating_check -rise -setup 0
set_clock_gating_check -fall -setup 0
set clk_name core_clock
set clk_port_name clock
set clk_period 2250.000000
set clk_io_pct 0.2
set clk_port [get_ports $clk_port_name]
if {[llength $clk_port] != 1} { error "Expected one clock port: $clk_port_name" }
create_clock -name $clk_name -period $clk_period $clk_port

# MbistClockGateCell_186 selects the gated core clock when aux_ckbp is 0.
# For a separate RAM clock-bypass run, set ram_aux_mode to 1 in the input
# SDC. The benchmark assumes a core-rate auxiliary clock in that mode.
# OpenSTA check_setup may trace both mux inputs despite case analysis.
# Check min/max capture paths by clock group on the RAM endpoints.
set ram_aux_mode 0
set ram_aux_period $clk_period
set ram_aux_port [get_ports io_dft_ram_aux_clk]
set_case_analysis $ram_aux_mode [get_ports io_dft_ram_aux_ckbp]
if {$ram_aux_mode} {
  create_clock -name ram_aux_clk -period $ram_aux_period $ram_aux_port
} else {
  set_case_analysis 0 $ram_aux_port
}
# Keep data bypass, RAM write hold and forced gate enable inactive.
set_case_analysis 0 [get_ports {
  io_dft_ram_hold io_dft_ram_bypass io_dft_ram_bp_clken io_dft_ram_mcp_hold io_dft_cgen
}]

set_input_delay  [expr {$clk_period * $clk_io_pct}] -clock $clk_name [all_inputs -no_clocks]
set_output_delay [expr {$clk_period * $clk_io_pct}] -clock $clk_name [all_outputs]
