# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = picorv32
export PLATFORM = nangate45

export ABC_AREA ?= 1
export REMOVE_CELLS_FOR_EQY ?= TAPCELL*

export CORE_UTILIZATION ?= 60
export CORE_MARGIN ?= 1
export PLACE_DENSITY_LB_ADDON ?= 0.10
export TNS_END_PERCENT ?= 100

# Design inputs
export VERILOG_FILES = $(DESIGN_HOME)/src/picorv32/nangate45/rtl/picorv32.sv
export SDC_FILE      = $(DESIGN_HOME)/nangate45_3D/picorv32/constraint.sdc
