# Bond cut geometry in microns. hb_layer has a 1.6 um pitch in both views.
export HB_LAYER_WIDTH_UM ?= 0.032
export HB_LAYER_SPACING_UM ?= 1.568

# The two technologies have unequal cell areas. Sweep the area split.
export PAR_SCALE_FACTOR ?= 0.08 0.92
export PAR_BAL_LO ?= 0.0
export PAR_BAL_HI ?= 3.0
