#!/usr/bin/env python3
"""Batch compressor for OpenClaw sessions. v5.0 — fixed removable filter, added backup."""

import os
import sys
import json
import shutil

def parse_line(line):
    try:
        obj = json.loads(line)
        if 'type' not in obj or obj['type'] != 'message':
            return 0

        role = obj.get('message', {}).get('role', '')

        if role == 'toolResult':
            content = obj.get('message', {}).get('content', '')
            content_len = len(str(content)) if content else 0
            return 1 if content_len > 2000 else 3

        if role == 'assistant':
            content = obj.get('message', {}).get('content', '')
            if isinstance(content, list):
                for part in content:
                    if isinstance(part, dict) and part.get('type') in ('tool_use', 'toolCall'):
                        return 3
            if isinstance(content, str) and '[SESSION SUMMARY]' in content:
                return 9
            return 6

        if role == 'user':
            return 7
        if role == 'system':
            return 8

        return 5
    except:
        return 0

def compress(input_path, target_chars=16000, tail_lines=60):
    with open(input_path, 'r', encoding='utf-8') as f:
        lines = [l.rstrip('\n\r') for l in f if l.strip()]

    total_chars = sum(len(l) for l in lines)

    if total_chars <= target_chars:
        return 0

    header_end = min(3, len(lines))

    scored = []
    for i, line in enumerate(lines):
        priority = 10 if i < header_end else parse_line(line)
        scored.append((i, priority, len(line), line))

    tail_start = len(scored)
    tail_count = 0
    for i in range(len(scored) - 1, header_end - 1, -1):
        if scored[i][1] >= 6:
            tail_count += 1
            if tail_count >= tail_lines:
                tail_start = scored[i][0]
                break

    removable = [(i, p, l) for i, p, l, _ in scored if i >= header_end and i < tail_start and p in (1, 2, 3, 4, 5)]

    removed_count = 0
    removed_chars = 0
    remove_set = set()
    max_iter = 5000
    iter_count = 0

    for idx, prio, length in sorted(removable, key=lambda x: (x[1], -x[2])):
        if total_chars - removed_chars <= target_chars:
            break
        if iter_count >= max_iter:
            break
        remove_set.add(idx)
        removed_count += 1
        removed_chars += length
        iter_count += 1

    keep = [s[3] for s in scored if s[0] not in remove_set and s[1] != 9]

    has_user = any(parse_line(l) == 7 for l in keep)
    has_assistant = any(parse_line(l) in (3, 6) for l in keep)

    if not (has_user and has_assistant):
        return -1

    bak_path = input_path + '.bak'
    shutil.copy2(input_path, bak_path)

    try:
        with open(input_path, 'w', encoding='utf-8') as f:
            for line in keep:
                f.write(line + '\n')
        os.remove(bak_path)
    except Exception:
        shutil.copy2(bak_path, input_path)
        return -1

    new_chars = sum(len(l) for l in keep)
    return (total_chars, new_chars, removed_count, len(keep))

def main():
    agents_dir = 'C:/Users/Administrator/.openclaw-autoclaw/agents'
    results = []

    for root, dirs, files in os.walk(agents_dir):
        for f in files:
            if f.endswith('.jsonl') and not '.reset.' in f:
                path = os.path.join(root, f)
                size = os.path.getsize(path)

                if size < 10000:
                    continue

                try:
                    result = compress(path)
                    if isinstance(result, tuple) and result[0] > 0:
                        saved_pct = (result[0] - result[1]) / result[0] * 100
                        print(f"{os.path.relpath(path)}: {size:,} -> {result[1]:,} chars ({saved_pct:.1f}% saved), removed {result[2]} lines")
                        results.append((path, size, result[1], saved_pct))
                    elif result == -1:
                        print(f"{os.path.relpath(path)}: SKIP (validation failed)")
                except Exception as e:
                    print(f"{os.path.relpath(path)}: ERROR - {e}")

    print(f"\n=== SUMMARY ===")
    for path, orig, new, pct in results:
        print(f"  {os.path.basename(path)}: {orig:,} -> {new:,} ({pct:.1f}% saved)")

if __name__ == '__main__':
    main()
