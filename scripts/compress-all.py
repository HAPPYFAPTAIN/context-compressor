#!/usr/bin/env python3
"""Batch compressor for OpenClaw sessions."""

import os
import sys

def parse_line(line):
    """Parse a line, return priority (lower = keep later)."""
    try:
        obj = __import__('json').loads(line)
        if 'type' not in obj or obj['type'] != 'message':
            return 0
        
        role = obj.get('message', {}).get('role', '')
        
        # Tool results with large content - trim first
        if role == 'toolResult':
            content = obj.get('message', {}).get('content', '')
            content_len = len(str(content)) if content else 0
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
    except:
        return 4

def compress(input_path, target_chars=16000, tail_lines=60):
    """Compress one session file."""
    
    with open(input_path, 'r', encoding='utf-8') as f:
        lines = [l.rstrip('\n\r') for l in f if l.strip()]
    
    total_chars = sum(len(l) for l in lines)
    
    if total_chars <= target_chars:
        return 0
    
    # Score each line
    scored = []
    for i, line in enumerate(lines):
        priority = parse_line(line)
        length = len(line)
        scored.append((i, priority, length, line))
    
    # Find tail boundary (last N lines with priority >= 6)
    tail_start = 0
    tail_count = 0
    for i in range(len(scored)-1, -1, -1):
        if scored[i][1] >= 6:
            tail_count += 1
            if tail_count >= tail_lines:
                tail_start = scored[i][0] + 1
                break
    
    # Remove lowest priority lines first
    removable = [(i, p, l) for i, p, l, _ in scored if i < min(3, len(scored))]
    
    removed_count = 0
    removed_chars = 0
    remove_set = set()
    
    for idx, prio, length in sorted(removable, key=lambda x: (x[1], -x[2])):
        if idx >= tail_start:
            break
        if idx not in remove_set:
            remove_set.add(idx)
            removed_count += 1
            removed_chars += length
            if total_chars - removed_chars <= target_chars:
                break
    
    # Build output - keep high priority lines
    keep = [s[3] for s in scored if s[0] not in remove_set]
    
    # Validate content
    has_user = any(parse_line(l) == 7 for l in keep)
    has_assistant = any(parse_line(l) == 6 for l in keep)
    
    if not (has_user and has_assistant):
        return -1  # Invalid, skip
    
    # Write output
    with open(input_path, 'w', encoding='utf-8') as f:
        for line in keep:
            f.write(line + '\n')
    
    # Remove backup if exists
    bak = input_path + '.bak'
    if os.path.exists(bak):
        os.remove(bak)
    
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
                
                if size < 10000:  # Skip small files
                    continue
                
                try:
                    result = compress(path)
                    if result[0] > 0:
                        saved_pct = (result[0] - result[1]) / result[0] * 100
                        print(f"{os.path.relpath(path)}: {size:,} -> {result[1]:,} chars ({saved_pct:.1f}% saved), removed {result[2]} lines")
                        results.append((path, size, result[1], saved_pct))
                    else:
                        print(f"{os.path.relpath(path)}: SKIP (validation failed)")
                except Exception as e:
                    print(f"{os.path.relpath(path)}: ERROR - {e}")
    
    print(f"\n=== SUMMARY ===")
    for path, orig, new, pct in results:
        print(f"  {os.path.basename(path)}: {orig:,} -> {new:,} ({pct:.1f}% saved)")

if __name__ == '__main__':
    main()
