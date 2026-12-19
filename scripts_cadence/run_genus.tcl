# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# run_genus.tcl  (cds-synth, config2d.mk)
# Inputs: VERILOG_FILES, LIB_FILES, SDC_FILE and optional HDL defines.
# Outputs: 1_synth.v and the original 1_synth.sdc for Innovus and TritonPart.
# Genus-specific constraints and intermediate DBs stay in reports and objects.
# ============================================================
source $::env(CADENCE_SCRIPTS_DIR)/lib_setup.tcl
source $::env(CADENCE_SCRIPTS_DIR)/design_setup.tcl
source $::env(CADENCE_SCRIPTS_DIR)/genus_synthesis_utils.tcl
source $::env(CADENCE_SCRIPTS_DIR)/genus_synthesis_timing_margin.tcl
source $::env(CADENCE_SCRIPTS_DIR)/genus_synthesis_max_fanout.tcl

# 1. Resolve inputs and outputs before compiling any RTL.
set RESULTS_DIR [_get RESULTS_DIR]
set REPORTS_DIR [_get REPORTS_DIR]
set OBJECTS_DIR [_get OBJECTS_DIR]
set SDC_IN [_get SDC_FILE]
set OUT_V [file join $RESULTS_DIR 1_synth.v]
set OUT_SDC [file join $RESULTS_DIR 1_synth.sdc]
set incomplete [file join $RESULTS_DIR 1_synth.incomplete]
set netlist_tmp "$OUT_V.[pid].tmp"
set prefix [file join $REPORTS_DIR $DESIGN]
if {![file isfile $SDC_IN]} { error "Missing input SDC $SDC_IN" }
set opt_mode [_get SYN3D_GENUS_OPT_MODE normal]
if {$opt_mode ni {normal low_effort}} { error "Unknown SYN3D_GENUS_OPT_MODE '$opt_mode'" }

# 2. Compile packages first and elaborate the top in one compilation unit.
set_db max_cpus_per_server [_get NUM_CORES 16]
set_db super_thread_servers localhost
set link_library $libworst
set target_library $libworst
set include_dirs [genus_include_dirs $VERILOG_INCLUDE_DIRS]
if {[llength $include_dirs]} { set_db init_hdl_search_path $include_dirs }
# Reject unresolved RTL during elaboration. check_design alone only reports it.
set_db hdl_error_on_blackbox true
set_db hdl_flatten_complex_port true
set_db hdl_record_naming_style %s_%s
set_db library $libworst
set rtl_ordered [genus_order_rtl $rtl_all $include_dirs]
set read_hdl_args [list -sv]
foreach definition [get_genus_verilog_defines] { lappend read_hdl_args -define $definition }
cds::log_cmd read_hdl {*}$read_hdl_args $rtl_ordered
cds::log_cmd elaborate $DESIGN
time_info Elaboration
cds::log_cmd read_sdc $SDC_IN
cds::log_cmd init_design

# 3. Apply temporary timing and fanout constraints for synthesis only.
set timing_margin_enabled [genus_synthesis_timing_margin_is_enabled]
set timing_margin_report [file join $REPORTS_DIR genus_synthesis_timing_margin.rpt]
puts "INFO: GENUS_SYNTHESIS_TIMING_MARGIN_ENABLE=$timing_margin_enabled"
if {$timing_margin_enabled} {
  configure_genus_synthesis_timing_margin \
    [_get GENUS_SETUP_UNCERTAINTY_RATIO 0.50] \
    [_get GENUS_TNS_CRITICAL_RANGE_RATIO 0.10] \
    $timing_margin_report
} else {
  if {[file exists $timing_margin_report]} {
    file delete -force -- $timing_margin_report
  }
  puts "INFO: Genus synthesis timing margin is disabled"
}

set max_fanout_limit [genus_synthesis_max_fanout_limit]
set max_fanout_report [file join $REPORTS_DIR genus_synthesis_max_fanout.rpt]
configure_genus_synthesis_max_fanout $max_fanout_limit $max_fanout_report

configure_constant_tie_cells
configure_genus_dont_use
configure_genus_functional_scan

check_design -unresolved
check_timing_intent
report_ple > [file join $REPORTS_DIR ple.rpt]

# 4. Keep the native default synthesis effort unless explicitly overridden.
cds::log_cmd syn_generic {*}[cds_args GENUS_GENERIC_ARGS]
time_info GENERIC
write_reports -directory $REPORTS_DIR -tag generic
write_db [file join $OBJECTS_DIR "${DESIGN}_generic.db"]

cds::log_cmd syn_map {*}[cds_args GENUS_MAP_ARGS]
time_info MAP
write_reports -directory $REPORTS_DIR -tag map
write_db [file join $OBJECTS_DIR "${DESIGN}_map.db"]

set opt_args {}
if {$opt_mode eq "low_effort"} { set opt_args {-incr -effort low} }
cds::log_cmd syn_opt {*}$opt_args {*}[cds_args GENUS_OPT_ARGS]
time_info OPT
report_genus_synthesis_max_fanout
write_db [file join $OBJECTS_DIR "${DESIGN}_opt.db"]

# 5. Keep the tool's restored SDC for inspection. The user SDC is the
# established downstream constraint file and must retain its original Tcl.
report_messages > "${prefix}_messages.rpt"
report_gates > "${prefix}_gates.rpt"
report_power > "${prefix}_power.rpt"
report_area > "${prefix}_area.rpt"
write_reports -directory $REPORTS_DIR -tag final
write_hdl > $netlist_tmp
if {$timing_margin_enabled} { restore_genus_synthesis_timing_margin }
restore_genus_synthesis_max_fanout
write_sdc > [file join $REPORTS_DIR 1_synth.genus.sdc]
if {![file isfile $netlist_tmp] || ![file size $netlist_tmp]} {
  error "Genus produced no netlist for $DESIGN"
}
genus_snapshot_sdc $SDC_IN $OUT_SDC
file rename -force -- $netlist_tmp $OUT_V
cds::require_outputs [list $OUT_V $OUT_SDC]
file delete -- $incomplete
exit
