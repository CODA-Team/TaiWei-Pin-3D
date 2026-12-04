set platform $::env(PLATFORM)
set root [file join $::env(PLATFORMS) $platform]
if {$platform eq "asap7_3D"} {
  set macro sram_asap7_16x256_1rw
  set tech asap7_tech_1x_2A6M7M_hbrdl.lef
} elseif {$platform eq "nangate45_3D"} {
  set macro fakeram45_64x32
  set tech NangateOpenCellLibrary.tech21.lef
} else {
  error "Unexpected platform $platform"
}
read_lef $root/lef/$tech
read_lef $root/lef_upper/fakeram_cover/${macro}.upper.cover.lef
read_lef $root/lef_bottom/fakeram_block/${macro}.bottom.lef
set f [file tempfile design]
puts $f "VERSION 5.8 ;\nDESIGN sram_pg ;\nUNITS DISTANCE MICRONS 1000 ;\nDIEAREA ( 0 0 ) ( 2000000 2000000 ) ;\nCOMPONENTS 2 ;"
puts $f "- upper_memory ${macro}_upper + FIXED ( 2000 2000 ) N ;"
puts $f "- bank_upper ${macro}_bottom + FIXED ( 1000000 2000 ) N ;\nEND COMPONENTS\nEND DESIGN"
close $f
read_def $design
file delete $design
set b [ord::get_db_block]
source $::env(SCRIPTS)/pdn_macro_utils.tcl
set domains [dict create upper {TOP_VDD TOP_VSS} bottom {BOT_VDD BOT_VSS}]
if {[pin3d_connect_stdcell_pg $domains] != 0} {error "SRAM incorrectly classified as a stdcell"}
dict for {tier pair} $domains {
  if {[pin3d_add_macro_global_connections $tier {*}$pair] != 1} {error "Missing macro rule $tier"}
}
global_connect
dict for {tier pair} $domains {
  set name [expr {$tier eq "upper" ? "upper_memory" : "bank_upper"}]
  set inst [$b findInst $name]
  set pg_kinds {}
  foreach it [$inst getITerms] {
    set term [$it getMTerm]
    set type [$term getSigType]
    if {$type ni {POWER GROUND}} {continue}
    set net [$it getNet]
    set expected [lindex $pair [expr {$type eq "GROUND"}]]
    if {$net in {"" NULL} || [$net getName] ne $expected} {error "Wrong binding $tier/[$term getName]"}
    if {![llength [$term getMPins]]} {error "Missing physical port $tier/[$term getName]"}
    dict set pg_kinds $type 1
    puts "SRAM $platform $tier [[$inst getMaster] getType] [$term getName] [$net getName]"
  }
  if {[dict size $pg_kinds] != 2} {error "Missing power/ground pins $tier"}
}
puts "REAL_LIBRARY_SRAM_PG_PASS"
