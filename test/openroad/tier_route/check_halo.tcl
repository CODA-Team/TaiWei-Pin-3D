# In this fixture the fixed macro has instance name memory2 and master sram_bottom.
set dir [file dirname [info script]]
read_lef $dir/tier_pg.lef
read_def $dir/tier_pg.def
source $::env(SCRIPTS)/placement_blockages.tcl
set block [ord::get_db_block]
pin3d_create_macro_halos 5 bottom
set blockages [$block getBlockages]
if {[llength $blockages] != 1} {error "Expected one soft blockage, got [llength $blockages]"}
set blockage [lindex $blockages 0]
set box [$blockage getBBox]
set coords [list [$box xMin] [$box yMin] [$box xMax] [$box yMax]]
if {![$blockage isSoft] || $coords ne {1000 2000 12000 7000}} {
    error "Incorrect bottom-tier 5-micron soft blockage at $coords"
}
# Simulate hard and soft user constraints. Rebuilding for a macro-free
# tier and publishing must remove only the halo created by this script.
set hard [odb::dbBlockage_create $block 1000 2000 2000 3000]
set soft [odb::dbBlockage_create $block 3000 4000 4000 5000]
$soft setSoft
set expected [lsort [list [$hard getId] [$soft getId]]]
pin3d_clear_macro_halos
pin3d_create_macro_halos 5 upper
pin3d_clear_macro_halos
set actual [lsort [lmap b [$block getBlockages] { $b getId }]]
if {$expected ne $actual} {error "Lost an input blockage or retained a halo"}
puts "TIER_HALO_PASS"
