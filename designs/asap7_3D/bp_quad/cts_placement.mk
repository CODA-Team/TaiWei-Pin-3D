# Slice placement rows less aggressively in CTS than during macro placement.
ifeq ($(origin PIN3D_REBUILD_ROW_BLOCKAGE_HALO),undefined)
ord-cts ord-cts-post: private export PIN3D_REBUILD_ROW_BLOCKAGE_HALO := 0.125
endif
ifeq ($(origin PIN3D_DPL_MAX_DISPLACEMENT),undefined)
ord-cts: private export PIN3D_DPL_MAX_DISPLACEMENT := 100 100
endif
