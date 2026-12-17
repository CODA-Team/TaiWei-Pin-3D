###############################################################
#  Design:            leon3_vta_soc
###############################################################
set_units -time ps -capacitance fF -resistance kOhm -voltage V -current mA -power pW
current_design leon3_vta_soc
set_clock_gating_check -rise -setup 0
set_clock_gating_check -fall -setup 0
set clk_name clk
set clk_port_name clk
set clk_period 2600.000000
set clk_io_pct 0.2
set clk_port [get_ports $clk_port_name]
if {[llength $clk_port] != 1} { error "Expected one clock port: $clk_port_name" }
create_clock -name $clk_name -period $clk_period $clk_port

# Imported constraints provide only the core period. Use a synchronous
# benchmark stress case until peripheral/interface budgets are supplied.
# Keep the crossings timed, including resetn and clklock shared by clk/clkapb.
set apb_period $clk_period
set rx_period  $clk_period
set tx_period  $clk_period
create_clock -name clkapb  -period $apb_period [get_ports clkapb]
create_clock -name erx_clk -period $rx_period  [get_ports erx_clk]
create_clock -name etx_clk -period $tx_period  [get_ports etx_clk]

# The per-interface delays below replace the core defaults (no -add_delay).
set_input_delay  [expr {$clk_period * $clk_io_pct}] -clock $clk_name [all_inputs -no_clocks]
set_output_delay [expr {$clk_period * $clk_io_pct}] -clock $clk_name [all_outputs]

# Budget up to 20% of each peripheral cycle externally, with zero minimum.
set apb_inputs [get_ports {rxd1 rxd2 gpioin* i2c_sclin i2c_sdain spi_miso scanen testrst}]
set apb_outputs [get_ports {
  txd1 txd2 wdogn gpioout* gpioen* i2c_sclout i2c_sclen i2c_sdaout i2c_sdaen
  spi_mosi spi_sck spi_slvsel*
}]
set_input_delay  -clock clkapb -min 0 $apb_inputs
set_input_delay  -clock clkapb -max [expr {$apb_period * $clk_io_pct}] $apb_inputs
set_output_delay -clock clkapb -min 0 $apb_outputs
set_output_delay -clock clkapb -max [expr {$apb_period * $clk_io_pct}] $apb_outputs

# The MAC samples carrier sense and collision on the transmit clock.
set rx_inputs  [get_ports {erxd* erx_dv erx_er}]
set tx_inputs  [get_ports {erx_col erx_crs}]
set tx_outputs [get_ports {etxd* etx_en etx_er}]
set_input_delay  -clock erx_clk -min 0 $rx_inputs
set_input_delay  -clock erx_clk -max [expr {$rx_period * $clk_io_pct}] $rx_inputs
set_input_delay  -clock etx_clk -min 0 $tx_inputs
set_input_delay  -clock etx_clk -max [expr {$tx_period * $clk_io_pct}] $tx_inputs
set_output_delay -clock etx_clk -min 0 $tx_outputs
set_output_delay -clock etx_clk -max [expr {$tx_period * $clk_io_pct}] $tx_outputs
