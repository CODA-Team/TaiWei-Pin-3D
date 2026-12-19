# Name, library, geometry and connectivity helpers for generate_3d_views.tcl.
# The entry point owns the checkpoint paths, load order and output writes.
namespace eval ::pin3d {
  # Temporary names used while recreating instances and reconnecting nets.
  variable tmp_inst_idx 0
}

# ----------------------------------------------------------------------
# Logging and naming helpers
# ----------------------------------------------------------------------

proc ::pin3d::log {msg} {
  puts "INFO(PIN3D): $msg"
}

proc ::pin3d::warn {msg} {
  puts "WARN(PIN3D): $msg"
}

proc ::pin3d::strip_tier_suffix {master_name} {
  if {[string match "*_upper" $master_name]} {
    return [string range $master_name 0 end-6]
  }
  if {[string match "*_bottom" $master_name]} {
    return [string range $master_name 0 end-7]
  }
  return $master_name
}

# Deduplicate and normalize mixed 2D/3D LEF/LIB path lists before handing
# them to OpenROAD.
proc ::pin3d::normalize_path_list {paths} {
  set out {}
  set seen [dict create]
  foreach path $paths {
    if {$path eq ""} {
      continue
    }
    if {![file exists $path]} {
      continue
    }
    set norm [file normalize $path]
    if {[dict exists $seen $norm]} {
      continue
    }
    dict set seen $norm 1
    lappend out $norm
  }
  return $out
}

# Small recursive walker used to collect platform LEF/LIB payloads.
proc ::pin3d::collect_files_recursive {root pattern} {
  set out {}
  if {![file exists $root] || ![file isdirectory $root]} {
    return $out
  }
  foreach path [glob -nocomplain -directory $root *] {
    if {[file isdirectory $path]} {
      set out [concat $out [::pin3d::collect_files_recursive $path $pattern]]
    } elseif {[string match $pattern [file tail $path]]} {
      lappend out [file normalize $path]
    }
  }
  return $out
}

# ----------------------------------------------------------------------
# Mixed 2D/3D library view construction
# ----------------------------------------------------------------------

proc ::pin3d::derive_2d_platform_dir {} {
  if {![info exists ::env(PLATFORM)] || $::env(PLATFORM) eq ""} {
    utl::error PIN3D 100 "PLATFORM is not set."
  }
  if {![string match "*_3D" $::env(PLATFORM)]} {
    utl::error PIN3D 101 "PLATFORM '$::env(PLATFORM)' must end with '_3D'."
  }
  set platform_2d [string range $::env(PLATFORM) 0 end-3]
  set platform_root [file dirname [file normalize $::env(PLATFORM_DIR)]]
  set platform_dir_2d [file join $platform_root $platform_2d]
  if {![file isdirectory $platform_dir_2d]} {
    utl::error PIN3D 102 "Derived 2D platform directory not found: $platform_dir_2d"
  }
  return [file normalize $platform_dir_2d]
}

proc ::pin3d::collect_2d_lefs {platform_dir_2d} {
  set lef_root [file join $platform_dir_2d lef]
  set out {}
  foreach lef [::pin3d::collect_files_recursive $lef_root *.lef] {
    set tail [file tail $lef]
    if {[string match "*tech*.lef" $tail]} {
      continue
    }
    if {[string match "*.rect.lef" $tail]} {
      continue
    }
    if {[string match "*.macro.lef" $tail]} {
      set mod_variant [file join [file dirname $lef] [string map [list ".macro.lef" ".macro.mod.lef"] $tail]]
      if {[file exists $mod_variant]} {
        continue
      }
    }
    lappend out $lef
  }
  return [::pin3d::normalize_path_list $out]
}

proc ::pin3d::collect_2d_libs {platform_dir_2d} {
  set lib_root [file join $platform_dir_2d lib]
  return [::pin3d::normalize_path_list [::pin3d::collect_files_recursive $lib_root *.lib]]
}

proc ::pin3d::configure_mixed_library_view {} {
  # The 3D platform carries tier-suffixed stdcells, but the 2D seed design may
  # still reference unsuffixed masters. Load both views so either seed format
  # can be reopened inside one ODB session.
  set platform_dir_2d [::pin3d::derive_2d_platform_dir]
  set lefs_2d [::pin3d::collect_2d_lefs $platform_dir_2d]
  set libs_2d [::pin3d::collect_2d_libs $platform_dir_2d]

  if {![info exists ::env(LEF_FILES)] || $::env(LEF_FILES) eq ""} {
    utl::error PIN3D 103 "LEF_FILES is empty."
  }
  if {![info exists ::env(LIB_FILES)] || $::env(LIB_FILES) eq ""} {
    utl::error PIN3D 104 "LIB_FILES is empty."
  }

  set ::env(LEF_FILES) [::pin3d::normalize_path_list [concat $::env(LEF_FILES) $lefs_2d]]
  set ::env(LIB_FILES) [::pin3d::normalize_path_list [concat $::env(LIB_FILES) $libs_2d]]

  ::pin3d::log "Derived 2D platform: $platform_dir_2d"
  ::pin3d::log "Mixed LEF count=[llength $::env(LEF_FILES)] LIB count=[llength $::env(LIB_FILES)]"
}

# ----------------------------------------------------------------------
# Input parsing
# ----------------------------------------------------------------------

proc ::pin3d::is_power_pin_name {pin_name} {
  expr {[string toupper $pin_name] in {"VDD" "VSS" "VPWR" "VGND" "VPB" "VNB" "VNW"}}
}

# Keep the parsed cell map in a single dict so the later flow can pass one
# object around instead of many parallel arrays.
proc ::pin3d::empty_cell_map {} {
  return [dict create \
    base_to_bottom [dict create] \
    base_to_upper [dict create] \
    base_to_bottom_pin_map [dict create] \
    base_to_upper_pin_map [dict create] \
    base_to_bottom_const_pins [dict create] \
    base_to_upper_const_pins [dict create] \
    output_inverters [dict create] \
    base_to_tier_areas [dict create] \
    has_heterogeneous_area_map 0 \
    has_cell_map 0]
}

proc ::pin3d::require_dict {value context} {
  if {[catch {dict size $value}]} {
    utl::error PIN3D 117 "cell map format error: '$context' must be an object."
  }
  return $value
}

proc ::pin3d::require_string {value context} {
  if {$value eq "" || $value eq "null"} {
    utl::error PIN3D 118 "cell map format error: '$context' must be a non-empty string."
  }
  return $value
}

proc ::pin3d::require_pin_map {value context} {
  set mapping [::pin3d::require_dict $value $context]
  dict for {src dst} $mapping {
    if {$src eq "" || $src eq "null" || $dst eq "" || $dst eq "null"} {
      utl::error PIN3D 119 "cell map format error: '$context' entries must be non-empty strings."
    }
  }
  return $mapping
}

proc ::pin3d::parse_const_pins {tier_data context} {
  if {![dict exists $tier_data const_pins]} {
    return [dict create]
  }
  set const_pins [::pin3d::require_dict [dict get $tier_data const_pins] $context]
  dict for {pin value} $const_pins {
    if {$pin eq "" || $pin eq "null" || $value eq "" || $value eq "null"} {
      utl::error PIN3D 120 "cell map format error: '$context' entries must be non-empty strings."
    }
  }
  return $const_pins
}

proc ::pin3d::parse_cell_map {path} {
  if {$path eq ""} {
    ::pin3d::warn "cell map JSON is not set, skip explicit mapping and use suffix fallback."
    return [::pin3d::empty_cell_map]
  }
  if {![file exists $path]} {
    ::pin3d::warn "cell map JSON '$path' not found, skip explicit mapping and use suffix fallback."
    return [::pin3d::empty_cell_map]
  }
  if {[catch {set data [::json_lite::parse_file $path]} err]} {
    utl::error PIN3D 107 "cell map JSON '$path' parse failed: $err"
  }
  if {![::json_lite::dict_exists_path $data cells]} {
    utl::error PIN3D 108 "cell map JSON '$path' missing required 'cells' object."
  }

  set base_to_bottom [dict create]
  set base_to_upper [dict create]
  set base_to_bottom_pin_map [dict create]
  set base_to_upper_pin_map [dict create]
  set base_to_bottom_const_pins [dict create]
  set base_to_upper_const_pins [dict create]
  set output_inverters [dict create]
  set base_to_tier_areas [dict create]
  set has_heterogeneous_area_map 0

  set cells [::pin3d::require_dict [dict get $data cells] cells]
  dict for {cell_key cell_data} $cells {
    set cell_data [::pin3d::require_dict $cell_data "cells.$cell_key"]
    set base_data [::pin3d::require_dict [::json_lite::dict_get_default $cell_data base ""] "cells.$cell_key.base"]
    set bottom [::pin3d::require_dict [::json_lite::dict_get_default $cell_data bottom ""] "cells.$cell_key.bottom"]
    set upper [::pin3d::require_dict [::json_lite::dict_get_default $cell_data upper ""] "cells.$cell_key.upper"]

    set base [::pin3d::require_string [::json_lite::dict_get_default $base_data macro ""] "cells.$cell_key.base.macro"]
    set bottom_macro [::json_lite::dict_get_default $bottom macro ""]
    set upper_macro [::json_lite::dict_get_default $upper macro ""]
    set bottom_macro [::pin3d::require_string $bottom_macro "cells.$cell_key.bottom.macro"]
    set upper_macro [::pin3d::require_string $upper_macro "cells.$cell_key.upper.macro"]
    dict set base_to_bottom $base $bottom_macro
    dict set base_to_upper $base $upper_macro
    dict set base_to_bottom_pin_map $base [::pin3d::require_pin_map \
      [::json_lite::dict_get_default $bottom pin_map ""] "cells.$cell_key.bottom.pin_map"]
    dict set base_to_upper_pin_map $base [::pin3d::require_pin_map \
      [::json_lite::dict_get_default $upper pin_map ""] "cells.$cell_key.upper.pin_map"]

    set bottom_const_pins [::pin3d::parse_const_pins $bottom "cells.$cell_key.bottom.const_pins"]
    if {[dict size $bottom_const_pins] > 0} {
      dict set base_to_bottom_const_pins $base $bottom_const_pins
    }
    set upper_const_pins [::pin3d::parse_const_pins $upper "cells.$cell_key.upper.const_pins"]
    if {[dict size $upper_const_pins] > 0} {
      dict set base_to_upper_const_pins $base $upper_const_pins
    }

    # The target may expose the complement of a base output. Resolve the
    # inverter through this tier's existing cell and pin map.
    foreach die {0 1} tier {upper bottom} view [list $upper $bottom] {
      set extra_area($tier) 0.0
      set pins [::json_lite::dict_get_default $view inverted_outputs {}]
      if {![llength $pins]} { continue }
      set spec [dict get $data output_inverter]
      set inv [dict get $cells [dict get $spec cell] $tier]
      # Budget all potential outputs when orienting partition labels.
      set extra_area($tier) [expr {[llength $pins] * [dict get $inv width] * [dict get $inv height]}]
      set master [dict get $inv macro]
      set input [dict get $inv pin_map [dict get $spec input]]
      set output [dict get $inv pin_map [dict get $spec output]]
      foreach pin $pins {
        if {![dict exists $view pin_map $pin]} {
          error "Unknown inverted output $base/$pin in $tier pin_map"
        }
        dict set output_inverters $die $base $pin [list $master $input $output]
      }
    }

    set bw [::json_lite::try_double [::json_lite::dict_get_default $bottom width ""] ""]
    set bh [::json_lite::try_double [::json_lite::dict_get_default $bottom height ""] ""]
    set uw [::json_lite::try_double [::json_lite::dict_get_default $upper width ""] ""]
    set uh [::json_lite::try_double [::json_lite::dict_get_default $upper height ""] ""]
    if {$bw ne "" && $bh ne "" && $uw ne "" && $uh ne ""} {
      set bottom_area [expr {$bw * $bh + $extra_area(bottom)}]
      set upper_area [expr {$uw * $uh + $extra_area(upper)}]
      dict set base_to_tier_areas $base [list $bottom_area $upper_area]
      if {$bottom_macro ne $upper_macro || abs($bottom_area - $upper_area) > 1.0e-12} {
        set has_heterogeneous_area_map 1
      }
    }
  }

  return [dict create \
    base_to_bottom $base_to_bottom \
    base_to_upper $base_to_upper \
    base_to_bottom_pin_map $base_to_bottom_pin_map \
    base_to_upper_pin_map $base_to_upper_pin_map \
    base_to_bottom_const_pins $base_to_bottom_const_pins \
    base_to_upper_const_pins $base_to_upper_const_pins \
    output_inverters $output_inverters \
    base_to_tier_areas $base_to_tier_areas \
    has_heterogeneous_area_map $has_heterogeneous_area_map \
    has_cell_map 1]
}

# ----------------------------------------------------------------------
# ODB inspection and partition orientation
# ----------------------------------------------------------------------

proc ::pin3d::collect_block_context {block} {
  set insts {}
  set norm_to_inst [dict create]
  set norm_to_base [dict create]
  foreach inst [::odb::dbBlock_getInsts $block] {
    lappend insts $inst
    set inst_name [$inst getName]
    set inst_norm [::pin3d::normalize_name $inst_name]
    set master_name [[ $inst getMaster ] getName]
    dict set norm_to_inst $inst_norm $inst
    dict set norm_to_base $inst_norm [::pin3d::strip_tier_suffix $master_name]
  }
  set top_pins [dict create]
  foreach bterm [::odb::dbBlock_getBTerms $block] {
    dict set top_pins [::pin3d::normalize_name [$bterm getName]] 1
  }
  return [dict create \
    insts $insts \
    norm_to_inst $norm_to_inst \
    norm_to_base $norm_to_base \
    top_pins $top_pins]
}

proc ::pin3d::swap_partition_labels {part_map} {
  set swapped [dict create]
  dict for {name die} $part_map {
    if {$die ni {"0" "1"}} {
      dict set swapped $name $die
    } elseif {$die eq "0"} {
      dict set swapped $name 1
    } else {
      dict set swapped $name 0
    }
  }
  return $swapped
}

proc ::pin3d::choose_partition_orientation_by_area {part_map norm_to_base base_to_tier_areas has_heterogeneous_area_map} {
  if {[dict size $part_map] == 0 || !$has_heterogeneous_area_map || [dict size $base_to_tier_areas] == 0} {
    ::pin3d::log "Keep original partition labels: no usable heterogeneous map-based area data."
    return $part_map
  }

  set original_upper_area 0.0
  set original_bottom_area 0.0
  set swapped_upper_area 0.0
  set swapped_bottom_area 0.0
  set mapped_count 0
  set skipped_count 0

  dict for {name die} $part_map {
    if {$die ni {"0" "1"}} {
      incr skipped_count
      continue
    }
    if {![dict exists $norm_to_base $name]} {
      incr skipped_count
      continue
    }
    set base [dict get $norm_to_base $name]
    if {![dict exists $base_to_tier_areas $base]} {
      incr skipped_count
      continue
    }
    lassign [dict get $base_to_tier_areas $base] bottom_area upper_area
    incr mapped_count

    if {$die eq "0"} {
      set original_upper_area [expr {$original_upper_area + $upper_area}]
      set swapped_bottom_area [expr {$swapped_bottom_area + $bottom_area}]
    } else {
      set original_bottom_area [expr {$original_bottom_area + $bottom_area}]
      set swapped_upper_area [expr {$swapped_upper_area + $upper_area}]
    }
  }

  if {$mapped_count == 0} {
    ::pin3d::log "Keep original partition labels: no instances matched usable map-based area data."
    return $part_map
  }

  set original_max_area [expr {($original_upper_area > $original_bottom_area) ? $original_upper_area : $original_bottom_area}]
  set swapped_max_area [expr {($swapped_upper_area > $swapped_bottom_area) ? $swapped_upper_area : $swapped_bottom_area}]
  ::pin3d::log [format "Partition orientation area estimate: mapped=%d skipped=%d; original upper=%.6f bottom=%.6f max=%.6f; swapped upper=%.6f bottom=%.6f max=%.6f" \
    $mapped_count $skipped_count $original_upper_area $original_bottom_area $original_max_area \
    $swapped_upper_area $swapped_bottom_area $swapped_max_area]

  if {$swapped_max_area + 1.0e-12 < $original_max_area} {
    ::pin3d::log "Selected swapped partition orientation: label 0 -> bottom, label 1 -> upper."
    return [::pin3d::swap_partition_labels $part_map]
  }

  ::pin3d::log "Selected original partition orientation: label 0 -> upper, label 1 -> bottom."
  return $part_map
}

# Homogeneous libraries cannot use tier-area estimates, so fall back to the
# Python-compatible "pin-heavier cluster stays on bottom" heuristic.
proc ::pin3d::choose_partition_orientation_by_pins {part_map top_pins} {
  if {[dict size $part_map] == 0 || [dict size $top_pins] == 0} {
    ::pin3d::log "Keep original partition labels: no DEF top-level pins found for homogeneous pin-based orientation."
    return $part_map
  }

  set pin_count_0 0
  set pin_count_1 0
  set skipped_count 0
  dict for {name die} $part_map {
    if {![dict exists $top_pins $name]} {
      continue
    }
    if {$die eq "0"} {
      incr pin_count_0
    } elseif {$die eq "1"} {
      incr pin_count_1
    } else {
      incr skipped_count
    }
  }

  set total_pins [expr {$pin_count_0 + $pin_count_1}]
  if {$total_pins == 0} {
    ::pin3d::log "Keep original partition labels: no partitioned top-level pins matched DEF PINS."
    return $part_map
  }

  ::pin3d::log "Homogeneous pin-based orientation estimate: partition0_pins=$pin_count_0 partition1_pins=$pin_count_1 skipped=$skipped_count"
  if {$pin_count_0 > $pin_count_1} {
    ::pin3d::log "Selected swapped partition orientation: pin-heavier cluster moved to bottom tier."
    return [::pin3d::swap_partition_labels $part_map]
  }
  if {$pin_count_1 > $pin_count_0} {
    ::pin3d::log "Selected original partition orientation: pin-heavier cluster already on bottom tier."
  } else {
    ::pin3d::log "Keep original partition labels: homogeneous pin counts tie."
  }
  return $part_map
}

proc ::pin3d::choose_partition_orientation {part_map cell_map norm_to_base top_pins} {
  set adjusted_part_map [::pin3d::choose_partition_orientation_by_area \
    $part_map \
    $norm_to_base \
    [dict get $cell_map base_to_tier_areas] \
    [dict get $cell_map has_heterogeneous_area_map]]

  if {![dict get $cell_map has_heterogeneous_area_map] || [dict size [dict get $cell_map base_to_tier_areas]] == 0} {
    set adjusted_part_map [::pin3d::choose_partition_orientation_by_pins $adjusted_part_map $top_pins]
  }
  return $adjusted_part_map
}

# ----------------------------------------------------------------------
# Instance remapping and reconnection
# ----------------------------------------------------------------------

proc ::pin3d::target_master_name {base die cell_map stats_var} {
  upvar 1 $stats_var stats
  if {![dict get $cell_map has_cell_map]} {
    dict incr stats fallback_count
    if {$die eq "0"} {
      return "${base}_upper"
    }
    return "${base}_bottom"
  }
  if {$die eq "0"} {
    set explicit [::json_lite::dict_get_default [dict get $cell_map base_to_upper] $base ""]
    if {$explicit ne ""} {
      return $explicit
    }
    utl::error PIN3D 121 "cell map missing upper.macro for base cell '$base'."
  }
  set explicit [::json_lite::dict_get_default [dict get $cell_map base_to_bottom] $base ""]
  if {$explicit ne ""} {
    return $explicit
  }
  utl::error PIN3D 122 "cell map missing bottom.macro for base cell '$base'."
}

proc ::pin3d::target_pin_name {base die old_pin cell_map inst_name} {
  if {![dict get $cell_map has_cell_map]} {
    return $old_pin
  }
  if {$die eq "0"} {
    set pin_maps [dict get $cell_map base_to_upper_pin_map]
    set tier upper
  } else {
    set pin_maps [dict get $cell_map base_to_bottom_pin_map]
    set tier bottom
  }
  if {![dict exists $pin_maps $base]} {
    utl::error PIN3D 123 "cell map missing $tier.pin_map for base cell '$base'."
  }
  set pin_map [dict get $pin_maps $base]
  if {[dict exists $pin_map $old_pin]} {
    return [dict get $pin_map $old_pin]
  }
  if {[regexp {^(.+)(\[[^\]]+\])$} $old_pin -> bus_base bus_index] && [dict exists $pin_map $bus_base]} {
    return "[dict get $pin_map $bus_base]$bus_index"
  }
  utl::error PIN3D 124 "cell map missing $tier pin mapping for base cell '$base' pin '$old_pin' on instance '$inst_name'."
}

proc ::pin3d::tier_const_pins {base die cell_map} {
  if {![dict get $cell_map has_cell_map]} {
    return [dict create]
  }
  if {$die eq "0"} {
    return [::json_lite::dict_get_default [dict get $cell_map base_to_upper_const_pins] $base [dict create]]
  }
  return [::json_lite::dict_get_default [dict get $cell_map base_to_bottom_const_pins] $base [dict create]]
}

proc ::pin3d::record_instance_const_pins {const_bindings_var inst_name const_pins connected_targets} {
  upvar 1 $const_bindings_var const_bindings
  if {[dict size $const_pins] == 0} {
    return
  }
  set missing [dict create]
  dict for {pin value} $const_pins {
    if {![dict exists $connected_targets $pin]} {
      dict set missing $pin $value
    }
  }
  if {[dict size $missing] > 0} {
    dict set const_bindings [::pin3d::normalize_name $inst_name] $missing
  }
}

proc ::pin3d::index_instance_iterms {inst} {
  set by_name [dict create]
  foreach iterm [$inst getITerms] {
    dict set by_name [[$iterm getMTerm] getName] $iterm
  }
  return $by_name
}

proc ::pin3d::lookup_target_master {db target_master_name cache_var} {
  upvar 1 $cache_var cache
  if {![dict exists $cache $target_master_name]} {
    set target_master [::odb::dbDatabase_findMaster $db $target_master_name]
    dict set cache $target_master_name $target_master
  }
  return [dict get $cache $target_master_name]
}

# Keep the original net (including top ports and all loads) on the
# positive side. Only the driver and the new inverter share a private net.
proc ::pin3d::connect_inverted_output {block db driver net spec serial_var} {
  upvar 1 $serial_var serial
  lassign $spec master input output
  set target [$db findMaster $master]
  if {$target eq "NULL" || [[$driver getMTerm] getIoType] ne "OUTPUT"} {
    error "Invalid inverter $master or non-output driver on [$net getName]"
  }
  while {1} {
    set stem "PIN3D_inv_[incr serial]"
    if {[$block findInst $stem] eq "NULL" && [$block findNet $stem] eq "NULL"
        && [$block findInst "${stem}_net"] eq "NULL" && [$block findNet "${stem}_net"] eq "NULL"} { break }
  }
  set inv [odb::dbInst_create $block $target $stem]
  set a [$inv findITerm $input]
  set y [$inv findITerm $output]
  if {$a eq "NULL" || $y eq "NULL" || [[$a getMTerm] getIoType] ne "INPUT"
      || [[$y getMTerm] getIoType] ne "OUTPUT"} {
    error "Invalid inverter pins $master ($input -> $output)"
  }
  set internal [odb::dbNet_create $block "${stem}_net"]
  $driver connect $internal
  $a connect $internal
  $y connect $net
}

proc ::pin3d::replace_partitioned_instances {block db insts part_map cell_map norm_to_inst tie_masters} {
  set ties {}
  set stats [dict create upper_count 0 bottom_count 0 fallback_count 0 ignored_partition_names 0 total_partition_names [dict size $part_map]]
  set const_bindings [dict create]
  set target_master_cache [dict create]

  set ignored 0
  dict for {name die} $part_map {
    if {![dict exists $norm_to_inst $name]} {
      incr ignored
    }
  }
  dict set stats ignored_partition_names $ignored

  dict set stats total_instances [llength $insts]
  dict set stats replaced_instances 0
  dict set stats output_inverters 0
  set inv_serial 0

  foreach inst $insts {
    set inst_name [$inst getName]
    set inst_norm [::pin3d::normalize_name $inst_name]
    set die [dict get $part_map $inst_norm]

    set old_master [$inst getMaster]
    set old_master_name [$old_master getName]
    set base [::pin3d::strip_tier_suffix $old_master_name]
    set target_master_name [::pin3d::target_master_name $base $die $cell_map stats]
    set target_master [::pin3d::lookup_target_master $db $target_master_name target_master_cache]
    if {$target_master eq "" || $target_master eq "NULL"} {
      utl::error PIN3D 109 "Target master '$target_master_name' not found for instance '$inst_name'."
    }

    set pin_to_net [dict create]
    foreach iterm [$inst getITerms] {
      set net [$iterm getNet]
      if {$net eq "" || $net eq "NULL"} {
        continue
      }
      set pin_name [[$iterm getMTerm] getName]
      dict set pin_to_net $pin_name $net
    }

    set loc [$inst getLocation]
    set orient [$inst getOrient]
    set placement_status [$inst getPlacementStatus]
    set source_type [::odb::dbInst_getSourceType $inst]
    set region [::odb::dbInst_getRegion $inst]
    set group [::odb::dbInst_getGroup $inst]

    variable tmp_inst_idx
    incr tmp_inst_idx
    set tmp_name [format "__pin3d_tmp_%d__" $tmp_inst_idx]
    set new_inst [::odb::dbInst_create $block $target_master $tmp_name]
    if {$new_inst eq "" || $new_inst eq "NULL"} {
      utl::error PIN3D 110 "Failed to create replacement instance for '$inst_name'."
    }

    if {[llength $loc] == 2} {
      ::odb::dbInst_setLocation $new_inst [lindex $loc 0] [lindex $loc 1]
    }
    catch {::odb::dbInst_setOrient $new_inst $orient}
    catch {::odb::dbInst_setPlacementStatus $new_inst $placement_status}
    catch {::odb::dbInst_setSourceType $new_inst $source_type}
    if {$region ne "" && $region ne "NULL"} {
      catch {::odb::dbRegion_addInst $region $new_inst}
    }
    if {$group ne "" && $group ne "NULL"} {
      catch {::odb::dbGroup_addInst $group $new_inst}
    }

    set connected_targets [dict create]
    set const_pins [::pin3d::tier_const_pins $base $die $cell_map]
    set new_iterms [::pin3d::index_instance_iterms $new_inst]
    dict for {old_pin net} $pin_to_net {
      set new_pin [::pin3d::target_pin_name $base $die $old_pin $cell_map $inst_name]
      if {[dict exists $connected_targets $new_pin]} {
        utl::error PIN3D 111 "Duplicate target pin '$new_pin' while reconnecting '$inst_name'."
      }
      if {![dict exists $new_iterms $new_pin]} {
        utl::error PIN3D 112 "Target pin '$new_pin' not found on master '$target_master_name' for instance '$inst_name'."
      }
      set new_iterm [dict get $new_iterms $new_pin]
      if {[dict exists $cell_map output_inverters $die $base $old_pin]} {
        set spec [dict get $cell_map output_inverters $die $base $old_pin]
        ::pin3d::connect_inverted_output $block $db $new_iterm $net $spec inv_serial
        dict incr stats output_inverters
        dict incr stats total_instances
        dict incr stats [lindex {upper_count bottom_count} $die]
      } else {
        $new_iterm connect $net
      }
      dict set connected_targets $new_pin 1
    }
    ::pin3d::record_instance_const_pins const_bindings $inst_name $const_pins $connected_targets

    if {$die eq "0"} {
      dict incr stats upper_count
    } else {
      dict incr stats bottom_count
    }

    ::odb::dbInst_destroy $inst
    $new_inst rename $inst_name
    if {[dict exists $tie_masters $target_master_name]} { lappend ties $new_inst }
    dict incr stats replaced_instances
  }

  dict set stats extra_pin_injection_count [dict size $const_bindings]
  return [dict create stats $stats const_bindings $const_bindings ties $ties]
}

# ----------------------------------------------------------------------
# Verilog post-processing
# ----------------------------------------------------------------------

proc ::pin3d::split_verilog_statements {text} {
  set spans {}
  set depth 0
  set in_str 0
  set esc 0
  set start 0
  set n [string length $text]
  for {set i 0} {$i < $n} {incr i} {
    set ch [string index $text $i]
    if {$in_str} {
      if {$esc} {
        set esc 0
      } elseif {$ch eq "\\"} {
        set esc 1
      } elseif {$ch eq "\""} {
        set in_str 0
      }
      continue
    }
    switch -- $ch {
      "\"" { set in_str 1 }
      "("  { incr depth }
      ")"  { if {$depth > 0} { incr depth -1 } }
      ";"  {
        if {$depth == 0} {
          lappend spans [list $start [expr {$i + 1}]]
          set start [expr {$i + 1}]
        }
      }
    }
  }
  if {$start < $n} {
    lappend spans [list $start $n]
  }
  return $spans
}

proc ::pin3d::append_const_ports_instance {stmt const_pins} {
  if {[dict size $const_pins] == 0} {
    return $stmt
  }

  set existing {}
  set search_idx 0
  while {[regexp -indices -start $search_idx {\.\s*([A-Za-z_][A-Za-z0-9_$]*)\s*\(} $stmt match_idx pin_idx]} {
    lappend existing [string range $stmt [lindex $pin_idx 0] [lindex $pin_idx 1]]
    set search_idx [expr {[lindex $match_idx 1] + 1}]
  }

  set missing [dict create]
  dict for {pin value} $const_pins {
    if {[lsearch -exact $existing $pin] < 0} {
      dict set missing $pin $value
    }
  }
  if {[dict size $missing] == 0} {
    return $stmt
  }

  set pos [string last ");" $stmt]
  if {$pos < 0} {
    return $stmt
  }

  set prefix [string range $stmt 0 [expr {$pos - 1}]]
  set line_start [expr {[string last "\n" $prefix] + 1}]
  set indent "  "
  if {$line_start >= 0 && $line_start < [string length $prefix]} {
    set tail [string range $prefix $line_start end]
    if {[regexp {^(\s*)} $tail -> spaces]} {
      set indent $spaces
    }
  }

  set insert_text ""
  dict for {pin value} $missing {
    append insert_text ",\n${indent}.${pin}(${value})"
  }
  return "[string range $stmt 0 [expr {$pos - 1}]]$insert_text[string range $stmt $pos end]"
}

proc ::pin3d::patch_verilog_const_pins {path const_bindings} {
  if {[dict size $const_bindings] == 0} {
    return 0
  }
  set fh [open $path r]
  set text [read $fh]
  close $fh

  set out ""
  set last 0
  set patched 0
  foreach span [::pin3d::split_verilog_statements $text] {
    lassign $span start end
    if {$start > $last} {
      append out [string range $text $last [expr {$start - 1}]]
    }
    set stmt [string range $text $start [expr {$end - 1}]]
    set last $end

    if {[regexp -expanded -lineanchor {(?xs)
        ^\s*
        \S+
        \s+
        (?:\#\s*\([^;]*\)\s+)?
        ((?:\\\S+)|(?:[A-Za-z_][A-Za-z0-9_$]*))
        \s*\(
      } $stmt -> inst_tok]} {
      set inst_norm [::pin3d::normalize_name $inst_tok]
      if {[dict exists $const_bindings $inst_norm]} {
        set stmt2 [::pin3d::append_const_ports_instance $stmt [dict get $const_bindings $inst_norm]]
        if {$stmt2 ne $stmt} {
          incr patched
        }
        append out $stmt2
        continue
      }
    }
    append out $stmt
  }
  if {$last < [string length $text]} {
    append out [string range $text $last end]
  }

  set fh [open $path w]
  puts -nonewline $fh $out
  close $fh
  return $patched
}

# When Yosys preserves hierarchy, OpenROAD can reopen the placed seed more
# reliably from DEF than from the escaped instance names in Verilog.
proc ::pin3d::netlist_has_hier_instance_names {path} {
  if {![file exists $path]} {
    return 0
  }
  set fh [open $path r]
  set found 0
  while {[gets $fh line] >= 0} {
    if {[regexp {^\s*\S+\s+\\\S*/\S*\s*\(} $line]} {
      set found 1
      break
    }
  }
  close $fh
  return $found
}

# Pair the same logic value across dies. Heterogeneous cells may have
# unrelated names and output pins. IDs 0/1 here are already oriented.
proc ::pin3d::tie_master_pairs {specs} {
  if {[llength $specs] != 4} { error "Expected upper/bottom tie-high and tie-low cells" }
  set pairs {}
  foreach {upper bottom} $specs {
    foreach spec [list $upper $bottom] {
      if {[llength $spec] != 2} { error "Invalid tie cell and output pin: '$spec'" }
    }
    dict set pairs [lindex $upper 0] [list 0 [lindex $upper 1] {*}$bottom]
    dict set pairs [lindex $bottom 0] [list 1 [lindex $bottom 1] {*}$upper]
  }
  return $pairs
}

# Collect only signal loads. A second driver or an unknown assignment
# makes a split ambiguous, so stop before exporting a partial checkpoint.
proc ::pin3d::tie_loads {net driver parts} {
  set loads {0 {} 1 {}}
  foreach pin [$net getITerms] {
    if {$pin eq $driver} { continue }
    if {[[$pin getMTerm] getIoType] ne "INPUT"} {
      error "Unexpected driver or bidirectional pin on tie net [$net getName]"
    }
    set name [::pin3d::normalize_name [[$pin getInst] getName]]
    dict lappend loads [dict get $parts $name] $pin
  }
  foreach port [$net getBTerms] {
    if {[$port getIoType] ne "OUTPUT"} {
      error "Unexpected input or bidirectional port on tie net [$net getName]"
    }
    set name [::pin3d::normalize_name [$port getName]]
    dict lappend loads [dict get $parts $name] $port
  }
  return $loads
}

# Moving a tie keeps the original net. A mixed fanout needs exactly one
# extra driver and net. Leave new instances unplaced for the 3D placer.
proc ::pin3d::localize_ties {block db ties pairs parts stats_var} {
  upvar 1 $stats_var stats
  set moved 0
  set copied 0
  set reconnected 0
  set serial 0
  foreach inst $ties {
    set name [$inst getName]
    lassign [dict get $pairs [[$inst getMaster] getName]] side pin master output
    set driver [$inst findITerm $pin]
    if {$driver eq "NULL" || [[$driver getMTerm] getIoType] ne "OUTPUT"} {
      error "Invalid tie output $name/$pin"
    }
    set net [$driver getNet]
    if {$net eq "NULL"} { continue }
    set loads [::pin3d::tie_loads $net $driver $parts]
    set other [expr {1 - $side}]
    set remote [dict get $loads $other]
    if {![llength $remote]} { continue }

    set from [lindex {upper bottom} $side]
    set to [lindex {upper bottom} $other]
    set target [$db findMaster $master]
    if {$target eq "NULL"} { error "Missing $to tie master $master for $name" }
    while {1} {
      set stem "PIN3D_tie_${to}_[incr serial]"
      if {[$block findInst $stem] eq "NULL" && [$block findNet "${stem}_net"] eq "NULL"} { break }
    }
    set peer [odb::dbInst_create $block $target $stem]
    set new_driver [$peer findITerm $output]
    if {$new_driver eq "NULL" || [[$new_driver getMTerm] getIoType] ne "OUTPUT"} {
      error "Invalid tie output $master/$output"
    }
    set count [llength $remote]
    set local_count [llength [dict get $loads $side]]
    if {$local_count == 0} {
      odb::dbInst_destroy $inst
      $peer rename $name
      $new_driver connect $net
      set driver $new_driver
      set side $other
      set local_count $count
      dict incr stats "${from}_count" -1
      incr moved
      ::pin3d::log "Tie move: $name $from -> $to master=$master net=[$net getName] loads=$count"
    } else {
      set local_net [odb::dbNet_create $block "${stem}_net"]
      $new_driver connect $local_net
      foreach load $remote {
        $load disconnect
        $load connect $local_net
      }
      if {[llength [dict get [::pin3d::tie_loads $local_net $new_driver $parts] $other]] != $count} {
        error "Incomplete tie reconnection on [$local_net getName]"
      }
      incr copied
      incr reconnected $count
      ::pin3d::log "Tie copy: $name ($from) -> $stem ($to) master=$master net=[$net getName] -> [$local_net getName] loads=$count"
    }
    dict incr stats "${to}_count"
    set final [::pin3d::tie_loads $net $driver $parts]
    if {[llength [dict get $final [expr {1 - $side}]]] || [llength [dict get $final $side]] != $local_count} {
      error "Tie load count or tier mismatch on [$net getName]"
    }
  }
  dict set stats tie_cells [llength $ties]
  dict incr stats total_instances $copied
  dict set stats ties_moved $moved
  dict set stats ties_copied $copied
  dict set stats pins_reconnected $reconnected
  ::pin3d::log "Tie mapping: checked=[llength $ties] moved=$moved copied=$copied reconnected=$reconnected"
}

proc ::pin3d::write_outputs {run_inputs const_bindings stats_var} {
  upvar 1 $stats_var stats

  set def_out [dict get $run_inputs def_out]
  set v_out [dict get $run_inputs v_out]
  log_cmd write_def $def_out
  log_cmd write_verilog $v_out
  dict set stats extra_pin_injection_count [::pin3d::patch_verilog_const_pins $v_out $const_bindings]
}

# Both fresh partitions and imported checkpoints use the same orientation,
# master replacement, pin reconnection and export code.
proc ::pin3d::map_and_write {run_inputs part_map cell_map tie_specs} {
  set db [ord::get_db]
  set block [ord::get_db_block]
  if {$db eq "NULL" || $block eq "NULL"} {
    utl::error PIN3D 116 "OpenROAD database is not initialized."
  }

  set block_context [::pin3d::collect_block_context $block]
  set insts [dict get $block_context insts]
  set norm_to_inst [dict get $block_context norm_to_inst]
  set norm_to_base [dict get $block_context norm_to_base]
  set top_pins [dict get $block_context top_pins]

  # A stale partition would leave unsuffixed 2D cells in the exported 3D
  # netlist. Reject it before replacing any instances or publishing files.
  set missing {}
  foreach name [dict keys $norm_to_inst] {
    if {![dict exists $part_map $name]} { lappend missing $name }
  }
  if {[llength $missing]} {
    error "Missing [llength $missing] instances in [dict get $run_inputs partition_path]: [lrange $missing 0 7]. Rerun ord-tier-partition on this 2D checkpoint."
  }

  # Orient the partition labels, replace masters and reconnect pins.
  set adjusted_part_map [::pin3d::choose_partition_orientation $part_map $cell_map $norm_to_base $top_pins]
  # Orientation is a global label choice, not a per-instance reassignment.
  if {![llength $insts]} { error "Cannot map an empty design" }
  set first [::pin3d::normalize_name [[lindex $insts 0] getName]]
  set swapped [expr {[dict get $part_map $first] != [dict get $adjusted_part_map $first]}]
  set label0 [expr {$swapped ? "bottom" : "upper"}]
  set label1 [expr {$swapped ? "upper" : "bottom"}]
  ::pin3d::log "Partition orientation: 0=$label0 1=$label1 swapped=$swapped"
  set tie_masters [::pin3d::tie_master_pairs $tie_specs]
  set replace_result [::pin3d::replace_partitioned_instances $block $db $insts \
    $adjusted_part_map $cell_map $norm_to_inst $tie_masters]
  set stats [dict get $replace_result stats]
  dict set stats implementation tcl
  dict set stats labels_swapped $swapped
  # Repair constants only after all sink masters and their pin names are final.
  ::pin3d::localize_ties $block $db [dict get $replace_result ties] $tie_masters $adjusted_part_map stats
  set const_bindings [dict get $replace_result const_bindings]
  # Write the mapped design and patch extra constant pins in Verilog.
  ::pin3d::write_outputs $run_inputs $const_bindings stats

  ::pin3d::log [format "Summary: total_instances=%d replaced=%d upper=%d bottom=%d fallback=%d extra_pin_injections=%d ignored_partition_names=%d output_inverters=%d" \
    [dict get $stats total_instances] \
    [dict get $stats replaced_instances] \
    [dict get $stats upper_count] \
    [dict get $stats bottom_count] \
    [dict get $stats fallback_count] \
    [dict get $stats extra_pin_injection_count] \
    [dict get $stats ignored_partition_names] \
    [dict get $stats output_inverters]]
  return $stats
}
