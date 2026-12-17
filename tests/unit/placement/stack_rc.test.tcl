# Check the real platform files with stand-ins for the OpenROAD commands.
set root [file normalize [file join [file dirname [info script]] .. .. ..]]
set adapter [file join $root platforms nangate45 stack_rc.tcl]
set env(3D_PLATFORM_DIR) [file join $root platforms nangate45_3D]
set env(WORK_PLATFORM) nangate45_3D
set env(PLATFORM) nangate45

proc set_layer_rc {kind name args} {
  if {[dict exists $::layers $name]} {error "duplicate $name"}
  dict set ::layers $name [list $kind {*}$args]
}
proc set_wire_rc {args} {lappend ::wires $args}
proc capture {path} {
  set ::layers {}
  set ::wires {}
  source $path
  return [list $::layers $::wires]
}

lassign [capture [file join $env(3D_PLATFORM_DIR) setRC.tcl]] full expected
set tech [open [file join $root platforms nangate45 lef NangateOpenCellLibrary.tech.lef]]
set available {}
while {[gets $tech row] >= 0} {
  if {[regexp {^LAYER\s+(\S+)} $row -> name]} {lappend available $name}
}
close $tech
set common {}
dict for {name values} $full {
  if {$name in $available} {dict set common $name $values}
}
if {[dict size $common] != 19 || [llength $expected] != 2} {error "review platform coverage"}
foreach pass {first reload} {
  lassign [capture $adapter] actual wires
  if {$common ne $actual || $wires ne $expected} {error "RC mismatch ($pass)"}
  if {[namespace exists ::designopt_stack_rc]} {error "leaked command wrappers"}
}
set env(PLATFORM) asap7
if {![catch {capture $adapter}]} {error "unexpected platform allowed"}
set env(PLATFORM) nangate45
set env(WORK_PLATFORM) nangate45
if {![catch {capture $adapter}]} {error "standalone 2D run allowed"}
puts "PASS: all 19 common layers/vias, wire RC, repeated load and scope guards"
