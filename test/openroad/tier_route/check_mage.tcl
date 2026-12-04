set fixture [file dirname [info script]]
read_lef $fixture/tier_pg.lef
read_def $fixture/tier_pg.def
set block [ord::get_db_block]
set macro [$block findInst memory2]
set before [list [$macro getLocation] [$macro getOrient] [$macro getPlacementStatus]]
set stage_name macro-bottom
set ::env(MAGE_BOTTOM_PLACEMENT) [file join $::env(TEST_TMPDIR) mage.tsv]
proc rows {text} {set f [open $::env(MAGE_BOTTOM_PLACEMENT) w]; puts $f $text; close $f}
rows "Name\tX\tY\tOrient\nmemory2\t6\t2\tR0"
source $::env(SCRIPTS)/mage_macro_place.tcl
if {[$macro getPlacementStatus] ne "FIRM"} {error "valid import did not fix macro"}
set imported [list [$macro getLocation] [$macro getOrient] [$macro getPlacementStatus]]
foreach text [list "bad header" "Name\tX\tY\tOrient\nunknown\t6\t2\tR0" "Name\tX\tY\tOrient\nmemory2\t20\t2\tR0" "Name\tX\tY\tOrient\nmemory2\t6\t2\tR0\nmemory2\t6\t2\tR0"] {
 rows $text
 if {![catch {source $::env(SCRIPTS)/mage_macro_place.tcl} msg]} {error "invalid TSV accepted"}
 if {[list [$macro getLocation] [$macro getOrient] [$macro getPlacementStatus]] ne $imported} {error "invalid import changed macro"}
 puts "MAGE_REJECTED $msg"
}
rename place_macro native_place_macro
proc place_macro {args} {error "injected native placement failure"}
rows "Name\tX\tY\tOrient\nmemory2\t6\t2\tR0"
if {![catch {source $::env(SCRIPTS)/mage_macro_place.tcl} msg]} {error "native error lost"}
if {[list [$macro getLocation] [$macro getOrient] [$macro getPlacementStatus]] ne $imported} {error "failed placement did not restore macro"}
rename place_macro {}
rename native_place_macro place_macro
proc calculate_placement_density {} {error NATIVE_PLACEMENT_DISPATCH}
foreach stage_name {2d-opt macro-upper} placer {mage rtlmp} {
 set ::env(PIN3D_MACRO_PLACER) $placer
 if {![catch {source $::env(SCRIPTS)/place_macro_util.tcl} msg] || $msg ne "NATIVE_PLACEMENT_DISPATCH"} {
  error "Native placement dispatch changed for $stage_name/$placer: $msg"
 }
}
puts MAGE_IMPORT_PASS
