#!/usr/bin/env python3
"""
Diary Logger for Context Compressor.
Handles Phase 1 (extraction) and post-compression logging.

Features:
- Extract important content from session before compression
- Log compression events to daily diary
- Update MEMORY.md index
- Validate diary integrity
- Anti-corruption: backup before write, atomic append

Usage:
  python diary-logger.py extract <session.jsonl> <workspace_dir>
  python diary-logger.py log-compression <workspace_dir> --mode standard --before 8000 --after 4000
  python diary-logger.py validate <workspace_dir>
  python diary-logger.py update-index <workspace_dir>
"""

import json
import os
import sys
import shutil
import re
from datetime import datetime, timezone, timedelta
from pathlib import Path

CST = timezone(timedelta(hours=8))

EXTRACT_CATEGORIES = {
    "Decision": r"(?:决定|选择|decision|chose|decided to)",
    "Creative": r"(?:写了|创作|文章|poem|story|creative)",
    "Technical": r"(?:修复|解决|bug|fix|resolved|error|问题|配置|config)",
    "Fact": r"(?:偏好|喜欢|习惯|preference|fact|记住|记得)",
    "Conversation": r"(?:讨论|聊了|discussed|talked about)",
}

def today_cst():
    return datetime.now(CST).strftime("%Y-%m-%d")

def now_cst():
    return datetime.now(CST).strftime("%H:%M")

def get_diary_path(workspace_dir):
    return Path(workspace_dir) / "memory" / f"{today_cst()}.md"

def get_memory_index_path(workspace_dir):
    return Path(workspace_dir) / "MEMORY.md"

def get_soul_path(workspace_dir):
    return Path(workspace_dir) / "SOUL.md"

def ensure_memory_dir(workspace_dir):
    mem_dir = Path(workspace_dir) / "memory"
    mem_dir.mkdir(parents=True, exist_ok=True)
    return mem_dir

def atomic_append(filepath, content):
    """Append content to file with backup protection."""
    filepath = Path(filepath)
    bak_path = filepath.with_suffix(filepath.suffix + ".bak")

    if filepath.exists():
        shutil.copy2(str(filepath), str(bak_path))

    try:
        with open(str(filepath), 'a', encoding='utf-8') as f:
            f.write(content)
        if bak_path.exists():
            bak_path.unlink()
        return True
    except Exception as e:
        if bak_path.exists():
            shutil.copy2(str(bak_path), str(filepath))
            bak_path.unlink()
        print(f"ERROR: Failed to append to {filepath}: {e}")
        return False

def extract_text_from_content(content):
    """Extract text from message content (handles structured format)."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        texts = []
        for item in content:
            if isinstance(item, dict):
                if item.get("type") == "text" and item.get("text"):
                    texts.append(item["text"])
                elif "text" in item:
                    texts.append(str(item["text"]))
        return " ".join(texts)
    return str(content) if content else ""

def extract_important_from_session(session_path, workspace_dir):
    """Phase 1: Extract important content from session and write to diary."""
    session_path = Path(session_path)
    if not session_path.exists():
        print(f"ERROR: Session file not found: {session_path}")
        return []

    messages = []
    with open(str(session_path), 'r', encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
                messages.append(msg)
            except json.JSONDecodeError:
                continue

    extracted = []

    for msg in messages:
        try:
            inner = msg.get("message", msg)
            role = inner.get("role", "")
            content = extract_text_from_content(inner.get("content", ""))

            if role == "user" and len(content) > 10:
                for category, pattern in EXTRACT_CATEGORIES.items():
                    if re.search(pattern, content, re.IGNORECASE):
                        snippet = content[:200].replace('\n', ' ').strip()
                        extracted.append({
                            "category": category,
                            "role": role,
                            "snippet": snippet,
                            "full_content": content
                        })
                        break

            if role == "assistant" and "[SESSION SUMMARY]" in content:
                summary_text = content.replace("[SESSION SUMMARY]", "").strip()
                for line in summary_text.split('\n'):
                    line = line.strip()
                    if line.startswith('•') or line.startswith('-'):
                        m = re.match(r'^[•\-]\s*\[(\w+)\]\s*(.+)', line)
                        if m:
                            extracted.append({
                                "category": m.group(1),
                                "role": "summary",
                                "snippet": m.group(2)[:200],
                                "full_content": m.group(2)
                            })
        except Exception:
            continue

    if not extracted:
        print("No important content found to extract.")
        return []

    ensure_memory_dir(workspace_dir)
    diary_path = get_diary_path(workspace_dir)

    entry = f"\n---\n\n## 压缩提取 {now_cst()}\n\n"

    for item in extracted:
        cat = item["category"]
        snippet = item["snippet"]
        entry += f"### {cat}: {snippet[:50]}\n"
        entry += f"- **Context**: 从session中提取\n"
        entry += f"- **Content**: {snippet}\n"
        entry += f"- **Source**: {item['role']}\n\n"

    if atomic_append(diary_path, entry):
        print(f"Extracted {len(extracted)} items to {diary_path}")
    else:
        print("ERROR: Failed to write extraction to diary")

    return extracted

def log_compression(workspace_dir, mode, before_tokens, after_tokens, removed_lines=0):
    """Log a compression event to the daily diary."""
    ensure_memory_dir(workspace_dir)
    diary_path = get_diary_path(workspace_dir)

    saved_pct = ((before_tokens - after_tokens) / before_tokens * 100) if before_tokens > 0 else 0

    entry = f"\n---\n\n## 压缩执行 {now_cst()}\n\n"
    entry += f"### Compression: {mode} mode\n"
    entry += f"- **Before**: {before_tokens:,} tokens\n"
    entry += f"- **After**: {after_tokens:,} tokens\n"
    entry += f"- **Saved**: {saved_pct:.1f}%\n"
    entry += f"- **Removed lines**: {removed_lines}\n"
    entry += f"- **Timestamp**: {datetime.now(CST).isoformat()}\n\n"

    if atomic_append(diary_path, entry):
        print(f"Compression log written to {diary_path}")
    else:
        print("ERROR: Failed to write compression log")

    update_memory_index(workspace_dir, f"压缩执行 ({mode}): {before_tokens}→{after_tokens} tokens")

def update_memory_index(workspace_dir, note=""):
    """Update MEMORY.md with today's entry."""
    memory_path = get_memory_index_path(workspace_dir)

    if not memory_path.exists():
        content = f"---\n\n## 🌟 学习历程\n\n### {today_cst()}\n- {note}\n\n---\n\n_这个文件属于你。随着你了解自己，更新它。_\n"
        memory_path.write_text(content, encoding='utf-8')
        print(f"Created {memory_path}")
        return

    existing = memory_path.read_text(encoding='utf-8')
    today_str = today_cst()

    date_prefix = f"### {today_str}"
    if date_prefix in existing:
        lines = existing.split('\n')
        insert_idx = -1
        for i, line in enumerate(lines):
            if line.strip().startswith(date_prefix):
                insert_idx = i + 1
                break

        if insert_idx > 0 and insert_idx < len(lines):
            if note and note not in existing:
                lines.insert(insert_idx, f"- {note}")
                bak_path = memory_path.with_suffix(".md.bak")
                shutil.copy2(str(memory_path), str(bak_path))
                try:
                    memory_path.write_text('\n'.join(lines), encoding='utf-8')
                    bak_path.unlink()
                    print(f"Updated {memory_path}")
                except Exception as e:
                    shutil.copy2(str(bak_path), str(memory_path))
                    bak_path.unlink()
                    print(f"ERROR: Failed to update MEMORY.md: {e}")
        else:
            print("MEMORY.md date section found but could not insert")
    else:
        new_section = f"\n### {today_str}\n- {note}\n"
        insertion_point = existing.find("---\n\n_这个文件属于你")
        if insertion_point < 0:
            insertion_point = existing.rfind("\n---\n")
        if insertion_point > 0:
            updated = existing[:insertion_point] + new_section + "\n" + existing[insertion_point:]
        else:
            updated = existing + new_section

        bak_path = memory_path.with_suffix(".md.bak")
        shutil.copy2(str(memory_path), str(bak_path))
        try:
            memory_path.write_text(updated, encoding='utf-8')
            bak_path.unlink()
            print(f"Updated {memory_path} with new date section")
        except Exception as e:
            shutil.copy2(str(bak_path), str(memory_path))
            bak_path.unlink()
            print(f"ERROR: Failed to update MEMORY.md: {e}")

def validate_diary(workspace_dir):
    """Validate diary integrity: file existence, format, no corruption."""
    ensure_memory_dir(workspace_dir)
    diary_path = get_diary_path(workspace_dir)
    memory_path = get_memory_index_path(workspace_dir)
    soul_path = get_soul_path(workspace_dir)

    issues = []
    checks = []

    # Check 1: Today's diary exists
    if diary_path.exists():
        content = diary_path.read_text(encoding='utf-8')
        checks.append(f"✅ 今日日记存在: {diary_path.name} ({len(content)} chars)")

        # Check 2: Diary has proper header
        if content.startswith(f"# {today_cst()}"):
            checks.append("✅ 日记标题格式正确")
        else:
            issues.append(f"❌ 日记标题格式异常，期望 '# {today_cst()}'")

        # Check 3: Diary has content sections
        sections = re.findall(r'^## .+', content, re.MULTILINE)
        checks.append(f"✅ 日记包含 {len(sections)} 个章节")

        # Check 4: No empty sections (## header with no content)
        empty_sections = re.findall(r'^## .+\n\n(?=##|\Z)', content, re.MULTILINE)
        if empty_sections:
            issues.append(f"⚠️ 发现 {len(empty_sections)} 个空章节")

        # Check 5: No duplicate extraction markers
        extractions = re.findall(r'## 压缩提取', content)
        if len(extractions) > 3:
            issues.append(f"⚠️ 压缩提取次数过多: {len(extractions)} 次")

    else:
        issues.append(f"❌ 今日日记不存在: {diary_path}")

    # Check 6: MEMORY.md exists and has today's entry
    if memory_path.exists():
        mem_content = memory_path.read_text(encoding='utf-8')
        if today_cst() in mem_content:
            checks.append("✅ MEMORY.md 包含今日条目")
        else:
            issues.append("⚠️ MEMORY.md 缺少今日条目")
    else:
        issues.append("❌ MEMORY.md 不存在")

    # Check 7: SOUL.md exists
    if soul_path.exists():
        checks.append("✅ SOUL.md 存在")
    else:
        issues.append("❌ SOUL.md 不存在")

    # Check 8: memory directory has recent files
    mem_dir = Path(workspace_dir) / "memory"
    if mem_dir.exists():
        md_files = list(mem_dir.glob("*.md"))
        checks.append(f"✅ memory/ 目录包含 {len(md_files)} 个文件")
    else:
        issues.append("❌ memory/ 目录不存在")

    # Check 9: No .bak files (means previous writes succeeded)
    bak_files = list(Path(workspace_dir).rglob("*.bak"))
    if bak_files:
        issues.append(f"⚠️ 发现 {len(bak_files)} 个 .bak 文件（可能写入失败）: {[str(f) for f in bak_files]}")
    else:
        checks.append("✅ 无残留 .bak 文件")

    print("\n=== 日记完整性验证 ===\n")
    print("--- 检查通过 ---")
    for c in checks:
        print(f"  {c}")
    print()
    if issues:
        print("--- 发现问题 ---")
        for i in issues:
            print(f"  {i}")
    else:
        print("--- 无问题 ✅ ---")

    return len(issues) == 0

def main():
    if len(sys.argv) < 3:
        print("Usage:")
        print("  diary-logger.py extract <session.jsonl> <workspace_dir>")
        print("  diary-logger.py log-compression <workspace_dir> --mode standard --before 8000 --after 4000")
        print("  diary-logger.py validate <workspace_dir>")
        print("  diary-logger.py update-index <workspace_dir> [--note 'some note']")
        sys.exit(1)

    command = sys.argv[1]

    if command == "extract":
        if len(sys.argv) < 4:
            print("ERROR: extract requires <session.jsonl> <workspace_dir>")
            sys.exit(1)
        extract_important_from_session(sys.argv[2], sys.argv[3])

    elif command == "log-compression":
        if len(sys.argv) < 3:
            print("ERROR: log-compression requires <workspace_dir>")
            sys.exit(1)
        workspace_dir = sys.argv[2]
        mode = "standard"
        before = 0
        after = 0
        removed = 0

        i = 3
        while i < len(sys.argv):
            if sys.argv[i] == "--mode" and i + 1 < len(sys.argv):
                mode = sys.argv[i + 1]
                i += 2
            elif sys.argv[i] == "--before" and i + 1 < len(sys.argv):
                before = int(sys.argv[i + 1])
                i += 2
            elif sys.argv[i] == "--after" and i + 1 < len(sys.argv):
                after = int(sys.argv[i + 1])
                i += 2
            elif sys.argv[i] == "--removed" and i + 1 < len(sys.argv):
                removed = int(sys.argv[i + 1])
                i += 2
            else:
                i += 1

        log_compression(workspace_dir, mode, before, after, removed)

    elif command == "validate":
        if len(sys.argv) < 3:
            print("ERROR: validate requires <workspace_dir>")
            sys.exit(1)
        validate_diary(sys.argv[2])

    elif command == "update-index":
        if len(sys.argv) < 3:
            print("ERROR: update-index requires <workspace_dir>")
            sys.exit(1)
        note = ""
        i = 3
        while i < len(sys.argv):
            if sys.argv[i] == "--note" and i + 1 < len(sys.argv):
                note = sys.argv[i + 1]
                i += 2
            else:
                i += 1
        update_memory_index(sys.argv[2], note)

    else:
        print(f"ERROR: Unknown command '{command}'")
        sys.exit(1)

if __name__ == "__main__":
    main()
