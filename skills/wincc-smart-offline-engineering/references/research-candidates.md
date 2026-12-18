# 后续原生合同候选

本页登记已接入范围之外的后续方向。v0.3新增资源/动作只读审计和三个既有资源窄补丁；v0.4新增独立S7 Classic DB外部变量新建/更新、PropertyTag重绑、普通页新建、控件（IOField/Switch/TextField/Rectangle/navButton）插入与单事务原子batch，其同修订离线验收以[版本验收](release-validation.json)为准。历史项目专用实现与包外说明不能替代可调用实现和同修订证据。

| 方向 | 已有线索 | 验证入口与边界 |
|---|---|---|
| Popup | 审计分别发现原生类型、实际对象、函数注册与有序参数；无完整正样本时明确不足。 | 仍无Popup writer，不复制外部固定类型码、GUID或含义未确认的参数；类型存在不等于有调用样本。 |
| TextList / SymbolicIO | 已有配置/范围/正文/消费者只读审计，支持显式消费者清单下的单值条目替换及既有SymbolicIO的ProcessValue重绑（`rebindPropertyTag`）。 | 新建列表、范围、SymbolicIO控件仍需新合同。空Triggers不能证明状态切换已验证。 |
| 图片与资源 | 已有PNG/alpha/消费者审计及既有唯一同尺寸PNG替换，写入只改OleStream。 | 新建/克隆图片、跨尺寸、共享或多语言图像、其它格式仍需独立样本；不从PNG推断全部图片合同。 |
| 共享文字与多语言 | 可读取全部实际正文语言键、缓存和共享消费者；独占单语言plain TextField可受限替换。 | 共享Text copy-on-write、富文本和多语言写入仍未实现；不凭外部说明替换已证formatter参数。 |
| 状态动画 | Bool Appearance、Visibility、按钮反馈与字体有项目级历史合同；其它状态范围、空 Trigger 和 alpha 仍需样本。 | Integer 状态、视觉选中、按钮禁用、联锁、设备状态分开验收；业务状态编码和配色由目标工程确认。 |
| Layer / Group / PageGroup | v0.4已支持普通页新建、单事务合并更新33槽`LayerBlob`插入直系控件及软删替换静态TextField占位符。 | 控件Group成员修改、已有非占位符控件删除、页面文件夹与Popup容器仍无写入合同，不能混作PageGroup合同。 |
| 结构体变量定义 | v0.4已对`IsStructureElement=1`结构体成员加写前强拦截，避免破坏结构体偏移。 | 结构体类型（UDT）增删字段或改偏移仍无写入合同；当前推荐新建独立DB变量后重绑。 |
| 其它侧车 | 当前文件合同覆盖主文件、配对日志和同名前缀 `.data`。 | 发现其它侧车先记录用途和消费路径，不能默默丢弃，也不能仅按扩展名把邻项目文件混入。 |

吸收外部经验时重写为本机待验证合同，不迁入未审代码、私人路径、工程身份、状态映射或版本假设。原厂 editor 的真实渲染、保存关闭重开、完整编译和 Runtime 是独立证据层；当前任务禁止这些操作时继续标未验，不以 SQL/native 或预览图替代。
