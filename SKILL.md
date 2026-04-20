---
name: Context Compressor
slug: context-compressor
version: 4.0.0
description: 自动上下文压缩。当session超阈值时，先提取重要内容到日记，再压缩JSONL。支持light/standard/aggressive模式。触发条件：session>8K tokens、用户要求压缩、心跳维护时发现session过大。
metadata: {"openclaw":{"emoji":"📦","requires":{"bins":[]},"os":["linux","darwin","win32"]}}
---

# Context Compressor 📦

**两阶段压缩：先提取，再压缩。不提取就压缩 = 丢信息。**

## 何时压缩

| 条件 | 动作 |
|------|------|
| Session > 8K tokens（~32K字符） | 主动压缩 |
| 用户说"压缩上下文"/"compress context" | 立即压缩 |
| 心跳检查发现session膨胀 | 主动压缩 |
| 长任务开始前，session已很大 | 先压缩再继续 |

**不要压缩**：任务进行中、session即将结束、刚压缩过且仍低于2倍阈值。

## Token估算

| 内容 | 公式 | 说明 |
|------|------|------|
| 主要中文 | `字符数 / 1.5` | 中文token密度高 |
| 主要英文 | `字符数 / 4` | 英文token密度低 |
| 混合 | `字符数 / 3` | 通用估算（脚本默认） |
| JSON/代码多 | `字符数 / 3.5` | 结构化内容更紧凑 |

**注意**：以上为粗略估算，实际token数因模型而异。建议用模型官方tokenizer精确计算。

**快速判断**：session文件 > 32K字符 ≈ > 8K tokens（混合内容），该压缩了。

---

## Phase 1: 提取（必须先做）

扫描session中间部分，把重要内容存到外部文件。

| 要提取的 | 存到哪里 | 格式 |
|---------|---------|------|
| 用户偏好/事实 | SOUL.md → 偏好部分 | 更新或新增bullet |
| 关键决策/结论 | memory/YYYY-MM-DD.md | `## Decision: <topic>` |
| 创作作品全文 | memory/YYYY-MM-DD.md | `## Creative: <title>` |
| 重要对话摘录 | memory/YYYY-MM-DD.md | `## Conversation: <topic>` |
| 技术解决方案 | memory/YYYY-MM-DD.md | `## Technical: <issue>` |
| 新话题/类别 | SOUL.md → 事件索引 | 新增条目 |
| 闲聊/日常 | **不存** | — |

**日记追加格式**：

```markdown
---

## 压缩提取 HH:mm

### <Category>: <Brief Title>
- **Context**: 为什么重要
- **Content**: 实际信息
- **Session ref**: 大致轮次范围
```

**日记追加，绝不覆盖。**

---

## Phase 2: 压缩Session

### 优先级系统（从低到高删）

| 优先级 | 内容 | 删减顺序 |
|--------|------|---------|
| P0 | 无法解析的行（安全保留） | 保留 |
| P1 | 大型tool输出（>2000字符） | 1st |
| P2 | 导航/探索调用（ls, pwd, grep未命中） | 2nd |
| P3 | 成功但常规的tool调用 | 3rd |
| P4 | 冗长的assistant解释 | 4th |
| P5 | 日常寒暄（"好的""谢谢"） | 5th |
| P6 | 有意图的用户消息 | 保留 |
| P7 | 最近对话（tail） | 保留 |
| P8 | System消息 | 保留 |
| P9 | 已有Summary（合并处理） | 合并 |
| P10 | Session header | 保留 |

### 压缩模式

| 模式 | Token目标 | 操作 | 适用场景 |
|------|----------|------|---------|
| light | 6K | 只删P1-P2 | 刚过阈值，主要是tool膨胀 |
| standard | 4K | 删P1-P3，摘要P4-P5 | 常规维护（默认） |
| aggressive | 2.5K | 删P1-P5，最大化摘要 | session很长，需要最大压缩 |

### 操作步骤

```
1. 读取 session JSONL
   路径: ~/.openclaw-autoclaw/agents/<agentId>/sessions/<sessionId>.jsonl

2. 估算token数，低于阈值则退出

3. 备份原文件 → <sessionId>.jsonl.bak

4. 分类每行（P0-P8）

5. 识别tail（从末尾往前数60行P6+内容）

6. 按优先级从低到高删除（不删tail）
   直到token数达标或只剩P6+

7. 生成 [SESSION SUMMARY]（合并已有摘要，不要堆叠）
   ≤6条bullet，每条≤2行，带文件引用

8. 组装：header + summary(1行) + tail

9. 验证：每行有效JSON、至少1条user+1条assistant、token数达标

10. 写入，验证通过后删.bak，失败则回滚

11. 日志：追加到 memory/YYYY-MM-DD.md
```

### Summary格式

```
[SESSION SUMMARY]
• [Decision] <决定内容> → memory/<YYYY-MM-DD>.md##Section
• [Technical] <解决方案> → memory/<YYYY-MM-DD>.md##Section
• [Fact] <关键事实>
• [State] <当前任务状态>
• [Warning] <未来必须知道的事>
```

**规则**：≤6条、每条≤2行、带文件引用、用标签分类、只写结果不写过程。日期使用当天日期。

### 处理已有Summary

如果session中已有 `[SESSION SUMMARY]`：
1. 解析旧summary
2. 与新内容合并
3. 去重（旧State替换为新State，已解决的Warning删除）
4. 结果始终只有一条 `[SESSION SUMMARY]`

**绝对不要堆叠多条summary。**

---

## 安全与恢复

| 步骤 | 动作 |
|------|------|
| 压缩前 | 复制 `.jsonl` → `.jsonl.bak` |
| 验证通过 | 删除 `.jsonl.bak` |
| 验证失败 | 回滚 `.jsonl.bak` → `.jsonl` |
| 手动恢复 | 用户可从 `.jsonl.bak` 恢复 |

验证清单：每行有效JSON ✅ 至少1条user消息 ✅ 至少1条assistant消息 ✅ token数达标 ✅

---

## 脚本（可选）

如需脚本化执行，见 `scripts/` 目录：

| 脚本 | 平台 | 用法 |
|------|------|------|
| `compress-session.ps1` | Windows | `.\compress-session.ps1 -SessionFile <path> [-Mode standard] [-KeepTail 60] [-DryRun]` |
| `compress-session.sh` | Linux/macOS | `./compress-session.sh <session-file> [mode] [keep-tail] [dry-run]` |

**模型内操作优先**：直接用read/write/exec工具按上述步骤执行，比脚本更灵活。

---

## 配置

| 参数 | 默认值 | 说明 |
|------|--------|------|
| tokenThreshold | 8000 | 超过此token数触发压缩 |
| charThreshold | 32000 | 备用：超过此字符数触发 |
| keepTail | 60 | 保留最近对话的最小行数 |
| mode | standard | 压缩模式：light/standard/aggressive |
| autoBackup | true | 压缩前自动备份 |

---

## 最佳实践

1. **先提取再压缩** — 不提取就压缩 = 永久丢失信息
2. **按token不是按行** — 100行短对话 ≠ 100行tool输出
3. **先删tool调用** — 最低价值、最高token，通常单这一步就能省20-40%
4. **只有一条summary** — 合并不堆叠
5. **summary里引用外部文件** — 让未来的自己能找到详情
6. **不中途压缩** — 等任务边界再压缩
7. **日志记录** — 压缩后追加到日记：`"Compressed X→Y tokens (mode)"`
