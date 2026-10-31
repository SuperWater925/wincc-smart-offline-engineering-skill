# 已有页、动态、样式和字体的离线审查规则

这些是所述V5/设备历史案例提炼的规则，没有对应的新wrapper命令；不因此批量修改已有业务工程。

## 成员和动态

Visible/LayerVisible=false或离线PNG干净不能证明Runtime无重复。按Parent、全部33层、Group、真实Template、owned child和外入引用闭包展开成员，保留启动页/导航/连接/变量/事件。对Dynamic同时核准确TypeCode+GUID owner ForwardRefs、ParentProperties、trigger/cycle、Parent/Container/session与BackRefs；只有Parent和Tag正确仍不够。

历史后续案例补齐过owner引用发现路径，但没有软件绑定识别实证；保留先前用户绑定失败。复杂Trend/Alarm、ShowValueTable/Table*、有边界护栏的Increase/Decrease及部分device Context getter仍无通用合同。

## V5021边框和按钮

V5021 IO/SymbolicIO的EdgeStyle只有Full/Bottom合法，None非法；raw None而getter为Full可能是回退，不等于合法。BorderWidth0合法，缺键默认1。其它设备/版本须重新查谓词及消费者，不能仅凭CLR枚举或codec往返判断。

瞬时操作按钮可审查按下/松开/禁用三态及PressedAuto/DisabledAuto开关；工程自动推导可能覆盖自定义色。保留Mode、DownUp、SetBit/ResetBit及全部参数/命令Tag、权限、文字和导航。按下绿色只表示触摸反馈，不证明PLC执行。真实ON/OFF调试开关、状态灯、报警红及导航分别处理，不批量改成瞬时语义。

## 字体和设计态占位

先native规范化再量度。历史FontGenerator先Math.Round→Int32再按原Unit构造，例如10.5Point规范为10Point；Pixel与Point同数字不等价。历史整数Point候选的最大名义em漂移2/3px，部分GDI整数行高最多缩2px，非像素等价；完整32语言/字体族/Style/CharSet/Vertical和owner Font引用都要保全，旧共享字体不原位改。

IO长0可来自FieldLength/FormatPattern的设计态占位，SymbolicIO还有TextOff/TextList分支；不能由占位判断绑定或为了隐藏占位改变量地址、量程、事件或IO格式。实际设计器/Font/SRT编译/Runtime裁剪和交叠另需证据，静态预览不替代。
