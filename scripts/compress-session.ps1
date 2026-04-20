<#
.SYNOPSIS
    Compresses an OpenClaw session JSONL file using priority-based trimming.
    v5.0 — performance-optimized: O(n) arrays, cached JSON, single-pass validation
.PARAMETER SessionFile
    Path to the session .jsonl file
.PARAMETER Mode
    Compression mode: light, standard, aggressive
.PARAMETER KeepTail
    Minimum lines of recent conversation to preserve
.PARAMETER SummaryText
    Pre-generated summary text (if empty, script will only trim, not summarize)
.PARAMETER MaxIter
    Maximum trim iterations to prevent infinite loops (0 = unlimited)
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
    [int]$MaxIter = 100,
    [bool]$DryRun = $false
)

$charBudgets = @{ light = 24000; standard = 16000; aggressive = 10000 }
$targetChars = $charBudgets[$Mode]

if (-not (Test-Path $SessionFile)) {
    Write-Error "Session file not found: $SessionFile"
    exit 1
}

$lines = Get-Content $SessionFile -Encoding UTF8
if ($lines.Count -le 3) {
    Write-Host "Session too short to compress ($($lines.Count) lines)"
    exit 0
}

$totalChars = 0
foreach ($line in $lines) { $totalChars += $line.Length }
if ($totalChars -le $targetChars) {
    $estTokens = [math]::Round($totalChars / 3)
    Write-Host "Session under threshold ($totalChars chars = $estTokens tokens). No compression needed."
    exit 0
}

$headerEnd = [Math]::Min(3, $lines.Count)

$parsedObjs = New-Object object[] $lines.Count
$priorities = New-Object int[] $lines.Count
$charCounts = New-Object int[] $lines.Count
$textContentCache = New-Object string[] $lines.Count

for ($i = 0; $i -lt $lines.Count; $i++) {
    $charCounts[$i] = $lines[$i].Length
    if ($i -lt $headerEnd) {
        $priorities[$i] = 10
        continue
    }
    try {
        $obj = $lines[$i] | ConvertFrom-Json -ErrorAction Stop
        $parsedObjs[$i] = $obj
        if (-not $obj.type) { $priorities[$i] = 0; continue }

        $role = ""
        if ($obj.message -and $obj.message.role) {
            $role = $obj.message.role
        }

        if ($role -eq "toolResult") {
            $contentLen = 0
            if ($obj.message.content) {
                if ($obj.message.content -is [string]) {
                    $contentLen = $obj.message.content.Length
                } else {
                    try { $contentLen = ($obj.message.content | ConvertTo-Json -Compress -Depth 3).Length } catch { $contentLen = 500 }
                }
            }
            $priorities[$i] = if ($contentLen -gt 2000) { 1 } else { 3 }
            continue
        }

        if ($role -eq "assistant") {
            $tc = ""
            if ($obj.message.content -is [string]) {
                $tc = $obj.message.content
            } elseif ($obj.message.content -is [array]) {
                $isToolCall = $false
                foreach ($part in $obj.message.content) {
                    if ($part.type -eq "tool_use" -or $part.type -eq "toolCall") {
                        $isToolCall = $true
                    }
                    if ($part.type -eq "text" -and $part.text -and -not $tc) {
                        $tc = $part.text
                    }
                }
                if ($isToolCall) {
                    $textContentCache[$i] = $tc
                    $priorities[$i] = 3
                    continue
                }
            }
            $textContentCache[$i] = $tc
            if ($tc -match '\[SESSION SUMMARY\]') {
                $priorities[$i] = 9
            } else {
                $priorities[$i] = 6
            }
            continue
        }

        if ($role -eq "user") { $priorities[$i] = 7; continue }
        if ($role -eq "system") { $priorities[$i] = 8; continue }
        $priorities[$i] = 5
    } catch {
        $priorities[$i] = 0
    }
}

$tailCount = 0
$tailStartIdx = $lines.Count
for ($i = $lines.Count - 1; $i -ge $headerEnd; $i--) {
    if ($priorities[$i] -ge 6) {
        $tailCount++
        if ($tailCount -ge $KeepTail) {
            $tailStartIdx = $i
            break
        }
    }
}

$removed = @{}
$trimmedChars = 0
$trimOrder = @(1, 2, 3, 4, 5)
$iterCount = 0

foreach ($priority in $trimOrder) {
    if ($totalChars - $trimmedChars -le $targetChars) { break }
    if ($MaxIter -gt 0 -and $iterCount -ge $MaxIter) {
        Write-Warning "Max iterations ($MaxIter) reached. Stopping trim."
        break
    }

    for ($i = $headerEnd; $i -lt $lines.Count; $i++) {
        if ($i -ge $tailStartIdx) { continue }
        if ($priorities[$i] -ne $priority) { continue }
        if ($removed.ContainsKey($i)) { continue }

        $removed[$i] = $true
        $trimmedChars += $charCounts[$i]
        $iterCount++
        if ($totalChars - $trimmedChars -le $targetChars) { break }
        if ($MaxIter -gt 0 -and $iterCount -ge $MaxIter) { break }
    }
}

$keepList = [System.Collections.Generic.List[string]]::new($lines.Count - $removed.Count)
$existingSummary = ""
$userMsgCount = 0
$asstMsgCount = 0

for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($removed.ContainsKey($i)) { continue }

    if ($priorities[$i] -eq 9) {
        $existingSummary = $textContentCache[$i] -replace '.*\[SESSION SUMMARY\]\s*', ''
        continue
    }

    if ($priorities[$i] -eq 7) { $userMsgCount++ }
    if ($priorities[$i] -eq 6 -or $priorities[$i] -eq 3) {
        if ($parsedObjs[$i] -and $parsedObjs[$i].message.role -eq "assistant") { $asstMsgCount++ }
    }

    $keepList.Add($lines[$i])
}

if ($SummaryText -or $existingSummary) {
    function Parse-SummaryBullets {
        param([string]$summaryText)
        $bullets = [System.Collections.Generic.List[Tuple[string,string]]]::new()
        $sLines = $summaryText -split "`n"
        foreach ($line in $sLines) {
            $trimmed = $line.Trim()
            if ($trimmed -match '^•\s*\[(\w+)\]\s*(.+)$') {
                $bullets.Add([Tuple]::Create($matches[1], $matches[2]))
            }
        }
        return $bullets
    }

    $oldBullets = Parse-SummaryBullets $existingSummary
    $newBullets = Parse-SummaryBullets $SummaryText

    $tagMap = @{}
    $tagOrder = @("Decision", "Creative", "Technical", "Fact", "State", "Warning")
    foreach ($bullet in $oldBullets) {
        $key = $bullet.Item1
        if (-not $tagMap.ContainsKey($key)) { $tagMap[$key] = [System.Collections.Generic.List[string]]::new() }
        $tagMap[$key].Add($bullet.Item2)
    }
    foreach ($bullet in $newBullets) {
        $key = $bullet.Item1
        if ($key -eq "State" -or $key -eq "Warning") {
            $tagMap[$key] = [System.Collections.Generic.List[string]]::new()
        }
        if (-not $tagMap.ContainsKey($key)) { $tagMap[$key] = [System.Collections.Generic.List[string]]::new() }
        $tagMap[$key].Add($bullet.Item2)
    }

    $summaryLines = [System.Collections.Generic.List[string]]::new()
    $bulletCount = 0
    foreach ($tag in $tagOrder) {
        if ($tagMap.ContainsKey($tag)) {
            foreach ($content in $tagMap[$tag]) {
                if ($bulletCount -ge 6) { break }
                $summaryLines.Add("• [$tag] $content")
                $bulletCount++
            }
        }
        if ($bulletCount -ge 6) { break }
    }
    foreach ($tag in $tagMap.Keys) {
        if ($tag -notin $tagOrder) {
            foreach ($content in $tagMap[$tag]) {
                if ($bulletCount -ge 6) { break }
                $summaryLines.Add("• [$tag] $content")
                $bulletCount++
            }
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

    $asstMsgCount++
    $keepList.Insert($headerEnd, $summaryLine)
}

$origTokens = [math]::Round($totalChars / 3)
$newChars = 0
foreach ($line in $keepList) { $newChars += $line.Length }
$newTokens = [math]::Round($newChars / 3)
$savedPct = if ($totalChars -gt 0) { [math]::Round(($totalChars - $newChars) / $totalChars * 100, 1) } else { 0 }
$removedCount = $removed.Count

if ($DryRun) {
    Write-Host "[DRY RUN] Would compress from $origTokens -> $newTokens tokens (saved ~$savedPct%)"
    Write-Host "[DRY RUN] Would remove $removedCount lines, keep $($keepList.Count) lines"
    Write-Host "[DRY RUN] Mode: $Mode, Tail preserved: $tailCount lines"
    exit 0
}

if ($userMsgCount -lt 1 -or $asstMsgCount -lt 1) {
    Write-Error "Validation failed: need at least 1 user + 1 assistant message. Found: $userMsgCount user, $asstMsgCount assistant. Aborting."
    exit 1
}

$bakPath = "$SessionFile.bak"
Copy-Item $SessionFile $bakPath -Force

try {
    $keepList | Set-Content $SessionFile -Encoding UTF8
    Write-Host "Compressed from $origTokens -> $newTokens tokens (saved ~$savedPct%). Mode: $Mode"
    Write-Host "Removed $removedCount lines, kept $($keepList.Count) lines. Tail: $tailCount lines."
    Write-Host "Messages: $userMsgCount user, $asstMsgCount assistant."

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
    Write-Error "Write failed, rolling back from backup"
    Copy-Item $bakPath $SessionFile -Force
    exit 1
}
