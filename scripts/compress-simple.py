#!/usr/bin/env python3
"""Simple session compressor for OpenClaw."""

import json
import sys
import os

def parse_line(line):
    """Parse a line, return priority or None if invalid."""
    try:
        obj = json.loads(line)
        if 'type' not in obj:
            return 0
        
        role = ''
        if 'message' in obj and 'role' in obj['message']:
            role = obj['message']['role']
        
        # Tool results - low priority (trim first)
        if role == 'toolResult':
            content_len = 0
            content = obj.get('message', {}).get('content', '')
            if isinstance(content, str):
                content_len = len(content)
            elif isinstance(content, list):
                try:
                    content_len = len(json.dumps(content, ensure_ascii=False))
                except:
                    pass
            
            return 1 if content_len > 2000 else 3
        
        # Assistant text - lower priority
        if role == 'assistant':
            return 6
        
        # User messages - keep
        if role == 'user':
            return 7
        
        # System messages - keep
        if role == 'system':
            return 8
        
        return 5
    except (json.JSONDecodeError, KeyError, TypeError):
        return 4

def compress_session(input_path, mode='standard', tail_lines=60):
    """Compress a session file."""
    
    # Read all lines
    with open(input_path, 'r', encoding='utf-8') as f:
        lines = [l.rstrip('\n\r') for l in f if l.strip()]
    
    # Count total chars
    total_chars = sum(len(l) for l in lines)
    
    # Token budget per mode
    budgets = {'light': 24000, 'standard': 16000, 'aggressive': 10000}
    target = budgets.get(mode, 16000)
    
    if total_chars <= target:
        print(f"Under threshold ({total_chars} chars). Skipping.")
        return
    
    # Parse priorities and lengths
    scored = []
    for i, line in enumerate(lines):
        priority = parse_line(line)
        length = len(line)
        scored.append({'idx': i, 'priority': priority, 'length': length, 'line': line})
    
    # Find tail boundary (last N lines with priority >= 6)
    tail_start = 0
    tail_count = 0
    for i in range(len(scored)-1, -1, -1):
        if scored[i]['priority'] >= 6:
            tail_count += 1
            if tail_count >= tail_lines:
                tail_start = scored[i]['idx'] + 1
                break
    
    # Sort by priority (low first) for removal
    removable = [s for s in scored if s['idx'] < min(3, len(scored))]  # exclude header
    
    removed_chars = 0
    remove_set = set()
    
    # Remove lowest priority lines until under target
    for item in sorted(removable, key=lambda x: (x['priority'], -x['length'])):
        if item['idx'] >= tail_start:
            break
        if item['idx'] not in remove_set:
            remove_set.add(item['idx'])
            removed_chars += item['length']
            if total_chars - removed_chars <= target:
                break
    
    # Build output
    keep = [s for s in scored if s['idx'] not in remove_set]
    
    # Validate: need at least 1 user + 1 assistant message
    has_user = any(parse_line(s['line']) == 7 for s in keep)
    has_assistant = any(parse_line(s['line']) == 6 for s in keep)
    
    if not (has_user and has_assistant):
        print(f"Validation failed: no user({has_user}) or assistant({has_assistant}) messages")
        return
    
    # Write output
    with open(input_path, 'w', encoding='utf-8') as f:
        for s in keep:
            f.write(s['line'] + '\n')
    
    # Cleanup backup if exists
    bak_path = input_path + '.bak'
    if os.path.exists(bak_path):
        os.remove(bak_path)
    
    new_chars = sum(len(s['line']) for s in keep)
    saved_pct = (total_chars - new_chars) / total_chars * 100
    
    print(f"Compressed: {total_chars} -> {new_chars} chars ({saved_pct:.1f}% saved)")
    print(f"Removed {len(remove_set)} lines, kept {len(keep)} lines")

if __name__ == '__main__':
    if len(sys.argv) < 3:
        print("Usage: compress-simple.py <session.jsonl> [mode] [tail_lines]")
        sys.exit(1)
    
    input_path = sys.argv[1]
    mode = sys.argv[2] if len(sys.argv) > 2 else 'standard'
    tail = int(sys.argv[3]) if len(sys.argv) > 3 else 60
    
    compress_session(input_path, mode, tail)
