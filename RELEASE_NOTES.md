# v0.4.0

新增 6 项面向实际工程联调的受限离线 `Patch` 能力及 7 项原生编解码操作（`EngineeringV4NativeOperations.cs`），全部沿用独立临时 LocalDB 16、写前精确行计划、全 94 表对账、重挂一致性校验、`DBCC CHECKDB` 与逐项原生回读：

- `createScreen`：克隆既有普通编号页新建普通页（支持 `usingTemplate: true/false`），并在 `batch` 内注册 `screenRefName`。
- `createExternalTag`：在既有设备变量文件夹下新建独立 `SIMATIC S7 Classic` DB 外部变量（`Bool`/`Int`/`DInt`/`Real`），经 `spInsertTag` + `spInsertASAddress` + 3 条 BackReference 及原生 `addressBuild` 双向回读写入。
- `updateExternalTag`：按精确 `beforeAddress`/`beforeDataType` 更新既有独立 DB 外部变量地址与/或数据类型（联动更新 `HmiAddressTable`、`HmiTagTable` 与 `DataType` BackReference）；对 `IsStructureElement=1` 结构体成员变量做写前强拦截，避免破坏结构体偏移。
- `rebindPropertyTag`：按精确前像将既有 `IOField`/`SymbolicIOField`/`Switch` 的 `PropertyTag (ProcessValue)` 重绑至目标变量（支持 `batch` 内 `afterTagRefName`），并可选更新 `IOField` 的 `formatPattern`/`fieldLength`/`mode`。
- `insertScreenControl`：克隆目标工程实样在普通编号页（既有或新建）插入绑定 `IOField`/`Switch`、`ActivateScreen` 画面跳转按钮 `navButton` 或静态 `TextField`/`Rectangle`，维护 33 槽 `LayerBlob` 与完整引用链；可选 `replacePlaceholderId` 软删除并从 `LayerBlob` 移除同页静态无动态 `TextField` 占位符。
- `batch`：在单个 `Serializable` 事务内原子执行 1..400 个子操作，支持 `tagRefName`/`screenRefName` 跨步骤引用新对象，并按页面合并写入单次 `LayerBlob` 更新（新建页直接嵌入 `spInsertScreen`）。

新增 `tools/Test-V4EngineeringPatch.ps1`（29 项隔离合同与负例断言）；全部 10 组仓库纯测试（411 项 JSON 合同断言 + 更新检查测试）及 `tools/validate_release.py` 在同修订源码下全部通过。离线真实工程实测覆盖 8 步冒烟 batch、158 步全量工程 batch（94 表精确对账、重挂零差异、CHECKDB 通过、后置全量只读 Inventory 0 增量问题）及 `IsStructureElement=1` 负例零变更回滚。

本版本仍只报告离线文件、SQL、native 编解码与只读 Inventory 证据；SMART 编辑器加载、保存关闭重开、工程编译和 Runtime/PLC 行为仍标记为未验证。保留 v0.1/v0.2/v0.3 历史验收记录与 v0.4 开发期修复历史。[用法](README.md) [实际验收](skills/wincc-smart-offline-engineering/references/release-validation.json) [失败历史](skills/wincc-smart-offline-engineering/references/known-issues.md)

# v0.3.1

每次调用 SMART V5 技能时，Codex 会先检查 GitHub 默认分支。发现新提交时会用中文说明变化并提供比较链接，由用户选择“现在更新”或“继续使用当前版”。GitHub 暂时无法访问时，仍可用本机技能处理工程。

通过标签 ZIP 或直接复制发行版技能目录安装的用户，均可用随包的版本标记检查更新，无需 Git 工作区。安装未打标签的开发快照时可记录其确切提交。[安装与检查](README.md#安装与检查)

# v0.3.0

最终冻结源码通过15项实际离线操作（含6项预设拒绝）、392项纯合同断言及29个native样本。

新增资源与动作只读审计：嵌入图片与alpha、共享正文和语言缓存、TextList范围、SymbolicIO配置与变量链、事件有序参数、Appearance/组/层及Popup发现。每类记录覆盖范围、消费者来源和未解析原因。

新增三个精确前像补丁：替换既有唯一GraphicView的同尺寸嵌入PNG；替换独占静态TextField的单项目语言正文；按规格显式列明整列表消费者，替换既有Decimal TextList单值条目正文。保留现有变量、触发器、控件和图层，不自动克隆资源或重绑业务。

保留v0.1公开历史和未发布的本地v0.2基线、用户报告的状态绑定失败及后续离线限制。资源观察曾因每批输入超过32项停止，保留失败并仅分批恢复原输入。发布使用逐字节Git属性和清洁载荷清单，保全已验源码哈希。

本轮只报告离线文件、SQL、native数据与GDI栅格证据。没有SMART工程加载、保存重开、编译或Runtime证据；Popup写入、共享Text克隆、多语言写入与新资源创建仍无合同。消费者完整性限声明的固定版本引用协议。[用法](README.md) [实际验收](skills/wincc-smart-offline-engineering/references/release-validation.json) [失败历史](skills/wincc-smart-offline-engineering/references/known-issues.md)

既有Generate、geometry与owner修补的真实SQL证据沿用v0.2保存基线；本轮旧分支做纯合同回归，不宣称v0.3完整重跑所有旧功能。
