# 已有页、动态、样式和字体的离线审查规则

这些规则来自所述 V5/设备历史案例。Inventory 导出可解码的引用和样式。Preflight 校验有限生成模板。批量业务样式、动态和字体修改仍属研究范围。

## 成员和动态

Visible/LayerVisible=false或离线PNG干净不能证明Runtime无重复。按Parent、全部33层、Group、真实Template、owned child和外入引用闭包展开成员，保留启动页/导航/连接/变量/事件。对Dynamic同时核准确TypeCode+GUID owner ForwardRefs、ParentProperties、trigger/cycle、Parent/Container/session与BackRefs；只有Parent和Tag正确仍不够。

历史后续案例补齐过owner引用发现路径，但没有软件绑定识别实证；保留先前用户绑定失败。复杂Trend/Alarm、ShowValueTable/Table*、有边界护栏的Increase/Decrease及部分device Context getter仍无通用合同。

## V5021边框和按钮

V5021 IO/SymbolicIO的EdgeStyle只有Full/Bottom合法，None非法；raw None而getter为Full可能是回退，不等于合法。BorderWidth0合法，缺键默认1。其它设备/版本须重新查谓词及消费者，不能仅凭CLR枚举或codec往返判断。

瞬时按钮审查按下、松开、禁用三态的存储颜色与原生默认，以及 PressedAuto、DisabledAuto 等开关。缺省且未解析的值记为 unresolved，显示效果仍需工程验收。保留 Mode、DownUp、SetBit/ResetBit、参数、命令 Tag、权限、文字和导航。真实 ON/OFF 开关、状态灯、报警红和导航继续沿用各自的语义。

## 字体和设计态占位

先 native 规范化再量度。历史 FontGenerator 将 10.5 Point 规范为 10 Point。工具报告 Point/Pixel、规范化前后描述和 96 dpi 度量，把 Pixel 及描述变化标为显示复核。历史整数 Point 候选仍有微小 em 与行高差异。保留完整 32 语言、字体族、Style、CharSet、Vertical 和 owner Font 引用，避免改写旧共享字体。

IO长0可来自FieldLength/FormatPattern的设计态占位，SymbolicIO还有TextOff/TextList分支；不能由占位判断绑定或为了隐藏占位改变量地址、量程、事件或IO格式。实际设计器/Font/SRT编译/Runtime裁剪和交叠另需证据，静态预览不替代。
