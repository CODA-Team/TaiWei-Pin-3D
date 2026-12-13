# ============================================================
# stage_image_utils.tcl
# Save batch GUI snapshots with stage-specific display controls.
# Paths and snapshot timing are chosen explicitly by the stage scripts.
# ============================================================

proc pin3d_stage_images_enabled {} {
  if {[info exists ::env(SKIP_STAGE_IMAGES)] && $::env(SKIP_STAGE_IMAGES) eq "1"} {
    return 0
  }
  return [expr {[llength [info commands gui::supported]] && [gui::supported]}]
}

# Honor an explicit display; otherwise render with Qt's offscreen backend.
# This is local to the OpenROAD process, not a server-wide setting.
proc pin3d_prepare_image_environment {} {
  if {![pin3d_stage_images_enabled]} { return 0 }
  if {(![info exists ::env(DISPLAY)] || $::env(DISPLAY) eq "") &&
      (![info exists ::env(QT_QPA_PLATFORM)] || $::env(QT_QPA_PLATFORM) eq "")} {
    set ::env(QT_QPA_PLATFORM) offscreen
  }
  return 1
}

# The GUI is opened temporarily by save_image in batch mode. Set its options
# on that call, rather than using gui::set_display_controls outside GUI mode.
# The optional tier restricts PDN/routing layers to the mirrored upper stack
# or the ordinary bottom stack, using the platform's *_m layer naming.
proc pin3d_save_stage_image {path profile {tier ""}} {
  if {![pin3d_prepare_image_environment]} { return }

  # Congestion data needs an initialized GUI data source. Run this profile
  # within the temporary GUI so that rebuilding the map and its legend use
  # the live block, not the uninitialized batch renderer.
  if {$profile eq "congestion" && ![gui::enabled]} {
    set command [list pin3d_save_stage_image $path $profile $tier]
    set render_script [format {try {%s} on error {message} {
      puts stderr "WARNING(OR): congestion image failed: $message"
    } finally {gui::hide}} $command]
    if {[catch {gui::show $render_script false} message]} {
      puts stderr "WARNING(OR): could not start GUI for $path: $message"
    }
    return
  }

  # Start from a known visibility state for reproducible plots. The GUI
  # applies each display_option only for this image and restores its state.
  set controls [dict create * false "Misc/Scale bar" true]
  switch -- $profile {
    floorplan - io - macro {
      dict set controls "Instances/Macro" true
      dict set controls "Rows/*" true
      dict set controls "Blockages/Placement" true
      dict set controls "Misc/Instances/Names" true
      if {$profile ne "io"} { dict set controls "Layers/*" true }
      dict set controls "Nets/*" true
      dict set controls "Shape Types/Pins" true
      if {$profile eq "io"} { dict set controls "Shape Types/Pin Names" true }
    }
    placement - legalization - design_opt - resizer {
      dict set controls "Instances/StdCells/*" true
      dict set controls "Instances/Macro" true
      dict set controls "Instances/Physical/*" true
      dict set controls "Instances/Physical/Cover" false
      dict set controls "Blockages/Placement" true
      if {$profile eq "legalization"} { dict set controls "Rows/*" true }
      if {$profile eq "resizer"} { dict set controls "Misc/Highlight selected" true }
    }
    pdn {
      dict set controls "Instances/Macro" true
      dict set controls "Nets/Power" true
      dict set controls "Nets/Ground" true
      dict set controls "Shape Types/Special Routing/*" true
      dict set controls "Shape Types/Pins" true
    }
    clock {
      dict set controls "Instances/StdCells/Clock tree/*" true
      dict set controls "Instances/Macro" true
      dict set controls "Nets/Clock" true
      dict set controls "Shape Types/Routing/*" true
    }
    congestion {
      dict set controls "Instances/Macro" true
      dict set controls "Heat Maps/Routing Congestion" true
    }
    ir_drop {
      dict set controls "Instances/StdCells/*" true
      dict set controls "Instances/Macro" true
      dict set controls "Heat Maps/IR Drop" true
    }
    routing {
      dict set controls "Instances/Macro" true
      dict set controls "Nets/*" true
      dict set controls "Nets/Power" false
      dict set controls "Nets/Ground" false
      dict set controls "Shape Types/Routing/*" true
      dict set controls "Shape Types/Pins" true
    }
    default { error "Unknown stage image profile '$profile'" }
  }

  if {$profile in {io pdn clock routing}} {
    if {$tier eq "" || $profile eq "clock"} {
      dict set controls "Layers/*" true
    } else {
      foreach layer [[ord::get_db_tech] getLayers] {
        if {[$layer getType] ni {ROUTING CUT}} { continue }
        set name [$layer getName]
        if {[string match -nocase "*_m" $name] == ($tier eq "upper")} {
          dict set controls "Layers/$name" true
        }
      }
    }
  }

  # Unplaced cells may make the database bounding box invalid or much
  # larger than the die, especially before the first placement. Use the
  # explicit die area for stable, comparable stage images.
  lassign [ord::get_die_area] lx ly ux uy
  set margin [expr {0.05 * min($ux - $lx, $uy - $ly)}]
  set area [list [expr {$lx - $margin}] [expr {$ly - $margin}] \
    [expr {$ux + $margin}] [expr {$uy + $margin}]]
  set args [list -width 1200 -area $area]
  dict for {name visible} $controls {
    lappend args -display_option [list $name $visible]
  }
  file mkdir [file dirname $path]
  if {$profile eq "congestion"} {
    # The GCell utilization map already exists after global_route. Build the
    # GUI representation and show its scale before rendering the image.
    if {[catch {
      gui::set_heatmap Routing rebuild
      gui::set_heatmap Routing ShowLegend 1
      set has_congestion [gui::get_heatmap_bool Routing has_data]
    } message]} {
      puts stderr "WARNING(OR): could not prepare congestion image $path: $message"
      return
    }
    if {!$has_congestion} {
      puts "INFO(OR): no routing-congestion data for $path"
      return
    }
  }
  if {[catch {save_image {*}$args $path} message]} {
    puts stderr "WARNING(OR): could not save $profile image $path: $message"
  } elseif {[file isfile $path] && [file size $path] > 0} {
    puts "INFO(OR): saved $profile image $path"
  } else {
    puts stderr "WARNING(OR): no image written: $path"
  }
}

# For callers outside an already selected tier view, temporarily hide the
# inactive die for the plot. No row rebuild, library or netlist policy changes.
# The regular full-stack checkpoint is written only after restoring masters.
proc pin3d_save_tier_image {path profile tier} {
  if {![pin3d_stage_images_enabled]} { return }
  pin3d_with_tier_view $tier {
    pin3d_save_stage_image $path $profile $tier
  }
}
