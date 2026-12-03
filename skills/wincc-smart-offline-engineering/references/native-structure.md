# 已观察的内部数据合同

适用所述V5版本及已审查模板，不是公开SDK。公开源码清单见[toolkit-provenance.json](toolkit-provenance.json)，均为自有源码的公开派生版，不声明与私人原文件逐字节相同。

- 主文件是SQL数据文件，配对日志和资源保持完整；不能原位字节替换、仅改扩展名或只复制主文件。
- 从目标HmiTypeTable读取TypeCode，核ObjId/session、Parent/Container/类型和typed ForwardRefs/BackRefs。新对象GUID自行创建，模板对象和system合同从目标版本确认，不复制客户身份。
- 图层为33槽原生ArrayList，用户Layer0在index1；保留成员和顺序，所有权与Template闭包单独审查。
- Blob使用本机数据转换/序列化组件构造和回读；DLL名、方法名、INSERT或codec通过不证明完整host加载合同。
- 文本是owned HmiText及实际语言键的Utah结构，含XML转义正文、原生hash和最多100UTF-16单位缓存；不以Language0代替全部正文。共享字体维护typed引用及BackRefs。
- IO PropertyTag需要ProcessValue ParentProperties、准确trigger/cycle、新Tag身份与owner Dynamic引用。按钮按下为EventScript→FunctionList→SetValue entry→两参数，保留原生空编辑槽和参数位置。
- 真实存储过程参数由DeriveParameters核对；缺失/多余参数即失败，不猜表INSERT兜底。内部32位是Long.Internal；不要由Int字样猜位宽。
- 静态种子要同时核 owned child、native handle 和 owner ForwardRefs。ForwardRefs 为空而 SQL 仍有 Dynamic child，不能据空引用把它当静态模板。
- 窄 owner repair 只补现存 Rectangle 到 Bool Appearance 的 typed 引用。Parent/Container、动态形状、原标量 Bool、触发器和 BackReference 都是前提；不改 ByteBlob，不创建 Tag 或更改命令。具体前像与拒绝条件见[工作流](workflow.md)。
- 既有图片链为GraphicView.Picture→HmiImage→默认HmiInternalImage；当前已观察的全局图片device0可由页面device1控件引用，不把两者数字不同直接判坏。只支持明确global Folder、空容器/路径/32语言句柄、Image cache NULL和ImageType1/.png/gzip的窄替换形状；不是通用资源新建合同。
- TextList的Range EntryHandle与SymbolicIO的TextList句柄属于显示配置；ProcessValue的PropertyTag/Trigger属于独立变量绑定。修改既有条目正文必须显式确认全部列表消费者，并保全Range值/类型/成员、Tag、Trigger和控件。
- 资源审计的完整性以[列出的固定引用协议](resource-audit.md)为限。额外schema GUID列扫描仅Text；PNG/List依赖声明的typed/backrefs、scene/control/dynamic/parameter native和显式资源字段，未知opaque协议不被视为已经解析。

这里只证明受限内部合同。读取getter/设备谓词和工程软件加载属于不同层级，见[验证矩阵](validation-matrix.md)。
