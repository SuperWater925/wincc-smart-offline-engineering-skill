---
name: wincc-smart-offline-engineering
description: 离线检查 WinCC flexible SMART V5 5.0.2.1 工程副本，使用已审查模板生成有限静态页或按钮IO代表页，并审查动态引用、样式与字体数据。公开移植版仅做离线合同检查；不是通用SDK、MicroWIN PLC工具或设备运行工具。
---

# WinCC flexible SMART 离线工程

使用用户合法安装的数据组件和独立的已保存关闭快照。便携入口限Inspect/Prepare/静态或代表页Generate；已有页引用、样式、字体仅有参考规则。不能从零构造任意完整工程、控件或跨版本通用SDK。

## 边界与路由

- 此公开技能只提供离线工作流，不启动GUI、工程host、Runtime、仿真，不连接PLC或下载。历史某项目的GUI禁令和失败不是所有用户永久权限政策；独立的软件验收须按用户当前授权另做，本技能不会隐式执行。
- 原工程、安装目录及旧证据只读。完整快照包括主文件、配对日志和全部前缀资源；缺日志/锁冲突即停，不关闭编辑器、强解锁或重建日志。
- 默认读[workflow.md](references/workflow.md)，再用`scripts/Invoke-SmartOffline.ps1`的Help/Inspect。Prepare/Generate要求SavedAndClosed；声明不替代独占文件复制和协调锁。
- 生成静态/代表页前，读[native-structure.md](references/native-structure.md)与[validation-matrix.md](references/validation-matrix.md)。代表页必须显式提供目标工程的Button/IO/SetValue entry样本GUID；示例没有这些值，不可直接Generate。
- 审查已有页、IO/按钮或字体时读[review-rules.md](references/review-rules.md)和[known-issues.md](references/known-issues.md)。没有状态图实验生成器或通用修复命令。

## 写入与验收

经授权的Generate只写新候选：唯一任务LocalDB16实例，不连接或清理现存实例；真实存储过程参数预检、事务、全部用户表多重行比较、正常重挂/CHECKDB、native回读及仅自身实例清理。失败保留候选与报告，不覆盖原文件或既有交付。

精确比较值、类型、顺序、重复、图层及引用归属，不能以数量/类型集合代替。分开报告文件保全、SQL、codec、消费者/设备合法性、工程加载、编译和Runtime。候选完成约定验收后才发布；旧编译产物或success字段不能补缺层。

本公开移植未重新Generate或做工程加载/编译。历史有限样本有软件验证；另一状态图有用户绑定失败，后续改进只到离线候选。事实和证据缺失见[capability-history.json](references/capability-history.json)，公开包检查见[release-validation.json](references/release-validation.json)。这些匿名摘要不是私人原始证据，也不证明新工程可用。

自有公开源码与文档采用[MIT](LICENSE)，独立复制技能目录时保留该许可通知。
