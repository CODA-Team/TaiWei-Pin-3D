# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = gcd
export PLATFORM = asap7

# Adders degrade GCD
export ABC_AREA ?= 1

export CORE_UTILIZATION ?= 60
export CORE_MARGIN ?= 0.2
export PLACE_DENSITY_LB_ADDON ?= 0.10
export TNS_END_PERCENT ?= 100

# Design inputs
export VERILOG_FILES = $(sort $(wildcard $(DESIGN_HOME)/src/$(DESIGN_NAME)/*.v))
export SDC_FILE      = $(DESIGN_HOME)/asap7_3D/$(DESIGN_NAME)/constraint.sdc
