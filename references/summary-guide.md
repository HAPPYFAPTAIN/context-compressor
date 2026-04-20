# Summary Writing Guide

好的summary = 有用上下文。差的summary = 垃圾上下文。

## 结构

```
[SESSION SUMMARY]
• [Topic] <结果/决定> → memory/<YYYY-MM-DD>.md##Section
• [Topic] <结果/决定> → SOUL.md#EventIndex
• [State] 当前任务状态
• [Facts] 关键事实（如有）
• [Warning] 未来必须知道的事（如有）
```

## 标签

| 标签 | 用途 | 示例 |
|------|------|------|
| `[Decision]` | 在选项间做了选择 | `[Decision] 文件夹式组织（非平铺/标签） → memory/<YYYY-MM-DD>.md##Decision:FileOrg` |
| `[Creative]` | 创作产出 | `[Creative] 散文"秋雨"完成 → memory/<YYYY-MM-DD>.md##Creative:AutumnRain` |
| `[Technical]` | 技术问题已解决 | `[Technical] 修复Windows路径编码bug → memory/<YYYY-MM-DD>.md##Technical:PathEncoding` |
| `[Fact]` | 新事实 | `[Fact] 用户偏好暗色模式，工作在UTC+8` |
| `[State]` | 当前任务进度 | `[State] 文件重构完成，3/5目录已迁移` |
| `[Warning]` | 未来轮次必须知道的关键信息 | `[Warning] 不要删除 /tmp/xyz，后台进程仍在使用` |

## 规则

| 规则 | 原因 |
|------|------|
| ≤6条 | 更多=噪音，未来的自己不会读 |
| 每条≤2行 | 密集比冗长好 |
| 带文件引用 | 未来的自己能找到详情 |
| 用标签分类 | 快速扫描 |
| 明确写出当前状态 | "调试X中途，下一步：Y" 是关键上下文 |
| 省略显而易见的 | "用户说了你好" = 无用。"用户决定迁移到React" = 有用 |
| 写结果不写过程 | "迁移到了React" 不是 "讨论了迁移选项，然后用户选择了React" |

## 好与坏的示例

### ❌ 差

```
• 用户问文件组织，讨论了几个选项，看了三种不同方法，最终选了文件夹方式
• 有一些tool调用报错但我们修好了
• 用户似乎偏好简单方案
```

问题：太冗长、无标签、无文件引用、描述过程而非结果、"似乎"含糊

### ✅ 好

```
• [Decision] 文件夹式组织（非平铺/标签） → memory/<YYYY-MM-DD>.md##Decision:FileOrg
• [Technical] 修复Windows路径编码bug → memory/<YYYY-MM-DD>.md##Technical:PathEncoding
• [State] 文件重构完成，3/5目录已迁移
```

## 处理已有Summary

1. **解析**旧summary的所有bullet
2. **合并**旧bullet与新bullet
3. **去重**：旧`[State]`→替换为新`[State]`，已解决的`[Warning]`→删除
4. **结果**始终只有一条`[SESSION SUMMARY]`

### 合并示例

```
已有：
• [Decision] 用PostgreSQL做主DB → memory/<YYYY-MM-DD>.md##Decision:DB
• [State] Schema设计进行中

新增：
• [Technical] 修复用户仪表盘N+1查询 → memory/<YYYY-MM-DD>.md##Technical:N+1
• [State] Schema完成，API端点50%完成

合并后：
• [Decision] 用PostgreSQL做主DB → memory/<YYYY-MM-DD>.md##Decision:DB
• [Technical] 修复用户仪表盘N+1查询 → memory/<YYYY-MM-DD>.md##Technical:N+1
• [State] Schema完成，API端点50%完成
```

## 常见错误

| 错误 | 修正 |
|------|------|
| 写"用户说了..." | 替换为决定/事实本身 |
| 写段落 | 用bullet，≤2行 |
| 无文件引用 | 加 `→ memory/date.md##Section` 或 `→ SOUL.md#Section` |
| 堆叠多条summary | 始终合并为一条`[SESSION SUMMARY]` |
| 包含tool调用细节 | 摘要结果，不摘要过程 |
| 忘记当前状态 | 始终包含`[State]`bullet |
