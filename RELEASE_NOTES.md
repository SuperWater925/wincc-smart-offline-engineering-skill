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
