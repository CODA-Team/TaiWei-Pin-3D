# ============================================================
# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# floorplan_utils.tcl
#   - Tier-aware area, core sizing and RDL track generation
#   - Assumes master name suffix: *_upper or *_bottom
# ============================================================
namespace eval tier {

  # Sum a list of numeric values (ignore empty)
  proc _sum_list {lst} {
    set s 0.0
    foreach v $lst {
      if {$v eq ""} { continue }
      set s [expr {$s + double($v)}]
    }
    return $s
  }

  # Get total instance area for tier: upper|bottom
  proc get_inst_area {tier} {
    set t [string tolower $tier]
    if {$t ne "upper" && $t ne "bottom"} {
      error "tier::get_inst_area: tier must be upper or bottom (got '$tier')"
    }

    set pat "*_${t}"
    set insts {}
    catch { set insts [dbGet -p2 top.insts.cell.name $pat] }

    if {![llength $insts]} {
      puts "WARN: tier::get_inst_area: no instances match pattern '$pat' (tier=$t)."
      return 0.0
    }

    # Prefer inst.area; fallback to master(cell).area
    set areas {}
    if {[catch { set areas [dbGet $insts.area] }]} {
      catch { set areas [dbGet $insts.cell.area] }
    }

    set a [_sum_list $areas]
    puts "INFO: tier=$t inst_count=[llength $insts] total_area=$a"
    return $a
  }

  # Compute core W/H (microns) so that max-tier util == target_util
  # aspect_ratio = H/W
  proc core_wh_for_max_tier_util {target_util aspect_ratio} {
    if {$target_util <= 0.0 || $target_util > 1.0} {
      error "tier::core_wh_for_max_tier_util: target_util must be in (0,1]. got $target_util"
    }
    if {$aspect_ratio <= 0.0} {
      error "tier::core_wh_for_max_tier_util: aspect_ratio must be > 0. got $aspect_ratio"
    }

    set A_upper  [get_inst_area upper]
    set A_bottom [get_inst_area bottom]
    set A_max    [expr {($A_upper > $A_bottom) ? $A_upper : $A_bottom}]

    if {$A_max <= 0.0} {
      return [list 0.0 0.0 $A_upper $A_bottom $A_max]
    }

    set core_area [expr {$A_max / $target_util}]
    set W [expr {sqrt($core_area / double($aspect_ratio))}]
    set H [expr {$W * double($aspect_ratio)}]
    return [list $W $H $A_upper $A_bottom $A_max]
  }
}

# Innovus generateTracks can shift the origin and borrow the pitch of a
# neighboring metal. Rebuild only the platform's RDL layers on the LEF grid.
# The floorplan starts at (0,0). Count tracks in integer DBU across the die.
proc tier::create_rdl_tracks {layer} {
  set ptr [lindex [dbGet -e -p head.layers.name $layer] 0]
  if {$ptr eq ""} { error "Missing RDL layer $layer in the loaded technology" }
  set dbu [dbGet head.dbUnits]
  lassign [lindex [dbGet -d top.fPlan.box] 0] lx ly ux uy
  cds::log_cmd deleteTrack -layer $layer
  foreach axis {X Y} lower [list $lx $ly] upper [list $ux $uy] {
    set pitch [dbGet -d $ptr.pitch$axis]
    set offset [dbGet -d $ptr.offset$axis]
    set start [expr {$lower + $offset}]
    if {$pitch <= 0 || $offset < 0 || $start >= $upper} {
      error "Invalid RDL grid on $layer axis=$axis offset=$offset pitch=$pitch die_limit=$upper"
    }
    set count [expr {1 + ($upper - $start) / $pitch}]
    cds::log_cmd createTrack -dir $axis -layer $layer -num $count \
      -start [expr {double($start) / $dbu}] -step [expr {double($pitch) / $dbu}]
  }
}
