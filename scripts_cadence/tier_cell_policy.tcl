# This script was written and developed by Zhiyu Zheng at Fudan University; however, the underlying
# commands and reports are copyrighted by Cadence. We thank Cadence for
# granting permission to share our research to help promote and foster the next
# generation of innovators.
# ==========================================
# tier_cell_policy.tcl | Configure the active tier's libraries and net mask.
# apply_tier_policy selects PLACE_SITE, tie cells and supplies. Each physical
# stage explicitly rebuilds rows and resets halos after choosing its tier.
# ==========================================
source [file join [file dirname [info script]] .. util tier_options.tcl]
source $::env(CADENCE_SCRIPTS_DIR)/place_macro_util.tcl
source $::env(CADENCE_SCRIPTS_DIR)/tier_classification.tcl

proc _as_list {envname} {
  if {[info exists ::env($envname)] && $::env($envname) ne ""} {
    return $::env($envname)
  }
  return {}
}

proc _env_or {envname default} {
  if {[info exists ::env($envname)] && $::env($envname) ne ""} {
    return $::env($envname)
  }
  return $default
}

# Compatible set_dont_use (recognized by Innovus/Encounter/Genus)
proc _set_dont_use {cells {flag true}} {
  foreach c $cells {
    if {[catch {set_dont_use $c $flag} message]} {
      if {!$flag} { error $message }
      set_dont_use $c
    }
    puts "set_dont_use $c"
  }
}

# Expand wildcard names into lib cell objects/names, robustly for Common UI
proc _expand_libcells {patterns} {
  set out {}
  foreach p $patterns {
    if {![catch {set hits [get_lib_cells $p]}]} {
      if {[llength $hits] > 0} {
        foreach h $hits {
          if {[catch {set name [get_object_name $h]} err]} {
             if {[catch {set name [get_property $h name]} err2]} {
                set name $h
             }
          }
          lappend out $name
        }
        continue
      }
    }
    lappend out $p
  }
  return [lsort -unique $out]
}

# PDN parks fixed macros until cutRow has finished on the other tier.
proc cds_hide_pdn_tier {tier} {
  # A runtime class change alone leaves fixed blocks in cutRow's way.
  # Keep their coordinates in DBU and check them when restoring the view.
  set fixed_macros {}
  foreach inst [pmu::get_tier_macro_insts $tier] {
    if {[dbGet $inst.pStatus] eq "fixed"} {
      dict set fixed_macros $inst [list [dbGet -d $inst.pt] [dbGet $inst.orient]]
    }
  }
  try {
    foreach inst [dict keys $fixed_macros] { dbSet $inst.pStatus unplaced }
    set classes [cds_cover_tier_masters $tier]
  } on error {message options} {
    foreach inst [dict keys $fixed_macros] { dbSet $inst.pStatus fixed }
    return -options $options $message
  }
  return [dict create classes $classes macros $fixed_macros]
}

# Innovus derives baseClass from subClass. Preserve each original subclass,
# including block, tie and filler variants, across PDN and placement passes.
proc cds_cover_tier_masters {tier} {
  set originals {}
  foreach master [dbGet -e -p head.libCells.name "*_$tier"] {
    set class [dbGet $master.subClass]
    if {$class ne "cover"} {
      dict lappend originals $class $master
    }
  }
  try {
    dict for {class masters} $originals {
      dbSet $masters.subClass cover
      if {[lsort -unique [dbGet $masters.subClass]] ne "cover"} {
        error "Cannot switch $tier masters from $class to COVER"
      }
    }
  } on error {message options} {
    cds_restore_tier_masters $originals
    return -options $options $message
  }
  puts "INFO(CDS): COVER tier=$tier original classes=[dict keys $originals]"
  return $originals
}

proc cds_restore_tier_masters {originals} {
  dict for {class masters} $originals {
    dbSet $masters.subClass $class
    if {[lsort -unique [dbGet $masters.subClass]] ne [list $class]} {
      error "Cannot restore masters to $class"
    }
  }
}

proc cds_restore_pdn_tier {saved_view} {
  cds_restore_tier_masters [dict get $saved_view classes]
  dict for {inst geometry} [dict get $saved_view macros] {
    dbSet $inst.pStatus fixed
    if {[dbGet $inst.pStatus] ne "fixed" ||
        [list [dbGet -d $inst.pt] [dbGet $inst.orient]] ne $geometry} {
      error "PDN changed fixed macro [dbGet $inst.name]"
    }
  }
}

# Rebuild from the unchanged die, never from the previous tier's snapped
# core. Upper and bottom sites can have different widths and row heights.
proc rebuild_rows_for_site {site_name tier {core_margin ""}} {
  if {$site_name eq ""} { error "Missing placement site for $tier" }
  if {$core_margin eq ""} { set core_margin [_get CORE_MARGIN 0] }
  set die [lindex [dbGet -d top.fPlan.box] 0]
  set box [cds::row_box $site_name $die $core_margin]
  cds::log_cmd deleteRow -all
  cds::log_cmd createRow -noCheck -site $site_name -area $box
  return $box
}

# ------------------------------------------------------------
# Lock instances by master suffix. Net restrictions are handled separately.
#   suffix: "*_upper" or "*_bottom"
# ------------------------------------------------------------
proc set_dont_touch_by_ref_suffix {suffix args} {
  array set opt {
    -quiet      0
  }
  if {([llength $args] % 2) != 0} {
    error "set_dont_touch_by_ref_suffix: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} { error "set_dont_touch_by_ref_suffix: unknown option $k" }
    set opt($k) $v
  }

  set inst_db [dbGet -e -p2 top.insts.cell.name $suffix]
  if {![llength $inst_db]} { return }
  # Use DB pointers so bracketed and escaped instance names remain literal.
  dbSet $inst_db.dontTouch true
  if {!$opt(-quiet)} {
    puts "INFO: dont_touch: locked [llength $inst_db] cells (ref suffix '$suffix')."
  }
}

# ------------------------------------------------------------
# Helper:
# Return three flags for a net:
#   has_upper   : connected to at least one upper-tier object
#   has_bottom  : connected to at least one bottom-tier object
#   has_unknown : connected to at least one object with unknown tier
#
# IMPORTANT:
#   Use "dbGet -e" to avoid counting "0x0" as a real object.
# ------------------------------------------------------------
proc _net_tier_presence {net_ptr} {
  lassign [tier_net_presence_counts $net_ptr] upper_count bottom_count unknown_count
  return [list [expr {$upper_count > 0}] [expr {$bottom_count > 0}] [expr {$unknown_count > 0}]]
}

# ------------------------------------------------------------
# Net-class strategy:
#   upper_only : upper-tier objects only
#   bottom_only: bottom-tier objects only
#   mixed      : both upper-tier and bottom-tier objects, still optimizable
#   unknown    : any net with unknown-tier connectivity, kept locked
# ------------------------------------------------------------
proc _net_optimization_class {net_ptr} {
  lassign [_net_tier_presence $net_ptr] has_upper has_bottom has_unknown

  if {$has_unknown} {
    return "unknown"
  }
  if {$has_upper && $has_bottom} {
    return "mixed"
  }
  if {$has_upper} {
    return "upper_only"
  }
  if {$has_bottom} {
    return "bottom_only"
  }
  return "ignore"
}

proc _net_class_is_unlocked {allow_net klass} {
  switch -- $allow_net {
    all { return 1 }
    upper_only {
      return [expr {$klass eq "upper_only" || $klass eq "mixed"}]
    }
    bottom_only {
      return [expr {$klass eq "bottom_only" || $klass eq "mixed"}]
    }
    default {
      error "Unexpected allow_net class '$allow_net'"
    }
  }
}

proc _lock_state_name {lock_net} {
  if {$lock_net} {
    return "locked"
  }
  return "unlocked"
}

# Use Innovus DB objects for both operations. Bus names are Tcl patterns
# and optDesign may change the name of a surviving net.
proc _set_tier_net_lock {net flag} {
  dbSet $net.dontTouch $flag
  if {bool([dbGet $net.dontTouch]) != bool($flag)} {
    error "Failed to set dontTouch=$flag on [dbGet $net.name]"
  }
}

# Only restore locks acquired by this pass. Do not dereference an object
# removed during optimization or resolve its old name to a replacement net.
proc _release_tier_net_locks {locks} {
  if {![llength $locks]} { return }
  set live {}
  foreach net [dbGet -e top.nets] { dict set live $net 1 }
  set removed 0
  set failures {}
  foreach net $locks {
    if {![dict exists $live $net]} {
      incr removed
      continue
    }
    if {[catch {_set_tier_net_lock $net false} msg]} { lappend failures $msg }
  }
  if {$removed} { puts "INFO(CDS): Temporary net objects removed during optimization: $removed" }
  if {[llength $failures]} { error "Cannot release placement locks: $failures" }
}

proc _apply_net_class_optimization_mask {active_class quiet} {
  array set stats {
    upper_only_locked 0
    upper_only_unlocked 0
    bottom_only_locked 0
    bottom_only_unlocked 0
    mixed_locked 0
    mixed_unlocked 0
    unknown_locked 0
    unknown_unlocked 0
  }
  set ignore_cnt 0
  set fail_cnt 0
  set added_locks {}

  foreach n [dbGet -e top.nets] {
    if {[dbGet $n.isPwrOrGnd]} {
      continue
    }

    set klass [_net_optimization_class $n]
    if {$klass eq "ignore"} {
      incr ignore_cnt
      continue
    }

    set unlock_net [_net_class_is_unlocked $active_class $klass]
    set lock_net [expr {!$unlock_net}]

    # Preserve incoming constraints. Only these new locks may be released
    # when the next tier runs in this same database.
    if {[dbGet $n.dontTouch] in {true 1}} {
      set lock_net 1
    } elseif {$lock_net} {
      if {[catch {_set_tier_net_lock $n true} msg]} {
        if {!$quiet} { puts "WARN(CDS): $msg" }
        incr fail_cnt
        continue
      }
      lappend added_locks $n
    }

    set state_name [_lock_state_name $lock_net]
    set stat_key "${klass}_${state_name}"
    incr stats($stat_key)
  }

  if {!$quiet} {
    puts "INFO: Applied staged net-class mask for active_class=$active_class"
    puts "INFO:   upper_only unlocked=$stats(upper_only_unlocked) locked=$stats(upper_only_locked)"
    puts "INFO:   bottom_only unlocked=$stats(bottom_only_unlocked) locked=$stats(bottom_only_locked)"
    puts "INFO:   mixed unlocked=$stats(mixed_unlocked) locked=$stats(mixed_locked)"
    puts "INFO:   unknown unlocked=$stats(unknown_unlocked) locked=$stats(unknown_locked)"
    puts "INFO:   ignored=$ignore_cnt failures=$fail_cnt"
  }
  if {$fail_cnt} {
    _release_tier_net_locks $added_locks
    error "Could not protect $fail_cnt nets for $active_class"
  }
  return $added_locks
}

# ------------------------------------------------------------
# apply_tier_policy:
# -fixlib: fix the other tier library
# -notouch: fix the other tier cell
# -allow_net: keep only one net class movable in this run
#   Allowed values:
#     upper-only / bottom-only / all
#   Behavior:
#     upper-only  -> unlock upper_only + mixed, lock bottom_only + unknown
#     bottom-only -> unlock bottom_only + mixed, lock upper_only + unknown
#     all         -> leave the current net constraints untouched
# ------------------------------------------------------------
proc apply_tier_policy {tier args} {
  set tier [string tolower $tier]
  if {![string match "upper" $tier] && ![string match "bottom" $tier]} {
    error "apply_tier_policy: tier must be 'upper' or 'bottom'"
  }

  array set opt {
    -quiet      0
    -fixlib     0
    -notouch    0
    -allow_net  all
  }

  if {([llength $args] % 2) != 0} {
    error "apply_tier_policy: args must be key-value pairs, got: $args"
  }
  foreach {k v} $args {
    if {![info exists opt($k)]} {
      error "apply_tier_policy: unknown option $k"
    }
    set opt($k) $v
  }

  set DNU_UP   [_as_list DNU_FOR_UPPER]
  set DNU_BOT  [_as_list DNU_FOR_BOTTOM]
  set FILL_UP  [_as_list FILL_CELLS_UPPER]
  set FILL_BOT [_as_list FILL_CELLS_BOTTOM]

  if {$tier eq "upper"} {
    if {$opt(-fixlib)} {
      _set_dont_use [_expand_libcells $DNU_UP] true
    }

    if {[llength $FILL_UP]} {
      setFillerMode -core $FILL_UP
    }

    if {[info exists ::env(UPPER_SITE)] && $::env(UPPER_SITE) ne ""} {
      set ::env(PLACE_SITE) $::env(UPPER_SITE)
    }
    set ::env(TIEHI_CELL_AND_PORT) $::env(UPPER_TIEHI_CELL_AND_PORT)
    set ::env(TIELO_CELL_AND_PORT) $::env(UPPER_TIELO_CELL_AND_PORT)
    set ::env(PIN3D_ACTIVE_TIER) upper
    set ::env(PIN3D_ACTIVE_PWR_NET) [_env_or UPPER_POWER_NET TOP_VDD]
    set ::env(PIN3D_ACTIVE_GND_NET) [_env_or UPPER_GROUND_NET TOP_VSS]

    if {$opt(-notouch)} {
      set_dont_touch_by_ref_suffix "*_bottom" -quiet $opt(-quiet)
    }

  } else {
    if {$opt(-fixlib)} {
      _set_dont_use [_expand_libcells $DNU_BOT] true
    }

    if {[llength $FILL_BOT]} {
      setFillerMode -core $FILL_BOT
    }

    if {[info exists ::env(BOTTOM_SITE)] && $::env(BOTTOM_SITE) ne ""} {
      set ::env(PLACE_SITE) $::env(BOTTOM_SITE)
    }
    set ::env(TIEHI_CELL_AND_PORT) $::env(BOTTOM_TIEHI_CELL_AND_PORT)
    set ::env(TIELO_CELL_AND_PORT) $::env(BOTTOM_TIELO_CELL_AND_PORT)
    set ::env(PIN3D_ACTIVE_TIER) bottom
    set ::env(PIN3D_ACTIVE_PWR_NET) [_env_or BOTTOM_POWER_NET BOT_VDD]
    set ::env(PIN3D_ACTIVE_GND_NET) [_env_or BOTTOM_GROUND_NET BOT_VSS]

    if {$opt(-notouch)} {
      set_dont_touch_by_ref_suffix "*_upper" -quiet $opt(-quiet)
    }
  }

  set allow_net [_normalize_allow_net_class $opt(-allow_net)]
  if {$allow_net ne "all"} {
    if {!$opt(-quiet)} {
      puts "INFO: Apply allow_net=[_format_allow_net_class $allow_net] for tier=$tier"
    }
    return [_apply_net_class_optimization_mask $allow_net $opt(-quiet)]
  }
  return {}
}
