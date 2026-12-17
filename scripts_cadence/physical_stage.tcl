# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# Common Innovus physical-stage I/O and command logging.
# Entry scripts choose their own inputs, outputs and LEF view.

source $::env(CADENCE_SCRIPTS_DIR)/lib_setup.tcl
source $::env(CADENCE_SCRIPTS_DIR)/design_setup.tcl
source $::env(CADENCE_SCRIPTS_DIR)/stage_images.tcl

# SDC source names are available even before Innovus builds timing graphs.
proc cds::clock_source_names {} {
  set clocks [all_clocks]
  if {![sizeof_collection $clocks]} { return {} }
  set sources [get_property $clocks sources]
  if {![sizeof_collection $sources]} { return {} }
  return [get_object_name [get_nets -quiet -of_objects $sources]]
}

proc cds_require_files {args} {
  foreach path $args {
    if {![file isfile $path]} {
      error "Missing input: $path"
    }
  }
}

# Map the physical master to its supply rails. The Cell-Flip view also
# uses this mapping, but must deliberately rebind already connected pins.
proc cds::supply_net {tier pin} {
  set prefix [expr {$tier eq "UPPER" ? "TOP" : "BOT"}]
  set kind [expr {$pin eq "VDD" ? "POWER" : "GROUND"}]
  return [_get ${tier}_${kind}_NET ${prefix}_$pin]
}

# Netlist edits may add cells after PDN. Filter in Innovus to avoid walking
# every placed instance in Tcl. Leave explicit power domains untouched.
proc cds::connect_missing_supplies {} {
  set repaired 0
  set unclassified 0
  foreach term [dbGet -e top.insts.pgInstTerms {.net == 0x0}] {
    set pin [dbGet $term.name]
    if {$pin ni {VDD VSS}} { continue }
    set master [dbGet $term.inst.cell.name]
    switch -glob -- $master {
      *_upper  { set tier UPPER }
      *_bottom { set tier BOTTOM }
      default  { incr unclassified; continue }
    }
    # dbGet returns a list. Bus names such as r[0] must reach Innovus unquoted.
    set inst [lindex [dbGet $term.inst.name] 0]
    set net [cds::supply_net $tier $pin]
    globalNetConnect $net -type pgpin -pin $pin -singleInstance $inst -override
    if {[dbGet $term.net.name] ne $net} {
      error "Failed to connect $inst/$pin to $net ($master)"
    }
    incr repaired
  }
  if {$unclassified} {
    puts stderr "WARNING(CDS): No tier suffix for $unclassified unconnected VDD/VSS pins"
  }
  puts "INFO(CDS): Connected $repaired missing tier supply pins"
}

proc cds_init_globals {netlist} {
  if {[_get DESIGN_DIMENSION 3D] eq "2D"} {
    set ::init_pwr_net [_get POWER_NET VDD]
    set ::init_gnd_net [_get GROUND_NET VSS]
  } else {
    set ::init_pwr_net [list [cds::supply_net BOTTOM VDD] [cds::supply_net UPPER VDD]]
    set ::init_gnd_net [list [cds::supply_net BOTTOM VSS] [cds::supply_net UPPER VSS]]
  }
  set ::init_lef_file $::lefs
  set ::init_mmmc_file ""
  set ::init_design_settop 1
  set ::init_top_cell $::DESIGN
  set ::init_verilog $netlist
  set ::init_design_netlisttype Verilog
}

# The entry script configures MMMC with its SDC before calling this helper.
proc cds_load_design {netlist sdc {def ""}} {
  cds_require_files $netlist $sdc
  if {$def ne ""} {
    cds_require_files $def
  }
  puts "INFO(CDS): Verilog=$netlist SDC=$sdc"
  cds_init_globals $netlist
  if {[_get DESIGN_DIMENSION 3D] eq "2D"} {
    cds::log_cmd setGenerateViaMode -auto [expr {[cds_boolean CDS_GENERATE_VIAS 1] ? "true" : "false"}]
  }
  cds::log_cmd init_design -setup {WC_VIEW} -hold {BC_VIEW}
  # Read LEF via resistances before DEF import to avoid the Innovus 25.12
  # 4-ohm fallback (IMPEXT-2882).
  if {[string equal -nocase [_get CDS_RC_MODE qrc] lef] && [llength [info commands get_db]]} {
    cds::log_cmd get_db via_defs .resistance
  }
  _common_setup
  if {$def ne ""} {
    cds::log_cmd defIn $def
  }
}

proc cds_apply_routing_layers {} {
  if {[_get MAX_ROUTING_LAYER] ne ""} {
    cds::log_cmd setDesignMode -topRoutingLayer $::env(MAX_ROUTING_LAYER)
  }
  if {[_get MIN_ROUTING_LAYER] ne ""} {
    cds::log_cmd setDesignMode -bottomRoutingLayer $::env(MIN_ROUTING_LAYER)
  }
}
