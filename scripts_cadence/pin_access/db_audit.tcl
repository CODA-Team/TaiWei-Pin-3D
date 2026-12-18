# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# Record native geometry in microns. The Python audit checks it against DEF DBU.
proc pa_value {path} {
  return [lindex [dbGet $path] 0]
}

proc pa_read {path} {
  set f [open $path r]
  set data [read $f]
  close $f
  return [string trimright $data "\n"]
}

# run.sh launches Innovus in a private directory. Resolve the library paths
# relative to the flow root and replace only the first LEF (technology).
proc pa_use_tech_lef {tech} {
  foreach key {LEF_FILES LIB_FILES LIB_DIR LEF_DIR QRC_FILE} {
    if {![info exists ::env($key)]} { continue }
    set paths {}
    foreach path $::env($key) {
      lappend paths [file normalize [file join $::env(FLOW_HOME) $path]]
    }
    set ::env($key) $paths
  }
  set ::env(LEF_FILES) [lreplace $::env(LEF_FILES) 0 0 $tech]
}

proc pa_has_suffix {value suffix} {
  return [string equal $suffix [string range $value end-[expr {[string length $suffix] - 1}] end]]
}

# Innovus DEF exports may carry special wires but omit PG terminal lists.
# Use the original tier in both passes. PG membership is independent of stack order.
proc pa_connect_supplies {lower_suffix upper_suffix} {
  set count 0
  foreach inst [dbGet -e top.insts] {
    set master [pa_value $inst.cell.name]
    if {[pa_has_suffix $master $lower_suffix]} {
      set tier BOTTOM
    } elseif {[pa_has_suffix $master $upper_suffix]} {
      set tier UPPER
    } else {
      continue
    }
    set instance [pa_value $inst.name]
    foreach pin {VDD VSS} {
      set net [cds::supply_net $tier $pin]
      globalNetConnect $net -type pgpin -pin $pin -singleInstance $instance -override
    }
    incr count
  }
  puts "INFO(CDS): Matched supply rails to $count instances by active master"
}

proc pa_pin_snapshot {prefix suffix} {
  set f [open $prefix.pins.tsv w]
  puts $f "net\tinstance\tpin\tlayer\trect"
  foreach inst [dbGet -e top.insts] {
    if {![pa_has_suffix [pa_value $inst.cell.name] $suffix]} { continue }
    set instance [pa_value $inst.name]
    foreach term [dbGet -e $inst.instTerms] {
      set net [pa_value $term.net]
      if {$net eq "0x0" || [pa_value $net.isPwrOrGnd]} { continue }
      set net_name [pa_value $net.name]
      set pin [pa_value $term.cellTerm.name]
      puts $f "$net_name\t$instance\t$pin\t\t"
      foreach shape [dbGet -e $term.cellTerm.pins.allShapes] {
        set layer [pa_value $shape.layer.name]
        foreach local [dbGet -e $shape.shapes.rect] {
          set global [dbTransform -inst $inst -localPt $local]
          if {[llength $global] == 1} { set global [lindex $global 0] }
          if {[llength $global] != 4} { error "Invalid pin rectangle: $instance $pin $global" }
          puts $f "$net_name\t$instance\t$pin\t$layer\t$global"
        }
      }
    }
  }
  close $f
}

proc pa_via_snapshot {path vias} {
  set f [open $path w]
  puts $f "net\tmaster\tpoint\tstatus\tbot_layer\tbot_rects\tcut_layer\tcut_rects\ttop_layer\ttop_rects"
  foreach v $vias {
    set net_name [pa_value $v.net.name]
    set master [pa_value $v.via.name]
    set point [pa_value $v.pt]
    set status [pa_value $v.status]
    set bottom [pa_value $v.via.botLayer.name]
    set cut [pa_value $v.via.cutLayer.name]
    set top [pa_value $v.via.topLayer.name]
    puts $f "$net_name\t$master\t$point\t$status\t$bottom\t[dbGet $v.botRects]\t$cut\t[dbGet $v.cutRects]\t$top\t[dbGet $v.topRects]"
  }
  close $f
}

# The injected DEF has only the anchors. Harvest and route also need
# signal wires to check contact with the target pins.
proc pa_snapshot {prefix suffix {mode signals}} {
  if {$mode ni {signals -vias_only}} { error "Unknown pin access snapshot mode '$mode'" }
  pa_pin_snapshot $prefix $suffix
  set signal_vias {}
  foreach via [dbGet -e top.nets.vias] {
    if {![pa_value $via.net.isPwrOrGnd]} { lappend signal_vias $via }
  }
  pa_via_snapshot $prefix.vias.tsv $signal_vias
  if {$mode eq "-vias_only"} { return }

  set f [open $prefix.wires.tsv w]
  puts $f "net\tlayer\trect"
  foreach net [dbGet -e top.nets] {
    if {[pa_value $net.isPwrOrGnd]} { continue }
    set net_name [pa_value $net.name]
    foreach kind {wires pWires sWires} {
      foreach wire [dbGet -e $net.$kind] {
        puts $f "$net_name\t[pa_value $wire.layer.name]\t[pa_value $wire.box]"
      }
    }
  }
  close $f
}

proc pa_drc {prefix} {
  cds_verify_drc -exclude_pg_net -limit 0 -report $prefix.signals.rpt
  cds_verify_drc -limit 0 -report $prefix.all.rpt
}

proc pa_connectivity {prefix} {
  cds::log_cmd verify_connectivity -type all -error 0 -geom_connect -no_antenna \
    -report $prefix.connectivity.rpt
}

proc pa_harvest_net_policy {prefix target_suffix} {
  set f [open $prefix.skipped.tsv w]
  puts $f "net"
  foreach net [dbGet -e top.nets] {
    if {[pa_value $net.isPwrOrGnd]} { continue }
    set has_target 0
    foreach term [dbGet -e $net.instTerms] {
      if {[pa_has_suffix [pa_value $term.inst.cell.name] $target_suffix]} {
        set has_target 1
        break
      }
    }
    if {!$has_target} {
      set net_name [pa_value $net.name]
      setAttribute -net $net_name -skip_routing true
      puts $f $net_name
    }
  }
  close $f
}
