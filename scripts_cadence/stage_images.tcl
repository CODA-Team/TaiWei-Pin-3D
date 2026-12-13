# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# Stage snapshots for Innovus batch sessions. The caller chooses the view,
# the active tier and the output name while its physical policy is still live.

# A freshly imported DEF may not have isClock flags until timing analysis.
# Include the source nets from SDC without triggering a new timing update.
proc cds::clock_objects {} {
  set nets [dbGet -e -p top.nets.isClock 1]
  foreach name [cds::clock_source_names] {
    lappend nets {*}[dbGet -e -p top.nets.name $name]
  }
  lappend nets {*}[dbGet -e -p top.nets.name CTS_RECEIVER_NET_*]
  return [lsort -unique $nets]
}

# dumpToGIF always emits GIF bytes. Encode with the Tk instance already
# running inside Innovus and publish only after the PNG is complete.
proc cds::capture_png {path} {
  set pending [file join [file dirname $path] ".[pid].[file tail $path]"]
  set photo ""
  try {
    cds::log_cmd fit
    cds::log_cmd dumpToGIF $pending.gif
    set photo [image create photo -file $pending.gif]
    $photo write $pending -format png
    if {![file size $pending]} { error "empty PNG" }
    file rename -force -- $pending $path
  } finally {
    if {$photo ne ""} { image delete $photo }
    file delete -- $pending.gif $pending
  }
}

proc cds::draw_stage {path view tier} {
  set previous [getDrawView]
  set hidden {}
  if {$view in {clock pdn route}} { lappend hidden stdCell }
  if {$view in {pdn clock}} { lappend hidden net }
  if {$view in {clock placement postroute}} { lappend hidden powerNet }
  if {$view in {clock placement postroute route}} { lappend hidden text }
  set visibility {}
  set objects {}
  set color cyan
  if {$tier eq "bottom"} { set color yellow }
  try {
    foreach layer $hidden {
      dict set visibility $layer [getLayerPreference $layer -isVisible]
      setLayerPreference $layer -isVisible 0
    }
    # Floorplan view makes die, pin and macro geometry legible.
    if {$view in {floorplan io macro}} {
      setDrawView fplan
      if {$view eq "io"} { set objects [dbGet -e top.terms] }
      if {$view eq "macro"} { set objects [pmu::get_tier_macro_insts $tier] }
    } else {
      setDrawView place
      if {$view eq "pdn"} {
        foreach pin {VDD VSS} {
          set net $pin
          if {$tier ne ""} { set net [cds::supply_net [string toupper $tier] $pin] }
          lappend objects {*}[dbGet -e -p top.nets.name $net]
        }
      } elseif {$view eq "clock"} {
        set color cyan
        set objects [cds::clock_objects]
      } elseif {$tier ne "" && $view in {placement postroute}} {
        set objects [dbGet -e -p2 top.insts.cell.name *_$tier]
        # ECO can fill every remaining site. Keep filler and decap cells
        # in the layout but reserve the highlight for active logic.
        if {$view eq "postroute" && [llength $objects]} {
          set objects [dbGet -e -p $objects.isPhysOnly 0]
        }
      }
    }
    if {[llength $objects]} { highlight -color $color $objects }
    cds::capture_png $path
  } finally {
    if {[llength $objects]} { dehighlight $objects }
    setDrawView $previous
    dict for {layer visible} $visibility {
      setLayerPreference $layer -isVisible $visible
    }
  }
}

# A missing display should not invalidate a valid design checkpoint.
# Return an empty value on skip/failure so manifests never cite stale images.
proc cds_stage_image {path view {tier ""}} {
  if {[cds_boolean SKIP_STAGE_IMAGES]} { return "" }
  puts "INFO(CDS): Snapshot view=$view tier=$tier file=$path"
  if {[catch {cds::draw_stage $path $view $tier} message]} {
    puts stderr "WARNING(CDS): Could not save optional image $path: $message"
    return ""
  }
  return $path
}

# The final report can also save the GUI's individual analysis views.
proc cds_dump_final_pictures {dir} {
  if {[cds_boolean SKIP_STAGE_IMAGES]} { return }
  file mkdir $dir
  if {[catch {cds::log_cmd dumpPictures -dir $dir -prefix final} reason]} {
    puts stderr "WARNING(CDS): Could not save optional pictures in $dir: $reason"
  }
}
