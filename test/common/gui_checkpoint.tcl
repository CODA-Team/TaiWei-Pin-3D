# Resolve one saved checkpoint for open_gui.sh without loading an EDA tool.
# Keep inputs and outputs separate even when only one side is available.

proc require_file {path} {
  if {![file isfile $path] || [file size $path] == 0} {
    error "missing or empty checkpoint file: $path"
  }
}

proc check_complete {root} {
  if {[file exists $root.incomplete]} { error "incomplete checkpoint: $root" }
}

proc openroad_files {target side dir} {
  # Each row names the input and output of the actual Make target.
  # A dash denotes a stage that has no physical input to inspect.
  set stages {
    ord-floorplan           { -                        2_1_floorplan }
    ord-io                  { 2_1_floorplan            2_2_floorplan_io }
    ord-2d-opt              { 2_2_floorplan_io         2_3_physical_synth }
    ord-3d-floorplan        { -                        2_3_floorplan_3d }
    ord-3d-io               { 2_3_floorplan_3d         2_4_floorplan_io }
    ord-place-macro-upper   { 2_4_floorplan_io         2_5_place_macro_upper }
    ord-place-macro-bottom  { 2_5_place_macro_upper    2_5_place_macro_bottom }
    ord-3d-pdn-only         { 2_5_place_macro_bottom   2_floorplan }
    ord-3d-pdn-only-bottom  { 2_5_place_macro_bottom   2_6_floorplan_pdn_bottom }
    ord-3d-pdn-only-upper   { 2_6_floorplan_pdn_bottom 2_floorplan }
    ord-global-place        { 2_floorplan              3_global_place }
    ord-legalize            { 3_global_place           3_legalize }
    ord-design-opt          { 3_legalize               3_place }
    ord-placement           { 2_floorplan              3_place }
    ord-cts                 { 3_place                  4_0_cts }
    ord-cts-post            { 4_0_cts                  4_cts }
    ord-route-global        { 4_cts                    5_1_grt }
    ord-route-detail        { 5_1_grt                  5_route }
    ord-route               { 4_cts                    5_route }
    ord-final               { 5_route                  6_final }
  }
  if {![dict exists $stages $target]} { error "unsupported OpenROAD target: $target" }
  lassign [dict get $stages $target] input output
  set stem [expr {$side eq "in" ? $input : $output}]
  if {$stem eq "-"} { error "$target has no physical input checkpoint" }
  set root [file join $dir $stem]
  check_complete $root

  # Older floorplan checkpoints refer back to the synthesis constraints.
  set sdc $root.sdc
  if {$stem in {2_2_floorplan_io 2_3_physical_synth}
      || (![file exists $sdc] && $stem in {2_3_floorplan_3d 2_4_floorplan_io
                2_5_place_macro_upper 2_5_place_macro_bottom 2_6_floorplan_pdn_bottom})
      || ($target eq "ord-io" && $side eq "in")} {
    set sdc [file join $dir 1_synth.sdc]
  }

  # CTS and GRT explicitly import DEF. A portable DEF can also be the
  # only copy of an exchanged placement in a hybrid variant.
  set design $root.odb
  if {($side eq "in" && $target in {ord-cts ord-cts-post ord-route-global ord-route})
      || ![file exists $design] || [file exists $design.stale]} {
    set design $root.def
  }
  require_file $design
  require_file $sdc
  return [list $design $sdc "" LEF_FILES]
}

proc cadence_files {target side dir} {
  # The stage manifest records the exact published filenames. Keep the LEF
  # view consistent with the Innovus recipe that produced this checkpoint.
  set stages {
    cds-floorplan              {floorplan-2d}
    cds-io                     {io-2d}
    cds-2d-opt                 {preplace}
    cds-3d-floorplan           {floorplan-3d}
    cds-3d-io                  {io-place}
    cds-place-macro-upper      {macro-upper LEF_FILES_BOTTOM_COVER}
    cds-place-macro-bottom     {macro-bottom LEF_FILES_UPPER_COVER}
    cds-3d-pdn-only            {pdn}
    cds-place-init             {place-init}
    cds-global-place-rounds    {global-place}
    cds-design-opt             {design-opt}
    cds-cts-owner-tree         {cts-owner-tree LEF_FILES_CTS_OWNER}
    cds-cts-receive-opt        {cts-receive-opt LEF_FILES_CTS_RECEIVE}
    cds-cts-finalize           {cts-finalize LEF_FILES_CTS_FINALIZE}
    cds-route                  {route-legacy LEF_FILES_ROUTE}
    cds-route-only             {route-only LEF_FILES_ROUTE_ONLY}
    cds-postroute-receive      {postroute-receive LEF_FILES_POSTROUTE_RECEIVE}
    cds-postroute-owner        {postroute-owner LEF_FILES_POSTROUTE_OWNER}
    cds-postroute-finalize     {postroute-finalize LEF_FILES_ROUTE}
    cds-final                  {final LEF_FILES_ROUTE}
    cds-restore                {final-restore LEF_FILES_ROUTE}
  }
  # Group targets start at the first pass and publish the last pass.
  switch -- $target {
    cds-global-place { set target [expr {$side eq "in" ? "cds-place-init" : "cds-global-place-rounds"}] }
    cds-cts { set target [expr {$side eq "in" ? "cds-cts-owner-tree" : "cds-cts-finalize"}] }
    cds-tiered-postroute-eco { set target [expr {$side eq "in" ? "cds-route-only" : "cds-postroute-finalize"}] }
  }
  if {![dict exists $stages $target]} { error "unsupported Innovus target: $target" }
  lassign [dict get $stages $target] key lef
  if {$lef eq ""} { set lef LEF_FILES }
  set path [file join $dir handoffs $key.tcl]
  require_file $path

  # cds_write_manifest_file emits two Tcl commands. Parse the record as
  # list data so inspecting a copied variant never runs commands from it.
  set fp [open $path r]
  set data [read $fp]
  close $fp
  if {[llength $data] != 7 || [lrange $data 4 5] ne {set ::handoff::record}} {
    error "invalid stage manifest: $path"
  }
  set record [lindex $data 6]
  if {[dict get $record stage] ne $key} { error "wrong stage in $path" }

  # Evaluation stages only read a routed design. The ECO finalizer saves
  # a native database for the same routed DEF and unchanged constraints.
  if {$target in {cds-final cds-restore}} { set side in }
  set text_side $side
  if {$target eq "cds-postroute-finalize"} { set text_side in }
  if {![dict exists $record def_$text_side]} { error "no physical $text_side checkpoint" }
  set def [dict get $record def_$text_side]
  check_complete [file rootname $def]
  # Floorplan through macro placement reuse the same synthesis SDC.
  set sdc_key sdc_$text_side
  if {$key in {floorplan-3d io-place macro-upper macro-bottom}} { set sdc_key sdc_in }
  set sdc [dict get $record $sdc_key]
  require_file $sdc
  set netlist [dict get $record v_$text_side]
  require_file $netlist

  # Only consider an ENC on the selected side. Otherwise load its DEF/V pair.
  if {[dict exists $record enc_$side]} {
    set enc [dict get $record enc_$side]
    if {$enc ne ""} {
      if {[file extension $enc] ne ".dat"} { append enc .dat }
      if {[file isdirectory $enc] || ([file isfile $enc] && [file size $enc])} {
        return [list $enc $sdc $netlist $lef]
      }
    }
  }
  require_file $def
  return [list $def $sdc $netlist $lef]
}

lassign $argv target side dir
if {[catch {
  if {[string match ord-* $target]} {
    set files [openroad_files $target $side $dir]
  } else {
    set files [cadence_files $target $side $dir]
  }
} message]} {
  puts stderr "ERROR: $target ($side): $message"
  exit 1
}
# The launcher reads one design, SDC, optional Verilog and LEF variable in order.
foreach field $files {
  if {[regexp {[\r\n]} $field]} { error "unexpected newline in checkpoint field" }
  puts $field
}
