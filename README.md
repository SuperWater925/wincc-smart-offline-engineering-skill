# wincc-smart-offline-engineering-skill

WinCC flexible SMART 离线工程技能

用于 Codex 的 WinCC flexible SMART V5 **5.0.2.1** 离线技能，以及有明确边界的静态页/代表页生成源码。使用你自己合法安装的软件数据组件和已保存关闭的工程快照；仓库不附工程、数据库模板、Siemens DLL、安装包或许可证。

这不是 Siemens 官方 SDK，也不是 STEP 7-Micro/WIN SMART PLC 工具。产品内部数据结构只在所述版本/模板上有历史证据，不能承诺任意工程、控件或版本兼容。

## 能做什么

| 入口 | 范围 |
|---|---|
| Inspect（默认） | 文件集哈希、规格语法和路径检查；不挂库、不加载厂商组件、不启动软件 |
| Prepare | 向不存在的新工作区复制源码、完整快照和规格；需要 SavedAndClosed；WhatIf 不写文件 |
| Generate | 在独立候选中生成一个新静态页，或一个内部 Int32 + 按钮 SetValue=1 + IO 的代表页；使用本轮唯一 LocalDB、事务、全表比较、重挂/native回读和清理 |
| 参考规则 | 已有页的全层/Template闭包、typed动态引用、V5021 IO/按钮/字体审查；这些不是新生成器命令 |

公开版进行了路径/样本选择参数化和源码脱敏。**本次公开移植没有重新运行 Generate，没有加载、保存或编译任何 SMART 工程。** 历史有限模板曾有工程保存重开/编译记录，另一状态图曾被用户报告变量未绑定；后续引用/样式/字体候选仅有离线证据。匿名摘要和未验证边界见[能力历史](skills/wincc-smart-offline-engineering/references/capability-history.json)。私人原始工程和完整证据没有公开，匿名摘要不能替代独立复查。

## 依赖与输入

- Windows x64。公开包要求 PowerShell 7；公开包的文本/合同检查使用 PowerShell 7.6.6，完整生成兼容性没有在此公开移植中验证，也不承诺 Windows PowerShell 5.1。
- 合法的 WinCC flexible SMART V5 5.0.2.1 安装，历史程序集版本 500.201.0.0；显式传 `-InstallRoot`，不自动猜安装位置。
- Generate 需要 .NET SDK 10、对应 WindowsDesktop 运行时和 SQL Server LocalDB 16。自有 data-only 控制台目标 `net10.0-windows`；厂商组件有自身依赖。
- 自己的已保存关闭、可独占读取快照：`.hmismart`、同名 `_log.ldfsmart` 和所有同名前缀 `.data`。不重建缺失日志，不关闭编辑器、不强制解锁。
- 快照需要有相容、已审查的真实画面/控件/文本/字体等样本。**不是任意空工程即可生成。** 代表页还需要目标工程真实原生清单中的 Button、IO 和 SetValue entry GUID，详见[模板准备](skills/wincc-smart-offline-engineering/references/workflow.md)。Inspect 不读取数据库，仓库没有 Discovery 命令。

## 安装或搬迁

仅复制 `skills/wincc-smart-offline-engineering` 到 Codex skills 目录。下面命令从仓库根执行；已有同名技能立即停止，先由你选择独立备份/合并方案，避免覆盖自己的版本。

```powershell
$repo = (Resolve-Path '.').Path
$source = Join-Path $repo 'skills\wincc-smart-offline-engineering'
$codexRoot = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
$target = Join-Path $codexRoot 'skills\wincc-smart-offline-engineering'
if (Test-Path -LiteralPath $target) { throw '同名技能已存在，停止，勿覆盖。' }
New-Item -ItemType Directory -Force -Path (Split-Path $target -Parent) | Out-Null
Copy-Item -LiteralPath $source -Destination $target -Recurse
```

打开新 Codex 会话后使用 `$wincc-smart-offline-engineering`。也可让 `$skill-installer` 安装 GitHub 仓库内的 `skills/wincc-smart-offline-engineering` 目录；该公开仓库的命令参数形式为 `--repo SuperWater925/wincc-smart-offline-engineering-skill --path skills/wincc-smart-offline-engineering`。目标仓库为 [SuperWater925/wincc-smart-offline-engineering-skill](https://github.com/SuperWater925/wincc-smart-offline-engineering-skill)。不自动运行安装。

## 使用示例

从仓库根运行。路径由你输入；WorkRoot 必须全新且不与快照、安装目录或技能重叠。

```powershell
$entry = Join-Path (Resolve-Path '.').Path 'skills\wincc-smart-offline-engineering\scripts\Invoke-SmartOffline.ps1'
$layout = Join-Path (Resolve-Path '.').Path 'skills\wincc-smart-offline-engineering\assets\toolkit\examples\static-screen.json'
$snapshot = Read-Host '已保存关闭的快照主文件路径'
$installation = Read-Host '相容 SMART 安装根目录'
$workParent = Read-Host '独立输出父目录'
$newWork = Join-Path $workParent ('smart-run-' + [Guid]::NewGuid().ToString('N'))
& $entry -TemplatePath $snapshot -SpecPath $layout -InstallRoot $installation
& $entry -Mode Prepare -SavedAndClosed -TemplatePath $snapshot -SpecPath $layout -WorkRoot $newWork -WhatIf
```

实际 Prepare 去掉 WhatIf；实际 Generate 选择 `-Mode Generate` 并传同样的路径和 `-InstallRoot`，它会写新候选并运行本地数据组件/LocalDB，属于工程副本写入。遵守当前任务授权；只要求检查时不要执行生成。

两个 JSON 示例可携带、可编辑，不含客户对象 GUID。代表页示例是**未配置模板的规格**：为 Button/IO 增加各自 `templateId`，为 screen 增加 `setValueEntryTemplateId`，必须来自同一目标工程的已审查原生清单。公开版 Generate 会在加载厂商组件/创建数据库之前拒绝缺失、空或格式错误的这些值。SetValue 的产品系统 FunctionId 护栏仍固定在已验证版本，不能用任意二参数函数替代。

## 验证与分享

可选的发布文件检查需要 Python3.9+（仅标准库，无需PyYAML）；工程生成本身不需要Python。实际检查环境记录在release-validation摘要。

```powershell
python tools/validate_release.py
pwsh -NoProfile -File tools/Test-OfflineContracts.ps1
```

这两项仅验证公开包的文件/链接/JSON/哈希、PowerShell语法及合成规格/函数身份合同，不运行 Generate、LocalDB 或厂商组件。发布前检查记录见[公开版检查范围](skills/wincc-smart-offline-engineering/references/release-validation.json)。运行产生的工程/报告可能含你自己的数据，不要提交到公共仓库。

准备 GitHub 仓库后，上传解压后的**仓库根文件与目录**，保留 `skills/` 层级；不要只把 ZIP 当作源码上传。可按 [GitHub 官方上传说明](https://docs.github.com/en/repositories/working-with-files/managing-files/adding-a-file-to-a-repository) 操作。仓库采用全新公开历史；运行报告和用户工程不属于发布内容。

## 许可

自有源码与文档采用 [MIT](LICENSE)，署名 Project contributors。Siemens 产品名称仅用于兼容性说明；厂商软件、第三方组件和用户工程不在本仓库许可授予范围内。
