# 3D implementation from ord-pre through routing.
export DESIGN_NAME = gcd
export PLATFORM = asap7_nangate45_3D

export CORE_UTILIZATION ?= 40
export CORE_MARGIN ?= 2
export PLACE_DENSITY_LB_ADDON ?= 0.10
export MACRO_PLACE_HALO_UPPER ?= 1 1
export MACRO_PLACE_HALO_BOTTOM ?= 5 5

export SKIP_GATE_CLONING ?= 1
export DETAILED_ROUTE_END_ITERATION ?= 5
