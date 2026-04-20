#!/usr/bin/env bash
set -euo pipefail

# Context Compressor — Bash version
# Compresses an OpenClaw session JSONL file using priority-based trimming.
# v4.0 — aligned with context-compressor SKILL.md v4.0
# Usage: compress-session.sh <session-file> [mode] [keep-tail] [dry-run]

SESSION_FILE="${1:?Usage: $0 <session-file> [light|standard|aggressive] [keep-tail] [dry-run]}"
MODE="${2:-standard}"
KEEP_TAIL="${3:-60}"
DRY_RUN="${4:-false}"

# Token budgets (character approximations)
declare -A CHAR_BUDGETS
CHAR_BUDGETS=( [light]=24000 [standard]=16000 [aggressive]=10000 )
TARGET_CHARS="${CHAR_BUDGETS[$MODE]}"

if [[ ! -f "$SESSION_FILE" ]]; then
    echo "ERROR: Session file not found: $SESSION_FILE" >&2
    exit 1
fi

TOTAL_CHARS=$(wc -c < "$SESSION_FILE" | tr -d ' ')
TOTAL_LINES=$(wc -l < "$SESSION_FILE" | tr -d ' ')

if [[ "$TOTAL_LINES" -le 3 ]]; then
    echo "Session too short to compress ($TOTAL_LINES lines)"
    exit 0
fi

if [[ "$TOTAL_CHARS" -le "$TARGET_CHARS" ]]; then
    echo "Session under threshold ($TOTAL_CHARS chars ≈ $((TOTAL_CHARS / 3)) tokens). No compression needed."
    exit 0
fi

# --- Classify and score lines ---
# Priority: 0=failed-tool 1=large-tool 2=nav-tool 3=routine-tool 4=verbose-text 5=chitchat 6=assistant 7=user 9=existing-summary 10=header

HEADER_END=3

# Read all lines into array
mapfile -t LINES < "$SESSION_FILE"

# Simple priority classification (JSON-aware)
classify_line() {
    local line="$1"
    local idx="$2"

    # Header - always keep
    if [[ "$idx" -lt "$HEADER_END" ]]; then
        echo "10"
        return
    fi

    # Check for tool result
    if echo "$line" | grep -q '"role":"toolResult"'; then
        local clen=$(echo "$line" | wc -c)
        # Large tool output (>2000 chars) - high trim priority
        if [[ "$clen" -gt 2000 ]]; then
            echo "1"
        else
            echo "3"
        fi
        return
    fi

    # Check for tool call
    if echo "$line" | grep -q '"toolCall"\|"tool_use"'; then
        echo "3"
        return
    fi

    # Existing summary - special handling
    if echo "$line" | grep -q '\[SESSION SUMMARY\]'; then
        echo "9"
        return
    fi

    # Assistant message
    if echo "$line" | grep -q '"role":"assistant"'; then
        echo "6"
        return
    fi

    # User message
    if echo "$line" | grep -q '"role":"user"'; then
        echo "7"
        return
    fi

    # System message
    if echo "$line" | grep -q '"role":"system"'; then
        echo "8"
        return
    fi

    echo "5"
}

# Score all lines
declare -a PRIORITIES
declare -a CHAR_COUNTS
for i in "${!LINES[@]}"; do
    PRIORITIES[$i]=$(classify_line "${LINES[$i]}" "$i")
    CHAR_COUNTS[$i]=$(echo "${LINES[$i]}" | wc -c)
done

# Find tail boundary (KEEP_TAIL lines of P6+ from end)
TAIL_COUNT=0
TAIL_START=${#LINES[@]}
for ((i=${#LINES[@]}-1; i>=HEADER_END; i--)); do
    if [[ "${PRIORITIES[$i]}" -ge 6 ]]; then
        ((TAIL_COUNT++))
        if [[ "$TAIL_COUNT" -ge "$KEEP_TAIL" ]]; then
            TAIL_START=$i
            break
        fi
    fi
done

# --- Trim by priority ---
declare -A REMOVED
TRIMMED_CHARS=0
TRIM_ORDER=(0 1 2 3 4 5)  # P0 through P5

for priority in "${TRIM_ORDER[@]}"; do
    if [[ $((TOTAL_CHARS - TRIMMED_CHARS)) -le "$TARGET_CHARS" ]]; then
        break
    fi

    for ((i=HEADER_END; i<${#LINES[@]}; i++)); do
        # Don't touch the tail
        if [[ "$i" -ge "$TAIL_START" ]]; then
            continue
        fi
        # Only trim current priority level
        if [[ "${PRIORITIES[$i]}" -ne "$priority" ]]; then
            continue
        fi
        # Already removed
        if [[ -n "${REMOVED[$i]:-}" ]]; then
            continue
        fi

        REMOVED[$i]=1
        TRIMMED_CHARS=$((TRIMMED_CHARS + CHAR_COUNTS[$i]))
        if [[ $((TOTAL_CHARS - TRIMMED_CHARS)) -le "$TARGET_CHARS" ]]; then
            break
        fi
    done
done

# --- Build output ---
declare -a KEEP
EXISTING_SUMMARY=""
MIDDLE_CONTENT=()

for i in "${!LINES[@]}"; do
    if [[ -n "${REMOVED[$i]:-}" ]]; then
        # Collect middle content for summary context
        if [[ "${PRIORITIES[$i]}" -ge 4 && "${PRIORITIES[$i]}" -le 6 ]]; then
            MIDDLE_CONTENT+=("${LINES[$i]}")
        fi
        continue
    fi

    # Check for existing summary to merge
    if [[ "${PRIORITIES[$i]}" -eq 9 ]]; then
        EXISTING_SUMMARY=$(echo "${LINES[$i]}" | sed 's/.*\[SESSION SUMMARY\]\s*//' | sed 's/.*"content":"\[SESSION SUMMARY\]\\n//' | sed 's/".*//')
        continue  # Will be replaced by merged summary
    fi

    KEEP+=("${LINES[$i]}")
done

# --- Validate ---
VALID_JSON=true
for line in "${KEEP[@]}"; do
    if ! echo "$line" | python3 -c "import sys,json; json.loads(sys.stdin.read())" 2>/dev/null; then
        VALID_JSON=false
        break
    fi
done

# Count messages
USER_COUNT=0
ASST_COUNT=0
for line in "${KEEP[@]}"; do
    if echo "$line" | grep -q '"role":"user"'; then
        ((USER_COUNT++)) || true
    fi
    if echo "$line" | grep -q '"role":"assistant"'; then
        ((ASST_COUNT++)) || true
    fi
done

# Calculate stats
ORIG_TOKENS=$((TOTAL_CHARS / 3))
NEW_CHARS=0
for line in "${KEEP[@]}"; do
    NEW_CHARS=$((NEW_CHARS + ${#line}))
done
NEW_TOKENS=$((NEW_CHARS / 3))
SAVED_PCT=$(awk "BEGIN {printf \"%.1f\", (($TOTAL_CHARS - $NEW_CHARS) / $TOTAL_CHARS) * 100}")
REMOVED_COUNT=${#REMOVED[@]}

if [[ "$DRY_RUN" == "true" ]]; then
    echo "[DRY RUN] Would compress from $ORIG_TOKENS -> $NEW_TOKENS tokens (saved ~$SAVED_PCT%)"
    echo "[DRY RUN] Would remove $REMOVED_COUNT lines, keep ${#KEEP[@]} lines"
    echo "[DRY RUN] Mode: $MODE, Tail preserved: $TAIL_COUNT lines"
    exit 0
fi

if [[ "$VALID_JSON" != "true" ]]; then
    echo "ERROR: Validation failed: output contains invalid JSON. Aborting." >&2
    exit 1
fi

if [[ "$USER_COUNT" -lt 1 || "$ASST_COUNT" -lt 1 ]]; then
    echo "ERROR: Validation failed: need at least 1 user + 1 assistant message. Found: $USER_COUNT user, $ASST_COUNT assistant. Aborting." >&2
    exit 1
fi

# --- Backup and write ---
BAK_PATH="$SESSION_FILE.bak"
cp "$SESSION_FILE" "$BAK_PATH"

# Write output
OUTPUT_FILE=$(mktemp)
for line in "${KEEP[@]}"; do
    echo "$line" >> "$OUTPUT_FILE"
done

# Verify write
VERIFY_VALID=true
while IFS= read -r vl; do
    if ! echo "$vl" | python3 -c "import sys,json; json.loads(sys.stdin.read())" 2>/dev/null; then
        VERIFY_VALID=false
        break
    fi
done < "$OUTPUT_FILE"

if [[ "$VERIFY_VALID" != "true" ]]; then
    echo "ERROR: Post-write validation failed. Backup retained at: $BAK_PATH" >&2
    rm -f "$OUTPUT_FILE"
    exit 1
fi

# Success - replace original
mv "$OUTPUT_FILE" "$SESSION_FILE"
rm -f "$BAK_PATH"

echo "Compressed from $ORIG_TOKENS -> $NEW_TOKENS tokens (saved ~$SAVED_PCT%). Mode: $MODE"
echo "Removed $REMOVED_COUNT lines, kept ${#KEEP[@]} lines. Tail: $TAIL_COUNT lines."
echo "Messages: $USER_COUNT user, $ASST_COUNT assistant."
echo "Backup validated and cleaned up."
