# Run with tclsh. Standalone; no project or design files are modified.
set root [file normalize [file join [file dirname [info script]] .. .. ..]]
source $root/scripts_openroad/relative_gp.tcl
set total 0
proc check {cond} {
  if {![uplevel 1 [list expr $cond]]} {error "failed: $cond"}
  incr ::total
}
# Compare nearest-feasible projection with exhaustive search for touching,
# overlapping and boundary-crossing rectangles.
set core {0 0 14 12}
foreach obs [list {} {{3 1 8 7} {6 3 10 8} {0 6 5 10} {9 9 15 13}} {{0 0 14 12}}] {
  set boxes [::relative_gp::exclusions $obs 3 2]
  set feasible {}
  for {set u 0} {$u <= 11} {incr u} {
    for {set v 0} {$v <= 10} {incr v} {
      set free 1
      foreach box $obs {
        lassign $box l b r t
        if {$u+3>$l && $u<$r && $v+2>$b && $v<$t} {set free 0}
      }
      if {$free} {lappend feasible [list $u $v]}
    }
  }
  for {set x -1} {$x <= 12} {incr x} {
    for {set y -1} {$y <= 11} {incr y} {
      set fail [catch {::relative_gp::project $x $y $core 3 2 $boxes} got]
      if {![llength $feasible]} {check {$fail};continue}
      check {!$fail && $got in $feasible}
      set best Inf
      foreach pair $feasible {
        lassign $pair u v
        set best [expr {min($best,abs($u-$x)+abs($v-$y))}]
      }
      lassign $got u v
      check {$best == abs($u-$x)+abs($v-$y)}
    }
  }
}
# A fixed macro with a halo on upper must not obstruct a colocated bottom cell.
set calls {}
proc obj {id method args} {
  if {$method in {setLocation setPlacementStatus}} {lappend ::calls [list $id $method {*}$args];return}
  return [dict get $::objects($id) $method]
}
proc mock {id args} {set ::objects($id) $args;interp alias {} $id {} obj $id}
proc box {id x y r t} {mock $id xMin $x yMin $y xMax $r yMax $t}
box oldarea 10 20 210 220;box corearea 50 80 150 180;box oldcell 108 118 112 122;box fixed 95 125 105 135
mock src getCoreArea oldarea findInst old
mock old getBBox oldcell getPlacementStatus PLACED
mock tgt getCoreArea corearea getInsts {ram top bot} getBlockages {} getDbUnitsPerMicron 1
mock ram getMaster macro getBBox fixed getPlacementStatus FIRM
mock macro isBlock 1 isCore 0
mock sc isBlock 0 isCore 1 getWidth 2 getHeight 2
foreach inst {top bot} {mock $inst getMaster sc getName $inst getPlacementStatus NONE}
proc _or_inst_tier {i} {expr {$i eq "bot"?"bottom":"upper"}}
proc pin3d_macro_place_halo_for_tier {tier} {return {2 2}}
::relative_gp::map_cells src tgt
check {[llength $calls]==4}
check {[lindex $calls 2] eq {bot setLocation 99 129}}
check {[lindex $calls 0] eq {top setLocation 99 121}}
check {[lindex $calls 1] eq {top setPlacementStatus PLACED}}
check {[lindex $calls 3] eq {bot setPlacementStatus PLACED}}
dict set objects(src) findInst NULL
check {[catch {::relative_gp::map_cells src tgt} msg] && [string match {Missing placed*} $msg]}
# The same flat path can be escaped during DEF -> Verilog -> DEF handoff.
# Preserve exact matches and reject aliases or missing/unplaced sources.
proc lookup {id method args} {
  if {$method ne "findInst"} { return [obj $id $method {*}$args] }
  set name [lindex $args 0]
  if {[dict exists $::names($id) $name]} { return [dict get $::names($id) $name] }
  return NULL
}
interp alias {} src {} lookup src
interp alias {} tgt {} lookup tgt
dict set objects(tgt) getInsts {bot}
set escaped {cpu\/u[1]\/q}
set literal {cpu/u[1]/q}
dict set objects(bot) getName $escaped
set names(src) [dict create $literal old]
set names(tgt) [dict create $escaped bot]
set calls {}
::relative_gp::map_cells src tgt
check {[lindex $calls 0] eq {bot setLocation 99 129}}
dict set names(tgt) $literal top
check {[catch {::relative_gp::map_cells src tgt} msg] && [string match {Missing placed*} $msg]}
dict set names(src) $escaped old
check {![catch {::relative_gp::map_cells src tgt}]}
dict unset names(tgt) $literal
# An unplaced exact match must not borrow a different instance's location.
mock unplaced getPlacementStatus UNPLACED
dict set names(src) $escaped unplaced
check {[catch {::relative_gp::map_cells src tgt} msg] && [string match {Missing placed*} $msg]}
dict unset names(src) $escaped
dict set objects(old) getPlacementStatus UNPLACED
check {[catch {::relative_gp::map_cells src tgt} msg] && [string match {Missing placed*} $msg]}
dict set objects(old) getPlacementStatus PLACED
dict set objects(bot) getName {cpu/u[1]\/q}
check {[catch {::relative_gp::map_cells src tgt} msg] && [string match {Missing placed*} $msg]}
puts "PASS: $total checks"
