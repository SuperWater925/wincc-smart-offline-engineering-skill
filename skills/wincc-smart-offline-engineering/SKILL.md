---
name: wincc-smart-offline-engineering
description: 离线检查和比较 WinCC flexible SMART V5 5.0.2.1 工程副本，审计资源与动作链，生成有限静态页或代表页，按精确前像调整几何、修补既有 Bool owner 引用，替换既有唯一 PNG、独占 TextField 正文或规格显式列明消费者的 TextList 条目正文。用于 Windows 已保存关闭快照和相容数据组件。
---

# WinCC flexible SMART 离线工程

## 每次使用先检查 GitHub

每次调用本技能，先从技能目录运行 `./scripts/Test-SmartSkillUpdate.ps1`。它只读比较本机安装基线与 [GitHub 源仓库](https://github.com/SuperWater925/wincc-smart-offline-engineering-skill) 默认分支的最新提交。同一次调用内执行多个工程步骤只查一次。

- `current` 表示提交一致，直接继续用户的任务。
- 收到 `update_available` 时，根据提交说明和比较页，简要说明从本机版本到目标提交改了什么。区分功能、修复和文档变更。提交标题不足时查看差异或发布说明。给出版本或短提交号及比较链接，再询问“现在更新”或“继续使用当前版”，等待用户选择。
- 用户选择“继续使用当前版”后继续原任务，下次调用重新检查。用户选择“现在更新”后，先备份本机技能，再从回执中列出的确切目标提交合并 `skills/wincc-smart-offline-engineering/`，保留本机定制。验证安装成功后将目标完整 SHA 写入 `references/installed-upstream-commit.txt`，重读技能并继续原任务。更新失败时恢复备份并说明原因。
- `unavailable` 或 `history_mismatch` 时简要说明本次无法确认更新的原因，继续使用本机技能。

## 开始工程操作

使用用户合法安装的数据组件和独立的已保存关闭快照。读[工作流](references/workflow.md)，用 `scripts/Invoke-SmartOffline.ps1` 的 `-Help` 或默认 `Inspect` 核对输入。


## 边界与路由

- 工程 host、GUI、Runtime、仿真、PLC 连接和下载均在此工具范围之外。按本任务的授权执行离线操作。
- 原工程、安装目录和旧证据均只读。完整快照包括主文件、配对日志和全部同名前缀 `.data`。发现文件缺失、占用或协调锁冲突时停止依赖步骤。
- `Inspect` 和 `VerifyPrepared` 只读文件。用 `Inventory` 导出目标工程清单及[资源与动作审计](references/resource-audit.md)，`Preflight` 审查生成计划，`Diff` 对照两个独立快照的用户表。SQL 操作只挂本次另复制的私有文件集。
- 生成前读[原生结构](references/native-structure.md)。代表页的 Button、IOField 和 SetValue 模板 GUID 须来自目标工程；用清单筛选后再预检。设备和样式规则见[离线审查](references/review-rules.md)。
- `Patch` 规格见[工作流](references/workflow.md)：普通页直系静态 Rectangle/TextField 几何、既有两行 Bool Appearance 缺失 owner 引用、唯一 GraphicView 既有同尺寸嵌入 PNG、独占 TextField 单语言正文，以及规格显式列明全部 SymbolicIO 消费者的既有 TextList 单值条目正文。资源补丁不新建或克隆对象，不重绑变量；每类独立校验消费者、前像、父子/设备和图层。
- 通用业务绑定、批量样式、状态图、Popup 写入、新建图片/List/SymbolicIO、多语言/多页写入仍超出当前合同。Popup 仅发现类型、实样、函数注册与不足。已有专项与包外概念按[研究候选](references/research-candidates.md)登记；引用完整性只限声明的固定版本协议，不能把未知 opaque 数据视为已审。

## 写入与验收

经授权的 `Generate` 和 `Patch` 写入新候选。使用任务唯一 LocalDB 16 实例，按写前精确行键和字段计划在事务内对账全表行多重集，正常重挂复查、执行 CHECKDB 和相应 native 读回，清理本轮实例。失败保留候选和报告，源文件及配套资源用完整哈希复验。

按[验收矩阵](references/validation-matrix.md)分别报告文件保全、SQL、native 编解码、设备谓词或消费者结果，以及工程加载、编译和 Runtime 的证据。单独保留控件图层顺序、原生引用类型、参数位置和字体度量。

本版本的实际验证范围见[版本验收](references/release-validation.json)。历史状态图有用户绑定失败，后续修订止于所列离线证据。[能力历史](references/capability-history.json)

自有公开源码与文档采用[MIT](LICENSE)，独立复制技能目录时保留该许可通知。
