# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# io_placement_utils.tcl | Plan perimeter pins without editing the database.
# Input  Signal terms, die box, horizontal and vertical IO layers.
# Output Ordered records {pin side layer {x y}} for editPin.
# ============================================================
namespace eval cds_io {}

# Flatten various dbGet box formats into {lx ly ux uy}
proc cds_io::box_flat4 {box} {
  set nums {}
  set s "$box"
  foreach tok [split $s " \t\r\n{}"] {
    if {$tok eq ""} { continue }
    if {![string is double -strict $tok]} { continue }
    lappend nums $tok
  }
  if {[llength $nums] != 4} {
    error "Unsupported top.fPlan.box format: $box"
  }
  return $nums
}

# Parse pin name into {group_name index original_name}.
# Bus forms include data[3], data_3 and data3.
proc cds_io::pin_group_triplet {name} {
  if {[regexp {^(.*)\[([0-9]+)\]$} $name -> base idx]} {
    return [list $base $idx $name]
  }

  if {[regexp {^(.*?)(?:_)?([0-9]+)$} $name -> base idx]} {
    regsub {_$} $base "" base
    if {$base ne ""} {
      return [list $base $idx $name]
    }
  }

  return [list $name -1 $name]
}

# Build grouped pin list:
#   {
#     {groupA {pinA0 pinA1 ...}}
#     {groupB {pinB0 pinB1 ...}}
#   }
proc cds_io::build_pin_groups {pins} {
  set groups_dict [dict create]

  foreach pin $pins {
    lassign [pin_group_triplet $pin] group idx orig
    dict lappend groups_dict $group [list $idx $orig]
  }

  set grouped {}
  foreach group [lsort -dictionary [dict keys $groups_dict]] {
    set items [dict get $groups_dict $group]

    set all_indexed 1
    foreach item $items {
      if {[lindex $item 0] < 0} {
        set all_indexed 0
        break
      }
    }

    if {$all_indexed} {
      set items [lsort -integer -index 0 $items]
    } else {
      set items [lsort -dictionary -index 1 $items]
    }

    set ordered_pins {}
    foreach item $items {
      lappend ordered_pins [lindex $item 1]
    }

    lappend grouped [list $group $ordered_pins]
  }

  return $grouped
}

# Round proportional side quotas, then reconcile the remainder in perimeter
# order. Keep every group intact even when a bus exceeds a side's quota.
proc cds_io::assign_sides {groups total width height} {
  set sides {BOTTOM RIGHT TOP LEFT}
  set perimeter [expr {2.0 * ($width + $height)}]
  set remaining $total
  foreach side $sides length [list $width $height $width $height] {
    set target($side) [expr {round($total * $length / $perimeter)}]
    incr remaining -$target($side)
    set assigned($side) {}
  }

  if {$remaining > 0} {
    foreach side $sides {
      incr target($side)
      if {[incr remaining -1] == 0} { break }
    }
  } elseif {$remaining < 0} {
    foreach side [lreverse $sides] {
      if {!$target($side)} { continue }
      incr target($side) -1
      if {[incr remaining] == 0} { break }
    }
  }

  set index 0
  set side [lindex $sides $index]
  foreach group $groups {
    lassign $group name pins
    set count [llength $assigned($side)]
    if {$side ne "LEFT" && $count && $count + [llength $pins] > $target($side)} {
      set side [lindex $sides [incr index]]
    }
    lappend assigned($side) {*}$pins
  }
  return [array get assigned]
}

# A track entering from the left or right uses the horizontal routing layer.
# Coordinates run counterclockwise, starting at the bottom-left corner.
proc cds_io::perimeter_plan {horizontal vertical corner_fraction} {
  if {$horizontal eq "" || $vertical eq ""} {
    error "Set both IO_PLACER_H and IO_PLACER_V before assigning pins"
  }
  set pins {}
  foreach term [dbGet top.terms] {
    set name [dbGet $term.name]
    if {![regexp -nocase {^(VDD|VSS|VDDA|VSSA|VCCD|VSSD|PWR|GND)} $name]} {
      lappend pins $name
    }
  }
  set pins [lsort -dictionary -unique $pins]
  if {![llength $pins]} {
    puts "INFO(CDS): No signal IO pins to place"
    return {}
  }

  lassign [box_flat4 [dbGet top.fPlan.box]] lx ly ux uy
  set width [expr {$ux - $lx}]
  set height [expr {$uy - $ly}]
  set margin [expr {$corner_fraction * min($width, $height)}]
  set span_x [expr {$width - 2.0 * $margin}]
  set span_y [expr {$height - 2.0 * $margin}]
  if {$span_x <= 0 || $span_y <= 0} {
    error "No usable perimeter for die [list $lx $ly $ux $uy] with corner margin $margin"
  }

  set groups [build_pin_groups $pins]
  set assigned [assign_sides $groups [llength $pins] $span_x $span_y]
  puts "INFO(CDS): total_pins=[llength $pins] grouped_sets=[llength $groups]"
  set plan {}
  foreach side {BOTTOM RIGHT TOP LEFT} {
    set names [dict get $assigned $side]
    set count [llength $names]
    puts "INFO(CDS): side=$side count=$count"
    if {!$count} { continue }
    set vertical_track [expr {$side in {BOTTOM TOP}}]
    set span [expr {$vertical_track ? $span_x : $span_y}]
    set pitch [expr {$span / double($count)}]
    set layer [expr {$vertical_track ? $vertical : $horizontal}]
    set i 0
    foreach name $names {
      set delta [expr {($i + 0.5) * $pitch}]
      switch -- $side {
        BOTTOM { set xy [list [expr {$lx + $margin + $delta}] $ly] }
        RIGHT  { set xy [list $ux [expr {$ly + $margin + $delta}]] }
        TOP    { set xy [list [expr {$ux - $margin - $delta}] $uy] }
        LEFT   { set xy [list $lx [expr {$uy - $margin - $delta}]] }
      }
      lappend plan [list $name $side $layer $xy]
      incr i
    }
  }
  return $plan
}

# Enter and leave Innovus batch mode once per stage, including error exits.
proc cds_io::with_pin_batch {body} {
  cds::log_cmd setPinAssignMode -pinEditInBatch true
  catch {uplevel 1 $body} result options
  cds::log_cmd setPinAssignMode -pinEditInBatch false
  return -options $options $result
}
