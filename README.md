# WinCC flexible SMART 离线工程技能

v0.4.0 供 Codex 在 Windows 上处理已保存关闭的 WinCC flexible SMART V5 **5.0.2.1** 工程快照。使用用户合法安装的数据组件。包内含自有脚本、无项目 ID 的规格样例和匿名验收摘要。


| 入口 | 范围 |
|---|---|
| `Inspect` | 完整文件集、规格和组件版本元数据检查 |
| `Prepare`、`VerifyPrepared`、`RunPrepared` | 准备新工作区、只读复核、从经复核的工作区执行 |
| `Inventory` | 导出画面、控件、原始引用前像、标签、绑定与参数链、字体，以及图片、共享文本、TextList、Popup 发现和各类读取不足 |
| `Preflight` | 在私有副本预检目标设备、模板、原生属性、存储过程参数和写前精确行计划 |
| `Generate` | 新建一个静态页，或一个内部 Int32、按下 SetValue=1 的按钮及数字 IO 代表页 |
| `Patch` | 精确几何、既有 Bool owner 引用修补、唯一嵌入 PNG / 独占 TextField / 显式消费者 TextList 替换，以及 v0.4 扩展：新建普通页（`createScreen`）、独立 S7 Classic DB 外部变量新建/改址改型（`createExternalTag`/`updateExternalTag`）、`PropertyTag` 变量重绑与 IOField 格式更新（`rebindPropertyTag`）、既有/新建普通页插入 `IOField`/`Switch`/`TextField`/`Rectangle`/`ActivateScreen` 跳转按钮及静态占位符替换（`insertScreenControl`）、单事务原子批处理（`batch`） |
| `Diff` | 比较两个快照的 SQL 用户表全行多重集，报告变化表及增删行哈希 |

当前写入设备合同为 V5021 SLPV1ColorI06。快照包含 `.hmismart`、配对 `_log.ldfsmart` 和全部同名资源 `.data`。模板必须来自目标工程，清单中的候选还须通过写入预检；带动态子对象的 Rectangle 不能作为静态模板。

owner 引用修补要求动态和原 Bool 绑定已完整存在，仅补 owner 的类型码与 GUID 引用。资源补丁操作已有对象：PNG 保持像素尺寸，正文写入限现有单项目语言和 plain text，TextList 必须在规格中列出整张列表的当前 SymbolicIO 消费者。v0.4 外部变量写入仅支持独立 `SIMATIC S7 Classic` DB 变量（`Bool`/`Int`/`DInt`/`Real`），对 `IsStructureElement=1` 结构体成员变量做写前强拦截；新建控件与页面跳转按钮均克隆目标工程实样并维护 33 槽 `LayerBlob` 与完整 `ForwardRefs`/`BackReference`。

可以请求“列出共享文本与图片消费者”“把指定 GraphicView 的现有图片换成同尺寸 PNG”“只改指定静态 TextField 正文”“修改某列表状态的显示文字，并列出受影响控件”“新建独立 DB 外部变量并重绑或新增 IOField/Switch 控件”“新增一个继承模板的普通页并添加跳转按钮”。从 `Inventory` 与 `Inventory.resourceAudit` 取得精确身份与原始 SHA，再按[工作流与规格](skills/wincc-smart-offline-engineering/references/workflow.md)执行。列表配置与过程值变量绑定分别审计。[资源与动作输出](skills/wincc-smart-offline-engineering/references/resource-audit.md)

其它版本/设备、从零建工程、通用状态图或通用事件脚本、Popup 写入、新建图片/List/SymbolicIO、多语言写入与结构体定义修改仍无合同。资源消费者完整性限声明的固定版本引用协议；额外 schema GUID 扫描仅针对 Text，未知 opaque 数据不宣称已解析。[后续候选](skills/wincc-smart-offline-engineering/references/research-candidates.md)

## 安装与检查

需要 Windows x64、PowerShell 7、SMART V5 合法安装及其 500.201.0.0 数据组件、.NET SDK 10 与 WindowsDesktop、SQL Server LocalDB 16。将 `skills/wincc-smart-offline-engineering` 整目录复制到 Codex skills 目录。若已有同名技能，先保留独立备份并合并本地资料。从新的 Codex 会话使用 `$wincc-smart-offline-engineering`。

每次使用技能时，Codex 会先只读检查 GitHub 默认分支。如果有更新，它会用中文概括从当前版本到目标提交的变化，附上对应的 GitHub 比较链接，再让你选择 **“现在更新”** 或 **“继续使用当前版”**。只有选择“现在更新”才会安装。版本一致就直接继续。若 GitHub 暂时无法访问，会说明情况并使用本机版本。也可以在 PowerShell 7 中从技能目录运行 `./scripts/Test-SmartSkillUpdate.ps1` 查看检查结果。

从 `v0.4.0` 标签复制技能目录或下载该标签的 ZIP 时，包内的 `references/upstream-version.txt` 提供版本基线，安装目录无需包含 `.git`。若安装未打标签的开发快照，请在复制完成后将**实际复制的提交**的完整 40 位 SHA 写入已安装技能的 `references/installed-upstream-commit.txt`。从 Git 工作区复制时，可在复制时运行 `git rev-parse HEAD` 获取该值。从 GitHub 下载单个提交的 ZIP 时，可从该提交页复制完整 SHA。

以下工程命令从包根运行。

```powershell
$entry = Join-Path $PWD 'skills/wincc-smart-offline-engineering/scripts/Invoke-SmartOffline.ps1'
& $entry -Help
& $entry -TemplatePath $savedSnapshot -SpecPath $layout -InstallRoot $installation
& $entry -Mode Inventory -SavedAndClosed -TemplatePath $savedSnapshot -WorkRoot $freshWork -InstallRoot $installation
# inventoryReport 取运行报告显示的 inventory.json 路径。
$inv = Get-Content -LiteralPath $inventoryReport -Raw -Encoding utf8 | ConvertFrom-Json
$inv.resourceAudit.resources.images
$inv.resourceAudit.resources.texts | Where-Object shared
$inv.resourceAudit.contracts.symbolicIO

& $entry -Mode Prepare -PreparedMode Patch -SavedAndClosed -TemplatePath $savedSnapshot -SpecPath $patchSpec -WorkRoot $freshPatch
& $entry -Mode VerifyPrepared -WorkRoot $freshPatch
& $entry -Mode RunPrepared -WorkRoot $freshPatch -InstallRoot $installation
```

代表页与新建控件/跳转按钮规格均须从目标快照清单取得真实模板 GUID。生成前用 Preflight 检查具体样本。生成或补丁需用户授权写入独立候选。运行报告可能包含项目文本和 ID，应随私有工程管理。

## 验证

```powershell
python tools/validate_release.py
pwsh -NoProfile -File tools/Test-SmartSkillUpdate.ps1
pwsh -NoProfile -File tools/Test-OfflineContracts.ps1
pwsh -NoProfile -File tools/Test-InventoryAndPatch.ps1
pwsh -NoProfile -File tools/Test-ExactAndWorkspace.ps1 -ScratchRoot $freshTestDirectory
pwsh -NoProfile -File tools/Test-AppearanceOwnerPatch.ps1
pwsh -NoProfile -File tools/Test-ResourceAudit.ps1
pwsh -NoProfile -File tools/Test-PngResourcePatch.ps1
pwsh -NoProfile -File tools/Test-OwnedTextPatch.ps1
pwsh -NoProfile -File tools/Test-TextListPatch.ps1
pwsh -NoProfile -File tools/Test-V4EngineeringPatch.ps1
```

OwnedText 测试默认运行查询/写入合成合同；传 `-NativeAssembly $builtNativeInteropDll` 另查本包已编译DLL的纯XML与缓存静态方法，不构造原生序列化器。具体执行组和断言数以版本验收中的实际参数为准。

同一源码修订的离线结果和工程软件未验证项分别记录在版本验收。SQL一致性、native数据与GDI栅格解码不证明 SMART 工程加载、保存重开、编译或 Runtime。历史状态图的用户绑定失败、v0.1/v0.2/v0.3 验收范围和中断的早期回归都保留。[版本验收](skills/wincc-smart-offline-engineering/references/release-validation.json) [能力历史](skills/wincc-smart-offline-engineering/references/capability-history.json)

## 许可

自有源码与文档使用 [MIT](LICENSE)，署名 Project contributors。Siemens 产品名称用于兼容性说明。厂商软件、第三方组件和用户工程不属于本包。
