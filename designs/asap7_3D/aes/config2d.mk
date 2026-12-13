# 2D physical synthesis through ord-tier-partition.
export DESIGN_NICKNAME = aes
export DESIGN_NAME = aes_cipher_top
export PLATFORM = asap7

export ABC_AREA ?= 1
export REMOVE_CELLS_FOR_EQY ?= TAPCELL*

export CORE_UTILIZATION ?= 60
export CORE_MARGIN ?= 0.2
export PLACE_DENSITY_LB_ADDON ?= 0.10
export TNS_END_PERCENT ?= 100

# Design inputs
export VERILOG_FILES = $(sort $(wildcard $(DESIGN_HOME)/src/$(DESIGN_NICKNAME)/*.v))
export SDC_FILE      = $(DESIGN_HOME)/asap7_3D/$(DESIGN_NICKNAME)/constraint.sdc
