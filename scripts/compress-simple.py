#!/usr/bin/env python3
"""Simple session compressor for OpenClaw. v5.0 — fixed removable filter, added backup."""

import json
import sys
import os
import shutil

def parse_line(line):
    try:
        obj = json.loads(line)
        if 'type' not in obj:
            return 0

        role = ''
        if 'message' in obj and 'role' in obj['message']:
            role = obj['message']['role']

        if role == 'toolResult':
            content = obj.get('message', {}).get('content', '')
            content_len = 0
            if isinstance(content, str):
                content_len = len(content)
            elif isinstance(content, list):
                try:
                    content_len = len(json.dumps(content, ensure_ascii=False))
                except:
                    pass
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
    except (json.JSONDecodeError, KeyError, TypeError):
        return 0

def compress_session(input_path, mode='standard', tail_lines=60):
    budgets = {'light': 24000, 'standard': 16000, 'aggressive': 10000}
    target = budgets.get(mode, 16000)

    with open(input_path, 'r', encoding='utf-8') as f:
        lines = [l.rstrip('\n\r') for l in f if l.strip()]

    total_chars = sum(len(l) for l in lines)

    if total_chars <= target:
        print(f"Under threshold ({total_chars} chars). Skipping.")
        return

    header_end = min(3, len(lines))

    scored = []
    for i, line in enumerate(lines):
        priority = 10 if i < header_end else parse_line(line)
        scored.append({'idx': i, 'priority': priority, 'length': len(line), 'line': line})

    tail_start = len(scored)
    tail_count = 0
    for i in range(len(scored) - 1, header_end - 1, -1):
        if scored[i]['priority'] >= 6:
            tail_count += 1
            if tail_count >= tail_lines:
                tail_start = scored[i]['idx']
                break

    removable = [s for s in scored if s['idx'] >= header_end and s['idx'] < tail_start and s['priority'] in (1, 2, 3, 4, 5)]

    removed_chars = 0
    remove_set = set()
    max_iter = 5000
    iter_count = 0

    for item in sorted(removable, key=lambda x: (x['priority'], -x['length'])):
        if total_chars - removed_chars <= target:
            break
        if iter_count >= max_iter:
            print(f"Warning: max iterations ({max_iter}) reached.")
            break
        remove_set.add(item['idx'])
        removed_chars += item['length']
        iter_count += 1

    keep = [s for s in scored if s['idx'] not in remove_set and s['priority'] != 9]

    has_user = any(s['priority'] == 7 for s in keep)
    has_assistant = any(s['priority'] in (3, 6) for s in keep)

    if not (has_user and has_assistant):
        print(f"Validation failed: no user({has_user}) or assistant({has_assistant}) messages")
        return

    bak_path = input_path + '.bak'
    shutil.copy2(input_path, bak_path)

    try:
        with open(input_path, 'w', encoding='utf-8') as f:
            for s in keep:
                f.write(s['line'] + '\n')

        new_chars = sum(len(s['line']) for s in keep)
        saved_pct = (total_chars - new_chars) / total_chars * 100
        print(f"Compressed: {total_chars} -> {new_chars} chars ({saved_pct:.1f}% saved)")
        print(f"Removed {len(remove_set)} lines, kept {len(keep)} lines")

        os.remove(bak_path)
    except Exception as e:
        shutil.copy2(bak_path, input_path)
        print(f"Write failed, rolled back: {e}")

if __name__ == '__main__':
    if len(sys.argv) < 2:
        print("Usage: compress-simple.py <session.jsonl> [mode] [tail_lines]")
        sys.exit(1)

    input_path = sys.argv[1]
    mode = sys.argv[2] if len(sys.argv) > 2 else 'standard'
    tail = int(sys.argv[3]) if len(sys.argv) > 3 else 60

    compress_session(input_path, mode, tail)
