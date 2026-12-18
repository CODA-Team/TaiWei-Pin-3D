# Innovus 上层引脚两遍路由

## 入口

以下示例在 `TaiWei-Pin-3D/` 下使用 GCD。两遍路由使用 Layer-Flip：首遍反转金属层与切割层顺序，不更换单元库、宏或电源网络。OpenROAD 在全局布线阶段执行自己的 `pin_access`，无需运行这里的两遍路由。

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

`CDS_PIN_ACCESS=1` 启用两遍路由，`0` 走单遍原生路由。Nangate45、ASAP7 和异构 3D 平台都有 profile，常规 `cds-route` 默认开启。缺少 profile 时报告错误；未配置接入层的新平台可显式设为 `0`。独立的 `cds-tiered-postroute-eco` 只接受单遍路由。切换方案时请使用新的 variant，从相同 CTS 输入开始，不要混用旧 ENC。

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
- 设计配置沿用 `DESIGN_NAME`、`LEF_FILES`、`LIB_FILES`、`MIN_ROUTING_LAYER`、`MAX_ROUTING_LAYER`、`NUM_CORES`、实际工艺 `PROCESS` 和运行设置 `CDS_PROCESS_NODE`，以及现有 MMMC、RC 和 HBT 阻挡设置。使用 QRC 时需要有效的 `QRC_FILE`。LEF 列表的首项是技术 LEF，后续项应提供两层实际单元抽象。反向技术视图只用于第一遍，不能用来评估时序。
- `RESULTS_DIR` 需要完整的 `4_cts.def`、`4_cts.v` 和 `4_cts.sdc`。Verilog、SDC、实例 master、位置、朝向和 `SPECIALNETS` 保持不变。首遍只在 DEF 的生成型过孔中交换 `LAYERS` 两端、`ENCLOSURE` 和 `OFFSET`。具名的 `RECT` 和库过孔不改名。
- `CDS_PIN_ACCESS_PROFILE` 默认是平台 `pin_access/profile.json`，参考 [Nangate45](../platforms/nangate45_3D/pin_access/profile.json)、[ASAP7](../platforms/asap7_3D/pin_access/profile.json) 和 [异构](../platforms/asap7_nangate45_3D/pin_access/profile.json)。`pin_layers` 和 `cuts` 均填**原始上层**实际层名；`additional_pin_layers` 用于 SRAM 等只在部分设计出现的引脚层，只在目标引脚确实使用时扩大 DRC 检查范围。`upper_suffix` 和 `lower_suffix` 识别原始层归属，不要求成对的单元库。
- `cuts` 中的 `def_layer` 必须与该切割层相邻。带 `pin_layer` 的条目只保留与同网引脚正面积重叠的补充锚点，其他条目是必需锚点。`precheck_layers` 指定回注后的检查层。
- 默认从实际技术 LEF 生成反向视图。`route_tech` 可指定不同的正式技术 LEF（相对 profile 的路径）。`height_reference` 默认 `stack`，以金属上下表面反射高度；若高度相对各自 die 的衬底定义则用 `die`。交换 `ABOVE/BELOW`、`FROMABOVE/FROMBELOW` 与堆栈范围端点。跨切割层间距表只接受已支持的对称格式，遇到无法安全换向的表时直接报错。
- 首遍默认显式禁止布线后自动换孔，避免把针对临时走线优化的孔阵列带入第二遍。`harvest_swap_vias: true` 沿用工具的换孔策略。`harvest_auto_via` 只覆盖首遍的自动生成过孔设置，缺省沿用 `CDS_ROUTE_USE_AUTO_VIA`。`harvest_eco: true` 在首遍审计前运行 `ecoRoute -fix_drc`，除非显式要求 `SKIP_CDS_ROUTE_REPAIR=1`。以上选项不改变正式路由参数和接入检查。

## 两遍路由和检查

`CDS_PIN_ACCESS_REROUTE_CLOCKS=1` 在工作副本中移除 `NETS` 里标为 `USE CLOCK` 的已有 `FIXED` 和 `ROUTED` 走线。原始 CTS、时钟树实例、连接、约束和 `SPECIALNETS` 保持不变。设为 0 可以保留已有走线。第二遍始终启用 `-routeDesignFixClockNets true` 保护时钟锚点。此写法在 Innovus 21.39 和 25.12 上都可读写，21.39 不接受 `-route_fix_clock_nets`。即使 CTS 中尚无时钟布线，第一遍也可能为时钟引脚生成锚点。

第一遍只在临时进程中交换 `MIN_ROUTING_LAYER` 和 `MAX_ROUTING_LAYER`，保留物理层名。在两遍里按原始 master 的归属绑定电源端。电源端必须有真实的物理连接；逻辑重连不能替代缺失的宏电源过孔。第一遍的附加布线参数由 `CDS_PIN_ACCESS_ROUTE_ARGS` 提供。只有一个端点的网会记录在 `single_terminal_pins`，不计入需布线引脚。名称带有 UNCONNECTED 的多端点网仍然需要通过检查。脚本检查目标层 DRC、已路由网连通性和引脚覆盖，再按完整端点集合将锚点关联回原始 DEF 网名。生成型 via 映射交换堆叠两侧的 enclosure 和 offset，实际几何在回注后复查。

第二遍加载原始 CTS 与 FIXED 锚点。只有每个回注锚点的 master、网名、坐标、层、矩形和状态均匹配，目标引脚几何一致，且预检层 DRC 通过时才开始路由。`DETAILED_ROUTE_END_ITERATION` 默认为 20，附加参数使用 `CDS_ROUTE_ARGS`。默认再执行一次 `ecoRoute -fix_drc`，`SKIP_CDS_ROUTE_REPAIR=1` 或 `CDS_ROUTE_DRC_ECO=0` 跳过这一项。随后验证信号及全网 DRC、几何连通性和目标引脚覆盖。发布要求必需锚点保持 FIXED，所有目标引脚保持可达，且通过连通性检查。按引脚重叠提取的补充锚点在 ECO 中可能被重新实现，变化与非零最终 DRC 会在日志和报告中明确列出。

## 发布与排障

每次 `verify_drc` 前按真实工艺设置 `-process` 和 `-node`，无论成功或失败都恢复检查前两个值。`CDS_RC_MODE=lef` 下运行时默认用 45，使用原技术 LEF 的近似 RC。`CDS_RC_MODE=qrc` 要求在 profile 中额外指定反向栈的 `harvest_qrc`，不能复用第二遍原栈的 `QRC_FILE`。两个路径不同不代表工艺已标定；匹配性仍由平台维护者核实。具体配置见 [RC 评估说明](RC-evaluation-policy.md#cadence-runtime-and-verification)。

发布文件是 `RESULTS_DIR/5_route.def`、`5_route.v`、`5_route.sdc` 以及 `OBJECTS_DIR/${DESIGN_NAME}_postRoute.enc` 和 `.enc.dat`。单独运行 `cds-restore` 可读回 ENC 并出报告，`cds-final` 使用 DEF、Verilog 和 SDC。两遍路由的原生日志位于 `LOG_DIR/layer_flip_pin_access.*`，同名 REPORTS_DIR 链接指向独立工作目录。检查 `harvest_audit.json`、`injected_audit.json`、`final_audit.json` 以及对应的 `.signals.rpt`、`.all.rpt` 和 `.connectivity.rpt`。通过审计后才发布新路由文件，同名旧文件保留在对应目录的 `.layer_flip_previous.*` 中。

`5_route.incomplete` 表示本次路由尚未成功发布。检查最新的 `harvest.stdout` 和 `route.stdout` 后，从 `cds-route` 重跑。`cds-restore` 与 `cds-final` 都拒绝在该标志存在时读取旧结果。最终汇总中的 DRC 数仅含信号网，全网结果请查 `final_audit.json` 中的 `routed.drc`。
