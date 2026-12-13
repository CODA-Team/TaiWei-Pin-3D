# Innovus 上层引脚两遍路由

## 入口

从已经有 `4_cts` 检查点的 variant 执行 `cds-route`。需要配对的单元库和平台提供的 via 映射。先用 `cds-show-config` 核对实际配置和来源。

```bash
bash test/common/run_stage.sh "$platform" "$variant" cadence "$design" cds-show-config
CDS_CELL_FLIP_PIN_ACCESS=1 bash test/common/run_stage.sh "$platform" "$variant" cadence "$design" cds-route
bash test/common/run_stage.sh "$platform" "$variant" cadence "$design" cds-restore
```

`cds-route` 默认走单次布线。平台可用 `CDS_CELL_FLIP_PIN_ACCESS ?= 1` 启用两遍路由。[Bash 入口](../scripts_cadence/pin_access/run.sh) 负责隔离输入、调用三个独立的 Innovus 进程和发布结果。三个入口分别负责[在翻转视图采集接入点](../scripts_cadence/pin_access/harvest.tcl)、[在原视图回注并布线](../scripts_cadence/pin_access/route.tcl)和[恢复 ENC 再核对路由](../scripts_cadence/pin_access/restore.tcl)。`cds-tiered-postroute-eco` 是另一条分阶段 ECO 实验路径，不使用此逻辑。

## 环境和输入

- 路径与工具使用 `FLOW_HOME`、`CADENCE_SCRIPTS_DIR`、`PLATFORM_DIR`、`RESULTS_DIR`、`LOG_DIR`、`REPORTS_DIR`、`OBJECTS_DIR`、`INNOVUS_EXE`，以及可选的 `PYTHON_EXE`（默认 `python3`，需要 Python 3.9 及以上）。
- 设计配置沿用 `DESIGN_NAME`、`LEF_FILES`、`LIB_FILES`、`MIN_ROUTING_LAYER`、`MAX_ROUTING_LAYER`、`NUM_CORES`、实际工艺 `PROCESS` 和运行设置 `CDS_PROCESS_NODE`，以及现有 MMMC、RC 和 HBT 阻挡设置。使用 QRC 时需要有效的 `QRC_FILE`。LEF 列表的首项是技术 LEF，后续项应提供两层实际单元抽象。两遍路由均从私有 profile 选择技术 LEF。
- `RESULTS_DIR` 需要完整的 `4_cts.def`、`4_cts.v` 和 `4_cts.sdc`。临时设计以 flat structural Verilog 和已放置的 Innovus DEF 为输入。所有成对 master 的物理边界和用于接入的 pin shape 必须兼容。
- 私有 profile 默认使用 `$PLATFORM_DIR/pin_access/profile.json`，也可通过 `CDS_PIN_ACCESS_PROFILE` 指定。profile 定义两份经验证的技术 LEF、master 及 via 后缀、PG 网名映射、引脚层和 cut 层转换。cut 条目的 `def_layer` 是注入 DEF 时的相邻布线层。带 `pin_layer` 的条目只提取正面积重叠该层引脚的 via，其余条目的 via 均作为必需锚点。两份技术 LEF 和映射随平台私有部署。

## 两遍路由和检查

`CDS_PIN_ACCESS_REROUTE_CLOCKS=1` 用于 CTS 已经布过时钟线的情况。原始 CTS 保持不变。两遍共用的工作副本仅移除 `NETS` 中 `USE CLOCK` 的已有 `FIXED` 和 `ROUTED` 走线，保留时钟树实例、连接、约束和 `SPECIALNETS`。只有工作副本实际移除了时钟走线，第二遍才设置 `-route_fix_clock_nets true`，避免独立的时钟预布线改写已固定的接入 via。项目若要求保留既有时钟走线，应将该选项设为 0，并检查接入层冲突。

第一遍同时替换 DEF 和 Verilog 的成对 master，保留坐标、朝向和 SPECIALNETS 走线，并调整 PG 成员网名。按当前 master 所属层重连电源引脚。只路由带目标引脚的网，`CDS_PIN_ACCESS_ITERATIONS` 默认为 6，附加参数由 `CDS_PIN_ACCESS_ROUTE_ARGS` 提供。只有一个端点的网会记录在 `single_terminal_pins`，不计入需布线引脚。名称带有 UNCONNECTED 的多端点网仍然需要通过检查。脚本检查目标层 DRC、已路由网连通性和引脚覆盖，再按完整端点集合将锚点关联回原始 DEF 网名。生成型 via 映射交换堆叠两侧的 enclosure 和 offset，实际几何在回注后复查。

第二遍加载原始 CTS 与 FIXED 锚点。只有每个回注锚点的 master、网名、坐标、层、矩形和状态均匹配，目标引脚几何一致，且预检层 DRC 通过时才开始路由。`DETAILED_ROUTE_END_ITERATION` 默认为 20，附加参数使用 `CDS_ROUTE_ARGS`。默认再执行一次 `ecoRoute -fix_drc`，`SKIP_CDS_ROUTE_REPAIR=1` 或 `CDS_ROUTE_DRC_ECO=0` 跳过这一项。随后验证信号及全网 DRC、几何连通性和目标引脚覆盖。新进程恢复 ENC，并核对信号线、信号 via、SPECIALNETS、DRC 和锚点审计。发布要求必需锚点保持 FIXED，所有目标引脚保持可达，且通过连通性和 ENC 恢复检查。按引脚重叠提取的补充锚点在 ECO 中可能被重新实现，变化与非零最终 DRC 会在日志和报告中明确列出。

## 发布与排障

每次 `verify_drc` 前按真实工艺设置 `-process` 和 `-node`，无论成功或失败都恢复检查前两个值。`CDS_RC_MODE=lef` 下运行时默认用 45，使用原技术 LEF 的近似 RC。`CDS_RC_MODE=qrc` 需要匹配完整叠层的技术文件。具体配置见 [RC 评估说明](RC-evaluation-policy.md#cadence-runtime-and-verification)。

发布文件是 `RESULTS_DIR/5_route.def`、`5_route.v`、`5_route.sdc` 以及 `OBJECTS_DIR/${DESIGN_NAME}_postRoute.enc` 和 `.enc.dat`。现有 `cds-restore` 可从这个 ENC 路径读取。两遍路由及恢复的原生日志位于 `LOG_DIR/cell_flip_pin_access.*`，同名 REPORTS_DIR 链接指向独立工作目录。检查 `harvest_audit.json`、`injected_audit.json`、`final_audit.json` 以及对应的 `.signals.rpt`、`.all.rpt` 和 `.connectivity.rpt`。通过审计后才发布新路由文件，同名旧文件保留在对应目录的 `.cell_flip_previous.*` 中。

`5_route.incomplete` 表示本次路由尚未成功发布。检查最新的 `harvest.stdout`、`route.stdout` 和 `restore.stdout` 后，从 `cds-route` 重跑。`cds-restore` 与 `cds-final` 都拒绝在该标志存在时读取旧结果。最终汇总中的 DRC 数仅含信号网，全网结果请查 `final_audit.json`。
