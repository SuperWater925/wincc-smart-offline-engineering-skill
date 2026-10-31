# 已观察的内部数据合同

适用所述V5版本及已审查模板，不是公开SDK。公开源码清单见[toolkit-provenance.json](toolkit-provenance.json)，均为自有源码的公开派生版，不声明与私人原文件逐字节相同。

- 主文件是SQL数据文件，配对日志和资源保持完整；不能原位字节替换、仅改扩展名或只复制主文件。
- 从目标HmiTypeTable读取TypeCode，核ObjId/session、Parent/Container/类型和typed ForwardRefs/BackRefs。新对象GUID自行创建，模板对象和system合同从目标版本确认，不复制客户身份。
- 图层为33槽原生ArrayList，用户Layer0在index1；保留成员和顺序，所有权与Template闭包单独审查。
- Blob使用本机数据转换/序列化组件构造和回读；DLL名、方法名、INSERT或codec通过不证明完整host加载合同。
- 文本是owned HmiText及实际语言键的Utah结构，含XML转义正文、原生hash和最多100UTF-16单位缓存；不以Language0代替全部正文。共享字体维护typed引用及BackRefs。
- IO PropertyTag需要ProcessValue ParentProperties、准确trigger/cycle、新Tag身份与owner Dynamic引用。按钮按下为EventScript→FunctionList→SetValue entry→两参数，保留原生空编辑槽和参数位置。
- 真实存储过程参数由DeriveParameters核对；缺失/多余参数即失败，不猜表INSERT兜底。内部32位是Long.Internal；不要由Int字样猜位宽。

这里只证明受限内部合同。读取getter/设备谓词和工程软件加载属于不同层级，见[验证矩阵](validation-matrix.md)。
