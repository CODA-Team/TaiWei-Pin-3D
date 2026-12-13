# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = black_parrot
export DESIGN_NICKNAME = blackparrot_2
export PLATFORM = asap7

export SYNTH_HDL_FRONTEND ?= slang

export CORE_UTILIZATION ?= 30
export CORE_MARGIN ?= 0.2

# Design inputs
RTL_ROOT := $(DESIGN_HOME)/src/blackparrot_2/asap7
RTL_FILELIST := $(DESIGN_HOME)/src/blackparrot_2/asap7/rtl_files.f
export VERILOG_FILES = $(addprefix $(RTL_ROOT)/,$(shell awk 'NF' $(RTL_FILELIST)))
RTL_INCLUDE_LIST := $(DESIGN_HOME)/src/blackparrot_2/asap7/include_dirs.f
export VERILOG_INCLUDE_DIRS = $(addprefix $(RTL_ROOT)/,$(shell awk 'NF' $(RTL_INCLUDE_LIST)))
export SDC_FILE = $(DESIGN_HOME)/asap7_3D/blackparrot_2/constraint.sdc
export ADDITIONAL_LEFS = \
  $(PLATFORM_HOME)/asap7_3D/lef_original/blackparrot_2/ht_asap7_blackparrot_256x95.lef \
  $(PLATFORM_HOME)/asap7_3D/lef_original/blackparrot_2/ht_asap7_blackparrot_512x64.lef \
  $(PLATFORM_HOME)/asap7_3D/lef_original/blackparrot_2/ht_asap7_blackparrot_64x15.lef \
  $(PLATFORM_HOME)/asap7_3D/lef_original/blackparrot_2/ht_asap7_blackparrot_64x7.lef \
  $(PLATFORM_HOME)/asap7_3D/lef_original/blackparrot_2/ht_asap7_blackparrot_64x96.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_256x95.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_512x64.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x15.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x7.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/blackparrot_2/ht_asap7_blackparrot_64x96.lib
