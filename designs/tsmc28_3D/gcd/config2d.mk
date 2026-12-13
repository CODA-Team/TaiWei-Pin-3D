# Small 2D bootstrap for the private 3D technology stack.
export DESIGN_NAME = gcd
export PLATFORM = tsmc28
export VERILOG_FILES = $(DESIGN_HOME)/src/$(DESIGN_NAME)/gcd.v
# Reuse the reference GCD clock and IO delays for cross-platform smoke tests.
export SDC_FILE = $(DESIGN_HOME)/nangate45_3D/$(DESIGN_NAME)/constraint.sdc

export CORE_UTILIZATION ?= 35
export CORE_MARGIN ?= 1
export CORE_ASPECT_RATIO ?= 1
export PAR_BAL_ITERATION ?= 3
export NUM_CORES ?= 8

# OpenROAD synthesis and standalone 2D routing.
export ABC_AREA ?= 1
export PLACE_DENSITY_LB_ADDON ?= 0.10
export TNS_END_PERCENT ?= 100
export GLOBAL_ROUTE_ARGS ?= -verbose -congestion_iterations 30
export SKIP_GRT_REPAIR ?= 1
export DETAILED_ROUTE_END_ITERATION ?= 20
