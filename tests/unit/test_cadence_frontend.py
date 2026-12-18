"""Genus publication and library policy checks without a Cadence license."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class CadenceFrontendTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.work = Path(scratch.name)
        self.env = dict(PATH=os.environ["PATH"], CADENCE_SCRIPTS_DIR=str(ROOT / "scripts_cadence"),
                        REPORTS_DIR=str(self.work), WORK_HOME=str(self.work))

    def check_tcl(self, body):
        script = self.work / "check.tcl"
        script.write_text("source $::env(CADENCE_SCRIPTS_DIR)/utils.tcl\n"
                          "source $::env(CADENCE_SCRIPTS_DIR)/genus_synthesis_utils.tcl\n" + body)
        result = subprocess.run(["tclsh", str(script)], cwd=self.work, env=self.env,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_core_alignment_uses_each_site_and_the_original_die(self):
        self.check_tcl(r"""
set die {0 0 16581 16581}
set margins {2000 2000 2000 2000}
set bottom [cds::row_box_dbu $die $margins {190 1400}]
set upper [cds::row_box_dbu $die $margins {54 270}]
if {$bottom ne {2090 2800 14440 14000}} {error "bottom box: $bottom"}
if {$upper ne {2052 2160 14580 14580}} {error "upper box: $upper"}
if {[cds::row_box_dbu {0 0 100 90} {0 10 3 7} {10 10}] ne {0 10 90 80}} {
  error "incorrect asymmetric margins"
}
if {![catch {cds::row_box_dbu {0 0 100 90} {40 10 50 10} {20 10}}]} {
  error "accepted an empty site grid"
}
""")

    def test_die_and_row_grid_have_distinct_rounding(self):
        self.check_tcl(r"""
proc dbGet {args} {
  switch -- $args {
    head.dbUnits { return 2000 }
    {-d head.mfgGrid} { return 10 }
    {-e -p head.sites.name standard} { return site_ptr }
    {-d site_ptr.size} { return {{380 2800}} }
    default {error "Unexpected dbGet $args"}
  }
}
lassign [cds::floorplan_geometry standard 30.249628 30.249628 1] outline rows
if {$rows ne {1.14 1.4 31.16 30.8}} {error "row area: $rows"}
foreach actual $outline expected {32.25 32.25 1.14 1.4 1.09 1.45} {
  if {abs($expected - $actual) > 1e-9} {error "floorPlan -d: $outline"}
}
""")

    def test_empty_policy_differs_from_missing_policy(self):
        self.check_tcl(r"""
if {![catch configure_genus_dont_use]} {error "missing policy silently accepted"}
set ::env(DONT_USE_CELLS) ""
configure_genus_dont_use
set file [open genus_dont_use.rpt]
set report [read $file]
close $file
if {![string match "*unique_matched_cells=0*verification=PASS*" $report]} {error $report}
proc get_db {args} {return {lib/buf}}
set ::env(GENUS_DONT_USE_EXCEPTIONS) buf
if {![catch configure_genus_dont_use why] || ![string match "*not selected*" $why]} {
  error "accepted an exception outside the exclusion list"
}
""")

    def test_genus_functional_scan_mapping(self):
        self.check_tcl(r"""
# No option means no database queries, even on tools without the attribute.
configure_genus_functional_scan
set ::env(GENUS_USE_SCAN_SEQS_FOR_NON_DFT) ""
configure_genus_functional_scan
set ::cell_policy true
proc get_db {key} {
  if {$key ne "use_scan_seqs_for_non_dft"} {error "unexpected query: $key"}
  return $::cell_policy
}
proc set_db {key value} {
  if {$key ne "use_scan_seqs_for_non_dft"} {error "unexpected write: $key"}
  set ::cell_policy $value
}
foreach {flag expected} {0 false 1 true} {
  set ::env(GENUS_USE_SCAN_SEQS_FOR_NON_DFT) $flag
  configure_genus_functional_scan
  if {$::cell_policy ne $expected} {error "incorrect functional mapping: $flag"}
}
set ::env(GENUS_USE_SCAN_SEQS_FOR_NON_DFT) 2
if {![catch configure_genus_functional_scan] || $::cell_policy ne "true"} {
  error "invalid override was accepted or changed the database"
}
proc set_db {key value} {return}
set ::env(GENUS_USE_SCAN_SEQS_FOR_NON_DFT) 0
if {![catch configure_genus_functional_scan msg] || ![string match {*actual=true*} $msg]} {
  error "ignored override was not detected: $msg"
}
""")

    def test_genus_scan_policy_config(self):
        key = "GENUS_USE_SCAN_SEQS_FOR_NON_DFT"
        cmd = ["make", "-s", "DESIGN_CONFIG=designs/nangate45_3D/gcd/config2d.mk",
               "cds-show-config"]
        for args, value in [([], "<unset>"), ([f"{key}=0"], "0"), ([f"{key}=1"], "1")]:
            out = subprocess.check_output([*cmd, *args], cwd=ROOT, env=self.env, text=True)
            self.assertRegex(out, rf"(?m)^  {key}\s+{value}  ")
        bad = subprocess.run([*cmd, f"{key}=maybe"], cwd=ROOT, env=self.env,
                             text=True, capture_output=True)
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn(f"{key} must be 0 or 1", bad.stderr)

    def test_ordering_defines_and_logging(self):
        self.check_tcl(r"""
set ::env(VERILOG_DEFINES) {-DFOO=1 -D BAR BAZ}
if {[get_genus_verilog_defines] ne {FOO=1 BAR BAZ}} {error "unexpected macros"}
if {[genus_order_rtl {a.sv a_pkg.sv a.sv} {}] ne {a_pkg.sv a.sv}} {error "RTL order"}
set ::env(VERILOG_DEFINES) {-D}
if {![catch get_genus_verilog_defines]} {error "accepted dangling -D"}
proc run_in_scope {} {
  set args {-incr {a b} {literal [list]}}
  cds::log_cmd set pass_through $args
  if {$args ne $pass_through} {error "lost argument boundaries"}
}
run_in_scope
""")

    def test_sdc_snapshot_is_independent_of_symlink_and_source(self):
        self.check_tcl(r"""
set file [open input.sdc w]
puts $file {create_clock -period 1 [get_ports clk]}
close $file
file link -symbolic alias.sdc input.sdc
genus_snapshot_sdc alias.sdc 1_synth.sdc
file delete -- alias.sdc input.sdc
if {[file type 1_synth.sdc] ne "file"} {error "snapshot is not a file"}
set file [open 1_synth.sdc]
if {[gets $file] ne {create_clock -period 1 [get_ports clk]}} {error "SDC changed"}
close $file
""")

    def test_tool_exit_zero_cannot_publish_old_synthesis(self):
        # Some Genus exits return zero after a Tcl error. Redoing a run
        # must not let the following Innovus stage read older artifacts.
        results = self.work / "results"
        results.mkdir()
        for name in ("1_synth.v", "1_synth.sdc"):
            (results / name).write_text("previous run")
        tool = self.work / "genus"
        tool.write_text("#!/bin/bash\nexit 0\n")
        tool.chmod(0o755)
        result = subprocess.run(
            ["make", "-s", "DESIGN_CONFIG=designs/asap7_nangate45_3D/gcd/config2d.mk",
             f"GENUS_EXE={tool}", f"RESULTS_DIR={results}", "cds-synth"],
            cwd=ROOT, env=self.env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Genus did not publish", result.stderr)
        self.assertTrue((results / "1_synth.incomplete").is_file())
        self.assertEqual((results / "1_synth.sdc").read_text(), "previous run")

    def test_zero_exit_cannot_republish_stale_2d_opt(self):
        results = self.work / "results"
        results.mkdir()
        for ext in ("def", "v"):
            (results / f"2_3_physical_synth.{ext}").write_text("old")
        result = subprocess.run(
            ["make", "-s", "DESIGN_CONFIG=designs/nangate45_3D/gcd/config2d.mk",
             "INNOVUS_EXE=/bin/true", f"RESULTS_DIR={results}", "cds-2d-opt"],
            cwd=ROOT, env=self.env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Incomplete 2D physical synthesis", result.stderr)
        self.assertTrue((results / "2_3_physical_synth.incomplete").is_file())
        self.assertTrue((results / "partition.incomplete").is_file())

    def test_error_after_publish_blocks_next_stage(self):
        results = self.work / "results"
        tool = self.work / "innovus"
        tool.write_text("""#!/bin/bash
echo CDS_2D_OPT_COMPLETE
echo '**ERROR: late error after export'
exit 0
""")
        tool.chmod(0o755)
        command = ["make", "-s", "DESIGN_CONFIG=designs/nangate45_3D/gcd/config2d.mk",
                   f"INNOVUS_EXE={tool}", f"RESULTS_DIR={results}"]
        for stage, error in [("cds-2d-opt", "logged a tool error"),
                             ("cds-tier-partition", "Rerun cds-preplace")]:
            result = subprocess.run([*command, stage], cwd=ROOT, env=self.env,
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(error, result.stderr)
            self.assertTrue((results / "2_3_physical_synth.incomplete").is_file())

    def test_interrupted_route_blocks_evaluation_of_old_outputs(self):
        results = self.work / "results"
        results.mkdir()
        (results / "5_route.incomplete").touch()
        (results / "5_route.def").write_text("old DEF")
        for target in ("cds-final", "cds-restore"):
            result = subprocess.run(
                ["make", "-s", "DESIGN_CONFIG=designs/asap7_3D/gcd/config.mk",
                 f"RESULTS_DIR={results}", "INNOVUS_EXE=/bin/false", target],
                cwd=ROOT, env={**self.env, "USE_FLOW": "cadence"}, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Rerun cds-route", result.stderr)

    def test_clock_branch_requires_a_port_clock_and_exact_receiving_sinks(self):
        self.check_tcl(r"""
source $::env(CADENCE_SCRIPTS_DIR)/cts_stage_common.tcl
set ::env(CTS_LAYER) bottom
foreach bad {{clk} {clk BUF_bottom} {clk BUF_upper clk BUF_upper}} {
  set ::env(CDS_CTS_RECEIVE_ROOTS) $bad
  if {![catch {cts_receive_roots}]} {error "invalid mapping accepted: $bad"}
}
proc cds::clock_source_names {} {return clk}
array set db {
  {-e -p top.nets.name clk} n n.name clk {-e n.terms.isInput} 1
  {-e -p head.libCells.name BUF_upper} buf buf.name BUF_upper buf.isBuffer 1
  {-e n.instTerms} {a b c} a.inst i1 b.inst i2 c.inst i3
  a.isInput 1 b.isInput 1 c.isInput 1 a.cellTerm.isClk 1 b.cellTerm.isClk 1 c.cellTerm.isClk 1
  i1.cell.name DFF_upper i2.cell.name DFF_bottom i3.cell.name DFF_upper
  a.name {{reg[1]/CK}} b.name owner/CK c.name {{reg[0]/CK}}
  i1.pt_x 1 i1.pt_y 3 i3.pt_x 2 i3.pt_y 4
}
proc dbGet {args} {
  if {[info exists ::db($args)]} { return $::db($args) }
  if {[lindex $args 0] eq "-e"} { return {} }
  error "Unexpected dbGet $args"
}
proc ecoAddRepeater {args} {
  if {[lindex $args 1] ne {reg[1]/CK reg[0]/CK}} {error "wrong sink selection"}
  set {::db(-e -p top.nets.name CTS_RECEIVER_NET_0)} branch
  set {::db(-e branch.instTerms)} {c a}
}
set ::env(CDS_CTS_RECEIVE_ROOTS) {clk BUF_upper}
cts_check_receive_clocks [cts_receive_roots]
set {db(-e n.wires)} routed
if {![catch {cts_check_receive_clocks [cts_receive_roots]}]} {error "accepted routed clock"}
unset {db(-e n.wires)}
set db(a.cellTerm.isClk) 0
if {![catch {cts_insert_receive_root clk BUF_upper upper 0}]} {error "accepted data sink"}
set db(a.cellTerm.isClk) 1
cts_insert_receive_root clk BUF_upper upper 0
""")

    def test_failed_stage_image_restores_visibility_and_preserves_previous_file(self):
        self.check_tcl(r"""
source $::env(CADENCE_SCRIPTS_DIR)/stage_images.tcl
set visible [dict create stdCell 1 text 0]
set view fplan
proc getDrawView {} {return $::view}
proc setDrawView {value} {set ::view $value}
proc getLayerPreference {name flag} {return [dict get $::visible $name]}
proc setLayerPreference {name flag value} {dict set ::visible $name $value}
proc fit {} {}
proc dumpToGIF {path} {close [open $path w]; error "No display"}
set old [open previous.png w]
puts -nonewline $old previous
close $old
if {[cds_stage_image previous.png route] ne ""} {error "failed snapshot published"}
if {$view ne "fplan" || $visible ne {stdCell 1 text 0}} {error "GUI state leaked"}
if {[file size previous.png] != 8 || [llength [glob -nocomplain .*gif]]} {error "bad cleanup"}
""")

    def test_missing_timing_data_does_not_report_zero_slack(self):
        self.check_tcl(r"""
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
if {![catch {extract_from_timing_rpt unused.summary}]} {error "missing report accepted"}
close [open incomplete.summary w]
if {[lrange [extract_from_timing_rpt incomplete.summary] 0 1] ne {N/A N/A}} {
  error "missing timing summary reported as zero"
}
""")

    def test_connectivity_includes_special_net_opens_and_rejects_partial_reports(self):
        self.check_tcl(r"""
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
set fh [open test.rpt w]
puts $fh {Begin Summary
    52 Problem(s) (IMPVFC-200): Special Wires: Pieces of the net are not connected together.
    52 total info(s) created.
End Summary}
close $fh
if {[_parse_verifyConnectivity test.rpt] ne {0 0 52 52}} {error "PG opens missed"}
set fh [open test.rpt w]
puts $fh "Begin Summary\n    Found no problems or warnings."
close $fh
if {![catch {_parse_verifyConnectivity test.rpt}]} {error "partial report accepted"}
set fh [open test.rpt a]
puts $fh "End Summary"
close $fh
if {[_parse_verifyConnectivity test.rpt] ne {0 0 0 0}} {error "clean report rejected"}
""")

    def test_metrics_switch_gates_debug_work(self):
        self.check_tcl(r"""
source $::env(CADENCE_SCRIPTS_DIR)/extract_report.tcl
proc extract_cross_tier_nets {path args} {lappend ::seen count}
proc saveNetlist {path} {lappend ::seen snapshot}
foreach {mode expected} {off {} summary count full {count snapshot}} {
  set seen {}
  set ::env(PIN3D_METRIC_REPORT_MODE) $mode
  cds_stage_metrics diag.nets -clock_only 1
  cds_debug_netlist diag.v
  if {$seen ne $expected} {error "$mode produced $seen"}
}
""")

    def test_interrupted_preplace_blocks_partition_and_mapping(self):
        for target, config, reason in [
            ("cds-preplace", "config2d.mk", "Incomplete pre-placement"),
            ("cds-tier-partition", "config2d.mk", "Rerun cds-preplace"),
            ("cds-pre", "config.mk", "Rerun cds-preplace"),
        ]:
            with self.subTest(target=target):
                result = subprocess.run(
                    ["make", "-s", f"DESIGN_CONFIG=designs/asap7_nangate45_3D/gcd/{config}",
                     "INNOVUS_EXE=/bin/true", "OPENROAD_EXE=/bin/false",
                     f"RESULTS_DIR={self.work}/results", target],
                    cwd=ROOT, env=self.env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(reason, result.stderr)
        self.assertTrue((self.work / "results/partition.incomplete").is_file())


if __name__ == "__main__":
    unittest.main()
