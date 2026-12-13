# Shared two-way partition reader for scoring, 3D mapping and IO.
# Keep escaped bus bits and hierarchical instance names consistent.
namespace eval ::pin3d {}

proc ::pin3d::normalize_name {name} {
  set t [string trim $name]
  if {[string index $t 0] eq "\\"} {
    set t [string range $t 1 end]
  }
  set t [string map [list {\/} {/} {\[} {[} {\]} {]}] $t]
  return $t
}

proc ::pin3d::parse_partition_file {path} {
  if {$path eq "" || ![file exists $path]} {
    error "partition file not found: $path"
  }
  set fh [open $path r]
  set part_map [dict create]
  try {
    while {[gets $fh line] >= 0} {
      set s [string trim $line]
      if {$s eq "" || [string match "#*" $s] || [string match "//*" $s]} {
        continue
      }
      set toks [split $s]
      if {[llength $toks] < 2} {
        continue
      }
      set die_s [lindex $toks end]
      if {$die_s ni {"0" "1"}} {
        continue
      }
      set name [::pin3d::normalize_name [lindex $toks 0]]
      if {[dict exists $part_map $name] && [dict get $part_map $name] ne $die_s} {
        error "Conflicting assignments for '$name' in $path"
      }
      dict set part_map $name $die_s
    }
  } finally {
    close $fh
  }
  if {[dict size $part_map] == 0} {
    error "partition file is empty or invalid: $path"
  }
  return $part_map
}
