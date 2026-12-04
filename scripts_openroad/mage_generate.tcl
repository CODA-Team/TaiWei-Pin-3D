source [file join [file dirname [info script]] mage_export.tcl]

proc pin3d_mage_generate {tier} {
  set root [file normalize [file join $::env(OBJECTS_DIR) mage $tier]]
  set directory [file join $root "input-[pid]-[clock microseconds]"]
  set design "${::env(DESIGN_NAME)}_${tier}"
  set has_macros 0
  foreach inst [[ord::get_db_block] getInsts] {
    if {[[$inst getMaster] getType] eq "BLOCK"} {set has_macros 1; break}
  }
  set count 0
  file mkdir $directory
  if {$has_macros} {set count [pin3d_mage_export $directory $design $tier]}
  set output [file join $directory generated.tsv]
  if {$count == 0} {
    set stream [open $output w]
    puts $stream "Name\tX\tY\tOrient"
    close $stream
    puts "INFO(MAGE): tier=$tier has no active macros"
    return $output
  }
  set flow [file dirname [file normalize $::env(OPENROAD_SCRIPTS_DIR)]]
  set installed [file join [file dirname $flow] ORFS-Research tools install mage]
  set python [file join $installed venv bin python3]
  if {![file executable $python]} {set python $::env(PYTHON_EXE)}
  if {[info exists ::env(MAGE_PYTHON)] && $::env(MAGE_PYTHON) ne ""} {
    set python $::env(MAGE_PYTHON)
  }
  set command [list $python [file join $flow util mage run_mage.py] \
    --data-dir $directory --run-root $root --design $design \
    --channel-width [pin3d_mage_channel_width $tier] --output $output]
  set log [file join $directory generation.log]
  puts "INFO(MAGE): generating tier=$tier macros=$count log=$log"
  if {[catch {exec {*}$command >$log 2>@1} message options]} {
    return -options $options "MAGE generation failed for $tier: $message. See $log"
  }
  if {![file isfile $output]} {error "MAGE did not publish a validated placement. See $log"}
  puts "INFO(MAGE): generation passed tier=$tier placement=$output"
  return $output
}

proc pin3d_mage_channel_width {tier} {
  if {[info exists ::env(MAGE_CHANNEL_WIDTH)] && $::env(MAGE_CHANNEL_WIDTH) ne ""} {
    set width $::env(MAGE_CHANNEL_WIDTH)
    if {![string is double -strict $width] || ![expr {$width >= 0 && $width < Inf}]} {
      error "MAGE_CHANNEL_WIDTH must be a finite, nonnegative distance in microns"
    }
    return $width
  }
  lassign [pin3d_macro_place_halo_for_tier $tier] x y
  return [expr {2.0*max($x,$y)}]
}
