# Exercise the pre-CTS input tree on a connected DEF. The SDC clock source
# and its SIGNAL net have different names. Both tiers start at the threshold.
set pd [file join $::env(PLATFORMS) nangate45_3D]
read_lef $pd/lef/nangate45_3D.lef
foreach tier {upper bottom} {
  read_liberty $pd/lib_$tier/NangateOpenCellLibrary_typical.$tier.lib
  read_lef $pd/lef_$tier/NangateOpenCellLibrary.macro.mod.$tier.lef
}
set ::env(REPORTS_DIR) [pwd]
set ::env(OPENROAD_SCRIPTS_DIR) $::env(SCRIPTS)
foreach script {load util placement_utils tier_local_tree} {
  source [file join $::env(SCRIPTS) $script.tcl]
}

set f [open port_tree.def w]
puts $f {VERSION 5.8 ;
DESIGN port_tree ;
UNITS DISTANCE MICRONS 2000 ;
DIEAREA ( 0 0 ) ( 304000 28000 ) ;
COMPONENTS 65 ;}
set clocks {}
set data {}
for {set i 0} {$i < 64} {incr i} {
  set tier [expr {$i < 32 ? "upper" : "bottom"}]
  puts $f "- ff$i DFF_X1_$tier + PLACED ( [expr {9120 * ($i % 32)}] 0 ) N ;"
  append clocks " ( ff$i CK )"
  append data " ( ff$i D )"
}
puts $f "- repeater BUF_X1_upper + PLACED ( 0 5600 ) N ;"
puts $f {END COMPONENTS
PINS 2 ;
- clk_i + NET core_clock + DIRECTION INPUT + USE SIGNAL ;
- data_i + NET data_i + DIRECTION INPUT + USE SIGNAL ;
END PINS
NETS 5 ;}
puts $f "- core_clock ( PIN clk_i )$clocks + USE SIGNAL ;"
puts $f "- data_i ( PIN data_i )$data + USE SIGNAL ;"
puts $f "- divided ( ff0 Q ) ( repeater A ) + USE SIGNAL ;"
puts $f "- leaf ( repeater Z ) + USE SIGNAL ;"
puts $f "- scan_clk ( ff1 Q ) + USE CLOCK ;"
puts $f "END NETS\nEND DESIGN"
close $f
read_def port_tree.def
create_clock -period 1 [get_ports clk_i]
create_generated_clock -name div2 -source [get_ports clk_i] -divide_by 2 [get_pins ff0/Q]

# Port trees need only SDC roots. Masks also need DEF clocks and propagated nets.
unset -nocomplain ::env(CLOCK_PORT) ::env(CLK_PORT_NAME) ::env(CLK_PORT)
set roots [lsort [dict values [_sdc_clock_source_nets]]]
if {$roots ne {core_clock divided}} { error "Unexpected SDC sources: $roots" }
set clocks [lsort [_clock_net_name_set]]
if {$clocks ne {core_clock divided leaf scan_clk}} { error "Unexpected clock nets: $clocks" }

set block [ord::get_db_block]
set data_net [$block findNet data_i]
set sink [$block findInst ff0]
set ::env(PIN3D_PORT_TREE_ENABLE) 1
set ::env(PIN3D_PORT_ROOT_MIN_FANOUT) 32
set ::env(PIN3D_LOCAL_TREE_BRANCH_FACTOR) 32
proc check_tree {expected} {
  set result [pin3d_build_local_trees_for_tier upper -report tree.rpt]
  if {[dict get $result buffers] != $expected} { error "Unexpected port buffers: $result" }
  for {set i 0} {$i < 64} {incr i} {
    set ff [$::block findInst ff$i]
    if {[[[$ff findITerm CK] getNet] getName] ne "core_clock"} { error "Rewired ff$i/CK" }
    set moved [expr {[[[$ff findITerm D] getNet] getName] ne "data_i"}]
    if {$moved != ($expected && $i < 32)} { error "Unexpected connection on ff$i/D" }
  }
}

# A protected root allows no edits. One protected sink leaves only 31 eligible.
$data_net setDoNotTouch 1
check_tree 0
$data_net setDoNotTouch 0
$sink setDoNotTouch 1
check_tree 0
$sink setDoNotTouch 0
check_tree 1
puts "TIER_PORT_TREE_PASS"
