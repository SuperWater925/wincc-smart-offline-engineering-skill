# 资源与动作审计

本版同修订实际验收已通过：资源Inventory、三个新Patch、六项预设拒绝与Diff等15项实际操作；392项纯合同断言；29个native数据样本。SQL、native与工程未验证层分别记录在版本验收。

`Inventory` 的 `resourceAudit` 在原页面、控件、变量和函数清单之外，返回 `resources`、`contracts`、`issues` 和 `coverage`。此结果只读，不启动工程 host，也不修改资源或参数。

资源包含 Text 正文、全部实际语言键与 32 个缓存槽，Image→InternalImage 的默认句柄、原始路径和 PNG 元数据，以及 TextList→Range→Text 配置。缓存和参数的 `state=null/empty/bytes` 与原始 Base64 区分 SQL NULL、空字节及非空前像。`texts[].consumerIds/shared` 帮助发现共用正文；TextList 配置和 SymbolicIO 的变量绑定分别报告。

Text按真实 `IsFormattedText` 区分：false 的日期格式或 literal XML样字符串按原文读，不解析成markup；true才解析有界XML，坏XML保留具体错误；NULL/未知flag不猜为false。`storedTexts`保留各语言实际存储字符串，`plainTexts`是plain原文或已解析正文，`formattedTexts`仅含格式化XML。Message控件的ViewTypes由受产品/程序集版本约束的Message.Interfaces数据enum解析，不启动消息管理器或工程host。

图片检查仅接受有界 gzip PNG：压缩 16 MiB、解压 64 MiB、边长 8192、总像素 16 Mi。它检查 CRC、限定的静态 chunk 次序和 GDI 全栅格解码，输出尺寸、PNG/栅格哈希与 alpha 统计；拒绝 APNG。它不是完整 PNG 标准认证，也不能证明 SMART 渲染或编译。其它图像格式保留具体失败，不影响无关文本和引用读取。

`contracts.referenceEdges` 合并带来源的消费者边：所有 live typed ForwardRefs、未删除 BackReferences、screen/item/dynamic/parameter 的原生句柄、图像默认/语言句柄、列表范围与参数对象列，以及 dbo `uniqueidentifier` 列对 live Text ID 的等值发现。SQL 扫描排除所选 owner 身份列；BackReference 表单独按 `ObjDest` 消费 `ObjSource` 的正确方向归一化，避免重复误判。不能映射到 live owner 的行仍保留为未解析消费者。损坏的 typed 引用、原生读取不完整和悬空 BackReference 均可见。

这里的完整性仅针对列出的固定版本引用协议。连接、变量、配方、库等其它 opaque 二进制、非 GUID 字符串标识以及未复制侧车文件不被宣称已经解析。只读发现不会自动批准写入：每种 Patch 仍须独立校验目标类型、所有实际消费者、父子/设备/容器、typed 引用、前像与页面 33 层顺序。

动作审计按 EventScript→FunctionList→Entry→Position 展开参数，保留函数注册、对象类型及 `NativeValue` 数据类型和值。`popupDiscovery` 分别列出类型映射、实际 live Popup 对象、函数注册和候选调用；类型存在不能证明有可用样本或参数合同。Popup 写入不受支持，不补猜缺失参数或尾部常量。Appearance 和组/层审计保留完整可解析数据字段与顺序，不据此新建状态配色或业务绑定。

读取先按 live/session -1 统计资源行数和二进制大小，再物化受限资源。单类最多 20,000 行、所选二进制合计 256 MiB；每个 text blob 2 MiB、普通数据 blob 8 MiB。超限类别列在 `readBounds/issues`，不得据空结果认定“没有资源”。native 调用每批最多 32 项并核对完整响应键集合。

侧车完整性由 `Inspect`、准备清单和文件哈希报告；SQL 资源读取不能发现未复制的原目录文件。正文可读多个实际语言键，不等于支持多语言写入。实际版本验收范围见 [release-validation.json](release-validation.json)。
