# 安装输入、目标模板和便携工作区

依赖和安装见[公开仓库README](https://github.com/SuperWater925/wincc-smart-offline-engineering-skill#readme)。目标环境是Windows x64、PowerShell7（公开包检查使用7.6.6，不承诺5.1）、SMART V5 5.0.2.1/程序集500.201.0.0、.NET SDK10及WindowsDesktop、LocalDB16。其它环境未承诺兼容。工具不附厂商组件、数据库或模板；InstallRoot由用户传入，不加载工程host。

## 三种模式

Inspect默认只读，检查完整快照哈希、JSON整数/几何/命名合同和路径；InstallRoot如提供只读文件版本。它不读数据库、不证明所有依赖相容，也不能给出模板GUID或确认工程已关闭。`spec_ready_for_generate`仅表示规格的目标模板字段已配置，不是环境/工程兼容证明。

Prepare创建全新WorkRoot，复制源码到offline-generator、快照到templates、规格到specs，生成coordination/snapshot.lock.json及源前/副本/源后哈希记录。WhatIf不创建目录。新工作区不得与源快照、技能、安装或已知锁目录重叠；已有目录不覆盖。

Generate先staging再运行自有data-only助手及唯一LocalDB16；输出在新工作区verification/runs的唯一子目录。它会构建自己的助手并加载本地数据序列化组件。不调用SMART工程host/工程编译器/Runtime。实例清理只按本轮确切创建记录，失败如实报告，不按前缀批量清理。

只有明确要求写独立候选时运行Generate。输入声明SavedAndClosed不代表可停止编辑器；若存在协调锁目录，显式传CoordinationDirectory。没有锁文件也不证明编辑器已关闭。

## 模板与规格

版本1支持一个新普通画面。静态控件只有rectangle/text；代表页为一个新内部有符号32位Long.Internal、初值0、一个button按下SetValue=1、一个io绑定同一新变量，包含至少一个静态控件。IO固定六位整数格式；不新增PLC变量、链接或命令。

无GUID静态示例的自动选样只在同目标设备的现存普通画面/控件中选取，并有后续引用/几何/native护栏；不能保证选中样本适合你的工程。正式使用先取得目标工程自己的已审查原生清单，必要时填写screen.templateScreenId及各控件templateId；不得从别人的工程照抄GUID。多语言/复杂控件并非通用支持。

代表页不再依赖固定名字的私有Button。必须在自己的规格副本里填写：

- button.templateId：该目标工程洁净、可见、无既有事件/动态的Button样本。
- io.templateId：该目标工程已审查的IO样本，含所需空错误文本和PropertyTag链。
- screen.setValueEntryTemplateId：该目标工程已审查的SetValue函数条目及其完整两参数/空编辑槽/事件链。

这些GUID要通过目标工程真实原生清单或用户已有的受控模板资料取得。Inspect是文件检查，**不提供数据库对象发现功能**；本仓库没有Discovery命令。代表页JSON未配置上述值时可供Inspect/编辑，Generate会在创建工作区/加载厂商组件前拒绝。不能把样例缺GUID解释成能在任意空工程运行。

SetValue的FunctionId是产品版本合同身份，不是客户对象ID，保留精确系统身份护栏；入口对象ID仍由目标工程显式提供。条目不存在、函数身份错误或参数链不符则停止，不退化为任意两个参数的函数。该参数化改版只做合成规格/行合同测试，尚未重新做SMART生成或编译验收。

目标模板还须有同设备普通用户页/空Container、无动态TextField、内部Long datatype及单一实际项目语言。File-only Inspect不读取这些条件；实际数据库/native阶段的守门条件仍会拒绝不符合的模板。
