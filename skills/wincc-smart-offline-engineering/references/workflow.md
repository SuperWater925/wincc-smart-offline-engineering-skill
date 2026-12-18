# SMART V5 v0.4.0 工作流

使用 Windows x64、PowerShell 7、WinCC flexible SMART V5 5.0.2.1 / 500.201.0.0 组件、.NET SDK 10 与 WindowsDesktop、LocalDB 16。原始工程和证据只读。选择已保存关闭的完整快照，已有协调锁目录用 `-CoordinationDirectory` 指定。文件可读与缺少锁均无法证明工程已经关闭。

## 选择入口

- `Inspect` 检查工程三类文件和哈希，可选规格只接受 Generate 的单页格式；不要向 Inspect 传 Patch 规格。字段 `spec_ready_for_generate` 仅检查生成规格的模板 ID 存在和格式，不能证明实际目标可写。
- `Prepare` 写入全新的 `WorkRoot`，按 `-PreparedMode` 保存计划，默认 Generate。工作区存放经源前、复制结果、源后哈希核对的工程集、源码、规格和锁记录。可先用 `-WhatIf`。
- `VerifyPrepared` 只读检查原输入、暂存文件与当前工具源码。工作区需保持原位置，源文件与规格需可读、哈希一致。使用新的调查目录可再次准备。
- `RunPrepared` 完成同样的复核后，在暂存区下创建新的 run。若直接使用下列 SQL 模式，入口先自动准备工作区。
- `Inventory` 在新 scratch 快照上读取持久化 session -1 的对象，输出 `inventory.json`。逐项报告支持的 native 解析结果、无法读取或拒绝成为生成模板的原因。controls 的 `ownerForwardRefs` 保存原始 SQL 前像：NULL 为 `null`，空 varbinary 为 `""`，非空为 Base64；`typedForwardReferences` 另供类型/GUID审查，不能用它重建 NULL/空值前像。
- `Inventory.resourceAudit` 包含图片链、正文/共享消费者/语言缓存、TextList范围、SymbolicIO配置与绑定、动作有序参数、Appearance/组/层以及Popup发现。`coverage`与逐项错误区分“没有资源”和“未能读取”，用法见[资源审计](resource-audit.md)。
- `Preflight` 使用 Generate 对应规格。在新 scratch 快照上完成设备与样本检查和精确行计划，确认用户表内容保全。报告可能带有本次试算的新 GUID，正式 Generate 独立重新计划。
- `Diff` 传入 `-ComparisonPath`，以相同表结构并列比较两份独立副本。报告变更表、每个用户表的列序与完整行多重集摘要。不同表/列结构时报错。它针对 SQL 行内容，文件集各自另有哈希记录。
- `Generate` 和 `Patch` 写新候选，事务内以全表比较核对写前精确行计划。重挂比较、CHECKDB、相应 native 读回和本轮 LocalDB 清理均成功，才将 `summary.json` 的 success 置为 true。失败候选仍会保留作诊断。

SQL 操作需要 `-SavedAndClosed`、显式安装目录及新的工作区，使用本次自建唯一 LocalDB 16 实例。逻辑只读模式的 attach/detach 仍可能改写 scratch 主文件和日志。工程 host、GUI、Runtime、仿真、PLC 接入和设备下载均在工具范围之外。

## 生成模板

布局规格版本 1 支持一个新普通页。静态控件限 `rectangle`、`text`，文本使用一个实际项目语言；代表页另含一个内部 signed Long、一个按钮和数字 IOField。按钮 `OnButtonDown` 执行 `SetValue=1`，IO 的 ProcessValue 只绑定同一个新内部 tag，格式固定六位整数。

选择 V5021 SLPV1ColorI06 的普通页、合规矩形、无动态 TextField 和可解析的 font。静态样例可自动选种子，遇不兼容种子可用 `screen.templateScreenId` 与各控件 `templateId` 精确指定。模板对象要从同一项目和对应设备确认。代表页必须显式指定三件。

- `button.templateId` 使用无既有事件/动态、原生 Mode 为 Text 或 TextCheckBack 的可见样本。
- `io.templateId` 使用有空错误文本、单一 ProcessValue PropertyTag 链及相容边框的数字 IOField 样本。
- `screen.setValueEntryTemplateId` 使用带两参数、空编辑槽和事件链的本机产品 SetValue entry。

`Preflight` 检查 V5021 原生 IO 边框谓词、getter 回退、按钮三态存储色和默认来源、字体描述及单位。Pixel 或字体描述规范化变化需要显示复核。颜色默认来源可能为 unresolved，显示及设备实际效果有独立验收。样本无匹配身份或原生合同不符时停止写入。

## 已有页精确 Patch

适用于固定设备的普通页上，静态 Rectangle 或 TextField 在其直接图层槽内有唯一位置。填写目标工程 `Inventory` 所见页面与控件 ID，以及当前和期望的完整几何。使用 `-Mode Patch -SpecPath $patchSpec`。

只检查文件时使用 `Inspect -TemplatePath $snapshot`，不附 Patch 规格。需要在不挂库的情况下检查 Patch JSON 形状，可用 `Prepare -PreparedMode Patch -SavedAndClosed -TemplatePath $snapshot -SpecPath $patchSpec -WorkRoot $freshWork -WhatIf`；实际行前像、设备和引用合同仍由后续 Patch 在私有副本核对。

```json
{
  "version": 1,
  "operation": "layout",
  "screenId": "填写目标页 GUID",
  "controlId": "填写目标控件 GUID",
  "before": {"x": 12, "y": 16, "width": 120, "height": 30},
  "after": {"x": 24, "y": 16, "width": 120, "height": 30}
}
```

布局补丁要求准确前像、正尺寸和画面范围，并拒绝缺少图层证据、模板/Group、动态或相冲突的 Blob 几何。需要修改控件业务属性、事件、标签绑定，或者在已有页新建/替换控件时，应选用下方对应的 v0.4 显式操作或评估是否超出合同。

### 既有 Bool Appearance 的 owner 引用修补

`repairAppearanceOwnerRef` 只补普通页直系 Rectangle 到其唯一既有 Appearance 的 typed ForwardRef。先用 Inventory 定位缺链，再提供页面、owner、dynamic 的精确 ID 和 owner ForwardRefs 的完整前像：

```json
{
  "version": 1,
  "operation": "repairAppearanceOwnerRef",
  "screenId": "填写目标页 GUID",
  "controlId": "填写 Rectangle GUID",
  "dynamicId": "填写既有 Appearance GUID",
  "beforeForwardRefs": null
}
```

`beforeForwardRefs` 直接取目标 control 的 `ownerForwardRefs`，原样保留 `null` 或 Base64 字符串，包括 `""`。不要用字符串转换把 NULL 变空串，不要从 `typedForwardReferences=[]` 猜原始前像。当前合同只接受无既有 owner 引用的前像；有其它引用、目标引用已存在或类型冲突时拒绝。动态必须是已启用、无周期、无闪烁的 Bit0 两行 Bool Appearance，范围为 0/1，使用一个非空触发器身份和现存标量 Bool；Internal 与已审查 SIMATIC S7 Classic Bool 形态按现存类型/地址/连接关系核对，不能将修补用于新建业务绑定。

写入计划只允许该 owner 的 `HmiBasicTable.ForwardRefs` 一列变化。原页面、LayerBlob、owner 与 Appearance 的 Blob、Tag/地址/连接、触发器、唯一 Tag→Dynamic BackReference 均保全。事务内按完整前像更新，提交后重挂并独立读回同一链。补链通过只证明此离线引用修补，不证明 SMART 识别绑定、工程编译或 Runtime 切换。

### 替换既有唯一嵌入 PNG

`replaceGraphicPng` 要求普通页直系 GraphicView 经 Picture、typed 引用和 BackReference 唯一指向既有 global device 0 的 Image→InternalImage；资源属于已知 Folder，容器空、无外部路径、32语言句柄全 NULL、缓存 Image 为 NULL。只改指定 InternalImage 的 OleStream，不创建图片或控件。新 PNG 必须通过有界 CRC/静态 chunk 次序/GDI 全栅格解码并保持原像素尺寸，alpha 元数据一同回读。

从用户指定控件查 `resourceAudit.resources.images` 的 `consumerIds` 与 `replacementDiscovery`，取 imageId、internalImageId、beforePngSha256；screenId/controlId来自同一Inventory的控件记录。只读发现字段不能代替 Patch 自身校验。将 PNG 字节以规范 Base64 内嵌规格，后续 Prepare 冻结整份规格，不传外部图片路径：

```powershell
$patch = [ordered]@{
    version = 1; operation = 'replaceGraphicPng'
    screenId = $screenId; controlId = $controlId
    imageId = $imageId; internalImageId = $internalImageId
    beforePngSha256 = $beforePngSha256
    pngBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($replacementPng))
}
$patch | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $patchSpec -Encoding utf8
```

共享资源、语言别名、未知或额外实际消费者、尺寸不符、非 PNG/APNG、外部路径和错误前像均拒绝。消费者完整性限[声明的引用协议](resource-audit.md)，不宣称任意 opaque 格式已解析。

### 替换独占 TextField 正文

`replaceOwnedText` 使用普通页直系静态 TextField 的既有 Text/Font 链。Text必须仅由该控件消费，且只有一个实际项目语言、无样式的 `<text>` plain string。共享 Text、额外事件/动态、其它格式或未知元数据拒绝；不做自动克隆。保留字体、MiscellaneousHashtable和非正文元数据，只更新所需的 TextHashtable、4个原生Hashcode和32语言缓存字段。

```json
{
  "version": 1,
  "operation": "replaceOwnedText",
  "screenId": "填写目标页 GUID",
  "controlId": "填写 TextField GUID",
  "textId": "填写既有 Text GUID",
  "rawTextHashtableSha256": "填写原始 TextHashtable 的大写 SHA256",
  "afterText": "离线文字 & A < B"
}
```

原始SHA直接取 `resourceAudit.resources.texts[].hashtable.sha256`；不要用可见正文重新编码后猜前像。换行与长度服从目标 MaxLength/IsMultiline。写入后核原生正文、原始字节、缓存/hash及其它依赖均吻合计划。多语言只读发现不意味着多语言写入。

### 替换既有 TextList 条目正文

`replaceTextListEntry` 限既有 Decimal TextList 的既有单值 Range及其独占 Others/Formatted Text，复用单项目语言 plain-text codec。每个消费者必须是合规设备普通页的直系SymbolicIO成员，33层中唯一；Template、Group和Popup消费者拒绝。每个消费者须保留确切native TextList句柄和唯一BackReference，额外、重复或未知入引用拒绝。规格须显式列明当前整张列表全部 SymbolicIO 消费者身份：

```json
{
  "version": 1,
  "operation": "replaceTextListEntry",
  "listId": "填写既有 TextList GUID",
  "rangeId": "填写既有单值 Range GUID",
  "textId": "填写该 Range 的既有 Text GUID",
  "rawTextHashtableSha256": "填写原始 TextHashtable 的大写 SHA256",
  "afterText": "新的状态显示文字",
  "expectedConsumerIds": ["填写当前每个 SymbolicIO 消费者 GUID"]
}
```

列表与范围身份/计数取 `resourceAudit.resources.textLists`，正文SHA取texts，消费者由其列表消费者与 `contracts.symbolicIO` 交叉确认。数组是从Inventory取得的完整前像集合，必须与实际一致，不能只写当前页面上的控件；不得据名称相同猜为同一列表。这次更新只更改该Text正文/hash/cache，保留RangeFrom/To/Type、EntryHandle、列表/计数、其它条目、控件、Font、Tag和Trigger。它修改显示文字，不新建列表、控件或重绑变量。用户已授权修改整张列表时可直接执行；若目标仅为某一个共享控件，需要先说明整列表影响和当前没有独立复制能力。SymbolicIO的ProcessValue链与列表配置独立验收。

### v0.4 工程扩展 Patch：外部变量、变量重绑、新建普通页、控件插入与原子 batch

以下 6 项操作均沿用 `-Mode Patch -SpecPath $patchSpec`、独立临时 LocalDB 16、全表写前行计划对账、重挂一致性复查、`DBCC CHECKDB` 与原生读回：

1. **`createExternalTag`**：在既有设备变量文件夹下新建独立 `SIMATIC S7 Classic` DB 外部变量（`Bool`/`Int`/`DInt`/`Real`），`Bool` 须给 `bitOffset (0..7)`，非 `Bool` 禁止 `bitOffset`：
```json
{
  "version": 1, "operation": "createExternalTag",
  "folderId": "目标 HmiFolder GUID", "name": "EnableLimitBypass",
  "dataType": "Bool", "dbNumber": 4, "byteOffset": 2, "bitOffset": 0
}
```
2. **`updateExternalTag`**：按精确 `beforeAddress`/`beforeDataType` 更新既有独立外部变量（强制拒绝 `IsStructureElement=1`，联动更新 `HmiAddressTable`、`HmiTagTable` 及 `DataType` BackReference）：
```json
{
  "version": 1, "operation": "updateExternalTag",
  "tagId": "目标 HmiTag GUID",
  "beforeAddress": "DB 9 DBW 4", "beforeDataType": "Int",
  "dataType": "Real", "dbNumber": 9, "byteOffset": 4
}
```
3. **`rebindPropertyTag`**：按 `beforeTagId` 重绑既有 `IOField`/`SymbolicIOField`/`Switch` 的 `PropertyTag (ProcessValue)`（在 `batch` 内可用 `afterTagRefName` 引用前序新建变量），并可选更新 `IOField` 的 `formatPattern`/`fieldLength`/`mode`：
```json
{
  "version": 1, "operation": "rebindPropertyTag",
  "screenId": "目标页 GUID", "controlId": "目标控件 GUID",
  "beforeTagId": "原变量 GUID", "afterTagRefName": "Step1_Pressure",
  "formatPattern": "9999", "fieldLength": 4
}
```
4. **`insertScreenControl`**：克隆目标工程真实模板（`kind: "io" | "switch" | "text" | "rectangle" | "navButton"`）插入普通编号页（支持 `screenId` 或 `batch` 内的 `screenRefName`），更新 `LayerBlob`；`navButton` 通过目标工程中已审 `ActivateScreen` 函数项模板（产品函数 ID `bec8f1e5-2ab1-45f6-ad91-1d37c469eb91`）生成 `OnButtonUp`/`OnButtonDown` 跳转事件链（支持 `targetScreenId` 或 `targetScreenRefName`）；可选 `replacePlaceholderId` 将同页既有静态无动态 `TextField` 占位符从 `LayerBlob` 移除并软删除：
```json
{
  "version": 1, "operation": "insertScreenControl",
  "screenId": "目标页 GUID", "kind": "navButton", "name": "Btn_OpenParams",
  "templateId": "真实可见 Button 模板 GUID",
  "activateScreenEntryTemplateId": "真实 ActivateScreen FunctionListEntry GUID",
  "targetScreenRefName": "Parameters", "text": "Open Parameters",
  "layer": 10, "x": 26, "y": 366, "width": 440, "height": 44
}
```
5. **`createScreen`**：克隆既有普通编号页新建普通页（默认 `usingTemplate: true` 继承全局模板页眉/底栏），在 `batch` 中注册 `screenRefName` 供后续控件与 `navButton` 直接引用：
```json
{
  "version": 1, "operation": "createScreen",
  "name": "Parameters", "templateScreenId": "参考普通页 GUID",
  "number": 36, "usingTemplate": true
}
```
6. **`batch`**：在单事务内原子执行 1..400 个子操作（支持 `createScreen`/`createExternalTag`/`updateExternalTag`/`rebindPropertyTag`/`insertScreenControl`/`replaceOwnedText`/`layout`），共享 `tagRefName`/`screenRefName` 符号表并按页面合并单次 `LayerBlob` 更新（新建页直接嵌入 `spInsertScreen`）。

## 命令示例

```powershell
& $entry -Mode Prepare -PreparedMode Generate -SavedAndClosed -TemplatePath $snapshot -SpecPath $layout -WorkRoot $freshWork
& $entry -Mode VerifyPrepared -WorkRoot $freshWork
& $entry -Mode RunPrepared -WorkRoot $freshWork -InstallRoot $installation
& $entry -Mode Diff -SavedAndClosed -TemplatePath $baseline -ComparisonPath $candidate -WorkRoot $freshDiff -InstallRoot $installation
```

报告路径在每次运行的 `verification/runs/<run>/reports`。保留全文件集、写前预期行、实际差异、重挂与清理记录。评价工程可用前，独立确认相同文件集的工程加载和完整编译。[验收矩阵](validation-matrix.md)
