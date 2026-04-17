<#
.SYNOPSIS
Removes old log files based on configurable retention, file types, and target directories.

.DESCRIPTION
Scans one or more directories for files matching specified extensions that are older
than the retention period, then deletes them. Supports recursive and non-recursive
modes per directory, dry-run previews, and detailed reporting.

Designed to run as a scheduled task to keep log directories from filling up disks.

.PARAMETER ConfigPath
Path to a JSON configuration file. See CONFIG FORMAT below. If not specified,
uses the built-in defaults which can be overridden with the other parameters.

.PARAMETER Paths
One or more directories to clean. Each path can optionally be suffixed with
":norecurse" to disable recursive scanning for that path.

.PARAMETER RetentionDays
Number of days to retain files. Files older than this are deleted. Defaults to 30.

.PARAMETER FileTypes
Array of file extensions to target. Defaults to *.log, *.txt, *.csv, *.etl.

.PARAMETER WhatIf
Preview mode -- shows what would be deleted without actually removing anything.

.EXAMPLE
.\Invoke-LogCleanup.ps1 -Paths "C:\inetpub\logs","C:\app\logs" -RetentionDays 14
Deletes .log/.txt/.csv/.etl files older than 14 days from both directories.

.EXAMPLE
.\Invoke-LogCleanup.ps1 -Paths "C:\logs:norecurse" -RetentionDays 7 -FileTypes "*.log"
Deletes only .log files older than 7 days from C:\logs (non-recursive).

.EXAMPLE
.\Invoke-LogCleanup.ps1 -ConfigPath ".\cleanup-config.json"
Runs cleanup using settings from a JSON config file.

.EXAMPLE
.\Invoke-LogCleanup.ps1 -Paths "C:\logs" -RetentionDays 30 -WhatIf
Dry run -- shows what would be deleted without removing anything.

.NOTES
CONFIG FORMAT (JSON):
{
    "RetentionDays": 14,
    "FileTypes": ["*.log", "*.txt", "*.csv"],
    "Paths": [
        { "Path": "C:\\inetpub\\logs", "Recurse": true },
        { "Path": "C:\\app\\logs", "Recurse": false }
    ]
}
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = "Inline")]
Param(
    [Parameter(ParameterSetName = "Config", Mandatory)]
    [ValidateScript({ Test-Path $_ })]
    [string]$ConfigPath,

    [Parameter(ParameterSetName = "Inline", Position = 0)]
    [string[]]$Paths,

    [Parameter(ParameterSetName = "Inline")]
    [ValidateRange(1, 3650)]
    [int]$RetentionDays = 30,

    [Parameter(ParameterSetName = "Inline")]
    [string[]]$FileTypes = @("*.log", "*.txt", "*.csv", "*.etl")
)

# -------------------------------------------------------------------
# Load configuration
# -------------------------------------------------------------------
$cleanupTargets = @()

if ($ConfigPath) {
    $config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
    $RetentionDays = $config.RetentionDays
    $FileTypes = $config.FileTypes

    foreach ($entry in $config.Paths) {
        $cleanupTargets += [PSCustomObject]@{
            Path    = $entry.Path
            Recurse = [bool]$entry.Recurse
        }
    }
}
else {
    if (-not $Paths) {
        Write-Error "Specify at least one path with -Paths or use -ConfigPath."
        exit 1
    }

    foreach ($p in $Paths) {
        if ($p -match "^(.+):norecurse$") {
            $cleanupTargets += [PSCustomObject]@{ Path = $Matches[1]; Recurse = $false }
        }
        else {
            $cleanupTargets += [PSCustomObject]@{ Path = $p; Recurse = $true }
        }
    }
}

$cutoffDate = (Get-Date).AddDays(-$RetentionDays)

# -------------------------------------------------------------------
# Process each target directory
# -------------------------------------------------------------------
$totalDeleted = 0
$totalSize = 0
$totalErrors = 0

Write-Host "`n=== Log Cleanup ===" -ForegroundColor Cyan
Write-Host "Retention   : $RetentionDays days (files before $($cutoffDate.ToString('yyyy-MM-dd')))"
Write-Host "File types  : $($FileTypes -join ', ')"
Write-Host "Directories : $($cleanupTargets.Count)"
if ($WhatIfPreference) {
    Write-Host "Mode        : DRY RUN (no files will be deleted)" -ForegroundColor Yellow
}
Write-Host ""

foreach ($target in $cleanupTargets) {
    $dirPath = $target.Path
    $recurse = $target.Recurse

    if (-not (Test-Path $dirPath)) {
        Write-Warning "Directory not found, skipping: $dirPath"
        continue
    }

    $recurseLabel = if ($recurse) { "recursive" } else { "top-level only" }
    Write-Host "Scanning: $dirPath ($recurseLabel)" -ForegroundColor Gray

    $splat = @{
        Path    = $dirPath
        File    = $true
        Include = $FileTypes
    }
    if ($recurse) { $splat.Recurse = $true }

    $files = Get-ChildItem @splat -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoffDate }

    if (-not $files -or $files.Count -eq 0) {
        Write-Host "  No matching files found" -ForegroundColor DarkGray
        continue
    }

    $dirCount = 0
    $dirSize = 0

    foreach ($file in $files) {
        $fileSize = $file.Length
        try {
            if ($PSCmdlet.ShouldProcess($file.FullName, "Delete")) {
                Remove-Item $file.FullName -Force -ErrorAction Stop
            }
            $dirCount++
            $dirSize += $fileSize
        }
        catch {
            Write-Warning "  Failed to delete: $($file.FullName) -- $($_.Exception.Message)"
            $totalErrors++
        }
    }

    $sizeMB = [math]::Round($dirSize / 1MB, 2)
    $action = if ($WhatIfPreference) { "Would delete" } else { "Deleted" }
    Write-Host "  $action $dirCount files ($sizeMB MB)" -ForegroundColor $(if ($WhatIfPreference) { "Yellow" } else { "Green" })

    $totalDeleted += $dirCount
    $totalSize += $dirSize
}

# -------------------------------------------------------------------
# Summary
# -------------------------------------------------------------------
$totalSizeMB = [math]::Round($totalSize / 1MB, 2)
Write-Host "`n--- Summary ---" -ForegroundColor Cyan
if ($WhatIfPreference) {
    Write-Host "Would delete: $totalDeleted files ($totalSizeMB MB)" -ForegroundColor Yellow
}
else {
    Write-Host "Deleted: $totalDeleted files ($totalSizeMB MB)" -ForegroundColor Green
}
if ($totalErrors -gt 0) {
    Write-Host "Errors: $totalErrors" -ForegroundColor Red
}
Write-Host ""
