# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = swerv_wrapper
export PLATFORM = asap7_nangate45

export SWAP_ARITH_OPERATORS ?= 1

export CORE_UTILIZATION ?= 60
export CORE_MARGIN ?= 2
export PLACE_DENSITY_LB_ADDON ?= 0.08
export TNS_END_PERCENT ?= 100

# Design inputs
export VERILOG_FILES = $(DESIGN_HOME)/src/swerv/swerv_wrapper.sv2v.v \
                       $(DESIGN_HOME)/asap7_nangate45_3D/swerv_wrapper/macros.v
export SDC_FILE      = $(DESIGN_HOME)/asap7_nangate45_3D/swerv_wrapper/constraint.sdc
# This design already defines OPENROAD_CLKGATE in macros.v.
# Skip the platform clock-gate stub to avoid Yosys redefinition.
override export CLKGATE_MAP_FILE :=
export ADDITIONAL_LEFS = $(sort $(wildcard $(PLATFORM_DIR)/lef/fakeram/*.lef))
export ADDITIONAL_LIBS = $(sort $(wildcard $(PLATFORM_DIR)/lib/fakeram/*.lib))
export SYN3D_BOTTOM_ADDITIONAL_LIBS = $(sort $(wildcard $(PLATFORM_HOME)/asap7_nangate45_3D/lib_bottom/fakeram/*.lib))
export SYN3D_UPPER_ADDITIONAL_LIBS = $(sort $(wildcard $(PLATFORM_HOME)/asap7_nangate45_3D/lib_upper/NLDM/fakeram/*.lib))
