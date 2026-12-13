# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = picorv32
export PLATFORM = asap7

export ABC_AREA ?= 1

export CORE_UTILIZATION ?= 60
export CORE_MARGIN ?= 0.2
export PLACE_DENSITY_LB_ADDON ?= 0.10
export TNS_END_PERCENT ?= 100

# Design inputs
export VERILOG_FILES = $(DESIGN_HOME)/src/picorv32/asap7/rtl/picorv32.sv
export SDC_FILE      = $(DESIGN_HOME)/asap7_3D/picorv32/constraint.sdc
