# 3D implementation from ord-pre through routing.
export DESIGN_NAME = gcd
export PLATFORM = nangate45_3D

export CORE_UTILIZATION ?= 40
export CORE_MARGIN ?= 1
export PLACE_DENSITY_LB_ADDON ?= 0.10
export MACRO_PLACE_HALO_UPPER ?= 5 5
export MACRO_PLACE_HALO_BOTTOM ?= 5 5

export SKIP_GRT_REPAIR ?= 1
export DETAILED_ROUTE_END_ITERATION ?= 5
