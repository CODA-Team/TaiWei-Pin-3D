# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = tpu
export DESIGN_NICKNAME = tpu
export PLATFORM = nangate45

export SYNTH_HDL_FRONTEND ?= slang

export CORE_UTILIZATION ?= 60
export CORE_MARGIN ?= 1

# Design inputs
RTL_ROOT := $(DESIGN_HOME)/src/tpu/nangate45
RTL_FILELIST := $(DESIGN_HOME)/src/tpu/nangate45/rtl_files.f
export VERILOG_FILES = $(addprefix $(RTL_ROOT)/,$(shell awk 'NF' $(RTL_FILELIST)))
export SDC_FILE = $(DESIGN_HOME)/nangate45_3D/tpu/constraint.sdc
