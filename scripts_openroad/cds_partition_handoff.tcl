# ============================================================
# cds_partition_handoff.tcl
# Build the OpenDB snapshot required by TritonPart from the
# Cadence preCTS handoff. Prefer one source for connectivity and placement.
# ============================================================

source $::env(OPENROAD_SCRIPTS_DIR)/load.tcl

set results_dir $::env(RESULTS_DIR)
set input_name [_get ORD_PARTITION_INPUT 2_3_physical_synth]
set netlist_file [file join $results_dir ${input_name}.v]
set floorplan_def [file join $results_dir ${input_name}.def]
set sdc_file [file join $results_dir 1_synth.sdc]
set odb_file [file join $results_dir ${input_name}.odb]

foreach {label path} [list \
    "Cadence preCTS DEF" $floorplan_def \
    "synthesis constraints" $sdc_file] {
  if {![file exists $path]} {
    utl::error CDS 100 "$label does not exist: $path"
  }
}

puts "INFO: Building TritonPart OpenDB handoff from Cadence preCTS outputs."
# Overlaying a connected DEF on Verilog can split a multi-port net into
# separate port and cell nets when the tools choose different alias names.
set connected 0
set input [open $floorplan_def r]
try {
  while {[gets $input line] >= 0} {
    if {[regexp {^\s*NETS\s+([0-9]+)\s*;} $line -> count]} {
      set connected [expr {$count > 0}]
      break
    }
  }
} finally {
  close $input
}
if {$connected} {
  puts "INFO: Using Innovus DEF connectivity and placement: $floorplan_def"
  load_design $floorplan_def $sdc_file "Build Cadence-to-TritonPart handoff"
} else {
  # Older floorplan-only exports have no signal NETS section.
  if {![file isfile $netlist_file]} { utl::error CDS 100 "Missing legacy netlist: $netlist_file" }
  puts "INFO: Using Verilog connectivity and floorplan-only DEF: $netlist_file"
  load_design $netlist_file $sdc_file "Build legacy Cadence-to-TritonPart handoff"
  read_def -floorplan_initialize $floorplan_def
}

set db [ord::get_db]
set block [ord::get_db_block]
if {$db eq "NULL" || $block eq "NULL"} {
  utl::error CDS 101 "OpenROAD database was not initialized from the Cadence handoff."
}

set inst_count [llength [$block getInsts]]
set net_count [llength [$block getNets]]
if {$inst_count == 0} {
  utl::error CDS 102 "Cadence handoff contains no instances."
}
if {$net_count == 0} {
  utl::error CDS 103 "Cadence handoff contains no nets; signal connectivity was not imported."
}

write_db $odb_file
puts "INFO: Cadence-to-TritonPart handoff complete: $odb_file"
puts "INFO:   instances=$inst_count nets=$net_count"

exit
