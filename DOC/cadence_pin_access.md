# Innovus 上层引脚两遍路由

## 入口

以下示例在 `TaiWei-Pin-3D/` 下使用 GCD。两遍路由需要配对的单元库和平台提供的 via 映射。OpenROAD 在全局布线阶段执行自己的 `pin_access`，无需运行这里的两遍路由。

先用 `cds-show-config` 核对配置。已有对应的 `4_cts.{def,v,sdc}` 时跳过 `STOP_AFTER` 那条命令。它会从头运行 [Cadence 流程](cadence_3d_cooptimization_strategy.md)，清理同名 variant 并停在 CTS 末尾。

```bash
platform=nangate45_3D
variant=gcd_cds
design=gcd
bash test/common/run_stage.sh "$platform" "$variant" cadence "$design" cds-show-config
STOP_AFTER=cds-cts bash test/commercial/CDS_3D_NEW_FLOW.sh "$platform" "$variant" cadence "$design"
bash test/common/run_stage.sh "$platform" "$variant" cadence "$design" cds-route
bash test/common/run_stage.sh "$platform" "$variant" cadence "$design" cds-restore
```

有配对单元库和接入映射的工艺默认开启两遍路由，第一遍默认使用 `CDS_PIN_ACCESS_ITERATIONS=1`。Nangate45 3D 和 ASAP7 3D 的两遍都读取 OpenROAD 使用的技术 LEF，不另写 LEF，也不修改 via 的 DEFAULT 标记。异构平台没有可互换的同名单元，保留单遍路由。设置 `CDS_CELL_FLIP_PIN_ACCESS=0` 可以显式做单遍对照。独立的 `cds-tiered-postroute-eco` 使用单遍路由，不保留接入锚点。

[Bash 入口](../scripts_cadence/pin_access/run.sh) 隔离各次运行的输入和日志，依次启动两个 Innovus 进程。

1. [harvest.tcl](../scripts_cadence/pin_access/harvest.tcl) 在翻转后的视图中布线。[anchors.py](../scripts_cadence/pin_access/anchors.py) 将接入 via 映射到原始设计。
2. [innovus_3d_route.tcl](../scripts_cadence/innovus_3d_route.tcl) 读取带 FIXED 锚点的 DEF，核对几何和网连接，再执行 `routeDesign` 和可选的 DRC ECO。单遍路由也使用此入口。

第二遍保存 ENC 和交接文件，写出正式路径的 `handoffs/route-legacy.tcl`。随后 [anchors.py](../scripts_cadence/pin_access/anchors.py) 检查第二遍的布线快照，[publish.py](../scripts_cadence/pin_access/publish.py) 只在检查通过且输出齐全后发布。路由阶段不再重启 Innovus 回读 ENC。

## 第一遍的布线范围

第一遍只选有目标引脚的网。Innovus 仍要执行初始详细布线，才能在 DEF 中取得可回注的实际 via。`CDS_PIN_ACCESS_ITERATIONS` 设置第一遍的 `-drouteEndIteration`，与第二遍的 `DETAILED_ROUTE_END_ITERATION` 独立。

- 设为 `0` 时，第一遍关闭时序和 SI 驱动，保留初始布线、接入层 DRC、连通性和引脚检查。
- 设为正整数时，第一遍沿用 `TIMING_DRIVEN_ROUTING` 和 `CDS_ROUTE_SI_DRIVEN`，两项默认都开启。启用两遍路由的平台默认执行 1 轮。

缩短第一遍可能改变固定 via 的位置和数量。对比新设计时，同一份 CTS 输入应同时检查第二遍的信号 DRC、全网 DRC 和引脚覆盖。

`harvest.stdout` 的 `setup_ms`、`route_ms`、`audit_ms` 分别记录脚本准备与读库、`routeDesign`、绘图与检查导出耗时。进程总耗时还包括 Innovus 启动和退出。

## 环境和输入

- 路径与工具使用 `FLOW_HOME`、`CADENCE_SCRIPTS_DIR`、`PLATFORM_DIR`、`RESULTS_DIR`、`LOG_DIR`、`REPORTS_DIR`、`OBJECTS_DIR`、`INNOVUS_EXE`，以及可选的 `PYTHON_EXE`（默认 `python3`，需要 Python 3.9 及以上）。
- 设计配置沿用 `DESIGN_NAME`、`LEF_FILES`、`LIB_FILES`、`MIN_ROUTING_LAYER`、`MAX_ROUTING_LAYER`、`NUM_CORES`、实际工艺 `PROCESS` 和运行设置 `CDS_PROCESS_NODE`，以及现有 MMMC、RC 和 HBT 阻挡设置。使用 QRC 时需要有效的 `QRC_FILE`。LEF 列表的首项是技术 LEF，后续项应提供两层实际单元抽象。默认两遍都使用 `LEF_FILES` 首项。
- `RESULTS_DIR` 需要完整的 `4_cts.def`、`4_cts.v` 和 `4_cts.sdc`。临时设计以 flat structural Verilog 和已放置的 Innovus DEF 为输入。所有成对 master 的物理边界和用于接入的 pin shape 必须兼容。
- `CDS_PIN_ACCESS_PROFILE` 默认读取平台的 `pin_access/profile.json`。参考 [Nangate45](../platforms/nangate45_3D/pin_access/profile.json) 和 [ASAP7](../platforms/asap7_3D/pin_access/profile.json)。`via_map` 按名称配对固定 via，例如 `via1_4` 映射到 `via1_m_4`。没有映射表时使用 `via_suffix`。需要独立技术视图的私有平台仍可同时指定 `harvest_tech` 和 `route_tech`，路径相对 profile 解析。
- cut 条目的 `def_layer` 指定注入 DEF 时的相邻布线层。带 `pin_layer` 的条目仅提取正面积重叠该层引脚的补充 via，其余条目的 via 均作为必需锚点。

## 两遍路由和检查

`CDS_PIN_ACCESS_REROUTE_CLOCKS=1` 在工作副本中移除 `NETS` 里标为 `USE CLOCK` 的已有 `FIXED` 和 `ROUTED` 走线。原始 CTS、时钟树实例、连接、约束和 `SPECIALNETS` 保持不变。设为 0 可以保留已有走线。第二遍始终启用 `-routeDesignFixClockNets true` 保护时钟锚点。此写法在 Innovus 21.39 和 25.12 上都可读写，21.39 不接受 `-route_fix_clock_nets`。即使 CTS 中尚无时钟布线，第一遍也可能为时钟引脚生成锚点。

第一遍同时替换 DEF 和 Verilog 的成对 master，保留坐标、朝向和 SPECIALNETS 走线，并调整 PG 成员网名。按当前 master 所属层重连电源引脚。第一遍的附加布线参数由 `CDS_PIN_ACCESS_ROUTE_ARGS` 提供。只有一个端点的网会记录在 `single_terminal_pins`，不计入需布线引脚。名称带有 UNCONNECTED 的多端点网仍然需要通过检查。脚本检查目标层 DRC、已路由网连通性和引脚覆盖，再按完整端点集合将锚点关联回原始 DEF 网名。生成型 via 映射交换堆叠两侧的 enclosure 和 offset，实际几何在回注后复查。

第二遍加载原始 CTS 与 FIXED 锚点。只有每个回注锚点的 master、网名、坐标、层、矩形和状态均匹配，目标引脚几何一致，且预检层 DRC 通过时才开始路由。`DETAILED_ROUTE_END_ITERATION` 默认为 20，附加参数使用 `CDS_ROUTE_ARGS`。默认再执行一次 `ecoRoute -fix_drc`，`SKIP_CDS_ROUTE_REPAIR=1` 或 `CDS_ROUTE_DRC_ECO=0` 跳过这一项。随后验证信号及全网 DRC、几何连通性和目标引脚覆盖。发布要求必需锚点保持 FIXED，所有目标引脚保持可达，且通过连通性检查。按引脚重叠提取的补充锚点在 ECO 中可能被重新实现，变化与非零最终 DRC 会在日志和报告中明确列出。

## 发布与排障

每次 `verify_drc` 前按真实工艺设置 `-process` 和 `-node`，无论成功或失败都恢复检查前两个值。`CDS_RC_MODE=lef` 下运行时默认用 45，使用原技术 LEF 的近似 RC。`CDS_RC_MODE=qrc` 需要匹配完整叠层的技术文件。具体配置见 [RC 评估说明](RC-evaluation-policy.md#cadence-runtime-and-verification)。

发布文件是 `RESULTS_DIR/5_route.def`、`5_route.v`、`5_route.sdc` 以及 `OBJECTS_DIR/${DESIGN_NAME}_postRoute.enc` 和 `.enc.dat`。单独运行 `cds-restore` 可读回 ENC 并出报告，`cds-final` 使用 DEF、Verilog 和 SDC。两遍路由的原生日志位于 `LOG_DIR/cell_flip_pin_access.*`，同名 REPORTS_DIR 链接指向独立工作目录。检查 `harvest_audit.json`、`injected_audit.json`、`final_audit.json` 以及对应的 `.signals.rpt`、`.all.rpt` 和 `.connectivity.rpt`。通过审计后才发布新路由文件，同名旧文件保留在对应目录的 `.cell_flip_previous.*` 中。

`5_route.incomplete` 表示本次路由尚未成功发布。检查最新的 `harvest.stdout` 和 `route.stdout` 后，从 `cds-route` 重跑。`cds-restore` 与 `cds-final` 都拒绝在该标志存在时读取旧结果。最终汇总中的 DRC 数仅含信号网，全网结果请查 `final_audit.json` 中的 `routed.drc`。
