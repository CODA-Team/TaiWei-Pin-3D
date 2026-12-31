# The nominal cut pitch is 1.0 um. Routing also checks tracks and landing pads.
export HB_LAYER_WIDTH_UM ?= 0.032
export HB_LAYER_SPACING_UM ?= 0.968

# The two technologies have unequal cell areas. Sweep the area split.
export PAR_SCALE_FACTOR ?= 0.08 0.92
export PAR_BAL_LO ?= 0.0
export PAR_BAL_HI ?= 3.0
