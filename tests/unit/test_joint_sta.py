"""Tcl handoff checks for the full-stack F3DGR timing process."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "scripts_3droute" / "joint_sta.tcl"


@unittest.skipUnless(shutil.which("tclsh"), "Tcl is required")
class JointStaTest(unittest.TestCase):
    def probe(self, configure="", *, repair=False):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            script = work / SCRIPT.name
            shutil.copyfile(SCRIPT, script)
            (work / "joint_repair.tcl").write_text(r"""
proc pin3d_joint_repair {dir} {
  if {$dir ne "new checkpoint"} {error "wrong repair directory"}
  lappend ::sequence repair
}
""")
            (work / "load.tcl").write_text(r"""
proc load_design {def sdc msg} {
  if {$def ne "cts.def" || $sdc ne "cts.sdc" || [llength $::env(LEF_FILES)] != 2} {
    error "wrong CTS inputs"
  }
  lappend ::sequence load
}
""")
            probe = work / "probe.tcl"
            probe.write_text(r"""
proc all_clocks {} {return {core jtag}}
proc set_propagated_clock {clocks} {
  if {$clocks ne {core jtag}} {error "clocks changed"}
  lappend ::sequence propagate
}
proc estimate_parasitics {flag} {lappend ::sequence $flag}
proc pin3d_joint_route {input output flute threads} {
  if {[list $input $output $flute $threads] ne {{path in} out lut 3}} {error "wrong GR inputs"}
  if {[info exists ::env(PIN3D_JOINT_REPAIR_DIR)] && $::env(MYGR_STA_EAGER_REDUCE) ne "1"} {
    error "missing early RC reduction"
  }
  lappend ::sequence route
  set ::slack 2e-12
}
set slack -3e-12
namespace eval sta {
  proc worst_slack_vertex {mode} {return v}
  proc endpoint_count {} {return 1}
  proc worst_slack_cmd {mode} {return $::slack}
  proc total_negative_slack_cmd {mode} {return [expr {min(0,$::slack)}]}
  proc endpoint_violation_count {mode} {return [expr {$::slack < 0}]}
}
""" + configure + """
source [lindex $argv 0]
puts $sequence
""")
            env = dict(os.environ, OPENROAD_SCRIPTS_DIR=tmp, PLATFORM_DIR=tmp, SET_RC_TCL="rc",
                       PIN3D_JOINT_DEF="cts.def", PIN3D_JOINT_SDC="cts.sdc",
                       PIN3D_JOINT_LEFS="{tech file} macro", PIN3D_JOINT_THREADS="3",
                       PIN3D_JOINT_INPUT="path in", PIN3D_JOINT_OUTPUT="out", PIN3D_JOINT_FLUTE="lut")
            env.pop("PIN3D_JOINT_REPAIR_DIR", None)
            if repair:
                env.update(PIN3D_JOINT_REPAIR_DIR="new checkpoint", MYGR_STA_EAGER_REDUCE="0")
            return subprocess.run(["tclsh", str(probe), str(script)], env=env,
                                  capture_output=True, text=True)

    def test_full_stack_without_overwriting_post_gr_rc(self):
        run = self.probe()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("stage=placement check=setup worst_ps=-3.000000 wns_ps=-3.000000", run.stdout)
        self.assertIn("stage=joint_exit check=setup worst_ps=2.000000 wns_ps=0.000000", run.stdout)
        self.assertIn("load propagate -placement route", run.stdout.splitlines())

    def test_optional_repair_requires_gr_first(self):
        run = self.probe(repair=True)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("load propagate -placement route repair", run.stdout.splitlines())

    def run_repair(self, body, **settings):
        """Use TaiWei's real option parsing and masks, with a tiny fake OpenDB."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "input.sdc").write_text("# unchanged\n")
            harness = root / "joint.tcl"
            harness.write_text(r"""
namespace eval ord {proc get_db_block {} {return block}}
namespace eval grt {proc have_routes {} {return 0}}
namespace eval est {proc have_estimated_parasitics {} {return 1}}
proc design_is_routed {} {return 0}
source [file join $::env(OPENROAD_SCRIPTS_DIR) load.tcl]
source [lindex $argv 0]
# macOS ships Tcl 8.5. Only emulate the two 8.6 constructs used by
# the command logger and the manifest's try/finally close.
if {![llength [info commands lmap]]} {
  proc log_cmd {cmd args} {puts [list $cmd {*}$args]; uplevel 1 [list $cmd {*}$args]}
}
if {![llength [info commands try]]} {
  proc try {body keyword cleanup} {
    if {$keyword ne "finally"} {error $keyword}
    set code [catch {uplevel 1 $body} result options]
    uplevel 1 $cleanup
    return -options $options $result
  }
}
""" + body)
            env = dict(PATH=os.environ["PATH"], REPORTS_DIR=tmp, PIN3D_JOINT_SDC="input.sdc",
                       OPENROAD_SCRIPTS_DIR=str(SCRIPT.parents[1] / "scripts_openroad"),
                       **settings)
            result = subprocess.run(["tclsh", str(harness), str(SCRIPT.with_name("joint_repair.tcl"))],
                                    cwd=tmp, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            return result.stdout

    def test_repair_guards_user_locks_and_incomplete_sta(self):
        self.run_repair(r"""
proc block {op name} {return object}
proc object {op} {return 0}
proc pin3d_apply_route_masks {args} {}
foreach {kind label} {nets net instances instance} {
  set locks [dict create nets {} instances {}]
  dict set locks $kind keep 1
  if {![catch {pin3d_joint_masks upper_only upper $locks} msg] ||
      ![string match "*protected $label keep*" $msg]} {error "lost user lock: $msg"}
}
proc est::have_estimated_parasitics {} {return 0}
if {![catch {pin3d_joint_repair .} msg] || ![string match {*injected RC*} $msg]} {
  error "repair without STA allowed"
}
""")

    REPAIR_SETUP = r"""
array set locked {upper 0 bottom 0 local 0 mixed 0 keep 1}
proc block {op args} {
  switch -- $op {
    getInsts {return {upper bottom}}
    getNets {return {local mixed keep}}
    findNet {return [lindex $args 0]}
    default {error $op}
  }
}
proc obj {id op args} {
  switch -- $op {
    getName - getMaster {return $id}
    getITerms - getBTerms {return {}}
    getPlacementStatus {return PLACED}
    getSigType {return SIGNAL}
    isDoNotTouch {return $::locked($id)}
    setDoNotTouch {set ::locked($id) [lindex $args 0]}
    default {error "$id/$op"}
  }
}
foreach id [array names locked] {interp alias {} $id {} obj $id}
proc _net_optimization_class {net} {expr {$net eq "local" ? "upper_only" : "mixed"}}
proc _or_inst_tier {inst} {return $inst}
proc pin3d_with_tier_view {tier body} {uplevel 1 $body}
proc apply_tier_policy {tier args} {set ::active $tier}
proc set_dont_use {cells} {set ::dnu $cells}
proc inspect {args} {
  global locked active dnu
  if {$dnu ne "blacklist" || $locked(mixed) || !$locked(keep) || $locked($active)
      || !$locked([expr {$active eq "upper" ? "bottom" : "upper"}])
      || $locked(local) != ($active eq "bottom" && [pin3d_allow_net_flow_enabled])} {
    error "bad policy on $active: [array get locked]"
  }
}
proc repair_design {args} {inspect}
proc repair_timing {args} {inspect}
proc pin3d_detailed_placement_for_tier {tier limits} {puts "LEGAL $tier"}
proc pin3d_joint_sta_report {stage} {puts "STA $stage"}
# Run the body in the caller's scope like the C++ command. Distinct return
# counts, including zero, expose stale results and missing refreshes.
set refreshed -1
proc pin3d_with_repair_rc {body} {
  puts "RC begin $::active"
  uplevel 1 $body
  incr ::refreshed
  if {[info exists ::fail_refresh] && $::refreshed == $::fail_refresh} {
    error "RC refresh failed"
  }
  puts "RC end $::active"
  return $::refreshed
}
foreach name {set_placement_padding check_placement
              pin3d_clear_macro_halos pin3d_connect_existing_stdcell_pg
              write_verilog write_def} {proc $name {args} {}}
"""
    REPAIR_FLOW = REPAIR_SETUP + r"""
pin3d_joint_repair eco
foreach id [array names locked] {
  if {$locked($id) != ($id eq "keep")} {error "wrong final lock on $id"}
}
"""

    def test_repair_uses_native_options_and_tier_masks(self):
        for settings, args in [({}, "-repair_tns 100"),
                               (dict(PIN3D_ALLOW_NET_FLOW="off", SKIP_GATE_CLONING="1",
                                     HOLD_SLACK_MARGIN="0.005"),
                                "-hold_margin 0.005 -repair_tns 100 -skip_gate_cloning")]:
            with self.subTest(settings=settings):
                log = self.run_repair(self.REPAIR_FLOW, TNS_END_PERCENT="100",
                                      DONT_USE_CELLS="blacklist", **settings)
                steps = [s for s in log.splitlines() if s.startswith(("repair_", "LEGAL "))]
                self.assertEqual(steps, [s for tier in ("upper", "bottom") for s in (
                    "repair_design -verbose", f"LEGAL {tier}", f"repair_timing {args} -setup -verbose",
                    f"repair_timing {args} -hold -verbose", f"LEGAL {tier}")])

    def test_repair_refreshes_rc_after_each_enabled_phase(self):
        for flags, phases in [
            ({}, ("design", "setup", "hold")),
            ({"SKIP_GRT_REPAIR_DESIGN": "1"}, ("setup", "hold")),
            ({"SKIP_GRT_REPAIR_SETUP": "1"}, ("design", "hold")),
            ({"SKIP_GRT_REPAIR_HOLD": "1"}, ("design", "setup")),
            ({"SKIP_GRT_REPAIR_TIMING": "1"}, ("design",)),
        ]:
            with self.subTest(flags=flags):
                log = self.run_repair(self.REPAIR_FLOW, DONT_USE_CELLS="blacklist", **flags)
                self.assertIn("PIN3D_JOINT_REPAIR policy=native initial_rc=f3dgr incremental_rc=placement",
                              log.splitlines())
                expected = []
                count = 0
                for tier in ("upper", "bottom"):
                    for phase in phases:
                        expected.append(f"RC begin {tier}")
                        expected.append("repair_design -verbose" if phase == "design"
                                        else f"repair_timing -{phase} -verbose")
                        if phase in ("design", phases[-1]):
                            expected.append(f"LEGAL {tier}")
                        expected.append(f"RC end {tier}")
                        expected.append(f"PIN3D_JOINT_REPAIR_RC tier={tier} phase={phase} "
                                        f"changed_nets={count} model=placement")
                        count += 1
                    expected.append(f"STA repair_{tier}")
                expected.append("PIN3D_JOINT_REPAIR_COMPLETE dir=eco")
                self.assertEqual([s for s in log.splitlines() if s.startswith(
                    ("RC ", "repair_", "LEGAL ", "PIN3D_JOINT_REPAIR_RC ", "STA ",
                     "PIN3D_JOINT_REPAIR_COMPLETE "))], expected)

    def test_repair_or_rc_error_aborts_before_hold_and_checkpoint(self):
        for inject, message in [
            ('proc repair_timing {args} {error "setup failed"}', "setup failed"),
            ("set fail_refresh 1", "RC refresh failed"),
        ]:
            with self.subTest(inject=inject):
                log = self.run_repair(self.REPAIR_SETUP + inject + r"""
if {![catch {pin3d_joint_repair eco} why]} {error "ignored repair error"}
if {[llength [glob -nocomplain eco/*]]} {error "published partial checkpoint"}
puts "ERROR $why"
""", DONT_USE_CELLS="blacklist")
                self.assertIn(f"ERROR {message}", log.splitlines())
                self.assertIn("repair_timing -setup -verbose", log)
                self.assertEqual(log.count("PIN3D_JOINT_REPAIR_RC "), 1)
                self.assertIn("tier=upper phase=design changed_nets=0", log)
                self.assertNotIn("repair_timing -hold", log)
                self.assertNotIn("STA repair_", log)
                self.assertNotIn("RC begin bottom", log)
                self.assertNotIn("PIN3D_JOINT_REPAIR_COMPLETE", log)

    def test_each_incremental_step_legalizes_and_checks_one_tier(self):
        for tier in ("upper", "bottom"):
            for phase, settings, operations in [
                ("design", {}, ["repair_design -verbose"]),
                ("timing", {}, ["repair_timing -setup -verbose", "repair_timing -hold -verbose"]),
                ("timing", {"SKIP_GRT_REPAIR_HOLD": "1"}, ["repair_timing -setup -verbose"]),
                ("timing", {"SKIP_GRT_REPAIR_SETUP": "1"}, ["repair_timing -hold -verbose"]),
            ]:
                step = f"{tier}_{phase}"
                with self.subTest(step=step, settings=settings):
                    log = self.run_repair(self.REPAIR_FLOW, PIN3D_JOINT_REPAIR_STEP=step,
                                          DONT_USE_CELLS="blacklist", **settings)
                    operations_run = [line for line in log.splitlines()
                                      if line.startswith(("repair_", "LEGAL ", "STA "))]
                    self.assertEqual(operations_run, operations + [f"LEGAL {tier}", f"STA repair_{tier}"])
                    self.assertIn(f"PIN3D_JOINT_REPAIR_STEP step={step}", log)
                    self.assertIn("PIN3D_JOINT_REPAIR_COMPLETE dir=eco", log)

    def test_invalid_or_disabled_incremental_step_never_creates_a_checkpoint(self):
        for step, flags, message in [
            ("", {}, "Invalid PIN3D_JOINT_REPAIR_STEP"),
            ("upper_hold", {}, "Invalid PIN3D_JOINT_REPAIR_STEP"),
            ("upper_design", {"SKIP_GRT_REPAIR_DESIGN": "1"}, "upper_design is disabled"),
            ("bottom_timing", {"SKIP_GRT_REPAIR_TIMING": "1", "SKIP_GRT_REPAIR_SETUP": "0"},
             "bottom_timing is disabled"),
            ("upper_timing", {"SKIP_GRT_REPAIR_SETUP": "1", "SKIP_GRT_REPAIR_HOLD": "1"},
             "upper_timing is disabled"),
            ("bottom_design", {"SKIP_INCREMENTAL_REPAIR": "yes"}, "all repair steps are disabled"),
            ("upper_design", {"PIN3D_INACTIVE_TIER_DONT_TOUCH": "0"}, "inactive-tier instance protection"),
        ]:
            with self.subTest(step=step, flags=flags):
                log = self.run_repair(r"""
if {![catch {pin3d_joint_repair eco} why] || [file exists eco]} {
  error "Invalid repair step created a checkpoint"
}
puts $why
""", PIN3D_JOINT_REPAIR_STEP=step, **flags)
                self.assertIn(message, log)

    def test_manifest_classifies_clones_and_removed_buffers(self):
        out = self.run_repair(r"""
proc ord::get_db {} {return db}
proc db {op name} {return $name}
proc block {op} {return new}
proc _or_inst_tier {inst} {return upper}
proc new {op} {
  switch -- $op {
    getName {return new}
    getMaster {return NAND_upper}
    getITerms {return {A B Z VDD VSS}}
    getPlacementStatus {return PLACED}
  }
}
proc NAND_upper {op} {return NAND_upper}
proc BUF_upper {op} {return {A Z VDD VSS}}
namespace eval sta {
  proc find_liberty_cell {name} {return $name}
  proc LibertyCell_is_buffer {name} {expr {$name eq "BUF_upper"}}
}
proc pin {id op} {
  switch -- $op {
    getName - getMTerm - getNet {return $id}
    getSigType {return [dict get {A SIGNAL B SIGNAL Z SIGNAL VDD POWER VSS GROUND TOP_VDD POWER TOP_VSS GROUND} $id]}
    getIoType {expr {$id eq "Z" ? "OUTPUT" : "INPUT"}}
  }
}
foreach id {A B Z VDD VSS TOP_VDD TOP_VSS} {interp alias {} $id {} pin $id}
proc VDD {op} {if {$op eq "getNet"} {return TOP_VDD}; return [pin VDD $op]}
proc VSS {op} {if {$op eq "getNet"} {return TOP_VSS}; return [pin VSS $op]}
pin3d_joint_verify_cells [dict create old {BUF_upper upper}] cells
set f [open cells]
puts [read $f]
close $f
if {![catch {pin3d_joint_verify_cells [dict create old {NAND_upper upper}] bad} msg]
    || ![string match {*Removal of non-buffer*} $msg]} {error "deleted unrelated gate: $msg"}
""")
        self.assertIn("clone\tnew\tNAND_upper", out)
        self.assertIn("remove\told\tBUF_upper\tA\tZ", out)
        self.assertIn("pg\tnew\tVSS\tTOP_VSS", out)
        self.assertNotIn("driver\t", out)

    def test_no_untimed_fallback(self):
        for statement, message in [
            ("rename pin3d_joint_route {}", "requires an OpenROAD build"),
            ("proc all_clocks {} {return {}}", "No clocks"),
            ("proc sta::worst_slack_vertex {mode} {return NULL}", "No constrained setup"),
            ("proc pin3d_joint_route {args} {error {route failed}}", "route failed"),
        ]:
            with self.subTest(statement=statement):
                run = self.probe(statement)
                self.assertNotEqual(run.returncode, 0)
                self.assertIn(message, run.stderr)
                self.assertNotIn("stage=joint_exit", run.stdout)
