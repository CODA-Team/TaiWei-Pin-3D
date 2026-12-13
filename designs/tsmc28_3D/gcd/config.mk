# 3D GCD smoke case. The technology and cell data are installed separately.
export DESIGN_NAME = gcd
export PLATFORM = tsmc28_3D

export CORE_UTILIZATION ?= 25
export CORE_MARGIN ?= 1
export CORE_ASPECT_RATIO ?= 1
export NUM_CORES ?= 8
export PIN3D_INACTIVE_TIER_DONT_TOUCH ?= 1
export PIN3D_METRIC_REPORT_MODE ?= summary

# OpenROAD reserves one site on each side to improve pin access.
export CELL_PAD_IN_SITES_GLOBAL_PLACEMENT ?= 1
export CELL_PAD_IN_SITES_DETAIL_PLACEMENT ?= 1
export PLACE_DENSITY_LB_ADDON ?= 0.10
export TNS_END_PERCENT ?= 100
export SKIP_GRT_REPAIR ?= 1
export GLOBAL_ROUTE_ARGS ?= -verbose -congestion_iterations 30
export DETAILED_ROUTE_END_ITERATION ?= 20
