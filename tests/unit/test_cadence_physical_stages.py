#!/usr/bin/env python3
"""Exercise the Cadence restart files and native call order with Tcl stubs."""

import json
import os
import sys
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[2]
CADENCE = REPO / "scripts_cadence"


STUB_COMMANDS = """
foreach name {
  setGenerateViaMode set_power_analysis_mode setAnalysisMode generateVias
  createBasicPathGroups floorPlan generateTracks setMultiCpuUsage clearGlobalNets
  loadFootPrint setBufFootPrint setInvFootPrint
  globalNetConnect init_design defIn place_design place_opt_design refinePlace optDesign
  setPlaceMode setFillerMode setDesignMode setDelayCalMode spefIn setNanoRouteMode set_interactive_constraint_modes set_propagated_clock
  set_clock_propagation routeDesign set_default_switching_activity restoreDesign
  set_ccopt_property setOptMode create_ccopt_clock_tree_spec ccopt_design
} {
  proc $name {args} [format {puts [list STUB %s {*}$args]} $name]
}
proc write_stub {path kind} {
  set fh [open $path w]
  puts $fh $kind
  close $fh
}
proc checkPlace {args} {
  puts "STUB checkPlace"
  return [_get TEST_VIOLATIONS 0]
}
proc fit {} {}
proc getDrawView {} {return place}
proc setDrawView {args} {}
proc getLayerPreference {args} {return 1}
proc setLayerPreference {args} {}
proc highlight {args} {}
proc dehighlight {args} {}
proc image {action args} {
  if {$action eq "create"} {return photo_stub}
}
proc photo_stub {action path args} {
  if {$action ne "write" || $args ne "-format png"} {error "Expected PNG encoder"}
  write_stub $path PNG
}
proc dumpToGIF {path} { write_stub $path image }
proc defOut {args} { puts [list STUB defOut {*}$args]; write_stub [lindex $args end] DEF }
proc saveNetlist {path} { write_stub $path Verilog }
proc saveDesign {path} { write_stub $path ENC; file mkdir $path.dat }
proc dbGet {args} {
  if {$args eq {-e -p top.insts.pStatus unplaced}} { return [_get TEST_UNPLACED] }
  if {$args eq {-e -u top.fPlan.rows.site.name}} { return [_get TEST_ROW_SITE] }
  if {$args eq {-e top.insts.pgInstTerms {.net == 0x0}}} { puts "STUB scan_missing_pg" }
  return {}
}
proc all_clocks {} { return clk }
proc all_constraint_modes {args} { return CON }
source [lindex $argv 0]
"""


class CadenceStages(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        self.results = self.root / "results"
        self.results.mkdir()
        self.env = {
            **os.environ,
            "CADENCE_SCRIPTS_DIR": str(self.scripts),
            "REAL_SCRIPTS": str(CADENCE),
            "RESULTS_DIR": str(self.results),
            "OBJECTS_DIR": str(self.root),
            "REPORTS_DIR": str(self.root),
            "LOG_DIR": str(self.root),
            "SKIP_STAGE_IMAGES": "1",
            "PROCESS": "45",
        }
        for name in tuple(self.env):
            if name.startswith(("CDS_", "SKIP_CDS_", "PIN3D_")) or name in {
                "TIER_ALLOW_NET", "ALLOW_NET", "CTS_LAYER",
                "VISUALIZE_FINAL",
            }:
                del self.env[name]

        for name in ("physical_stage", "stage_images", "route_options", "cts_stage_common", "utils", "final_rc",
                     "place_macro_util", "tier_classification"):
            shutil.copyfile(CADENCE / f"{name}.tcl", self.scripts / f"{name}.tcl")

        stubs = {
            "lib_setup": """
source $::env(CADENCE_SCRIPTS_DIR)/utils.tcl
set lefs fixture.lef
proc _common_setup {} {}
""",
            "design_setup": "set DESIGN demo",
            "mmmc_setup": "set cds_rc_mode lef",
            "tie_cells": """
namespace eval pc {}
proc pc::repair_tie_cells {name} { puts "STUB repair_ties $name" }
""",
            "place_common": """
source $::env(REAL_SCRIPTS)/place_common.tcl
proc pc::freeze_inactive_tier {tier} { return $tier }
proc pc::restore_inactive_tier {tier locks} { puts "STUB restored $tier" }
""",
            "tier_cell_policy": """
source $::env(REAL_SCRIPTS)/tier_cell_policy.tcl
proc pmu::set_all_tier_macros_fixed {} {}
proc pmu::set_tier_macro_status {args} {}
proc apply_tier_policy {tier args} {
  set ::env(PLACE_SITE) site_$tier
  puts [list STUB policy $tier {*}$args]
}
proc rebuild_rows_for_site {args} {puts [list STUB rows {*}$args]}
proc pmu::reset_tier_halos {tier} {puts "STUB halos $tier"}
proc set_tier_placement_status {args} { puts [list STUB status {*}$args] }
""",
            "tier_metrics": """
proc extract_cross_tier_nets {args} {}
proc cds_stage_metrics {args} {}
proc _report_clock_names {} { return clk }
""",
            "extract_report": """
proc extract_report {args} {
  puts [list STUB extract_report {*}$args]
  foreach flag {-write_csv -write_summary} {
    set i [lsearch -exact $args $flag]
    if {$i < 0} {error "Missing report argument $flag"}
    write_stub [lindex $args [expr {$i+1}]] $flag
  }
}
""",
        }
        for name, body in stubs.items():
            (self.scripts / f"{name}.tcl").write_text(body)
        self.runner = self.root / "runner.tcl"
        self.runner.write_text(STUB_COMMANDS)

    def seed(self, stem, extensions=("def", "v", "sdc")):
        for ext in extensions:
            (self.results / f"{stem}.{ext}").write_text(f"fixture {ext}\n")

    def stage(self, name, **overrides):
        script = f"innovus_{name}.tcl" if name.startswith("2d_") else f"innovus_3d_{name}.tcl"
        result = subprocess.run(
            ["tclsh", str(self.runner), str(CADENCE / script)],
            cwd=self.root,
            env={**self.env, **overrides},
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = [line for line in result.stdout.splitlines() if line.startswith("STUB ")]
        policies = [i for i, call in enumerate(calls) if call.startswith("STUB policy ")]
        rebuilt = 0
        for i in policies:
            tier = calls[i].split()[2]
            if name == "postroute" and overrides.get("TEST_ROW_SITE") == f"site_{tier}":
                self.assertEqual(calls[i+1], f"STUB halos {tier}")
            else:
                rebuilt += 1
                self.assertEqual(calls[i+1:i+3], [f"STUB rows site_{tier} {tier}", f"STUB halos {tier}"])
        self.assertEqual(sum(c.startswith("STUB rows ") for c in calls), rebuilt)
        return calls

    def test_macro_handoff_snaps_only_movable_placement_seeds(self):
        script = self.root / "macro_grid.tcl"
        script.write_text(r"""
source $::env(CADENCE_SCRIPTS_DIR)/place_macro_util.tcl
set grid 10
set writes {}
array set pt {a.pt {122 168} b.pt {-15 25} c.pt {10 30} fixed.pt {5 15}}
proc dbGet {args} {
  if {$args eq {-d head.mfgGrid}} {return $::grid}
  if {$args eq {-e -p top.insts.pStatus placed}} {return {a b c}}
  if {[lindex $args 0] eq "-d"} {return [list $::pt([lindex $args 1])]}
  if {$args eq "a.name"} {return a}
  error "unexpected query $args"
}
proc dbSet {units key point} {
  if {$units ne "-d"} {error "expected DBU"}
  lappend ::writes $key
  set ::pt($key) $point
}
pmu::snap_placed_to_mfg_grid
pmu::snap_placed_to_mfg_grid
if {$writes ne {a.pt b.pt} || $pt(a.pt) ne {120 170} || $pt(b.pt) ne {-20 30}
    || $pt(fixed.pt) ne {5 15}} {error "bad grid adjustment: $writes"}
set grid 1
set pt(a.pt) {11 13}
pmu::snap_placed_to_mfg_grid
if {$writes ne {a.pt b.pt}} {error "grid=1 must be a no-op"}
set grid 0
if {![catch pmu::snap_placed_to_mfg_grid]} {error "invalid grid accepted"}
set grid 10
proc dbSet {args} {}
if {![catch pmu::snap_placed_to_mfg_grid msg] || ![string match {Failed to align*} $msg]} {
  error "silent write failure: $msg"
}
""")
        result = subprocess.run(["tclsh", str(script)], env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_rdl_tracks_follow_lef_offsets_across_die(self):
        script = """
source scripts_cadence/floorplan_utils.tcl
namespace eval cds {}
proc cds::log_cmd {args} {puts $args}
proc dbGet {args} {
  switch -- $args {
    {-e -p head.layers.name HBM_T} {return ptr}
    head.dbUnits {return 1000}
    {-d top.fPlan.box} {return {{0 0 6701 5015}}}
    {-d ptr.offsetX} - {-d ptr.offsetY} {return 16}
    {-d ptr.pitchX} - {-d ptr.pitchY} {return 1000}
    default {error "unexpected dbGet $args"}
  }
}
tier::create_rdl_tracks HBM_T
"""
        result = subprocess.run(["tclsh"], cwd=REPO, input=script, capture_output=True, text=True)
        self.assertEqual(result.stderr, "")
        self.assertEqual(result.stdout.splitlines(), [
            "deleteTrack -layer HBM_T",
            "createTrack -dir X -layer HBM_T -num 7 -start 0.016 -step 1.0",
            "createTrack -dir Y -layer HBM_T -num 5 -start 0.016 -step 1.0",
        ])

    def test_bond_redistribution_layers_match_in_both_tools(self):
        script = """
source scripts_cadence/tier_classification.tcl
source scripts_openroad/placement_tier_metrics_policy.tcl
foreach layer {HBM_B HBM_T hb_layer V_HB_B V_HB_T M6_m M7} {
  puts [list [tier_layer_to_tier $layer] [_or_layer_to_tier $layer]]
}
"""
        result = subprocess.run(["tclsh"], cwd=REPO, input=script, capture_output=True, text=True)
        self.assertEqual(result.stderr, "")
        expected = ("bottom", "upper", "unknown", "unknown", "unknown", "upper", "bottom")
        self.assertEqual(result.stdout.splitlines(), [f"{tier} {tier}" for tier in expected])

    def test_3dsyn_keeps_the_coarse_netlist_and_pin_helper(self):
        self.seed("base", ("v",))
        self.seed("1_synth", ("sdc",))
        (self.scripts / "place_pin.tcl").write_text('puts "STUB backend_pins"')
        adapter = REPO / "scripts_3dsyn/handoff/cds/01_backend_preplace.tcl"
        result = subprocess.run(
            ["tclsh", str(self.runner), str(adapter)], cwd=self.root, text=True,
            env={**self.env, "SYN3D_HANDOFF_DIR": str(self.root), "SYN3D_BACKEND_PREPLACE_OPT": "0"},
            capture_output=True,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("STUB backend_pins", result.stdout)
        self.assertIn("STUB place_design -noPrePlaceOpt", result.stdout)
        record = (self.root / "backend_preplace.tcl").read_text()
        for path in ("base.v", "1_synth.sdc", "2_2_floorplan_io.backend.def",
                     "2_2_floorplan_io.backend.v", "2_2_floorplan_io.backend.enc"):
            self.assertIn(path, record)

    def test_tier_pg_only_connects_missing_supply_pins(self):
        script = self.root / "check_pg.tcl"
        script.write_text(r"""
source $::env(CADENCE_SCRIPTS_DIR)/physical_stage.tcl
set ::env(UPPER_POWER_NET) CUSTOM_TOP
set ::env(BOTTOM_GROUND_NET) CUSTOM_GND
set keys {A B C D E F}
array set cell {A BUF_upper B BUF_bottom C BUF_upper D SRAM E BUF_bottom F BUF_upper}
array set pin {A VDD B VSS C VSS D VDD E BIAS F VDD}
array set net {A 0x0 B 0x0 C 0x0 D 0x0 E 0x0 F PRIVATE_RAIL}
proc dbGet {args} {
  global keys cell pin net
  if {$args eq {-e -p top.insts.pStatus unplaced}} { return [_get TEST_UNPLACED] }
  if {$args eq {-e -u top.fPlan.rows.site.name}} { return [_get TEST_ROW_SITE] }
  if {$args eq {-e top.insts.pgInstTerms {.net == 0x0}}} {
    return [lmap key $keys { if {$net($key) ne "0x0"} continue; set key }]
  }
  if {![regexp {^([A-F])\.(.+)$} $args -> k attr]} { error "Unexpected dbGet $args" }
  switch -- $attr {
    inst.name {if {$k eq "B"} {return [list {ctrl_state_out_reg[0]}]}; return $k}
    inst.cell.name {return $cell($k)}
    name {return $pin($k)}
    net.name {return $net($k)}
    default {error "Unexpected attribute $attr"}
  }
}
set writes {}
proc globalNetConnect {rail args} {
  set inst [lindex $args [expr {[lsearch -exact $args -singleInstance]+1}]]
  if {$inst eq {ctrl_state_out_reg[0]}} { set inst B }
  lappend ::writes $inst
  if {$::net($inst) ne "0x0"} {error "existing rail was overwritten"}
  if {$::apply} {set ::net($inst) $rail}
}
set apply 1
cds::connect_missing_supplies
cds::connect_missing_supplies
if {$writes ne {A B C} || $net(A) ne "CUSTOM_TOP" || $net(B) ne "CUSTOM_GND"
    || $net(C) ne "TOP_VSS" || $net(F) ne "PRIVATE_RAIL"} {error "wrong rail mapping"}
set apply 0
set net(A) 0x0
if {![catch {cds::connect_missing_supplies} why] || ![string match "Failed to connect*" $why]} {
  error "unconnected terminal was silently published"
}
""")
        result = subprocess.run(["tclsh", str(script)], env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_fixed_via_route_keeps_single_native_pass(self):
        self.seed("4_cts")
        calls = self.stage("route", CDS_ROUTE_USE_AUTO_VIA="0")
        self.assertIn("STUB setNanoRouteMode -routeUseAutoVia false", calls)
        self.assertEqual(calls.count("STUB routeDesign -noPlacementCheck"), 1)

    def test_innovus_drc_metrics_keep_legacy_scope(self):
        summary = self.root / "final_summary.txt"
        output = self.root / "innovus_eval.json"
        for count in (None, 0, 17):
            summary.write_text("DRC Violations 0\n" + ("" if count is None else f"DRC All Nets {count}\n"))
            subprocess.run([sys.executable, str(REPO / "util/extract_eval_metrics.py"),
                            "--innovus-summary", str(summary), "--innovus-output", str(output)],
                           check=True, capture_output=True)
            payload = json.loads(output.read_text())
            self.assertEqual(payload["finish__route__drc_errors"]["value"], 0)
            key = "finish__route__drc_errors_all_nets"
            if count is None:
                self.assertNotIn(key, payload)
            else:
                self.assertEqual(payload[key]["value"], count)

    def test_postroute_text_import_propagates_clocks_before_reporting(self):
        self.seed("5_route")
        for stage in ("final", "restore"):
            calls = self.stage(stage)
            report = next(c for c in calls if c.startswith("STUB extract_report "))
            self.assertIn(f"-write_summary {self.root / 'innovus_final_summary.txt'}", report)
            self.assertLess(calls.index("STUB set_propagated_clock clk"), calls.index(report))
            self.assertLess(calls.index("STUB set_clock_propagation propagated"), calls.index(report))

        (self.root / "demo_postRoute.enc.dat").mkdir()
        self.assertNotIn("STUB set_propagated_clock clk", self.stage("restore"))

    def test_final_spef_is_explicit_and_restore_keeps_native_rc(self):
        self.seed("5_route")
        spef = self.results / "custom corner.spef"
        opts = dict(CDS_FINAL_RC_MODE="spef", CDS_FINAL_SPEF=str(spef), CDS_SI_AWARE="0")
        with self.assertRaisesRegex(AssertionError, "Final SPEF is missing"):
            self.stage("final", **opts)
        spef.write_text("fixture")
        os.utime(spef, (1, 1))
        with self.assertRaisesRegex(AssertionError, "predates routed input"):
            self.stage("final", **opts)
        os.utime(spef, None)
        calls = self.stage("final", **opts)
        loads = [c for c in calls if c.startswith("STUB spefIn")]
        self.assertEqual(loads, [f"STUB spefIn -rc_corner {c} {{{spef}}}" for c in ("Cmax", "Cmin")])
        self.assertIn("STUB setDelayCalMode -siAware false", calls)
        metadata = self.root / "extraction_config.txt"
        self.assertIn(f"spef={spef}", metadata.read_text())
        (self.root / "demo_postRoute.enc.dat").mkdir()
        spef.unlink()
        calls = self.stage("restore", **opts)
        self.assertFalse(any(c.startswith("STUB spefIn") for c in calls))
        self.assertIn("final_rc_mode=native", metadata.read_text())
        self.assertNotIn("spef=", metadata.read_text())

    def test_2d_mesh_reaches_the_original_rail_and_bridges_macro_layers(self):
        recipe = self.root / "recipe.tcl"
        recipe.write_text("""
set minCh 0
set layers {M1 M2 M3 M5 M6}
set width {0 0.02 0.2 0.3 0.4}
set pitch {0 0 4 6 8}
set spacing {0 0 0.2 0.3 0.4}
set soffset {0 0 1 1 1}
set ldir {0 0 1 1 0}
set isFP {1 1 0 0 0}
set isBM {1 1 1 0 0}
set isMacro {0 0 0 1 0}
set isAM {0 0 0 1 1}
set addch {0 0 0 0 0}
""")
        runner = self.root / "pdn_test.tcl"
        runner.write_text("""
source $::env(REAL_SCRIPTS)/utils.tcl
source $::env(REAL_SCRIPTS)/pdn_util.tcl
foreach command {dbGet finishFloorplan cutRow editDelete setViaGenMode sroute
                 setAddStripeMode deselectAll editSelect editDuplicate editResize editPowerVia addStripe} {
  proc $command {args} {}
}
cds::build_2d_pdn [lindex $argv 0]
""")
        result = subprocess.run(["tclsh", str(runner), str(recipe)], env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("-stacked_via_bottom_layer M1 -stacked_via_top_layer M3", result.stdout)
        self.assertIn("-stacked_via_bottom_layer M3 -stacked_via_top_layer M6", result.stdout)
        self.assertIn("editPowerVia -add_vias 1 -bottom_layer M3 -top_layer M6", result.stdout)

    def test_standalone_2d_reference_keeps_both_placement_passes(self):
        self.seed("2_2_floorplan_io", ("def", "v"))
        self.seed("1_synth", ("sdc",))
        (self.root / "util").mkdir()
        (self.root / "util/pdn_config.tcl").touch()
        (self.scripts / "pdn_util.tcl").write_text("proc cds::build_2d_pdn {recipe} {}")
        calls = self.stage("2d_flow", PLATFORM_DIR=str(self.root), DETAILED_ROUTE_END_ITERATION="9")
        actions = [c for c in calls if c.startswith(("STUB place_opt_design", "STUB repair_ties",
                                                     "STUB checkPlace", "STUB ccopt_design",
                                                     "STUB routeDesign", "STUB optDesign"))]
        expected = []
        for name in ("prects", "legalize"):
            expected.extend([f"STUB place_opt_design -out_dir {self.root} -prefix {name}",
                             f"STUB repair_ties {name}", "STUB checkPlace"])
        self.assertEqual(actions, expected + ["STUB ccopt_design", "STUB routeDesign", "STUB optDesign -postRoute"])
        self.assertIn("STUB setNanoRouteMode -drouteEndIteration 9", calls)
        self.assertEqual((self.results / "5_route.sdc").read_bytes(),
                         (self.results / "1_synth.sdc").read_bytes())

        self.runner.write_text(STUB_COMMANDS.replace("ccopt_design", "ccopt_design clock_opt_design"))
        optimized = self.stage("2d_flow", PLATFORM_DIR=str(self.root))
        self.assertIn("STUB clock_opt_design", optimized)
        self.assertNotIn("STUB ccopt_design", optimized)
        skipped = self.stage("2d_flow", PLATFORM_DIR=str(self.root), SKIP_CDS_2D_OPT_REPAIR="1",
                             SKIP_CDS_CTS_OWNER_REPAIR="1", SKIP_CDS_POSTROUTE_REPAIR="1")
        self.assertEqual(skipped.count("STUB place_design -noPrePlaceOpt"), 2)
        self.assertIn("STUB ccopt_design -cts", skipped)
        self.assertIn("STUB routeDesign", skipped)
        self.assertFalse(any("repair_ties" in call or "optDesign" in call for call in skipped))

    def test_2d_physical_synthesis_defers_ties_to_3d_placement(self):
        self.seed("2_2_floorplan_io", ("def", "v"))
        self.seed("1_synth", ("sdc",))
        options = dict(CDS_2D_OPT_ARGS="-optOnly", CDS_2D_OPT_PLACE_ARGS="-placeOnly",
                       MIN_ROUTING_LAYER="M2", MAX_ROUTING_LAYER="M9")
        calls = self.stage("2d_opt", **options)
        self.assertIn("STUB setDesignMode -topRoutingLayer M9", calls)
        self.assertIn("STUB setDesignMode -bottomRoutingLayer M2", calls)
        self.assertIn("STUB setPlaceMode -place_detail_legalization_inst_gap 1", calls)
        self.assertIn("STUB setFillerMode -fitGap true", calls)
        opt = f"STUB place_opt_design -out_dir {self.root} -prefix physical_synth -optOnly"
        self.assertFalse(any(c.startswith("STUB repair_ties") for c in calls))
        self.assertLess(calls.index(opt), calls.index("STUB checkPlace"))
        calls = self.stage("2d_opt", SKIP_CDS_2D_OPT_REPAIR="1", **options)
        self.assertIn("STUB place_design -placeOnly -noPrePlaceOpt", calls)
        self.assertFalse(any(c.startswith(("STUB repair_ties", "STUB place_opt_design")) for c in calls))
        self.assertIn("STUB checkPlace", calls)

    def test_placement_restores_only_temporary_restrictions(self):
        # Exercise the actual view and lock helpers across the first tier boundary.
        script = """
source $::env(CADENCE_SCRIPTS_DIR)/utils.tcl
source $::env(CADENCE_SCRIPTS_DIR)/place_common.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_cell_policy.tcl
set ::env(UPPER_SITE) site
set ::env(UPPER_TIEHI_CELL_AND_PORT) HI
set ::env(UPPER_TIELO_CELL_AND_PORT) LO
set ::env(DNU_FOR_UPPER) {free banned}
set ::env(PIN3D_INACTIVE_TIER_DONT_TOUCH) 1
proc dbGet {args} {
  set key [lindex $args end]
  if {$key eq "*_bottom"} {
    if {[lindex $args 2] eq "head.libCells.name"} {return master}
    return {a b c}
  }
  if {$key eq "top.nets"} {return {user temp active}}
  return $::db($key)
}
proc dbSet {field value} {
  lassign [split $field .] objects attr
  foreach obj $objects {set ::db($obj.$attr) $value}
}
array set db {
  a.pStatus unplaced b.pStatus placed c.pStatus fixed
  a.dontTouch none b.dontTouch true c.dontTouch none master.subClass core
  user.isPwrOrGnd 0 temp.isPwrOrGnd 0 active.isPwrOrGnd 0
  user.name user temp.name temp active.name active
  user.dontTouch true temp.dontTouch false active.dontTouch false
  free.dont_use false banned.dont_use true
}
proc get_lib_cells {x} {return $x}
proc get_object_name {x} {return $x}
proc get_property {x prop} {return $::db($x.$prop)}
proc foreach_in_collection {var objs body} {uplevel 1 [list foreach $var $objs $body]}
proc set_dont_use {cells flag} {foreach cell $cells {set ::db($cell.dont_use) $flag}}
proc _net_optimization_class {net} {expr {$net eq "active" ? "upper_only" : "bottom_only"}}
proc get_nets {n} {return $n}
proc set_dont_touch {n flag} {set ::db($n.dontTouch) $flag}
proc rebuild_rows_for_site {args} {}
proc pmu::reset_tier_halos {args} {}
set original [array get db]
set rc [catch {
  pc::with_placement_tier upper -fixlib 1 -notouch 1 -allow_net upper_only {
    if {$db(a.pStatus) ne "fixed" || $db(master.subClass) ne "cover" ||
        !$db(free.dont_use) || !$db(temp.dontTouch) || $db(active.dontTouch)} {error "missing mask"}
    error "injected failure"
  }
} message]
if {!$rc || $message ne "injected failure"} {error "wrong exit: $message"}
foreach {key value} $original {if {$db($key) ne $value} {error "leaked $key"}}
# A vanished object must never be dereferenced or matched by name.
set db(temp.dontTouch) true
set db(temp.name) renamed
proc get_nets {n} { error "unexpected net lookup: $n" }
_release_tier_net_locks {temp gone}
if {$db(temp.dontTouch) || !$db(user.dontTouch)} {error "bad cleanup after ECO"}
set db(temp.dontTouch) true
proc dbSet {field value} {}
if {![catch {_release_tier_net_locks {temp}}]} {error "silent unlock failure"}
"""
        probe = self.root / "restore.tcl"
        probe.write_text(script)
        result = subprocess.run(["tclsh", str(probe)], capture_output=True, text=True,
                                env={**self.env, "CADENCE_SCRIPTS_DIR": str(CADENCE)})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_placement_restarts_and_repair_switches(self):
        self.seed("2_floorplan")
        calls = self.stage("initial_place", CDS_INITIAL_PLACE_ARGS="-placeOnly")
        self.assertEqual(calls.count("STUB place_design -placeOnly"), 3)
        self.assertEqual([c.split()[2] for c in calls if c.startswith("STUB restored ")],
                         ["bottom", "upper", "bottom"])
        self.assertEqual(sum(c.startswith("STUB defIn ") for c in calls), 1)
        self.assertEqual(sum(c.startswith("STUB defOut ") for c in calls), 1)
        self.assertEqual(sum(c.startswith("STUB repair_ties ") for c in calls), 3)
        self.assertEqual(sorted(f.stem for f in self.results.glob("*.def")), ["2_floorplan", "3_place_init"])

        calls = self.stage("global_place", OUTER_ITERATIONS="2", CDS_GLOBAL_PLACE_ARGS="-timing")
        self.assertEqual([c.split()[2] for c in calls if c.startswith("STUB restored ")],
                         ["upper", "bottom"] * 2)
        self.assertEqual([c for c in calls if c.startswith("STUB defIn ")],
                         [f"STUB defIn {self.results / '3_place_init.def'}"])
        self.assertEqual(sum(c.startswith("STUB defOut ") for c in calls), 1)
        self.assertEqual(sum(c.startswith("STUB place_opt_design ") and c.endswith(" -timing")
                             for c in calls), 4)
        reset = "STUB setPlaceMode -place_opt_run_global_place full"
        self.assertEqual([calls[i-1] for i, c in enumerate(calls)
                          if c.startswith("STUB place_opt_design ")], [reset] * 4)
        self.assertEqual(calls.count("STUB checkPlace"), 4)
        place = next(call for call in calls if call.startswith("STUB place_opt_design"))
        self.assertLess(calls.index(place), calls.index("STUB scan_missing_pg"))
        self.assertLess(calls.index("STUB scan_missing_pg"), calls.index("STUB checkPlace"))
        self.assertTrue((self.results / "3_legalize.def").is_file())
        self.assertFalse((self.results / "3_global_place.def").exists())
        self.assertFalse(any(c.startswith("STUB refinePlace") for c in calls))

        calls = self.stage("initial_place", SKIP_CDS_INITIAL_PLACE_REPAIR="1")
        self.assertEqual(calls.count("STUB place_design -noPrePlaceOpt"), 3)
        self.assertFalse(any(c.startswith("STUB repair_ties") for c in calls))
        calls = self.stage("global_place", OUTER_ITERATIONS="1", SKIP_CDS_GLOBAL_PLACE_REPAIR="1")
        self.assertEqual(calls.count("STUB place_design -incremental -noPrePlaceOpt"), 2)
        self.assertNotIn(reset, calls)
        self.assertFalse(any(c.startswith("STUB repair_ties") for c in calls))
        calls = self.stage("global_place", CDS_GLOBAL_PLACE_ARGS="-incremental")
        self.assertNotIn(reset, calls)

        self.seed("3_place_init")
        (self.results / "3_legalize.odb").write_text("old native result")
        calls = self.stage("global_place", OUTER_ITERATIONS="0")
        self.assertEqual(calls.count("STUB checkPlace"), 2)
        self.assertFalse(any(c.startswith(("STUB defOut", "STUB place_")) for c in calls))
        self.assertTrue((self.results / "3_legalize.odb.stale").exists())
        for ext in ("def", "v", "sdc"):
            self.assertEqual((self.results / f"3_legalize.{ext}").read_bytes(),
                             (self.results / f"3_place_init.{ext}").read_bytes())

    def test_placement_net_policy_is_shared(self):
        self.seed("2_floorplan")
        for stage in ("initial_place", "global_place", "design_opt"):
            for env, mask in (({}, None), ({"TIER_ALLOW_NET": "active"}, None),
                              ({"TIER_ALLOW_NET": "all"}, "all"),
                              ({"TIER_ALLOW_NET": "upper-only"}, "upper_only"),
                              ({"PIN3D_ALLOW_NET_FLOW": "off", "TIER_ALLOW_NET": "bottom-only"}, "all")):
                with self.subTest(stage=stage, env=env):
                    calls = self.stage(stage, PIN3D_INACTIVE_TIER_DONT_TOUCH="0", **env)
                    policies = [c for c in calls if c.startswith("STUB policy ")]
                    self.assertEqual(len(policies), 3 if stage == "initial_place" else 2)
                    for call in policies:
                        expected = mask or call.split()[2] + "_only"
                        self.assertTrue(call.endswith(f"-fixlib 1 -notouch 0 -allow_net {expected}"), call)

    def test_gp_manifest_records_each_image_and_handles_skips(self):
        self.seed("3_place_init")
        self.stage("global_place", OUTER_ITERATIONS="2", SKIP_STAGE_IMAGES="0")
        manifest = self.results / "handoffs/global-place.tcl"
        images = [str(self.root / f"3_global_place_{i}_{tier}.png")
                  for i in (1, 2) for tier in ("upper", "bottom")]
        self.assertIn("images {" + " ".join(images) + "}", manifest.read_text())
        self.assertIn("png_out " + images[-1], manifest.read_text())
        self.stage("global_place", SKIP_STAGE_IMAGES="1")
        self.assertIn("png_out {} images {}", manifest.read_text())

    @unittest.skipUnless(shutil.which("sha256sum"), "restart fingerprints require sha256sum")
    def test_zero_round_reuses_only_unchanged_legal_init(self):
        self.seed("2_floorplan")
        self.stage("initial_place")
        calls = self.stage("global_place", OUTER_ITERATIONS="0")
        self.assertFalse(any(c.startswith(("STUB defIn ", "STUB checkPlace", "STUB place_")) for c in calls))
        for ext in ("def", "v", "sdc"):
            self.assertEqual((self.results / f"3_legalize.{ext}").read_bytes(),
                             (self.results / f"3_place_init.{ext}").read_bytes())

        # Geometry settings and the input checkpoint both invalidate the last check.
        for changes in ({"UPPER_SITE": "changed"}, {}):
            if not changes:
                (self.results / "3_place_init.def").write_text("new DEF")
            calls = self.stage("global_place", OUTER_ITERATIONS="0", **changes)
            self.assertEqual(calls.count("STUB checkPlace"), 2)
            self.assertFalse(any(c.startswith("STUB place_") for c in calls))

        # A regular GP can improve an imperfect Init. Zero rounds need fresh checks.
        self.stage("initial_place", TEST_VIOLATIONS="1")
        calls = self.stage("global_place", OUTER_ITERATIONS="0")
        self.assertEqual(calls.count("STUB checkPlace"), 2)

    def test_gp_rejects_illegal_outputs_even_in_check_only_mode(self):
        self.seed("3_place_init")
        for rounds in ("0", "1"):
            with self.subTest(rounds=rounds):
                result = subprocess.run(
                    ["tclsh", str(self.runner), str(CADENCE / "innovus_3d_global_place.tcl")],
                    cwd=self.root, capture_output=True, text=True,
                    env={**self.env, "TEST_VIOLATIONS": "1", "OUTER_ITERATIONS": rounds})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Cannot publish 3_legalize", result.stderr)
                self.assertFalse((self.results / "3_legalize.def").exists())

    def test_gp_switches_buffer_families_before_each_optimizer(self):
        self.seed("3_place_init")
        footprint = self.root / "buffers.footprint"
        footprint.touch()
        opts = dict(CDS_TIER_FOOTPRINT_FILE=str(footprint),
                    CDS_BUF_FOOTPRINT_UPPER="upper_buf", CDS_INV_FOOTPRINT_UPPER="upper_inv",
                    CDS_BUF_FOOTPRINT_BOTTOM="bottom_buf", CDS_INV_FOOTPRINT_BOTTOM="bottom_inv",
                    CDS_PLACE_MODE_ARGS="-place_detail_check_route true", OUTER_ITERATIONS="1")
        calls = self.stage("global_place", **opts)
        footprint_calls = [c for c in calls if "FootPrint" in c]
        self.assertEqual(footprint_calls, [
            f"STUB loadFootPrint -infile {footprint}", "STUB setBufFootPrint upper_buf",
            "STUB setInvFootPrint upper_inv", f"STUB loadFootPrint -infile {footprint}",
            "STUB setBufFootPrint bottom_buf", "STUB setInvFootPrint bottom_inv",
        ])
        self.assertTrue(any("-place_detail_check_route true" in c for c in calls))
        skipped = self.stage("global_place", **opts, SKIP_CDS_GLOBAL_PLACE_REPAIR="1")
        self.assertFalse(any("FootPrint" in c for c in skipped))

    def test_gp_checks_an_overlap_again_in_the_same_session(self):
        self.seed("3_place_init")
        self.runner.write_text(STUB_COMMANDS.replace(
            "return [_get TEST_VIOLATIONS 0]", "return [expr {[incr ::checks] == 1}]"))
        calls = self.stage("global_place", OUTER_ITERATIONS="1")
        self.assertEqual(calls.count("STUB refinePlace"), 1)
        self.assertEqual(calls.count("STUB checkPlace"), 3)
        self.assertLess(calls.index("STUB refinePlace"), calls.index("STUB restored upper"))
        self.assertEqual(sum(c.startswith("STUB defOut ") for c in calls), 1)

    def test_design_opt_rejects_invalid_placement_and_mode_overrides(self):
        self.seed("3_legalize")
        for option, value, reason in (
            ("TEST_VIOLATIONS", "1", "Cannot publish 3_place"),
            ("TEST_UNPLACED", "cell1", "Cannot publish 3_place"),
            ("CDS_DESIGN_OPT_ARGS", "-incr", "cannot override -incr"),
            ("CDS_DESIGN_OPT_ARGS", "-postCTS", "cannot override -postCTS"),
        ):
            with self.subTest(option=option, value=value):
                result = subprocess.run(
                    ["tclsh", str(self.runner), str(CADENCE / "innovus_3d_design_opt.tcl")],
                    cwd=self.root, text=True, capture_output=True,
                    env={**self.env, "SKIP_CDS_DESIGN_OPT_REPAIR": "1", option: value})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(reason, result.stderr)
                self.assertFalse((self.results / "3_place.def").exists())

    def test_design_opt_reads_legal_placement_once_and_keeps_checks_when_skipping_repair(self):
        self.seed("3_legalize")
        calls = self.stage("design_opt")
        self.assertEqual([c for c in calls if c.startswith("STUB defIn ")],
                         [f"STUB defIn {self.results / '3_legalize.def'}"])
        self.assertEqual(sum(c.startswith("STUB defOut ") for c in calls), 1)
        self.assertEqual(sum(c.startswith("STUB optDesign -preCTS -outDir") for c in calls), 2)
        self.assertEqual([c for c in calls if c.startswith("STUB repair_ties")],
                         ["STUB repair_ties 3_design_opt_upper", "STUB repair_ties 3_design_opt_bottom"])
        self.assertEqual(calls.count("STUB refinePlace"), 2)
        self.assertEqual(sorted(f.stem for f in self.results.glob("*.def")), ["3_legalize", "3_place"])
        calls = self.stage("design_opt", SKIP_CDS_DESIGN_OPT_REPAIR_DESIGN="1")
        self.assertFalse(any(c.startswith("STUB optDesign") for c in calls))
        self.assertIn("STUB repair_ties 3_design_opt_bottom", calls)
        self.assertEqual(calls.count("STUB refinePlace"), 2)
        calls = self.stage("design_opt", SKIP_CDS_DESIGN_OPT_REPAIR="1")
        self.assertNotIn("STUB refinePlace", calls)
        self.assertEqual(calls.count("STUB checkPlace"), 2)
        self.assertFalse(any(c.startswith(("STUB optDesign", "STUB repair_ties")) for c in calls))

    def test_design_opt_uses_stage_sdc_and_full_pre_cts(self):
        self.seed("3_legalize")
        (self.results / "2_floorplan.sdc").write_text("obsolete")
        old_odb = self.results / "3_place.odb"
        old_odb.write_text("old native result")
        calls = self.stage("design_opt")
        self.assertTrue((self.results / "3_place.odb.stale").exists())
        self.assertEqual(old_odb.read_text(), "old native result")
        opts = [c for c in calls if c.startswith("STUB optDesign ")]
        self.assertEqual(len(opts), 2)
        for tier, opt in zip(("upper", "bottom"), opts):
            self.assertIn("optDesign -preCTS -outDir", opt)
            self.assertNotIn("-incr", opt)
            self.assertLess(calls.index(f"STUB policy {tier} -fixlib 1 -notouch 1 -allow_net {tier}_only"), calls.index(opt))
            start = calls.index(opt)
            end = calls.index(f"STUB restored {tier}")
            steps = calls[start:end]
            self.assertEqual(steps.count("STUB refinePlace"), 1)
            self.assertLess(steps.index(f"STUB repair_ties 3_design_opt_{tier}"), steps.index("STUB refinePlace"))
            self.assertLess(steps.index("STUB refinePlace"), steps.index("STUB checkPlace"))
        self.assertEqual((self.results / "3_place.sdc").read_bytes(),
                         (self.results / "3_legalize.sdc").read_bytes())

    def test_postcts_runs_on_both_dies_by_default_before_unlocking(self):
        self.seed("3_place")
        owner = self.stage("cts_owner_tree")
        receive = self.stage("cts_receive_opt")
        for calls, tier, prefix in [(owner, "bottom", "cts_owner_opt"),
                                    (receive, "upper", "cts_receive_opt")]:
            opts = [c for c in calls if c.startswith("STUB optDesign ")]
            self.assertEqual(len(opts), 1)
            self.assertIn("optDesign -postCTS -outDir", opts[0])
            self.assertIn("-prefix " + prefix, opts[0])
            self.assertLess(calls.index(opts[0]), calls.index("STUB checkPlace"))
            self.assertLess(calls.index("STUB checkPlace"), calls.index(f"STUB restored {tier}"))
        owner_opt = next(c for c in owner if c.startswith("STUB optDesign -postCTS"))
        self.assertLess(owner.index("STUB ccopt_design"), owner.index(owner_opt))
        self.assertNotIn("-incr", owner_opt.split())
        for flags in (dict(SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS="1"),
                      dict(SKIP_CDS_CTS_OWNER_REPAIR="1", SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS="0"),
                      dict(CDS_CTS_ARGS="-cts", SKIP_CDS_CTS_OWNER_REPAIR_POSTCTS="0")):
            calls = self.stage("cts_owner_tree", **flags)
            self.assertFalse(any(c.startswith("STUB optDesign") for c in calls))
            self.assertEqual(calls.count("STUB checkPlace"), 1)

    def test_postroute_cannot_publish_an_illegal_eco(self):
        self.seed("5_0_route")
        out = subprocess.run(
            ["tclsh", str(self.runner), str(CADENCE / "innovus_3d_postroute.tcl")],
            cwd=self.root, capture_output=True, text=True,
            env={**self.env, "CDS_POSTROUTE_ROLE": "receive", "TEST_VIOLATIONS": "1"})
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("Cannot publish postRoute ECO", out.stderr)
        self.assertFalse((self.results / "5_1_postroute_receive.def").exists())

    def test_clock_route_and_restore_checkpoints(self):
        self.seed("3_place")
        calls = self.stage("cts_owner_tree", SKIP_CDS_CTS_OWNER_REPAIR="1")
        self.assertIn("STUB ccopt_design -cts", calls)
        calls = self.stage("cts_receive_opt", SKIP_CDS_CTS_RECEIVE_REPAIR="1")
        self.assertFalse(any(call.startswith("STUB optDesign") for call in calls))
        self.stage("cts_finalize")

        calls = self.stage("route")
        self.assertEqual(calls.count("STUB routeDesign -noPlacementCheck"), 1)
        self.assertIn("STUB setNanoRouteMode -routeUseAutoVia true", calls)
        self.assertLess(calls.index("STUB scan_missing_pg"), calls.index("STUB routeDesign -noPlacementCheck"))
        self.assertLess(calls.index("STUB set_propagated_clock clk"), calls.index("STUB routeDesign -noPlacementCheck"))
        calls = self.stage("restore")
        self.assertIn(f"STUB restoreDesign {self.root / 'demo_postRoute.enc.dat'} demo", calls)
        (self.root / "demo_postRoute.enc.dat").rmdir()
        calls = self.stage("restore")
        self.assertIn(f"STUB defIn {self.results / '5_route.def'}", calls)

        self.stage("route", CDS_ROUTE_OUTPUT="staged")
        skipped = self.stage("postroute", CDS_POSTROUTE_ROLE="receive", SKIP_CDS_POSTROUTE_REPAIR="1")
        self.assertFalse(any(c.startswith(("STUB rows ", "STUB halos ", "STUB optDesign")) for c in skipped))
        calls = self.stage("postroute", CDS_POSTROUTE_ROLE="receive")
        self.assertTrue(any(c.startswith("STUB optDesign -postRoute -outDir") for c in calls))
        self.assertEqual(calls.count("STUB checkPlace"), 1)
        self.assertIn(f"STUB defIn {self.results / '5_0_route.def'}", calls)
        self.assertFalse(any(call.startswith("STUB restoreDesign") for call in calls))
        self.assertTrue(any(c.startswith("STUB rows ") for c in calls))
        calls = self.stage("postroute", CDS_POSTROUTE_ROLE="owner", TEST_ROW_SITE="site_bottom")
        self.assertFalse(any(c.startswith("STUB rows ") for c in calls))
        self.assertTrue(any(c.startswith("STUB optDesign ") for c in calls))
        self.assertTrue((self.root / "demo_postroute_owner.enc.dat").is_dir())
        self.assertFalse((self.root / "demo_postRoute.enc.dat").exists())
        calls = self.stage("postroute_finalize")
        self.assertIn(f"STUB defIn {self.results / '5_route.def'}", calls)
        self.assertTrue((self.root / "demo_postRoute.enc.dat").is_dir())


if __name__ == "__main__":
    unittest.main()
