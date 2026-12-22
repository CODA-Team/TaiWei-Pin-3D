# Distances are in microns, TSV resistance in ohms.
return [dict create landing M9 feed M10 faces {M10 M9_m} resistance 0.3171369756 \
  step 20 offset 12 snap 0 bottom_local M4 rail_width 0.14 use_2d_seed 1 \
  via_options {} clearance {} \
  bottom_fit {} upper_fit {} upper_local M4_m \
  bottom_stripes {} upper_stripes {{M8_m bridge} {M9_m feed}} \
  bottom_links {{M7 M10}} upper_links {{M7_m M8_m} {M8_m M9_m}} \
  halo 2 macro_stripes {{M5 0.28 2 0.5} {M6 0.28 4 0.5}} \
  macro_links {{M4 M5} {M5 M6} {M6 M7}} upper_halo {2 2} upper_track {} \
  upper_access {{M5_m HORIZONTAL 0.28 1.0} {M6_m VERTICAL 0.28 2.0}} \
  upper_macro_links {{M4_m M5_m} {M5_m M6_m} {M6_m M7_m}}]
