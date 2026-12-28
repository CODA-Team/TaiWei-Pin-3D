"""Exercise the real 2D DPL recovery and its stage gates with a small ODB fixture."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts_openroad"

FIXTURE = r'''
namespace eval ord {proc get_db_block {} {return block}}
proc block {method} {
  if {$method eq "getInsts"} {return {movable unplaced firm locked cover}}
  error "unexpected block method $method"
}
array set location {movable {11 22} unplaced {33 44} firm {55 66} locked {77 88} cover {99 110}}
array set orient {movable R0 unplaced MX firm MY locked R180 cover R0}
array set status {movable PLACED unplaced UNPLACED firm FIRM locked LOCKED cover COVER}
foreach name {location orient status} {set original($name) [array get $name]}
set calls 0
set checks 0
set improved 0
proc inst {name method args} {
  switch -- $method {
    getLocation {return $::location($name)}
    getOrient {return $::orient($name)}
    getPlacementStatus {return $::status($name)}
    setPlacementStatus {set ::status($name) [lindex $args 0]}
    setOrient {
      if {$::scenario eq "restore_fails"} {error "restore injected"}
      set ::orient($name) [lindex $args 0]
      # Simulate the bounding-box change when orientation is restored.
      set ::location($name) {-1 -1}
    }
    setLocation {set ::location($name) $args}
    default {error "unexpected instance method $method"}
  }
}
foreach name {movable unplaced firm locked cover} {interp alias {} $name {} inst $name}
proc assert_original {} {
  foreach name {location orient status} {
    array set expected $::original($name)
    foreach key [array names expected] {
      if {[set ::${name}($key)] ne $expected($key)} {
        error "entry $name not restored for $key"
      }
    }
    unset expected
  }
}
proc log_cmd {args} {uplevel 1 $args}
proc detailed_placement {args} {
  incr ::calls
  if {$::calls == 1} {
    if {$::initial eq ""} {set expected {}} else {
      set expected [list -max_displacement $::initial]
    }
    if {$args ne $expected} {error "wrong first displacement: $args"}
    if {$::scenario in {first_success first_check_fails}} {return}
    foreach name {movable unplaced firm locked cover} {
      set ::location($name) {999 999}
      set ::orient($name) MYR90
      set ::status($name) PLACED
    }
    if {$::scenario eq "other_error"} {
      return -code error -errorcode {TEST OTHER} "unexpected native failure"
    }
    return -code error -errorcode {TEST DPL} "DPL-0036: unplaced cells"
  }
  if {$::calls == 2} {
    assert_original
    if {$args ne [list -max_displacement $::retry]} {error "wrong retry displacement: $args"}
    if {$::scenario eq "retry_fails"} {
      set ::location(movable) {888 888}
      return -code error -errorcode {TEST RETRY} "DPL-0036: still unplaced"
    }
  }
  if {$::calls == 3 && $::scenario eq "final_dpl_fails"} {
    return -code error -errorcode {TEST FINALDPL} "DPL-0036: final legalization failed"
  }
}
proc check_placement {args} {
  incr ::checks
  if {$::scenario in {retry_check_fails first_check_fails}} {
    return -code error -errorcode {TEST CHECK} "placement overlap"
  }
  if {$::checks == 2 && $::scenario eq "final_check_fails"} {
    return -code error -errorcode {TEST FINALCHECK} "final placement overlap"
  }
}
proc improve_placement {} {
  if {$::checks == 0} {error "improve ran before legality was checked"}
  incr ::improved
}
proc optimize_mirroring {} {}
proc find_macros {} {return {}}
proc set_placement_padding {args} {}
'''


@unittest.skipUnless(shutil.which("tclsh"), "Tcl is required")
class PlacementRecoveryTests(unittest.TestCase):
    def run_case(self, scenario, retry="300 300", initial="", stage="helper"):
        body = "pin3d_legalize_2d test $initial"
        if stage == "physical_synth":
            source = (SCRIPTS / "technology_dependent_optimization.tcl").read_text()
            body = source.split("# 5. Legalize", 1)[1]
            body = "set skip_post_dp 1\n# 5. Legalize" + body.split("log_cmd estimate_parasitics", 1)[0]
        elif stage == "standalone":
            source = (SCRIPTS / "openroad_2d_flow.tcl").read_text()
            body = "proc legalize_inserted_cells" + source.split(
                "proc legalize_inserted_cells", 1
            )[1].split("set DEF_IN", 1)[0]
            body += "\nlegalize_inserted_cells post_cts\n"
        setup = (
            f"set scenario {{{scenario}}}\nset initial {{{initial}}}\nset retry {{{retry}}}\n"
            "set ::env(ORD_2D_DPL_RETRY_MAX_DISPLACEMENT) $retry\n"
            "set ::env(CELL_PAD_IN_SITES_DETAIL_PLACEMENT) 0\n"
            "set ::env(PLATFORM) nangate45\n"
            f"source {{{SCRIPTS / 'placement_recovery.tcl'}}}\n"
        )
        finish = r'''
} message options]
puts "RESULT code=$code calls=$calls checks=$checks improved=$improved"
puts "MESSAGE $message"
if {$code} {puts "ERRORCODE [dict get $options -errorcode]"}
if {$scenario in {retry_fails retry_check_fails}} {assert_original}
if {!$code} {puts OUTPUT_ALLOWED}
'''
        with tempfile.TemporaryDirectory() as scratch:
            script = Path(scratch) / "test.tcl"
            script.write_text(FIXTURE + setup + "set code [catch {\n" + body + finish)
            result = subprocess.run(["tclsh", str(script)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def test_first_success_does_not_retry(self):
        output = self.run_case("first_success")
        self.assertIn("code=0 calls=1 checks=1", output)
        self.assertNotIn("DPL_2D_RETRY", output)

    def test_retry_restores_coordinates_orientation_and_fixed_states(self):
        for initial in ("", "100 100"):
            with self.subTest(initial=initial):
                output = self.run_case("recover", initial=initial)
                self.assertIn("code=0 calls=2 checks=1", output)
                self.assertIn("DPL_2D_RECOVERED", output)

    def test_other_errors_keep_native_options_without_retry(self):
        output = self.run_case("other_error")
        self.assertIn("code=1 calls=1 checks=0 improved=0", output)
        self.assertIn("ERRORCODE TEST OTHER", output)
        self.assertNotIn("OUTPUT_ALLOWED", output)

    def test_retry_and_check_failures_block_output_and_keep_error_codes(self):
        for scenario, code in (("retry_fails", "RETRY"), ("retry_check_fails", "CHECK"),
                               ("first_check_fails", "CHECK")):
            with self.subTest(scenario=scenario):
                output = self.run_case(scenario)
                self.assertIn("RESULT code=1", output)
                self.assertIn(f"ERRORCODE TEST {code}", output)
                self.assertNotIn("OUTPUT_ALLOWED", output)

    def test_disabled_or_identical_budget_does_not_retry(self):
        for initial, retry in (("", ""), ("100 100", "100 100"),
                               ("100 100", "100  100")):
            with self.subTest(initial=initial, retry=retry):
                output = self.run_case("recover", initial=initial, retry=retry)
                self.assertIn("code=1 calls=1 checks=0", output)
                self.assertIn("ERRORCODE TEST DPL", output)

    def test_invalid_or_smaller_budget_is_rejected_before_dpl(self):
        for retry in ("100", "0 100", "-1 100", "1.5 100", "oops 100", "50 300"):
            with self.subTest(retry=retry):
                output = self.run_case("recover", initial="100 100", retry=retry)
                self.assertIn("code=1 calls=0 checks=0", output)

    def test_restore_error_keeps_original_failure(self):
        output = self.run_case("restore_fails")
        self.assertIn("DPL-0036", output)
        self.assertIn("cannot restore entry placement: restore injected", output)
        self.assertIn("ERRORCODE TEST DPL", output)

    def test_physical_synth_improvement_is_gated_by_successful_recovery(self):
        output = self.run_case("recover", stage="physical_synth")
        self.assertIn("code=0 calls=3 checks=2 improved=1", output)
        self.assertIn("TECH_OPT_DP_CHECK_PASSED", output)
        for scenario in ("retry_fails", "retry_check_fails", "other_error"):
            with self.subTest(scenario=scenario):
                output = self.run_case(scenario, stage="physical_synth")
                self.assertIn("improved=0", output)
                self.assertNotIn("TECH_OPT_DP_CHECK_PASSED", output)
                self.assertNotIn("OUTPUT_ALLOWED", output)

    def test_standalone_2d_repair_uses_safe_recovery_without_improvement(self):
        output = self.run_case("recover", stage="standalone")
        self.assertIn("code=0 calls=2 checks=1 improved=0", output)
        output = self.run_case("retry_fails", stage="standalone")
        self.assertIn("improved=0", output)
        self.assertNotIn("OUTPUT_ALLOWED", output)

    def test_final_legalization_and_check_after_improvement_gate_publication(self):
        for scenario, code in (("final_dpl_fails", "FINALDPL"),
                               ("final_check_fails", "FINALCHECK")):
            with self.subTest(scenario=scenario):
                output = self.run_case(scenario, stage="physical_synth")
                self.assertIn("improved=1", output)
                self.assertIn(f"ERRORCODE TEST {code}", output)
                self.assertNotIn("TECH_OPT_DP_CHECK_PASSED", output)
                self.assertNotIn("OUTPUT_ALLOWED", output)


if __name__ == "__main__":
    unittest.main()
