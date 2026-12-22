# NanGate45 backside/TSV and ASAP7 mirrored front side. hb_layer_0
# directly spans the existing M10 and M6_m meshes on this stack.
set platforms [file normalize [file join [file dirname [info script]] .. .. ..]]
set bottom [source [file join $platforms nangate45_3D openRoad pdn pdn_3d_config.tcl]]
set upper [source [file join $platforms asap7_3D openRoad pdn pdn_3d_config.tcl]]
foreach key {upper_local upper_fit upper_track upper_halo upper_access upper_macro_links} {
  dict set bottom $key [dict get $upper $key]
}
# This shared domain feeds the finer upper mesh directly. Keep the trial
# placement independent of 2D-only names introduced before cell mapping.
return [dict replace $bottom faces {M10 M6_m} upper_stripes {} upper_links {} \
  rail_width 0.17 use_2d_seed 0]
