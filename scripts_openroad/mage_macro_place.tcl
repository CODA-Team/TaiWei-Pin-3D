# Import validated data only. Never source model-generated Tcl as executable code.
switch -- $stage_name {
  macro-upper  { set mage_tier upper }
  macro-bottom { set mage_tier bottom }
  default      { error "Unexpected MAGE macro placement stage: $stage_name" }
}
set mage_path_key "MAGE_[string toupper $mage_tier]_PLACEMENT"
set mage_generated 0
if {![info exists ::env($mage_path_key)] || $::env($mage_path_key) eq ""} {
  source [file join [file dirname [info script]] mage_generate.tcl]
  set mage_path [pin3d_mage_generate $mage_tier]
  set mage_generated 1
} else {
  set mage_path $::env($mage_path_key)
}
set mage_block [ord::get_db_block]
set mage_dbu [$mage_block getDbUnitsPerMicron]
set mage_expected [dict create]
foreach mage_inst [$mage_block getInsts] {
  if {[[$mage_inst getMaster] getType] eq "BLOCK"} {
    dict set mage_expected [$mage_inst getName] $mage_inst
  }
}
set mage_fp [open $mage_path r]
try {
  if {[gets $mage_fp] ne "Name\tX\tY\tOrient"} { error "Invalid MAGE TSV header" }
  set mage_rows [dict create]
  while {[gets $mage_fp mage_line] >= 0} {
    if {$mage_line eq ""} { continue }
    set mage_fields [split $mage_line "\t"]
    if {[llength $mage_fields] != 4} { error "Invalid MAGE TSV row" }
    lassign $mage_fields mage_name mage_x mage_y mage_orient
    if {[dict exists $mage_rows $mage_name]} { error "Duplicate MAGE macro $mage_name" }
    if {![dict exists $mage_expected $mage_name]} { error "MAGE attempted to move inactive/non-macro instance $mage_name" }
    if {![string is double -strict $mage_x] || ![string is double -strict $mage_y]} { error "Invalid MAGE coordinate" }
    if {$mage_orient ni {R0 MX MY R180}} { error "Unsupported MAGE orientation" }
    dict set mage_rows $mage_name [list [expr {round($mage_x*$mage_dbu)}] [expr {round($mage_y*$mage_dbu)}] $mage_orient]
  }
} finally {
  close $mage_fp
}
if {[lsort [dict keys $mage_rows]] ne [lsort [dict keys $mage_expected]]} {
  error "MAGE macro coverage mismatch for $mage_tier"
}

# Validate all rectangles before changing the database.
set mage_core [$mage_block getCoreArea]
set mage_boxes {}
dict for {mage_name mage_pose} $mage_rows {
  lassign $mage_pose mage_x mage_y mage_orient
  set mage_inst [dict get $mage_expected $mage_name]
  set mage_master [$mage_inst getMaster]
  set mage_w [$mage_master getWidth]
  set mage_h [$mage_master getHeight]
  if {$mage_x < [$mage_core xMin] || $mage_y < [$mage_core yMin] || $mage_x+$mage_w > [$mage_core xMax] || $mage_y+$mage_h > [$mage_core yMax]} {
    error "MAGE macro outside core: $mage_name"
  }
  foreach mage_other $mage_boxes {
    lassign $mage_other mage_other_name mage_ox mage_oy mage_ow mage_oh
    if {min($mage_x+$mage_w,$mage_ox+$mage_ow) > max($mage_x,$mage_ox) && min($mage_y+$mage_h,$mage_oy+$mage_oh) > max($mage_y,$mage_oy)} {
      error "MAGE overlapping macros: $mage_name / $mage_other_name"
    }
  }
  lappend mage_boxes [list $mage_name $mage_x $mage_y $mage_w $mage_h]
}
set mage_channel_dbu 0
if {$mage_generated} {
  set mage_channel_dbu [expr {[pin3d_mage_channel_width $mage_tier]*$mage_dbu}]
}
set mage_before [dict create]
dict for {mage_name mage_inst} $mage_expected {
  dict set mage_before $mage_name [list [$mage_inst getLocation] [$mage_inst getOrient] [$mage_inst getPlacementStatus]]
}
# Place boundary-constrained macros first so nearby macros can yield space.
set mage_order {}
dict for {mage_name mage_pose} $mage_rows {
  lassign $mage_pose mage_x mage_y mage_orient
  set mage_master [[dict get $mage_expected $mage_name] getMaster]
  set mage_margin [expr {min($mage_x-[$mage_core xMin], $mage_y-[$mage_core yMin], [$mage_core xMax]-$mage_x-[$mage_master getWidth], [$mage_core yMax]-$mage_y-[$mage_master getHeight])}]
  set mage_boundary_count 0
  foreach mage_distance [list [expr {$mage_x-[$mage_core xMin]}] [expr {$mage_y-[$mage_core yMin]}] [expr {[$mage_core xMax]-$mage_x-[$mage_master getWidth]}] [expr {[$mage_core yMax]-$mage_y-[$mage_master getHeight]}]] {
    if {$mage_distance < $mage_dbu} { incr mage_boundary_count }
  }
  set mage_priority [expr {$mage_margin-$mage_boundary_count*max([expr {[$mage_core xMax]-[$mage_core xMin]}],[expr {[$mage_core yMax]-[$mage_core yMin]}])}]
  lappend mage_order [list $mage_priority $mage_name $mage_pose]
}
try {
  set mage_boxes {}
  foreach mage_entry [lsort -integer -index 0 $mage_order] {
    lassign $mage_entry mage_margin mage_name mage_pose
    lassign $mage_pose mage_x mage_y mage_orient
    set mage_inst [dict get $mage_expected $mage_name]
    set mage_master [$mage_inst getMaster]
    # Search in pin-layer pitch increments and let native Snapper pick each pose.
    set mage_step 1
    foreach mage_term [$mage_master getMTerms] {
      if {[$mage_term getSigType] ne "SIGNAL"} { continue }
      foreach mage_pin [$mage_term getMPins] {
        foreach mage_shape [$mage_pin getGeometry] {
          set mage_layer [$mage_shape getTechLayer]
          if {$mage_layer ne "NULL"} {
            set mage_step [expr {max($mage_step, [$mage_layer getPitchX], [$mage_layer getPitchY])}]
          }
        }
      }
    }
    set mage_candidates [list [list $mage_x $mage_y]]
    set mage_search_radius [dict size $mage_rows]
    if {$mage_generated} {
      set mage_search_radius [expr {max($mage_search_radius, int(ceil($mage_channel_dbu/$mage_step))+2)}]
    }
    for {set mage_radius 1} {$mage_radius <= $mage_search_radius} {incr mage_radius} {
      set mage_delta [expr {$mage_radius*$mage_step}]
      foreach {mage_dx mage_dy} [list 0 -$mage_delta -$mage_delta 0 $mage_delta 0 0 $mage_delta -$mage_delta -$mage_delta $mage_delta -$mage_delta -$mage_delta $mage_delta $mage_delta $mage_delta] {
        lappend mage_candidates [list [expr {$mage_x+$mage_dx}] [expr {$mage_y+$mage_dy}]]
      }
    }
    set mage_found 0
    foreach mage_candidate $mage_candidates {
      lassign $mage_candidate mage_cx mage_cy
      if {$mage_cx < [$mage_core xMin] || $mage_cy < [$mage_core yMin] || $mage_cx+[$mage_master getWidth] > [$mage_core xMax] || $mage_cy+[$mage_master getHeight] > [$mage_core yMax]} { continue }
      $mage_inst setPlacementStatus PLACED
      place_macro -macro_name $mage_name \
        -location [list [expr {double($mage_cx)/$mage_dbu}] [expr {double($mage_cy)/$mage_dbu}]] \
        -orientation $mage_orient -allow_overlap
      set mage_bbox [$mage_inst getBBox]
      lassign [list [$mage_bbox xMin] [$mage_bbox yMin] [$mage_bbox xMax] [$mage_bbox yMax]] mage_bx mage_by mage_xmax mage_ymax
      if {$mage_bx < [$mage_core xMin] || $mage_by < [$mage_core yMin] || $mage_xmax > [$mage_core xMax] || $mage_ymax > [$mage_core yMax]} { continue }
      set mage_overlaps 0
      foreach mage_other $mage_boxes {
        lassign $mage_other mage_other_name mage_ox mage_oy mage_oxmax mage_oymax
        if {(min($mage_xmax,$mage_oxmax) > max($mage_bx,$mage_ox)
             && min($mage_ymax,$mage_oymax) > max($mage_by,$mage_oy))
            || ($mage_generated && max($mage_ox-$mage_xmax,$mage_bx-$mage_oxmax,
                                       $mage_oy-$mage_ymax,$mage_by-$mage_oymax) < $mage_channel_dbu)} {
          set mage_overlaps 1
          break
        }
      }
      if {$mage_overlaps} { continue }
      set mage_found 1
      break
    }
    if {!$mage_found} { error "MAGE could not find a nonoverlapping native-snapped pose near $mage_name" }
    $mage_inst setPlacementStatus FIRM
    lappend mage_boxes [list $mage_name $mage_bx $mage_by $mage_xmax $mage_ymax]
    puts "INFO(MAGE): snapped tier=$mage_tier macro=$mage_name requested_dbu={$mage_x $mage_y} actual_dbu={$mage_bx $mage_by}"
  }
  if {$mage_generated} {
    set mage_record [open [file join [file dirname $mage_path] imported.tsv] w]
    try {
      puts $mage_record "Name\tX\tY\tOrient"
      dict for {mage_name mage_inst} $mage_expected {
        set mage_bbox [$mage_inst getBBox]
        puts $mage_record [join [list $mage_name [expr {double([$mage_bbox xMin])/$mage_dbu}] \
          [expr {double([$mage_bbox yMin])/$mage_dbu}] [$mage_inst getOrient]] "\t"]
      }
    } finally {close $mage_record}
  }
} on error {mage_error mage_options} {
  dict for {mage_name mage_previous} $mage_before {
    lassign $mage_previous mage_location mage_orient mage_status
    set mage_inst [dict get $mage_expected $mage_name]
    $mage_inst setPlacementStatus PLACED
    $mage_inst setOrient $mage_orient
    $mage_inst setLocation {*}$mage_location
    $mage_inst setPlacementStatus $mage_status
  }
  return -options $mage_options $mage_error
}
puts "INFO(MAGE): imported tier=$mage_tier macros=[dict size $mage_rows] units=microns source=$mage_path"
