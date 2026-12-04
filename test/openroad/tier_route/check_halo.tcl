# In this fixture the fixed macro has instance name memory2 and master sram_bottom.
set dir [file dirname [info script]]
read_lef $dir/tier_pg.lef
read_def $dir/tier_pg.def
source $::env(SCRIPTS)/placement_blockages.tcl
set block [ord::get_db_block]
block_channels 5 bottom
set blockages [$block getBlockages]
if {[llength $blockages] != 1} {error "Expected one soft blockage, got [llength $blockages]"}
set blockage [lindex $blockages 0]
set box [$blockage getBBox]
set coords [list [$box xMin] [$box yMin] [$box xMax] [$box yMax]]
if {![$blockage isSoft] || $coords ne {1000 2000 12000 7000}} {
    error "Incorrect bottom-tier 5-micron soft blockage at $coords"
}
puts "TIER_HALO_PASS"
