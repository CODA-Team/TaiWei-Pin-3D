# 2D physical synthesis through ord-tier-partition.
export DESIGN_NAME = leon3_vta_soc
export DESIGN_NICKNAME = leon3_vta_bus
export PLATFORM = asap7

export SYNTH_HDL_FRONTEND ?= slang

export CORE_UTILIZATION ?= 30
export CORE_MARGIN ?= 0.2

# Design inputs
RTL_ROOT := $(DESIGN_HOME)/src/leon3_vta_bus/asap7
RTL_FILELIST := $(DESIGN_HOME)/src/leon3_vta_bus/asap7/rtl_files.f
export VERILOG_FILES = $(addprefix $(RTL_ROOT)/,$(shell awk 'NF' $(RTL_FILELIST)))
export SDC_FILE = $(DESIGN_HOME)/asap7_3D/leon3_vta_bus/constraint.sdc
export ADDITIONAL_LEFS = \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1r1w.lef \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1rw.lef \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_mem_0_ext.lef \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_0_ext.lef \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_1_ext.lef \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_2_ext.lef \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_ext.lef \
  $(PLATFORM_DIR)/lef/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_vta_q_512x128.lef
export ADDITIONAL_LIBS = \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1r1w.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_256x16_1rw.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_mem_0_ext.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_0_ext.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_1_ext.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_2_ext.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_tensorFile_0_ext.lib \
  $(PLATFORM_DIR)/lib/NLDM/fakeram/leon3_vta_bus/ht_asap7_leon3vtabus_vta_q_512x128.lib
