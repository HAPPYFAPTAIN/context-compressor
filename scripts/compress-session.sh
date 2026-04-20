#!/usr/bin/env bash
set -euo pipefail

# Context Compressor — Bash version
# v5.0 — optimized: bash builtins instead of grep, fixed TRIM_ORDER, no python3 dependency
# Usage: compress-session.sh <session-file> [mode] [keep-tail] [dry-run]

SESSION_FILE="${1:?Usage: $0 <session-file> [light|standard|aggressive] [keep-tail] [dry-run]}"
MODE="${2:-standard}"
KEEP_TAIL="${3:-60}"
DRY_RUN="${4:-false}"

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

HEADER_END=3

mapfile -t LINES < "$SESSION_FILE"

classify_line() {
    local line="$1"
    local idx="$2"

    if [[ "$idx" -lt "$HEADER_END" ]]; then
        echo "10"
        return
    fi

    if [[ "$line" == *'"role":"toolResult"'* ]]; then
        if [[ "${#line}" -gt 2000 ]]; then
            echo "1"
        else
            echo "3"
        fi
        return
    fi

    if [[ "$line" == *'"toolCall"'* ]] || [[ "$line" == *'"tool_use"'* ]]; then
        echo "3"
        return
    fi

    if [[ "$line" == *'[SESSION SUMMARY]'* ]]; then
        echo "9"
        return
    fi

    if [[ "$line" == *'"role":"assistant"'* ]]; then
        echo "6"
        return
    fi

    if [[ "$line" == *'"role":"user"'* ]]; then
        echo "7"
        return
    fi

    if [[ "$line" == *'"role":"system"'* ]]; then
        echo "8"
        return
    fi

    echo "5"
}

declare -a PRIORITIES
declare -a CHAR_COUNTS
for i in "${!LINES[@]}"; do
    PRIORITIES[$i]=$(classify_line "${LINES[$i]}" "$i")
    CHAR_COUNTS[$i]=${#LINES[$i]}
done

TAIL_COUNT=0
TAIL_START=${#LINES[@]}
for ((i=${#LINES[@]}-1; i>=HEADER_END; i--)); do
    if [[ "${PRIORITIES[$i]}" -ge 6 ]]; then
        ((TAIL_COUNT++)) || true
        if [[ "$TAIL_COUNT" -ge "$KEEP_TAIL" ]]; then
            TAIL_START=$i
            break
        fi
    fi
done

declare -A REMOVED
TRIMMED_CHARS=0
TRIM_ORDER=(1 2 3 4 5)
MAX_ITER=5000
ITER_COUNT=0

for priority in "${TRIM_ORDER[@]}"; do
    if [[ $((TOTAL_CHARS - TRIMMED_CHARS)) -le "$TARGET_CHARS" ]]; then
        break
    fi

    for ((i=HEADER_END; i<${#LINES[@]}; i++)); do
        if [[ "$i" -ge "$TAIL_START" ]]; then
            continue
        fi
        if [[ "${PRIORITIES[$i]}" -ne "$priority" ]]; then
            continue
        fi
        if [[ -n "${REMOVED[$i]:-}" ]]; then
            continue
        fi

        REMOVED[$i]=1
        TRIMMED_CHARS=$((TRIMMED_CHARS + CHAR_COUNTS[$i]))
        ((ITER_COUNT++)) || true
        if [[ $((TOTAL_CHARS - TRIMMED_CHARS)) -le "$TARGET_CHARS" ]]; then
            break
        fi
        if [[ "$ITER_COUNT" -ge "$MAX_ITER" ]]; then
            echo "Warning: max iterations ($MAX_ITER) reached." >&2
            break 2
        fi
    done
done

declare -a KEEP
EXISTING_SUMMARY=""
USER_COUNT=0
ASST_COUNT=0

for i in "${!LINES[@]}"; do
    if [[ -n "${REMOVED[$i]:-}" ]]; then
        continue
    fi

    if [[ "${PRIORITIES[$i]}" -eq 9 ]]; then
        EXISTING_SUMMARY="${LINES[$i]}"
        continue
    fi

    if [[ "${PRIORITIES[$i]}" -eq 7 ]]; then
        ((USER_COUNT++)) || true
    fi
    if [[ "${PRIORITIES[$i]}" -eq 6 ]] || [[ "${PRIORITIES[$i]}" -eq 3 ]]; then
        if [[ "${LINES[$i]}" == *'"role":"assistant"'* ]]; then
            ((ASST_COUNT++)) || true
        fi
    fi

    KEEP+=("${LINES[$i]}")
done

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

if [[ "$USER_COUNT" -lt 1 || "$ASST_COUNT" -lt 1 ]]; then
    echo "ERROR: Validation failed: need at least 1 user + 1 assistant message. Found: $USER_COUNT user, $ASST_COUNT assistant. Aborting." >&2
    exit 1
fi

BAK_PATH="$SESSION_FILE.bak"
cp "$SESSION_FILE" "$BAK_PATH"

OUTPUT_FILE=$(mktemp)
for line in "${KEEP[@]}"; do
    echo "$line" >> "$OUTPUT_FILE"
done

VERIFY_VALID=true
while IFS= read -r vl; do
    if [[ "$vl" != '{'* ]]; then
        VERIFY_VALID=false
        break
    fi
done < "$OUTPUT_FILE"

if [[ "$VERIFY_VALID" != "true" ]]; then
    echo "ERROR: Post-write validation failed. Backup retained at: $BAK_PATH" >&2
    rm -f "$OUTPUT_FILE"
    exit 1
fi

mv "$OUTPUT_FILE" "$SESSION_FILE"
rm -f "$BAK_PATH"

echo "Compressed from $ORIG_TOKENS -> $NEW_TOKENS tokens (saved ~$SAVED_PCT%). Mode: $MODE"
echo "Removed $REMOVED_COUNT lines, kept ${#KEEP[@]} lines. Tail: $TAIL_COUNT lines."
echo "Messages: $USER_COUNT user, $ASST_COUNT assistant."
echo "Backup validated and cleaned up."
