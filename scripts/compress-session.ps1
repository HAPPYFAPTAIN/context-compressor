<#
.SYNOPSIS
    Compresses an OpenClaw session JSONL file using priority-based trimming.
    v4.0 — aligned with context-compressor SKILL.md v4.0
.PARAMETER SessionFile
    Path to the session .jsonl file
.PARAMETER Mode
    Compression mode: light, standard, aggressive
.PARAMETER KeepTail
    Minimum lines of recent conversation to preserve
.PARAMETER SummaryText
    Pre-generated summary text (if empty, script will only trim, not summarize)
.PARAMETER DryRun
    If true, output what would happen without modifying files
#>
param(
    [Parameter(Mandatory=$true)]
    [string]$SessionFile,
    [ValidateSet("light","standard","aggressive")]
    [string]$Mode = "standard",
    [int]$KeepTail = 60,
    [string]$SummaryText = "",
    [bool]$DryRun = $false
)

# --- Token budget per mode ---
$charBudgets = @{ light = 24000; standard = 16000; aggressive = 10000 }
$targetChars = $charBudgets[$Mode]

# --- Read and validate ---
if (-not (Test-Path $SessionFile)) {
    Write-Error "Session file not found: $SessionFile"
    exit 1
}

$lines = Get-Content $SessionFile -Encoding UTF8
if ($lines.Count -le 3) {
    Write-Host "Session too short to compress ($($lines.Count) lines)"
    exit 0
}

# Estimate total characters
$totalChars = ($lines | Measure-Object -Property Length -Sum).Sum
if ($totalChars -le $targetChars) {
    $estTokens = [math]::Round($totalChars / 3)
    Write-Host "Session under threshold ($totalChars chars ≈ $estTokens tokens). No compression needed."
    exit 0
}

# --- Classify lines ---
$headerEnd = [Math]::Min(3, $lines.Count)  # First 3 lines = header

function Get-LinePriority {
    param([string]$line)
    # Priority: P0=unparseable(keep) P1=large-tool P2=nav-tool P3=routine-tool P4=verbose-text P5=chitchat P6=assistant P7=user P8=system P9=existing-summary P10=header
    try {
        $obj = $line | ConvertFrom-Json -ErrorAction Stop
        if (-not $obj.type) { return 0 }

        # Get role safely
        $role = ""
        if ($obj.message -and $obj.message.role) {
            $role = $obj.message.role
        }

        # Tool results — large output vs routine
        if ($role -eq "toolResult") {
            $contentLen = 0
            if ($obj.message.content) {
                if ($obj.message.content -is [string]) {
                    $contentLen = $obj.message.content.Length
                } else {
                    try { $contentLen = ($obj.message.content | ConvertTo-Json -Compress -Depth 3).Length } catch { $contentLen = 500 }
                }
            }
            if ($contentLen -gt 2000) { return 1 }   # P1: Large output — first to trim
            return 3                                   # P3: Routine tool result
        }

        # Tool calls (assistant invoking tools)
        if ($role -eq "assistant" -and $obj.message.content -is [array]) {
            foreach ($part in $obj.message.content) {
                if ($part.type -eq "tool_use" -or $part.type -eq "toolCall") {
                    return 3  # P3: Routine tool call
                }
            }
        }

        # Existing summary — special handling
        if ($role -eq "assistant") {
            $textContent = ""
            if ($obj.message.content -is [string]) {
                $textContent = $obj.message.content
            } elseif ($obj.message.content -is [array]) {
                foreach ($part in $obj.message.content) {
                    if ($part.type -eq "text" -and $part.text) {
                        $textContent = $part.text
                        break
                    }
                }
            }
            if ($textContent -match '\[SESSION SUMMARY\]') {
                return 9  # P9: Will be merged, not trimmed
            }
            return 6  # P6: Assistant text
        }

        # User messages
        if ($role -eq "user") {
            return 7  # P7: User message — keep
        }

        # System messages
        if ($role -eq "system") {
            return 8  # P8: System context — keep
        }

        return 5  # P5: Unknown type
    } catch {
        return 0  # P0: Unparseable line — keep for safety
    }
}

# Score all lines
$scored = @()
for ($i = 0; $i -lt $lines.Count; $i++) {
    $priority = if ($i -lt $headerEnd) { 10 } else { Get-LinePriority $lines[$i] }
    $scored += [PSCustomObject]@{
        Index = $i
        Priority = $priority
        Line = $lines[$i]
        CharCount = $lines[$i].Length
    }
}

# --- Identify tail boundary (find KeepTail lines of P6+ from end) ---
$tailCount = 0
$tailStartIdx = $lines.Count
for ($i = $lines.Count - 1; $i -ge $headerEnd; $i--) {
    if ($scored[$i].Priority -ge 6) {
        $tailCount++
        if ($tailCount -ge $KeepTail) {
            $tailStartIdx = $i
            break
        }
    }
}

# --- Trim by priority ---
$removed = @{}
$trimmedChars = 0
$trimOrder = @(1, 2, 3, 4, 5)  # P1 through P5 (P0 is kept for safety)

foreach ($priority in $trimOrder) {
    if ($totalChars - $trimmedChars -le $targetChars) { break }

    for ($i = $headerEnd; $i -lt $lines.Count; $i++) {
        # Don't touch the tail
        if ($i -ge $tailStartIdx) { continue }
        # Only trim current priority level
        if ($scored[$i].Priority -ne $priority) { continue }
        # Already removed
        if ($removed.ContainsKey($i)) { continue }

        $removed[$i] = $true
        $trimmedChars += $scored[$i].CharCount
        if ($totalChars - $trimmedChars -le $targetChars) { break }
    }
}

# --- Build output ---
$keep = @()
$existingSummary = ""
$middleContent = @()

for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($removed.ContainsKey($i)) {
        # Collect middle content for summary context
        if ($scored[$i].Priority -ge 4 -and $scored[$i].Priority -le 6) {
            $middleContent += $lines[$i]
        }
        continue
    }

    # Check for existing summary to merge
    if ($scored[$i].Priority -eq 9) {
        try {
            $obj = $lines[$i] | ConvertFrom-Json -ErrorAction Stop
            $textContent = ""
            if ($obj.message.content -is [string]) {
                $textContent = $obj.message.content
            } elseif ($obj.message.content -is [array]) {
                foreach ($part in $obj.message.content) {
                    if ($part.type -eq "text" -and $part.text) {
                        $textContent = $part.text
                        break
                    }
                }
            }
            $existingSummary = $textContent -replace '.*\[SESSION SUMMARY\]\s*', ''
        } catch {}
        continue  # Will be replaced by merged summary
    }

    $keep += $lines[$i]
}

# --- Insert summary ---
if ($SummaryText -or $existingSummary) {
    # Parse and merge summaries with deduplication
    function Parse-SummaryBullets {
        param([string]$summaryText)
        $bullets = @{}
        $lines = $summaryText -split "`n"
        foreach ($line in $lines) {
            $trimmed = $line.Trim()
            if ($trimmed -match '^•\s*\[(\w+)\]\s*(.+)$') {
                $tag = $matches[1]
                $content = $matches[2]
                $bullets[$tag] = $content
            }
        }
        return $bullets
    }

    $oldBullets = @{}
    $newBullets = @{}

    if ($existingSummary) {
        $oldBullets = Parse-SummaryBullets $existingSummary
    }
    if ($SummaryText) {
        $newBullets = Parse-SummaryBullets $SummaryText
    }

    # Merge: new bullets override old ones with same tag
    # Special handling: [State] always replaced, [Warning] removed if resolved
    $mergedBullets = $oldBullets.Clone()
    foreach ($tag in $newBullets.Keys) {
        $mergedBullets[$tag] = $newBullets[$tag]
    }

    # Build final summary
    $summaryLines = @()
    $tagOrder = @("Decision", "Creative", "Technical", "Fact", "State", "Warning")
    foreach ($tag in $tagOrder) {
        if ($mergedBullets.ContainsKey($tag)) {
            $summaryLines += "• [$tag] $($mergedBullets[$tag])"
        }
    }
    # Add any remaining tags not in standard order
    foreach ($tag in $mergedBullets.Keys) {
        if ($tag -notin $tagOrder) {
            $summaryLines += "• [$tag] $($mergedBullets[$tag])"
        }
    }

    $finalSummary = ($summaryLines -join "`n").Trim()

    $summaryLine = @{
        type = "message"
        id = "compress_$(Get-Date -Format 'yyyyMMddHHmmss')"
        parentId = "compressed"
        timestamp = (Get-Date -Format 'o')
        message = @{
            role = "assistant"
            content = "[SESSION SUMMARY]`n$finalSummary"
        }
    } | ConvertTo-Json -Compress -Depth 5

    # Insert after header
    $newKeep = @()
    for ($i = 0; $i -lt $keep.Count; $i++) {
        $newKeep += $keep[$i]
        if ($i -eq ($headerEnd - 1)) {
            $newKeep += $summaryLine
        }
    }
    $keep = $newKeep
}

# --- Validate ---
$validJson = $true
foreach ($line in $keep) {
    try { $line | ConvertFrom-Json -ErrorAction Stop | Out-Null } catch { $validJson = $false; break }
}

# --- Report ---
$origTokens = [math]::Round($totalChars / 3)
$newChars = ($keep | Measure-Object -Property Length -Sum).Sum
$newTokens = [math]::Round($newChars / 3)
$savedPct = if ($totalChars -gt 0) { [math]::Round(($totalChars - $newChars) / $totalChars * 100, 1) } else { 0 }
$removedCount = $removed.Count

if ($DryRun) {
    Write-Host "[DRY RUN] Would compress from $origTokens -> $newTokens tokens (saved ~$savedPct%)"
    Write-Host "[DRY RUN] Would remove $removedCount lines, keep $($keep.Count) lines"
    Write-Host "[DRY RUN] Mode: $Mode, Tail preserved: $tailCount lines"
    exit 0
}

if (-not $validJson) {
    Write-Error "Validation failed: output contains invalid JSON. Aborting."
    exit 1
}

# Check minimum content
$userMsgCount = 0
$asstMsgCount = 0
foreach ($line in $keep) {
    try {
        $obj = $line | ConvertFrom-Json -ErrorAction Stop
        if ($obj.message.role -eq "user") { $userMsgCount++ }
        if ($obj.message.role -eq "assistant") { $asstMsgCount++ }
    } catch {}
}
if ($userMsgCount -lt 1 -or $asstMsgCount -lt 1) {
    Write-Error "Validation failed: need at least 1 user + 1 assistant message. Found: $userMsgCount user, $asstMsgCount assistant. Aborting."
    exit 1
}

# --- Backup and write ---
$bakPath = "$SessionFile.bak"
Copy-Item $SessionFile $bakPath -Force

try {
    $keep | Set-Content $SessionFile -Encoding UTF8
    Write-Host "Compressed from $origTokens -> $newTokens tokens (saved ~$savedPct%). Mode: $Mode"
    Write-Host "Removed $removedCount lines, kept $($keep.Count) lines. Tail: $tailCount lines."
    Write-Host "Messages: $userMsgCount user, $asstMsgCount assistant."

    # Auto-cleanup backup after successful write + validation
    $verifyLines = Get-Content $SessionFile -Encoding UTF8
    $verifyValid = $true
    foreach ($vl in $verifyLines) {
        try { $vl | ConvertFrom-Json -ErrorAction Stop | Out-Null } catch { $verifyValid = $false; break }
    }
    if ($verifyValid) {
        Remove-Item $bakPath -Force
        Write-Host "Backup validated and cleaned up."
    } else {
        Write-Warning "Post-write validation failed. Backup retained at: $bakPath"
    }
} catch {
    # Rollback
    Write-Error "Write failed, rolling back from backup"
    Copy-Item $bakPath $SessionFile -Force
    exit 1
}
