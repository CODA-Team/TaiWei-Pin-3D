# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ============================================================
# Standalone 2D PDN. The platform supplies one entry per metal layer.
# isFP copies rails, isBM builds below macros, isMacro covers the
# macros themselves, and isAM connects the mesh above them.
# ============================================================

proc cds::build_2d_pdn {recipe} {
  cds::log_cmd source $recipe
  set nets {VDD VSS}
  set rail [lindex $layers 0]

  # Cut rows before drawing rails. Remove only finishFloorplan's temporary blocks.
  set cells [dbGet -e -p2 top.insts.cell.subClass core]
  if {[llength $cells]} { dbSet $cells.pStatus unplaced }
  cds::log_cmd finishFloorplan -fillPlaceBlockage hard $minCh
  cds::log_cmd cutRow
  cds::log_cmd finishFloorplan -fillPlaceBlockage hard $minCh
  set gaps [dbGet -e -p top.fPlan.pBlkgs.name finishfp_place_blkg_*]
  if {[llength $gaps]} {
    deselectAll
    select_obj $gaps
    deleteSelectedFromFPlan
    deselectAll
  }

  # The entry script has already connected supplies and generated vias.
  cds::log_cmd editDelete -type Special -net $nets
  cds::log_cmd setViaGenMode -ignore_DRC false -optimize_cross_via true \
    -allow_wire_shape_change false -extend_out_wire_end false -viarule_preference generated
  cds::log_cmd sroute -nets $nets
  cds::log_cmd setAddStripeMode -orthogonal_only true -ignore_DRC false -over_row_extension true

  set previous $rail
  set below_macro $rail
  set above_macro ""
  set blocked 0
  for {set i 1} {$i < [llength $layers]} {incr i} {
    set layer [lindex $layers $i]
    set stripe_width [lindex $width $i]
    if {[lindex $isFP $i]} {
      deselectAll
      editSelect -layer $rail -net $nets
      cds::log_cmd editDuplicate -layer_horizontal $layer
      deselectAll
      editSelect -layer $layer -net $nets
      cds::log_cmd editResize -to $stripe_width -side high -direction y -keep_center_line 1
      deselectAll
      # A copy is electrically isolated until the first mesh stripe reaches
      # the original follow pin. Keep the via stack anchored on that pin.
      continue
    }

    set direction [expr {[lindex $ldir $i] ? "vertical" : "horizontal"}]
    set stripe [list -layer $layer -direction $direction -nets $nets -width $stripe_width \
      -spacing [lindex $spacing $i] -start_offset [lindex $soffset $i] \
      -set_to_set_distance [lindex $pitch $i]]
    if {[lindex $isAM $i] && ![lindex $isMacro $i] && $above_macro eq ""} {
      set above_macro $layer
      set previous $below_macro
    }
    cds::log_cmd setAddStripeMode -stacked_via_bottom_layer $previous -stacked_via_top_layer $layer \
      -inside_cell_only false -route_over_rows_only false -extend_to_closest_target area_boundary
    if {[lindex $isBM $i]} {
      set below_macro $layer
      cds::log_cmd setAddStripeMode -route_over_rows_only true
      cds::log_cmd addStripe {*}$stripe
    } elseif {[lindex $isMacro $i]} {
      cds::log_cmd setAddStripeMode -extend_to_closest_target none -inside_cell_only true
      set macros [dbGet -e -p2 top.insts.cell.subClass block]
      if {[llength $macros]} {
        foreach master [dbGet -u $macros.cell.name] {
          cds::log_cmd addStripe {*}$stripe -master $master
        }
        foreach inst [dbGet $macros.name] {
          cds::log_cmd createRouteBlk -inst $inst -cover -layer $previous -name cds_2d_pdn_macro
        }
        set blocked 1
      }
    } elseif {[lindex $isAM $i]} {
      cds::log_cmd addStripe {*}$stripe -extend_to design_boundary
    } else {
      continue
    }

    if {[lindex $addch $i] && ![lindex $isMacro $i]} {
      cds::log_cmd setAddStripeMode -extend_to_closest_target same_dir_stripe
      cds::log_cmd addStripe {*}$stripe -narrow_channel 1
    }
    set previous $layer
  }
  # When the intervening layers are macro-only, addStripe can leave two
  # disconnected meshes. Fill missing crossings while macro blocks remain.
  if {$above_macro ne ""} {
    cds::log_cmd editPowerVia -add_vias 1 -bottom_layer $below_macro -top_layer $above_macro -nets $nets
  }
  if {$blocked} { cds::log_cmd deleteRouteBlk -name cds_2d_pdn_macro }
}
