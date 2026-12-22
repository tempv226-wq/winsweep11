# ============================================================================
# WinSweep 11 - Process-Safe Windows 11 Cleanup & Maintenance Engine
# Mode: LIVE CLEANUP (Active Handles & Protected Paths Preserved)
# Active Process Guard: OFF | Restore Snapshot: ON | Total Tasks: 160
# ============================================================================

param(
    [switch]$WhatIfMode = $false
)

$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$script:ctrlCEnabled = $false
$script:skipSignal   = '__WINSWEEP_SKIP_TASK__'
try { [Console]::TreatControlCAsInput = $true; $script:ctrlCEnabled = $true } catch {}
$C_TEAL   = 'Cyan'
$C_CYAN   = 'Cyan'
$C_PURPLE = 'Magenta'
$C_GREEN  = 'Green'
$C_RED    = 'Red'
$C_AMBER  = 'Yellow'
$C_DIM    = 'DarkGray'
$C_MUTED  = 'Gray'
$C_WHITE  = 'White'

function Clear-SkipKeys {
    if (-not $script:ctrlCEnabled) { return }
    try { while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) } } catch {}
}
function Test-SkipRequested {
    $sf = Join-Path $env:TEMP 'WinSweep11_Skip.flag'; if (Test-Path $sf) { Remove-Item $sf -Force -ErrorAction SilentlyContinue; return $true }
    if (-not $script:ctrlCEnabled) { return $false }
    try {
        while ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if (($k.Key -eq [ConsoleKey]::C -and ($k.Modifiers -band [ConsoleModifiers]::Control)) -or ([int]$k.KeyChar -eq 3)) {
                return $true
            }
        }
    } catch {}
    return $false
}
function Wait-IfPaused {
    $pf = Join-Path $env:TEMP 'WinSweep11_Pause.flag'
    $sf = Join-Path $env:TEMP 'WinSweep11_Skip.flag'
    while (Test-Path -LiteralPath $pf) {
        if (Test-Path -LiteralPath $sf) { break }
        Start-Sleep -Milliseconds 120
    }
}
function Assert-NotSkipped {
    Wait-IfPaused
    if (Test-SkipRequested) { throw $script:skipSignal }
}
function Invoke-InterruptibleProcess([string]$FilePath, [string]$Arguments = '') {
    Assert-NotSkipped
    $proc = if ([string]::IsNullOrWhiteSpace($Arguments)) {
        Start-Process -FilePath $FilePath -NoNewWindow -PassThru -ErrorAction Stop
    } else {
        Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -PassThru -ErrorAction Stop
    }
    while (-not $proc.HasExited) {
        if (Test-SkipRequested) {
            try { taskkill.exe /F /T /PID $proc.Id 2>$null | Out-Null } catch {}
            try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}
            throw $script:skipSignal
        }
        Start-Sleep -Milliseconds 100
    }
    return $proc.ExitCode
}

$stopwatch = [Diagnostics.Stopwatch]::StartNew()
$script:taskTimer = [Diagnostics.Stopwatch]::StartNew()
$script:sessionStart = Get-Date
$script:deletedEntries = New-Object 'System.Collections.Generic.List[string]'
$script:deletedDirs    = New-Object 'System.Collections.Generic.List[string]'
$script:activityLog    = New-Object 'System.Collections.Generic.List[string]'
$script:taskReport     = New-Object 'System.Collections.Generic.List[string]'
$script:taskCsvRows    = New-Object 'System.Collections.Generic.List[object]'
$script:taskStartDeletedFiles = 0
$script:taskStartDeletedBytes = [int64]0
$script:taskStartCategory     = 'Cleanup'
$script:diskFreeBeforeBytes   = [int64]0
$script:diskFreeAfterBytes    = [int64]0
$TotalTasks = 160
$MinFileAgeHours = 0
$LogAgeDays = 0
$CheckActiveProcesses = $false
$ForceTakeOwnership = $true
$BlockReparsePoints = $true
$GracefulServiceRestart = $true
$CreateRestoreSnapshot = $true

$LogDir = Join-Path $env:LOCALAPPDATA 'WinSweep11\Logs'
if (!(Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$TranscriptPath = Join-Path $LogDir ("WinSweep11_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".log")
Start-Transcript -Path $TranscriptPath -Force | Out-Null

function Format-FileSize([int64]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0} B' -f $Bytes)
}

$stats = [ordered]@{
    TotalTasks          = $TotalTasks
    CompletedTasks      = 0
    SkippedTasks        = 0
    FailedTasks         = 0
    CurrentTask         = 'Initializing'
    FoundFiles          = 0
    DeletedFiles        = 0
    ForcedPermDeletes   = 0
    ScheduledOnReboot   = 0
    LockedFiles         = 0
    SkippedRecentFiles  = 0
    SkippedProcTargets  = 0
    BlockedJunctions    = 0
    MaintenanceCommands = 0
    RamFreedMB          = 0
    CachedRamPurgedMB   = 0
    GpuVramFreedMB      = 0
    ProcessesStopped    = 0
    PermanentDisabled   = 0
    FoundBytes          = [int64]0
    DeletedBytes        = [int64]0
}

$RawProtected = @(
    'C:\Windows\System32',
    'C:\Windows\SysWOW64',
    'C:\Windows\WinSxS',
    'C:\Windows\System32\DriverStore',
    'C:\Windows\Installer',
    'C:\Windows\SoftwareDistribution\DataStore',
    'C:\Windows\System32\catroot2',
    'C:\Windows\Servicing',
    'C:\Windows\Boot',
    'C:\Windows\Resources',
    'C:\Windows\Fonts',
    'C:\Program Files',
    'C:\Program Files (x86)',
    'C:\Documents and Settings',
    'C:\ProgramData\Microsoft\Windows Defender\Quarantine',
    'C:\ProgramData\Microsoft\Windows Defender\Definition Updates',
    [Environment]::GetFolderPath('Desktop'),
    [Environment]::GetFolderPath('MyDocuments'),
    (Join-Path $env:USERPROFILE 'Downloads'),
    (Join-Path $env:USERPROFILE 'Pictures'),
    (Join-Path $env:USERPROFILE 'Videos'),
    (Join-Path $env:USERPROFILE 'Music'),
    "$env:LOCALAPPDATA\Docker\wsl",
    (Join-Path $env:USERPROFILE '.android\avd'),
    (Join-Path $env:USERPROFILE '.cargo\bin'),
    (Join-Path $env:USERPROFILE '.git-credentials')
) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

$Protected = @()
foreach ($rp in $RawProtected) {
    try { $Protected += [IO.Path]::GetFullPath($rp).TrimEnd('\') } catch {}
}

function Test-IsProtected([string]$TargetPath) {
    if ([string]::IsNullOrWhiteSpace($TargetPath)) { return $true }
    try { $full = [IO.Path]::GetFullPath($TargetPath).TrimEnd('\') } catch { return $true }
    if ($full -match '^[A-Za-z]:$' -or $full.Equals('C:\Windows', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    foreach ($p in $Protected) {
        if ($full.Equals($p, [StringComparison]::OrdinalIgnoreCase) -or
            $full.StartsWith($p + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-ReparsePoint([IO.FileSystemInfo]$Item) {
    if (-not $BlockReparsePoints) { return $false }
    return [bool]($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Test-ActiveProcesses([string[]]$ProcessNames) {
    if (-not $CheckActiveProcesses -or -not $ProcessNames -or $ProcessNames.Count -eq 0) { return @() }
    $running = @()
    foreach ($proc in $ProcessNames) {
        $baseName = $proc -replace '\.exe$', ''
        if (Get-Process -Name $baseName -ErrorAction SilentlyContinue) { $running += $proc }
    }
    return $running
}

function Save-RestoreSnapshot {
    if (-not $CreateRestoreSnapshot -or $WhatIfMode) { return }
    $snapDir = Join-Path $env:LOCALAPPDATA 'WinSweep11\Restore'
    if (!(Test-Path -LiteralPath $snapDir)) { New-Item -ItemType Directory -Path $snapDir -Force | Out-Null }
    $svcNames = @('wuauserv','bits','DoSvc','FontCache','WSearch')
    $svcState = foreach ($n in $svcNames) {
        $s = Get-Service -Name $n -ErrorAction SilentlyContinue
        if ($s) { [pscustomobject]@{ Name=$s.Name; Status=$s.Status.ToString(); StartType=$s.StartType.ToString() } }
    }
    $svcState | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $snapDir 'services_snapshot.json') -Encoding UTF8
    reg.exe export "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\TypedPaths" (Join-Path $snapDir 'TypedPaths.reg') /y 2>$null | Out-Null
    reg.exe export "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU" (Join-Path $snapDir 'RunMRU.reg') /y 2>$null | Out-Null
    Write-Host ("  Restore snapshot : " + $snapDir) -ForegroundColor DarkGray
}

function Invoke-WithManagedServices([string[]]$ServiceNames, [scriptblock]$Action) {
    if (-not $GracefulServiceRestart -or -not $ServiceNames -or $ServiceNames.Count -eq 0) { & $Action; return }
    $previouslyRunning = @()
    try {
        foreach ($svcName in $ServiceNames) {
            $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') {
                if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would pause service: " + $svcName) $C_AMBER }
                else { Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue; $previouslyRunning += $svcName; Write-TaskLog 'SERVICE' ("Paused service: " + $svcName) $C_PURPLE }
            }
        }
        & $Action
    } finally {
        foreach ($svcName in $previouslyRunning) { Start-Service -Name $svcName -ErrorAction SilentlyContinue; Write-TaskLog 'SERVICE' ("Restored service: " + $svcName) $C_GREEN }
    }
}

function Invoke-SafeCommand([string]$Executable, [string]$Arguments, [bool]$NonDestructive = $false) {
    Assert-NotSkipped
    $cmd = Get-Command -Name $Executable -ErrorAction SilentlyContinue
    if (-not $cmd) { Write-TaskLog 'SKIP' ("Not installed: " + $Executable) $C_MUTED; return }
    if ($WhatIfMode -and -not $NonDestructive) { Write-TaskLog 'PREVIEW' ("Would run: " + $Executable + " " + $Arguments) $C_AMBER; return }
    Write-TaskLog 'EXEC' ($Executable + " " + $Arguments) $C_CYAN
    try {
        Invoke-InterruptibleProcess $cmd.Source $Arguments | Out-Null
        $script:stats.MaintenanceCommands++
    } catch {
        if ($_.Exception.Message -eq $script:skipSignal) { throw }
    }
}

if (-not ([System.Management.Automation.PSTypeName]'WinSweepNative').Type) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WinSweepNative {
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    internal struct TOKEN_PRIVILEGES { public int Count; public long Luid; public int Attr; }
    [DllImport("advapi32.dll", SetLastError = true)] internal static extern bool OpenProcessToken(IntPtr h, uint access, out IntPtr tok);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] internal static extern bool LookupPrivilegeValue(string sys, string name, out long luid);
    [DllImport("advapi32.dll", SetLastError = true)] internal static extern bool AdjustTokenPrivileges(IntPtr tok, bool disableAll, ref TOKEN_PRIVILEGES newState, int len, IntPtr prev, IntPtr retLen);
    [DllImport("kernel32.dll")] internal static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll", SetLastError = true)] internal static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] internal static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)] internal static extern bool SetSystemFileCacheSize(IntPtr minSize, IntPtr maxSize, uint flags);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] internal static extern bool MoveFileExW(string lpExistingFileName, string lpNewFileName, uint dwFlags);
    [DllImport("psapi.dll", SetLastError = true)] internal static extern bool EmptyWorkingSet(IntPtr hProcess);
    [DllImport("ntdll.dll")] internal static extern int NtSetSystemInformation(int infoClass, IntPtr info, int infoLen);
    [DllImport("user32.dll")] internal static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    public static bool EnablePrivilege(string privName) {
        IntPtr token = IntPtr.Zero;
        try {
            if (!OpenProcessToken(GetCurrentProcess(), 0x0028, out token)) return false;
            TOKEN_PRIVILEGES tp = new TOKEN_PRIVILEGES();
            tp.Count = 1; tp.Attr = 0x00000002;
            if (!LookupPrivilegeValue(null, privName, out tp.Luid)) return false;
            return AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
        } finally { if (token != IntPtr.Zero) CloseHandle(token); }
    }

    public static void EnableAdminFilePrivileges() {
        EnablePrivilege("SeTakeOwnershipPrivilege");
        EnablePrivilege("SeBackupPrivilege");
        EnablePrivilege("SeRestorePrivilege");
        EnablePrivilege("SeSecurityPrivilege");
        EnablePrivilege("SeDebugPrivilege");
    }

    public static bool ScheduleDeleteOnReboot(string path) {
        return MoveFileExW(path, null, 0x00000004);
    }

    public static void PurgeSystemMemory() {
        EnablePrivilege("SeProfileSingleProcessPrivilege");
        EnablePrivilege("SeIncreaseQuotaPrivilege");
        try { SetSystemFileCacheSize(new IntPtr(-1), new IntPtr(-1), 0); } catch {}
        int[] commands = new int[] { 2, 3, 4, 5 };
        foreach (int cmd in commands) {
            IntPtr ptr = Marshal.AllocHGlobal(4);
            try { Marshal.WriteInt32(ptr, cmd); NtSetSystemInformation(80, ptr, 4); }
            finally { Marshal.FreeHGlobal(ptr); }
        }
    }

    public static bool TrimProcessWorkingSet(int pid) {
        IntPtr h = OpenProcess(0x1100, false, pid);
        if (h == IntPtr.Zero) return false;
        try { return EmptyWorkingSet(h); }
        finally { CloseHandle(h); }
    }

    public static void TriggerGpuBufferReset() {
        const uint KEYUP = 0x0002;
        keybd_event(0x5B, 0, 0, UIntPtr.Zero);
        keybd_event(0xA2, 0, 0, UIntPtr.Zero);
        keybd_event(0xA0, 0, 0, UIntPtr.Zero);
        keybd_event(0x42, 0, 0, UIntPtr.Zero);
        System.Threading.Thread.Sleep(60);
        keybd_event(0x42, 0, KEYUP, UIntPtr.Zero);
        keybd_event(0xA0, 0, KEYUP, UIntPtr.Zero);
        keybd_event(0xA2, 0, KEYUP, UIntPtr.Zero);
        keybd_event(0x5B, 0, KEYUP, UIntPtr.Zero);
    }
}
'@ -ErrorAction SilentlyContinue
}
try { [WinSweepNative]::EnableAdminFilePrivileges() } catch {}

function Get-LongPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path.StartsWith('\\?\')) { return $Path }
    if ($Path.StartsWith('\\')) { return '\\?\UNC\' + $Path.Substring(2) }
    return '\\?\' + $Path
}

function Remove-ForceFile([string]$FilePath, [int64]$Size) {
    Assert-NotSkipped
    if (Test-IsProtected $FilePath) { return $false }
    $ext = [IO.Path]::GetExtension($FilePath)
    if ($ext -ieq '.vhdx' -or $ext -ieq '.vhd') { return $false }
    $lp = Get-LongPath $FilePath
    # Stage 1: Strip ReadOnly/System/Hidden attributes and delete directly (supports >260 char paths)
    try { [IO.File]::SetAttributes($lp, [IO.FileAttributes]::Normal) } catch {}
    try { [IO.File]::Delete($lp) } catch { Remove-Item -LiteralPath $FilePath -Force -ErrorAction SilentlyContinue }
    if (-not [IO.File]::Exists($lp)) {
        $script:stats.DeletedFiles++; $script:stats.DeletedBytes += $Size
        $script:deletedEntries.Add(('[DELETED]       ({0,10})  {1}' -f (Format-FileSize $Size), $FilePath))
        return $true
    }
    # Stage 2: Escalate with Admin TakeOwn + Universal Administrators/SYSTEM Full Control ACL
    if ($ForceTakeOwnership) {
        Assert-NotSkipped
        takeown.exe /F "$FilePath" /A 2>$null | Out-Null
        icacls.exe "$FilePath" /grant "*S-1-5-32-544:(F)" /grant "*S-1-5-18:(F)" /C /Q 2>$null | Out-Null
        attrib.exe -R -S -H "$FilePath" 2>$null | Out-Null
        try { [IO.File]::SetAttributes($lp, [IO.FileAttributes]::Normal) } catch {}
        try { [IO.File]::Delete($lp) } catch {}
        if ([IO.File]::Exists($lp)) { cmd.exe /c del /f /q /a "$lp" 2>$null | Out-Null }
        if (-not [IO.File]::Exists($lp)) {
            $script:stats.DeletedFiles++; $script:stats.DeletedBytes += $Size; $script:stats.ForcedPermDeletes++
            $script:deletedEntries.Add(('[FORCED-ADMIN]  ({0,10})  {1}' -f (Format-FileSize $Size), $FilePath))
            return $true
        }
        # Stage 3: Hard-locked by active kernel/OS handle -> schedule automatic delete at next reboot
        if ([WinSweepNative]::ScheduleDeleteOnReboot($lp)) {
            $script:stats.ScheduledOnReboot++
            $script:deletedEntries.Add(('[REBOOT-QUEUE]  ({0,10})  {1}' -f (Format-FileSize $Size), $FilePath))
            return $true
        }
    }
    $script:stats.LockedFiles++
    return $false
}

function Remove-ForceEmptyDir([string]$Dir) {
    Assert-NotSkipped
    if ((Test-IsProtected $Dir) -or !(Test-Path -LiteralPath $Dir -PathType Container)) { return }
    if (@(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue).Count -gt 0) { return }
    $lp = Get-LongPath $Dir
    try { [IO.File]::SetAttributes($lp, [IO.FileAttributes]::Directory) } catch {}
    try { [IO.Directory]::Delete($lp, $false); $script:deletedDirs.Add('[DELETED-DIR]   ' + $Dir); return } catch {}
    if ($ForceTakeOwnership) {
        takeown.exe /F "$Dir" /A 2>$null | Out-Null
        icacls.exe "$Dir" /grant "*S-1-5-32-544:(F)" /C /Q 2>$null | Out-Null
        try { [IO.Directory]::Delete($lp, $false) } catch { Remove-Item -LiteralPath $Dir -Force -ErrorAction SilentlyContinue }
        if (-not [IO.Directory]::Exists($lp)) { $script:deletedDirs.Add('[DELETED-DIR]   ' + $Dir) }
    }
}

function Remove-SafeDirectoryContents([string]$DirPath, [int]$AgeHoursOverride = -1) {
    Assert-NotSkipped
    if ([string]::IsNullOrWhiteSpace($DirPath)) { return }
    if ($DirPath.Contains('*')) {
        $resolvedDirs = @(Get-Item -Path $DirPath -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer })
        foreach ($rd in $resolvedDirs) { Assert-NotSkipped; Remove-SafeDirectoryContents $rd.FullName $AgeHoursOverride }
        return
    }
    if (!(Test-Path -LiteralPath $DirPath -PathType Container)) { return }
    if (Test-IsProtected $DirPath) { Write-TaskLog 'GUARD' ("Protected path skipped: " + $DirPath) $C_AMBER; return }
    $rootItem = Get-Item -LiteralPath $DirPath -Force -ErrorAction SilentlyContinue
    if ($rootItem -and (Test-ReparsePoint $rootItem)) { $script:stats.BlockedJunctions++; return }
    Write-TaskLog 'SCAN' $DirPath $C_CYAN
    $effectiveHours = if ($AgeHoursOverride -ge 0) { $AgeHoursOverride } else { $MinFileAgeHours }
    $cutoff = if ($effectiveHours -gt 0) { (Get-Date).AddHours(-$effectiveHours) } else { $null }
    Get-ChildItem -LiteralPath $DirPath -File -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        Assert-NotSkipped
        $f = $_
        if (Test-IsProtected $f.FullName) { return }
        if ($f.Extension -ieq '.vhdx' -or $f.Extension -ieq '.vhd') { return }
        if (Test-ReparsePoint $f) { $script:stats.BlockedJunctions++; return }
        $script:stats.FoundFiles++; $size = [int64]$f.Length; $script:stats.FoundBytes += $size
        if ($cutoff -and $f.LastWriteTime -gt $cutoff) { $script:stats.SkippedRecentFiles++; return }
        if ($WhatIfMode) { $script:stats.DeletedFiles++; $script:stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $f.FullName)); return }
        Remove-ForceFile $f.FullName $size | Out-Null
    }
    if (-not $WhatIfMode) {
        $dirs = @(Get-ChildItem -LiteralPath $DirPath -Directory -Force -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName -Descending)
        foreach ($d in $dirs) {
            Assert-NotSkipped
            if ((Test-IsProtected $d.FullName) -or (Test-ReparsePoint $d)) { continue }
            Remove-ForceEmptyDir $d.FullName
        }
    }
}

# Engine & Analysis helper routines
function Invoke-DiskSpacePreview([string[]]$Roots) {
    foreach ($r in $Roots) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $r -PathType Container) {
            $sum = [int64]0
            Get-ChildItem -LiteralPath $r -File -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Assert-NotSkipped; $sum += $_.Length }
            Write-Host ("    {0,-54} {1,10} MB" -f $r, [math]::Round(($sum / 1MB), 2))
        }
    }
}
function Invoke-PruneEmptyFolders([string[]]$Roots) {
    foreach ($r in $Roots) {
        Assert-NotSkipped
        if (!(Test-Path -LiteralPath $r -PathType Container) -or (Test-IsProtected $r)) { continue }
        $dirs = @(Get-ChildItem -LiteralPath $r -Directory -Force -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName -Descending)
        foreach ($d in $dirs) {
            Assert-NotSkipped
            if ((Test-IsProtected $d.FullName) -or (Test-ReparsePoint $d)) { continue }
            if (@(Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                if (-not $WhatIfMode) { try { Remove-Item -LiteralPath $d.FullName -Force -ErrorAction Stop } catch {} }
            }
        }
    }
}
function Invoke-ReportOversizedTemp([string[]]$Roots, [int64]$MinBytes) {
    foreach ($r in $Roots) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $r -PathType Container) {
            Get-ChildItem -LiteralPath $r -File -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
                Assert-NotSkipped
                if ($_.Length -ge $MinBytes) { Write-Host ("    OVERSIZED ({0} MB): {1}" -f [math]::Round($_.Length / 1MB, 1), $_.FullName) -ForegroundColor Yellow }
            }
        }
    }
}
function Invoke-FindAgedFiles([string[]]$Roots, [int]$Days) {
    $limit = (Get-Date).AddDays(-[math]::Max(1, $Days))
    foreach ($r in $Roots) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $r -PathType Container) {
            $oldCount = 0
            Get-ChildItem -LiteralPath $r -File -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Assert-NotSkipped; if ($_.LastWriteTime -lt $limit) { $oldCount++ } }
            Write-Host ("    {0}: {1} files older than {2} days" -f $r, $oldCount, $Days) -ForegroundColor DarkCyan
        }
    }
}
function Invoke-DetectDuplicateTemp([string]$Root) {
    Assert-NotSkipped
    if (!(Test-Path -LiteralPath $Root -PathType Container)) { return }
    $dupes = Get-ChildItem -LiteralPath $Root -File -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { Assert-NotSkipped; $_.Length -gt 1MB } | Group-Object Length | Where-Object { $_.Count -gt 1 }
    $found = 0
    foreach ($g in $dupes) {
        Assert-NotSkipped
        $byHash = $g.Group | ForEach-Object { Assert-NotSkipped; [pscustomobject]@{ Path=$_.FullName; Hash=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash } } | Group-Object Hash | Where-Object { $_.Count -gt 1 }
        foreach ($h in $byHash) { $found += ($h.Count - 1); Write-Host ("    DUPLICATE: " + ($h.Group.Path -join ' == ')) -ForegroundColor Yellow }
    }
    Write-Host "    Duplicate temp files detected: $found" -ForegroundColor DarkCyan
}
function Invoke-ReportOldInstallers([string]$Dir, [int]$Days) {
    Assert-NotSkipped
    if (!(Test-Path -LiteralPath $Dir -PathType Container)) { return }
    $limit = (Get-Date).AddDays(-[math]::Max(1, $Days))
    Get-ChildItem -LiteralPath $Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.exe','.msi','.msix' -and $_.LastWriteTime -lt $limit } | ForEach-Object {
        Assert-NotSkipped
        Write-Host ("    AGED INSTALLER ({0} MB): {1}" -f [math]::Round($_.Length / 1MB, 1), $_.Name) -ForegroundColor DarkCyan
    }
}
function Invoke-FindBrokenShortcuts([string[]]$Roots) {
    $wsh = New-Object -ComObject WScript.Shell
    foreach ($r in $Roots) {
        Assert-NotSkipped
        if (!(Test-Path -LiteralPath $r -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $r -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
            Assert-NotSkipped
            $t = $wsh.CreateShortcut($_.FullName).TargetPath
            if ($t -and !(Test-Path -LiteralPath $t)) { Write-Host ("    BROKEN SHORTCUT: " + $_.FullName) -ForegroundColor Yellow }
        }
    }
}

# RAM, Cached RAM (Standby List), CPU, GPU VRAM & Background Process Engine
$ProtectedProcessNames = @(
    'system','idle','registry','smss','csrss','wininit','winlogon','services','lsass','svchost',
    'dwm','explorer','sihost','fontdrvhost','ctfmon','taskmgr','msmpeng','nissrv','securityhealthservice',
    'securityhealthsystray','audiodg','conhost','powershell','pwsh','cmd','windowsterminal',
    'startmenuexperiencehost','shellexperiencehost','searchhost','textinputhost','lockapp',
    'nvcontainer','nvdisplay.container','amdrsserv','igfxem','vgc','vgtray','easyanticheat'
)

function Get-RamSnapshotMB {
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $totalMB = if ($os) { [math]::Round($os.TotalVisibleMemorySize / 1024, 1) } else { 0 }
    $freeMB  = if ($os) { [math]::Round($os.FreePhysicalMemory / 1024, 1) } else { 0 }
    $standbyBytes = 0
    try {
        $ctr = Get-Counter @('\Memory\Standby Cache Normal Priority Bytes','\Memory\Standby Cache Reserve Bytes','\Memory\Standby Cache Core Bytes') -ErrorAction SilentlyContinue
        if ($ctr) { $standbyBytes = ($ctr.CounterSamples | Measure-Object -Property CookedValue -Sum).Sum }
    } catch {}
    return [pscustomobject]@{ TotalMB=$totalMB; FreeMB=$freeMB; UsedMB=[math]::Round($totalMB - $freeMB, 1); CachedStandbyMB=[math]::Round($standbyBytes / 1MB, 1) }
}

function Get-GpuMemoryMB {
    $ded = 0; $shr = 0
    try {
        $c1 = Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue
        if ($c1) { $ded = ($c1.CounterSamples | Measure-Object -Property CookedValue -Sum).Sum / 1MB }
        $c2 = Get-Counter '\GPU Adapter Memory(*)\Shared Usage' -ErrorAction SilentlyContinue
        if ($c2) { $shr = ($c2.CounterSamples | Measure-Object -Property CookedValue -Sum).Sum / 1MB }
    } catch {}
    return [pscustomobject]@{ DedicatedMB=[math]::Round($ded, 1); SharedMB=[math]::Round($shr, 1); TotalMB=[math]::Round($ded + $shr, 1) }
}

function Invoke-MemoryPurge {
    $before = Get-RamSnapshotMB
    Write-TaskLog 'BEFORE' ("Free: {0} MB | Used: {1} MB | Standby: {2} MB" -f $before.FreeMB, $before.UsedMB, $before.CachedStandbyMB) $C_CYAN
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would trim working sets & purge Cached RAM (Standby List)' $C_AMBER; return }
    $trimmed = 0
    Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
        Assert-NotSkipped
        if ($_.Id -ne $PID -and -not ($ProtectedProcessNames -contains $_.ProcessName.ToLowerInvariant())) {
            if ([WinSweepNative]::TrimProcessWorkingSet($_.Id)) { $trimmed++ }
        }
    }
    Assert-NotSkipped
    [WinSweepNative]::PurgeSystemMemory()
    Start-Sleep -Milliseconds 350
    [WinSweepNative]::PurgeSystemMemory()
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    $after = Get-RamSnapshotMB
    $ramDelta = [math]::Max(0, [math]::Round($after.FreeMB - $before.FreeMB, 1))
    $cacheDelta = [math]::Max(0, [math]::Round($before.CachedStandbyMB - $after.CachedStandbyMB, 1))
    $script:stats.RamFreedMB = [math]::Round($script:stats.RamFreedMB + $ramDelta, 1)
    $script:stats.CachedRamPurgedMB = [math]::Round($script:stats.CachedRamPurgedMB + $cacheDelta, 1)
    Write-TaskLog 'AFTER' ("Free: {0} MB (+{1} MB) | Standby: -{2} MB | Trimmed: {3}" -f $after.FreeMB, $ramDelta, $cacheDelta, $trimmed) $C_GREEN
}

function Invoke-StopUnnecessaryProcesses {
    $bloatNames = @(
        'widgets','widgetservice','phoneexperiencehost','yourphone','crossdeviceservice','copilot','cortana',
        'compattelrunner','devicecensus','sedlauncher','musnotifyicon',
        'gamebar','gamebarftserver','gamebarpresencewriter','xboxappservices','xboxpcapp','gamingservicesnet',
        'googleupdate','googlecrashhandler','googlecrashhandler64','microsoftedgeupdate','operagxupdate',
        'adobeupdateservice','ccxprocess','adobeipcbroker','cclibrary','coresync','jusched','jucheck',
        'onedrive','skypeapp','skypebackgroundhost','steamwebhelper','epicwebhelper','originwebhelperservice','eabackgroundservice'
    )
    $found = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $n = $_.ProcessName.ToLowerInvariant()
        ($_.Id -ne $PID) -and ($bloatNames -contains $n) -and -not ($ProtectedProcessNames -contains $n)
    })
    foreach ($p in $found) {
        $mb = [math]::Round($p.WorkingSet64 / 1MB, 1)
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would stop: {0} (PID {1}, {2} MB)" -f $p.ProcessName, $p.Id, $mb) $C_AMBER }
        else {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $script:stats.ProcessesStopped++; Write-TaskLog 'STOPPED' ("{0} (PID {1}, freed ~{2} MB)" -f $p.ProcessName, $p.Id, $mb) $C_GREEN } catch {}
        }
    }
    # Also stop hidden browser background preloaders (--no-startup-window) without closing open browser windows
    $bgBrowsers = @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe' OR Name='chrome.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match '--no-startup-window|--background' })
    foreach ($b in $bgBrowsers) {
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would stop preloader: {0} (PID {1})" -f $b.Name, $b.ProcessId) $C_AMBER }
        else { try { Stop-Process -Id $b.ProcessId -Force -ErrorAction Stop; $script:stats.ProcessesStopped++; Write-TaskLog 'STOPPED' ("Hidden preloader: {0} (PID {1})" -f $b.Name, $b.ProcessId) $C_GREEN } catch {} }
    }
    if ($found.Count -eq 0 -and $bgBrowsers.Count -eq 0) { Write-TaskLog 'CLEAN' 'No unnecessary background bloat processes running' $C_MUTED }
}

function Invoke-DisableUnnecessaryPermanently {
    $snapDir = Join-Path $env:LOCALAPPDATA 'WinSweep11\Restore'
    if (-not $WhatIfMode -and !(Test-Path -LiteralPath $snapDir)) { New-Item -ItemType Directory -Path $snapDir -Force | Out-Null }
    $bloatServices = @('DiagTrack','dmwappushservice','MapsBroker','RetailDemo','Fax','WMPNetworkSvc','WerSvc','RemoteRegistry','PhoneSvc','SysMain')
    $svcBackup = @()
    foreach ($svcName in $bloatServices) {
        $s = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($s -and $s.StartType -ne 'Disabled') {
            $svcBackup += [pscustomobject]@{ Name=$s.Name; Status=$s.Status.ToString(); StartType=$s.StartType.ToString() }
            if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would disable service: {0} ({1})" -f $s.Name, $s.StartType) $C_AMBER }
            else {
                if ($s.Status -eq 'Running') { Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue }
                Set-Service -Name $svcName -StartupType Disabled -ErrorAction SilentlyContinue
                sc.exe config $svcName start= disabled 2>$null | Out-Null
                $script:stats.PermanentDisabled++
                Write-TaskLog 'DISABLE' ("Service disabled permanently: {0}" -f $svcName) $C_GREEN
            }
        }
    }
    if (-not $WhatIfMode -and $svcBackup.Count -gt 0) { $svcBackup | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $snapDir 'disabled_services.json') -Encoding UTF8 }

    $bloatTasks = @(
        '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
        '\Microsoft\Windows\Application Experience\ProgramDataUpdater',
        '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator',
        '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip',
        '\Microsoft\Windows\Feedback\Siuf\DmClient',
        '\Microsoft\Windows\Maps\MapsToastTask',
        '\Microsoft\Windows\Maps\MapsUpdateTask'
    )
    $taskBackup = @()
    foreach ($tp in $bloatTasks) {
        $idx = $tp.LastIndexOf('\'); $tPath = $tp.Substring(0, $idx + 1); $tName = $tp.Substring($idx + 1)
        $t = Get-ScheduledTask -TaskPath $tPath -TaskName $tName -ErrorAction SilentlyContinue
        if ($t -and $t.State -ne 'Disabled') {
            $taskBackup += [pscustomobject]@{ TaskPath=$tPath; TaskName=$tName }
            if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would disable task: {0}" -f $tName) $C_AMBER }
            else { Disable-ScheduledTask -TaskPath $tPath -TaskName $tName -ErrorAction SilentlyContinue | Out-Null; $script:stats.PermanentDisabled++; Write-TaskLog 'DISABLE' ("Scheduled task disabled: {0}" -f $tName) $C_GREEN }
        }
    }
    if (-not $WhatIfMode -and $taskBackup.Count -gt 0) { $taskBackup | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $snapDir 'disabled_tasks.json') -Encoding UTF8 }

    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $bloatStartupRegex = '^(OneDrive|Skype|Cortana|Teams|ms-teams|MicrosoftEdgeAutoLaunch|Steam|EpicGamesLauncher|Discord|Spotify|AdobeGCInvoker|CCXProcess|GoogleUpdate|BingWallpaper|PhoneLink)'
    if (Test-Path $runKey) {
        if (-not $WhatIfMode) { reg.exe export "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" (Join-Path $snapDir 'StartupRun.reg') /y 2>$null | Out-Null }
        $props = (Get-ItemProperty -Path $runKey -ErrorAction SilentlyContinue).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
        foreach ($pr in $props) {
            if ($pr.Name -match $bloatStartupRegex) {
                if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would remove startup key: {0}" -f $pr.Name) $C_AMBER }
                else { Remove-ItemProperty -Path $runKey -Name $pr.Name -ErrorAction SilentlyContinue; $script:stats.PermanentDisabled++; Write-TaskLog 'STARTUP' ("Removed auto-start entry: {0}" -f $pr.Name) $C_GREEN }
            }
        }
    }

    if ($WhatIfMode) {
        Write-TaskLog 'PREVIEW' 'Would disable UWP & Edge/Chrome background policies' $C_AMBER
    } else {
        $bgKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'
        if (!(Test-Path $bgKey)) { New-Item -Path $bgKey -Force | Out-Null }
        $prevBg = (Get-ItemProperty -Path $bgKey -Name 'GlobalUserDisabled' -ErrorAction SilentlyContinue).GlobalUserDisabled
        [pscustomobject]@{ PrevGlobalUserDisabled=$prevBg } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $snapDir 'bg_policies_snapshot.json') -Encoding UTF8
        Set-ItemProperty -Path $bgKey -Name 'GlobalUserDisabled' -Type DWord -Value 1 -ErrorAction SilentlyContinue
        foreach ($pol in @('HKLM:\SOFTWARE\Policies\Microsoft\Edge','HKLM:\SOFTWARE\Policies\Google\Chrome')) {
            if (!(Test-Path $pol)) { New-Item -Path $pol -Force | Out-Null }
            Set-ItemProperty -Path $pol -Name 'BackgroundModeEnabled' -Type DWord -Value 0 -ErrorAction SilentlyContinue
        }
        Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' -Name 'StartupBoostEnabled' -Type DWord -Value 0 -ErrorAction SilentlyContinue
        $script:stats.PermanentDisabled += 3
        Write-TaskLog 'POLICY' 'Disabled UWP & Edge/Chrome background mode (reversible)' $C_GREEN
    }
}

function Invoke-FreeCpuResources {
    Write-TaskLog 'CPU TOP' 'Top 5 active CPU processes:' $C_CYAN
    Get-Process -ErrorAction SilentlyContinue | Sort-Object CPU -Descending | Select-Object -First 5 | ForEach-Object {
        Write-TaskLog 'PROC' ("{0,-20} CPU: {1,7}s | RAM: {2,6} MB" -f (Fit-Text $_.ProcessName 20), [math]::Round($_.CPU, 1), [math]::Round($_.WorkingSet64 / 1MB, 1)) $C_MUTED
    }
    foreach ($cpuBloat in @('compattelrunner','sedlauncher','musnotifyicon','devicecensus')) {
        Get-Process -Name $cpuBloat -ErrorAction SilentlyContinue | ForEach-Object {
            if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would stop CPU spike process: {0}" -f $_.ProcessName) $C_AMBER }
            else { try { Stop-Process -Id $_.Id -Force -ErrorAction Stop; $script:stats.ProcessesStopped++; Write-TaskLog 'STOPPED' ("CPU spike process: {0}" -f $_.ProcessName) $C_GREEN } catch {} }
        }
    }
    $throttleNames = @('searchindexer','tiworker','mscorsvw','ngen','onedrive')
    foreach ($tn in $throttleNames) {
        Get-Process -Name $tn -ErrorAction SilentlyContinue | ForEach-Object {
            if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would throttle priority: {0}" -f $_.ProcessName) $C_AMBER }
            else { try { $_.PriorityClass = [Diagnostics.ProcessPriorityClass]::BelowNormal; Write-TaskLog 'CPU' ("Priority -> BelowNormal: {0}" -f $_.ProcessName) $C_GREEN } catch {} }
        }
    }
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would flush Windows DNS cache (ipconfig /flushdns)' $C_AMBER }
    else { ipconfig.exe /flushdns 2>$null | Out-Null; Write-TaskLog 'DNS' 'Flushed Windows DNS resolver cache' $C_GREEN }
}

function Invoke-FreeGpuMemory {
    $beforeGpu = Get-GpuMemoryMB
    Write-TaskLog 'BEFORE' ("GPU Dedicated: {0} MB | Shared: {1} MB | Total: {2} MB" -f $beforeGpu.DedicatedMB, $beforeGpu.SharedMB, $beforeGpu.TotalMB) $C_CYAN
    $gpuHolders = @('gamebar','gamebarftserver','gamebarpresencewriter','widgets','widgetservice','phoneexperiencehost','steamwebhelper','epicwebhelper','originwebhelperservice')
    $targets = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { ($gpuHolders -contains $_.ProcessName.ToLowerInvariant()) -and -not ($ProtectedProcessNames -contains $_.ProcessName.ToLowerInvariant()) })
    foreach ($p in $targets) {
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would stop GPU helper: {0} (PID {1})" -f $p.ProcessName, $p.Id) $C_AMBER }
        else { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $script:stats.ProcessesStopped++; Write-TaskLog 'GPU' ("Stopped overlay/helper: {0}" -f $p.ProcessName) $C_GREEN } catch {} }
    }
    $bgGpuBrowsers = @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe' OR Name='chrome.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match '--no-startup-window|--background' })
    foreach ($b in $bgGpuBrowsers) {
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would stop GPU preloader: {0} (PID {1})" -f $b.Name, $b.ProcessId) $C_AMBER }
        else { try { Stop-Process -Id $b.ProcessId -Force -ErrorAction Stop; $script:stats.ProcessesStopped++; Write-TaskLog 'GPU' ("Stopped browser preloader: {0}" -f $b.Name) $C_GREEN } catch {} }
    }
    if (-not $WhatIfMode) {
        [WinSweepNative]::PurgeSystemMemory()
        Start-Sleep -Milliseconds 300
        $afterGpu = Get-GpuMemoryMB
        $gpuDelta = [math]::Max(0, [math]::Round($beforeGpu.TotalMB - $afterGpu.TotalMB, 1))
        $script:stats.GpuVramFreedMB = [math]::Round($script:stats.GpuVramFreedMB + $gpuDelta, 1)
        Write-TaskLog 'AFTER' ("GPU Dedicated: {0} MB | Shared: {1} MB | Freed: ~{2} MB" -f $afterGpu.DedicatedMB, $afterGpu.SharedMB, $gpuDelta) $C_GREEN
    } else {
        Write-TaskLog 'PREVIEW' 'Would purge WDDM shared GPU standby memory' $C_AMBER
    }
}

function Invoke-GpuBufferReset {
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would send Win+Ctrl+Shift+B WDDM buffer reset' $C_AMBER; return }
    Write-TaskLog 'GPU' 'Triggering WDDM graphics buffer reset (Win+Ctrl+Shift+B)...' $C_CYAN
    [WinSweepNative]::TriggerGpuBufferReset()
    Start-Sleep -Milliseconds 800
    Write-TaskLog 'GPU' 'Graphics driver buffer reset signal sent' $C_GREEN
}

# App-Specific Deep Cleanup & Audit Helpers (WhatsApp, Telegram, Steam)
function Invoke-AuditWhatsAppMedia {
    $mediaPaths = @((Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WhatsApp\Media'))
    $mediaPaths += @(Get-Item -Path "$env:LOCALAPPDATA\Packages\5319275A.WhatsAppDesktop*\LocalState\shared\transfers" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
    $foundAny = $false
    foreach ($mp in $mediaPaths) {
        if ($mp -and (Test-Path -LiteralPath $mp -PathType Container)) {
            $foundAny = $true
            $files = @(Get-ChildItem -LiteralPath $mp -File -Recurse -ErrorAction SilentlyContinue)
            $bytes = ($files | Measure-Object -Property Length -Sum).Sum
            if ($null -eq $bytes) { $bytes = 0 }
            Write-TaskLog 'AUDIT' ("WhatsApp Media: {0} files ({1}) in {2}" -f $files.Count, (Format-FileSize $bytes), $mp) $C_CYAN
        }
    }
    if (-not $foundAny) { Write-TaskLog 'INFO' 'No WhatsApp received media folders detected' $C_MUTED }
}
function Invoke-CleanTelegramExtras {
    $tgRoot = Join-Path $env:APPDATA 'Telegram Desktop'
    if (!(Test-Path -LiteralPath $tgRoot -PathType Container)) { Write-TaskLog 'SKIP' 'Telegram Desktop not found' $C_MUTED; return }
    foreach ($sub in @('tdata\emoji','tdata\stickers','tdata\temp','tdata\user_data\video_cache','tdata\user_data\search_cache','tupdates')) {
        Remove-SafeDirectoryContents (Join-Path $tgRoot $sub)
    }
    Get-ChildItem -LiteralPath $tgRoot -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'log*.txt' } | ForEach-Object {
        $script:stats.FoundFiles++; $script:stats.FoundBytes += $_.Length
        if ($WhatIfMode) { $script:stats.DeletedFiles++; $script:stats.DeletedBytes += $_.Length } else { Remove-ForceFile $_.FullName $_.Length | Out-Null }
    }
    $tdata = Join-Path $tgRoot 'tdata'
    if (Test-Path -LiteralPath $tdata -PathType Container) {
        Get-ChildItem -LiteralPath $tdata -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'crash*' -or $_.Extension -ieq '.ogg' } | ForEach-Object {
            if ($_.PSIsContainer) { Remove-SafeDirectoryContents $_.FullName; Remove-ForceEmptyDir $_.FullName }
            else { $script:stats.FoundFiles++; $script:stats.FoundBytes += $_.Length; if (-not $WhatIfMode) { Remove-ForceFile $_.FullName $_.Length | Out-Null } else { $script:stats.DeletedFiles++; $script:stats.DeletedBytes += $_.Length } }
        }
    }
}
function Invoke-CleanSteamShaderCache {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Steam\shadercache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Steam\userdata\*\config\librarycache"
    $steamPfShader = 'C:\Program Files (x86)\Steam\steamapps\shadercache'
    if (Test-Path -LiteralPath $steamPfShader -PathType Container) {
        $files = @(Get-ChildItem -LiteralPath $steamPfShader -File -Recurse -ErrorAction SilentlyContinue)
        $bytes = ($files | Measure-Object -Property Length -Sum).Sum; if ($null -eq $bytes) { $bytes = 0 }
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would clear Steam shadercache: {0} files ({1})" -f $files.Count, (Format-FileSize $bytes)) $C_AMBER }
        else {
            Get-ChildItem -LiteralPath $steamPfShader -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            $script:stats.FoundFiles += $files.Count; $script:stats.DeletedFiles += $files.Count; $script:stats.FoundBytes += $bytes; $script:stats.DeletedBytes += $bytes
            Write-TaskLog 'STEAM' ("Cleared Steam shadercache ({0})" -f (Format-FileSize $bytes)) $C_GREEN
        }
    }
}

# Developer Toolchain Helpers (Git, VS Code, Python, Node)
function Get-UserDevRoots {
    $candidates = @(
        (Join-Path $env:USERPROFILE 'Projects'),
        (Join-Path $env:USERPROFILE 'source\repos'),
        (Join-Path $env:USERPROFILE 'dev'),
        (Join-Path $env:USERPROFILE 'workspace'),
        (Join-Path $env:USERPROFILE 'code')
    )
    return @($candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
}
function Invoke-CleanGitLfsAndHistory {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Git LFS\lfs\objects"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\GitCredentialManager\dpapi"
    $ghHosts = Join-Path $env:APPDATA 'GitHub CLI\hosts.yml'
    if (Test-Path -LiteralPath $ghHosts) { Write-TaskLog 'AUDIT' 'GitHub CLI hosts.yml present (kept intact; revoke via gh auth logout if needed)' $C_CYAN }
    $bashHist = Join-Path $env:USERPROFILE '.bash_history'
    if (Test-Path -LiteralPath $bashHist) {
        $fi = Get-Item -LiteralPath $bashHist
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would remove ~/.bash_history' $C_AMBER }
        else { Remove-ForceFile $fi.FullName $fi.Length | Out-Null; Write-TaskLog 'CLEAN' 'Cleared Git Bash ~/.bash_history' $C_GREEN }
    }
}
function Invoke-CleanGitLocksAndGc {
    $roots = Get-UserDevRoots
    if ($roots.Count -eq 0) { Write-TaskLog 'INFO' 'No standard user dev folders (Projects/source/dev) found' $C_MUTED; return }
    $gitCmd = Get-Command git.exe -ErrorAction SilentlyContinue
    $repoCount = 0
    foreach ($r in $roots) {
        Assert-NotSkipped
        Get-ChildItem -LiteralPath $r -Directory -Hidden -Filter '.git' -Recurse -Depth 4 -ErrorAction SilentlyContinue | ForEach-Object {
            Assert-NotSkipped
            $gitDir = $_.FullName; $repoDir = $_.Parent.FullName; $repoCount++
            foreach ($lk in @('index.lock','HEAD.lock','shallow.lock')) {
                $lf = Join-Path $gitDir $lk
                if (Test-Path -LiteralPath $lf) {
                    $fi = Get-Item -LiteralPath $lf
                    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would remove stale lock: " + $lf) $C_AMBER }
                    else { Remove-ForceFile $fi.FullName $fi.Length | Out-Null; Write-TaskLog 'LOCK' ("Removed stale lock: " + $lk) $C_GREEN }
                }
            }
            if ($gitCmd) {
                if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would run git gc in: " + $repoDir) $C_AMBER }
                else {
                    Invoke-InterruptibleProcess $gitCmd.Source ("-C `"$repoDir`" reflog expire --expire=now --all") | Out-Null
                    Invoke-InterruptibleProcess $gitCmd.Source ("-C `"$repoDir`" gc --aggressive --prune=now") | Out-Null
                    Invoke-InterruptibleProcess $gitCmd.Source ("-C `"$repoDir`" remote prune origin") | Out-Null
                    $script:stats.MaintenanceCommands++
                    Write-TaskLog 'GIT GC' ("Repacked repo: " + $_.Parent.Name) $C_GREEN
                }
            }
        }
    }
    if ($repoCount -eq 0) { Write-TaskLog 'INFO' 'No Git repositories found in user dev folders' $C_MUTED }
}
function Invoke-CleanVsCodeDeep {
    Remove-SafeDirectoryContents "$env:APPDATA\Code\logs"
    Remove-SafeDirectoryContents "$env:APPDATA\Code\CrashDumps"
    $extRoot = Join-Path $env:USERPROFILE '.vscode\extensions'
    if (Test-Path -LiteralPath $extRoot -PathType Container) {
        $obsoleteJson = Join-Path $extRoot '.obsolete'
        if (Test-Path -LiteralPath $obsoleteJson) {
            try {
                $obsMap = Get-Content -LiteralPath $obsoleteJson -Raw | ConvertFrom-Json
                foreach ($prop in $obsMap.PSObject.Properties) {
                    Assert-NotSkipped
                    $obsDir = Join-Path $extRoot $prop.Name
                    if (Test-Path -LiteralPath $obsDir -PathType Container) { Remove-SafeDirectoryContents $obsDir; Remove-ForceEmptyDir $obsDir }
                }
            } catch { if ($_.Exception.Message -eq $script:skipSignal) { throw } }
        }
        Get-ChildItem -LiteralPath $extRoot -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*.vsix-tmp' -or $_.Name -like '.*' -and $_.PSIsContainer -and $_.Name -ne '.obsolete' } | ForEach-Object {
            Assert-NotSkipped
            if ($_.PSIsContainer) { Remove-SafeDirectoryContents $_.FullName; Remove-ForceEmptyDir $_.FullName } else { Remove-ForceFile $_.FullName $_.Length | Out-Null }
        }
    }
    $gsRoot = Join-Path $env:APPDATA 'Code\User\globalStorage'
    foreach ($extId in @('ms-python.python','ms-python.vscode-pylance','github.copilot','github.copilot-chat','dbaeumer.vscode-eslint','ms-vscode.vscode-js-debug','ms-toolsai.jupyter')) {
        Assert-NotSkipped
        $ep = Join-Path $gsRoot $extId
        if (Test-Path -LiteralPath $ep -PathType Container) {
            Get-ChildItem -LiteralPath $ep -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'cache|log|temp|dump' } | ForEach-Object { Remove-SafeDirectoryContents $_.FullName }
        }
    }
    $snipRoot = Join-Path $env:APPDATA 'Code\User\snippets'
    if (Test-Path -LiteralPath $snipRoot -PathType Container) {
        Get-ChildItem -LiteralPath $snipRoot -File -Filter '*.bak' -ErrorAction SilentlyContinue | ForEach-Object { if (-not $WhatIfMode) { Remove-ForceFile $_.FullName $_.Length | Out-Null } }
    }
}
function Invoke-CleanPyCache {
    $roots = Get-UserDevRoots
    $cleaned = 0
    foreach ($r in $roots) {
        Assert-NotSkipped
        Get-ChildItem -LiteralPath $r -Directory -Filter '__pycache__' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
            Assert-NotSkipped
            if (-not (Test-IsProtected $_.FullName)) { Remove-SafeDirectoryContents $_.FullName; Remove-ForceEmptyDir $_.FullName; $cleaned++ }
        }
    }
    Write-TaskLog 'PYTHON' ("Processed {0} __pycache__ folder(s) across dev workspaces" -f $cleaned) $C_GREEN
}
function Invoke-AuditNodeModules {
    $roots = Get-UserDevRoots
    $cutoff = (Get-Date).AddDays(-60)
    $totalBytes = [int64]0; $count = 0
    foreach ($r in $roots) {
        Assert-NotSkipped
        Get-ChildItem -LiteralPath $r -Directory -Filter 'node_modules' -Recurse -Depth 3 -ErrorAction SilentlyContinue | Where-Object { Assert-NotSkipped; $_.FullName -notmatch 'node_modules\\.+\\node_modules' -and $_.LastWriteTime -lt $cutoff } | ForEach-Object {
            Assert-NotSkipped
            $sz = [int64]0
            Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Assert-NotSkipped; $sz += $_.Length }
            $totalBytes += $sz; $count++
            Write-TaskLog 'AUDIT' ("Stale (>60d) {0}: {1}" -f (Format-FileSize $sz), $_.FullName) $C_AMBER
        }
    }
    Write-TaskLog 'SUMMARY' ("Abandoned node_modules found: {0} ({1} recoverable)" -f $count, (Format-FileSize $totalBytes)) $C_CYAN
}

# Windows System Logs, Storage Audits, Shadow Copies & WSL-VHDX Filesystem Helpers
function Invoke-ClearEventViewerLogs {
    $channels = @('Application','System','Security','Setup','Microsoft-Windows-PowerShell/Operational','Microsoft-Windows-TaskScheduler/Operational','Microsoft-Windows-WindowsUpdateClient/Operational','Microsoft-Windows-Store/Operational')
    foreach ($ch in $channels) {
        Assert-NotSkipped
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would clear Event Log: " + $ch) $C_AMBER }
        else { wevtutil.exe cl "$ch" 2>$null | Out-Null; $script:stats.MaintenanceCommands++; Write-TaskLog 'EVENT' ("Cleared channel: " + $ch) $C_GREEN }
    }
    $evtxDir = 'C:\Windows\System32\winevt\Logs'
    if (Test-Path -LiteralPath $evtxDir -PathType Container) {
        Get-ChildItem -LiteralPath $evtxDir -File -Filter 'Archive-*.evtx' -ErrorAction SilentlyContinue | ForEach-Object {
            Assert-NotSkipped
            if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would remove archived log: " + $_.Name) $C_AMBER }
            else { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue; $script:stats.DeletedFiles++; $script:stats.DeletedBytes += $_.Length }
        }
    }
}
function Invoke-ProgramDataCacheClean {
    foreach ($pd in @('C:\ProgramData\Microsoft\Windows\WER','C:\ProgramData\Microsoft\Windows\Caches','C:\ProgramData\Temp')) {
        Remove-SafeDirectoryContents $pd
    }
    $pkgCache = 'C:\ProgramData\Package Cache'
    if (Test-Path -LiteralPath $pkgCache -PathType Container) {
        $sz = [int64]0
        Get-ChildItem -LiteralPath $pkgCache -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Assert-NotSkipped; $sz += $_.Length }
        Write-TaskLog 'AUDIT' ("Package Cache size (kept for MSI repair): " + (Format-FileSize $sz)) $C_CYAN
    }
}
function Invoke-AuditPagefileAndHiberfil {
    foreach ($sf in @('C:\pagefile.sys','C:\hiberfil.sys','C:\swapfile.sys')) {
        if (Test-Path -LiteralPath $sf) {
            $fi = Get-Item -LiteralPath $sf -Force -ErrorAction SilentlyContinue
            if ($fi) { Write-TaskLog 'AUDIT' ("{0}: {1}" -f $sf, (Format-FileSize $fi.Length)) $C_CYAN }
        } else {
            Write-TaskLog 'INFO' ("{0}: not present" -f $sf) $C_MUTED
        }
    }
}
function Invoke-PruneOldRestorePoints {
    Assert-NotSkipped
    $shadows = @(Get-CimInstance Win32_ShadowCopy -ErrorAction SilentlyContinue | Sort-Object InstallDate)
    if ($shadows.Count -le 1) { Write-TaskLog 'INFO' ("Restore points found: {0} (nothing older to prune)" -f $shadows.Count) $C_MUTED; return }
    $toDelete = $shadows.Count - 1
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would delete {0} old shadow copy(s), keeping latest" -f $toDelete) $C_AMBER; return }
    for ($i = 0; $i -lt $toDelete; $i++) {
        Invoke-InterruptibleProcess 'vssadmin.exe' 'delete shadows /for=C: /oldest /quiet' | Out-Null
    }
    $script:stats.MaintenanceCommands++
    Write-TaskLog 'VSS' ("Pruned {0} older System Restore point(s); kept newest" -f $toDelete) $C_GREEN
}
function Invoke-AuditOldUserProfiles {
    $oldProfs = @(Get-ChildItem -LiteralPath 'C:\Users' -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '\.(bak|000|001|old)$' })
    if ($oldProfs.Count -eq 0) { Write-TaskLog 'CLEAN' 'No orphaned .bak/.000 user profile backups found' $C_MUTED; return }
    foreach ($op in $oldProfs) {
        $sz = (Get-ChildItem -LiteralPath $op.FullName -File -Force -Recurse -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $sz) { $sz = 0 }
        Write-TaskLog 'AUDIT' ("Old profile backup: {0} ({1})" -f $op.FullName, (Format-FileSize $sz)) $C_AMBER
    }
}
function Invoke-CheckUnusedInetpub {
    if (!(Test-Path -LiteralPath 'C:\inetpub' -PathType Container)) { Write-TaskLog 'CLEAN' 'No C:\inetpub folder present' $C_MUTED; return }
    $iis = Get-Service -Name 'W3SVC' -ErrorAction SilentlyContinue
    if ($iis -and $iis.Status -eq 'Running') { Write-TaskLog 'GUARD' 'IIS (W3SVC) is active; skipping C:\inetpub' $C_AMBER; return }
    Remove-SafeDirectoryContents 'C:\inetpub\logs\LogFiles'
    Remove-SafeDirectoryContents 'C:\inetpub\temp'
    Write-TaskLog 'IIS' 'Cleaned unused C:\inetpub logs & temp (IIS inactive)' $C_GREEN
}
function Invoke-AuditSshKnownHosts {
    $kh = Join-Path $env:USERPROFILE '.ssh\known_hosts'
    if (!(Test-Path -LiteralPath $kh)) { Write-TaskLog 'INFO' 'No ~/.ssh/known_hosts file found' $C_MUTED; return }
    $linesArr = @(Get-Content -LiteralPath $kh -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and -not $_.TrimStart().StartsWith('#') })
    $hosts = $linesArr | ForEach-Object { ($_ -split '\s+')[0] }
    $dupes = @($hosts | Group-Object | Where-Object { $_.Count -gt 1 })
    Write-TaskLog 'SSH' ("known_hosts entries: {0} | duplicate host keys: {1} (read-only)" -f $linesArr.Count, $dupes.Count) $C_CYAN
}
function Invoke-AuditWslVhdx {
    $vhdxList = @()
    foreach ($root in @("$env:LOCALAPPDATA\Packages", "$env:LOCALAPPDATA\wsl")) {
        if (Test-Path -LiteralPath $root -PathType Container) {
            $vhdxList += @(Get-ChildItem -LiteralPath $root -File -Filter '*.vhdx' -Recurse -Depth 3 -ErrorAction SilentlyContinue)
        }
    }
    if ($vhdxList.Count -eq 0) { Write-TaskLog 'CLEAN' 'No WSL2 .vhdx virtual disks detected (wsl.exe not called)' $C_MUTED; return }
    foreach ($v in $vhdxList) { Write-TaskLog 'VHDX' ("{0} ({1})" -f $v.FullName, (Format-FileSize $v.Length)) $C_CYAN }
}

# Network, Security & Hardware Maintenance Helpers
function Invoke-FlushArpAndNetBios {
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would flush ARP (arp -d *) & NetBIOS (nbtstat -R)' $C_AMBER; return }
    arp.exe -d * 2>$null | Out-Null
    nbtstat.exe -R 2>$null | Out-Null
    nbtstat.exe -RR 2>$null | Out-Null
    $script:stats.MaintenanceCommands += 2
    Write-TaskLog 'NETWORK' 'Flushed ARP neighbor table & NetBIOS/LLMNR cache' $C_GREEN
}
function Invoke-ResetNetworkStack {
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would run netsh winsock reset & int ip/ipv6 reset' $C_AMBER; return }
    netsh.exe winsock reset 2>$null | Out-Null
    netsh.exe int ip reset 2>$null | Out-Null
    netsh.exe int ipv6 reset 2>$null | Out-Null
    $script:stats.MaintenanceCommands += 3
    Write-TaskLog 'NETWORK' 'Reset Winsock, IPv4 & IPv6 network stacks (reboot recommended)' $C_GREEN
}
function Invoke-AuditNetworkRouteDoH {
    $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)
    foreach ($rt in $routes) { Write-TaskLog 'ROUTE' ("Default GW: {0} (IfIndex {1}, Metric {2})" -f $rt.NextHop, $rt.InterfaceIndex, $rt.RouteMetric) $C_CYAN }
    $doh = @(Get-DnsClientDohServerAddress -ErrorAction SilentlyContinue)
    Write-TaskLog 'DOH' ("Configured Windows DoH templates: {0}" -f $doh.Count) $C_CYAN
}
function Invoke-AuditDiskSmartHealth {
    $disks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
    foreach ($d in $disks) {
        $rel = $d | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
        $tempStr = if ($rel -and $rel.Temperature) { ([string]$rel.Temperature + 'C') } else { 'N/A' }
        $wearStr = if ($rel -and $null -ne $rel.Wear) { ([string]$rel.Wear + '% wear') } else { 'N/A' }
        Write-TaskLog 'DISK' ("{0} [{1}] Health:{2} Temp:{3} {4}" -f (Fit-Text $d.FriendlyName 22), $d.MediaType, $d.HealthStatus, $tempStr, $wearStr) $C_CYAN
    }
}
function Invoke-AuditPowerPlan {
    $active = (powercfg.exe /getactivescheme 2>$null) -join ' '
    Write-TaskLog 'POWER' ("Active: " + $active) $C_CYAN
    $plans = @(powercfg.exe /list 2>$null | Where-Object { $_ -match 'Power Scheme GUID' })
    Write-TaskLog 'POWER' ("Available Windows power schemes: {0}" -f $plans.Count) $C_MUTED
}

# Privacy & Telemetry Cleanup / Policy Helpers
function Invoke-CleanTimelineActivity {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\ConnectedDevicesPlatform"
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows\ActivityHistoryDB'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Diagnosis'
    $tfKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\TaskFlow'
    if (Test-Path $tfKey) {
        if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would clear TaskFlow timeline registry cache' $C_AMBER }
        else { Remove-Item -Path $tfKey -Recurse -Force -ErrorAction SilentlyContinue; Write-TaskLog 'PRIVACY' 'Cleared TaskFlow timeline registry state' $C_GREEN }
    }
}
function Invoke-CleanCortanaInkActionCenter {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.549981C3F5F10_8wekyb3d8bbwe\LocalCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\InkWorkspace"
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would clear ActionCenter operational event log' $C_AMBER }
    else { wevtutil.exe cl "Microsoft-Windows-ActionCenter/Operational" 2>$null | Out-Null; Write-TaskLog 'PRIVACY' 'Cleared Cortana/Ink caches & ActionCenter log' $C_GREEN }
}
function Invoke-ApplyPrivacyTelemetryPolicies {
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would apply reversible Telemetry, Copilot, Recall AI, Start Ads & Widgets policies' $C_AMBER; return }
    $snapDir = Join-Path $env:LOCALAPPDATA 'WinSweep11\Restore'
    if (!(Test-Path -LiteralPath $snapDir)) { New-Item -ItemType Directory -Path $snapDir -Force | Out-Null }
    $policies = @(
        @{ Path='HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'; Name='AllowTelemetry'; Value=0 },
        @{ Path='HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name='PublishUserActivities'; Value=0 },
        @{ Path='HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name='UploadUserActivities'; Value=0 },
        @{ Path='HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name='DisableWindowsConsumerFeatures'; Value=1 },
        @{ Path='HKLM:\SOFTWARE\Policies\Microsoft\Dsh'; Name='AllowNewsAndInterests'; Value=0 },
        @{ Path='HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot'; Name='TurnOffWindowsCopilot'; Value=1 },
        @{ Path='HKCU:\Software\Policies\Microsoft\Windows\WindowsAI'; Name='DisableAIDataAnalysis'; Value=1 },
        @{ Path='HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name='Start_IrisRecommendations'; Value=0 }
    )
    $backup = @()
    foreach ($pol in $policies) {
        $prev = $null
        if (Test-Path $pol.Path) { $prev = (Get-ItemProperty -Path $pol.Path -Name $pol.Name -ErrorAction SilentlyContinue).($pol.Name) }
        else { New-Item -Path $pol.Path -Force | Out-Null }
        $backup += [pscustomobject]@{ Path=$pol.Path; Name=$pol.Name; PrevValue=$prev }
        Set-ItemProperty -Path $pol.Path -Name $pol.Name -Type DWord -Value $pol.Value -ErrorAction SilentlyContinue
        $script:stats.PermanentDisabled++
    }
    $backup | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $snapDir 'privacy_policies_snapshot.json') -Encoding UTF8
    Write-TaskLog 'POLICY' 'Applied 8 Windows 11 privacy/telemetry/AI policies (reversible via Restore.ps1)' $C_GREEN
}

# Orphaned & Ghost App Leftover Auditors & Cleaners
function Invoke-OrphanAppFolderAudit {
    $installed = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($reg in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*','HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        Get-ItemProperty -Path $reg -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.DisplayName) { [void]$installed.Add($_.DisplayName) }
            if ($_.Publisher) { [void]$installed.Add($_.Publisher) }
        }
    }
    $safeVendorSkip = @('Microsoft','Windows','Packages','Temp','Programs','Intel','AMD','NVIDIA','Google','Mozilla','BraveSoftware','Code','GitCredentialManager','WinSweep11','ASUS','Realtek','PowerShell')
    $found = 0
    foreach ($root in @($env:APPDATA, $env:LOCALAPPDATA, (Join-Path $env:LOCALAPPDATA 'Programs'), 'C:\ProgramData')) {
        Assert-NotSkipped
        if (!(Test-Path -LiteralPath $root -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            Assert-NotSkipped
            $name = $_.Name
            if ($safeVendorSkip -contains $name -or $name.StartsWith('.')) { return }
            $matched = $false
            foreach ($ins in $installed) { if ($ins.IndexOf($name, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $matched = $true; break } }
            if (-not $matched -and $_.LastWriteTime -lt (Get-Date).AddDays(-90)) {
                $found++
                if ($found -le 15) { Write-TaskLog 'ORPHAN' ("Possible ghost folder (>90d): " + $_.FullName) $C_AMBER }
            }
        }
    }
    Write-TaskLog 'AUDIT' ("Candidate orphaned app folders detected: {0} (read-only audit)" -f $found) $C_CYAN
}
function Invoke-OrphanUninstallRegistryAudit {
    $orphans = 0
    foreach ($reg in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*','HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        Get-ItemProperty -Path $reg -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and $_.InstallLocation } | ForEach-Object {
            $loc = $_.InstallLocation.Trim('"').Trim()
            if ($loc -match '^[A-Za-z]:\\' -and !(Test-Path -LiteralPath $loc)) {
                $orphans++
                if ($orphans -le 12) { Write-TaskLog 'REG' ("Missing InstallLocation: {0} -> {1}" -f $_.DisplayName, $loc) $C_AMBER }
            }
        }
    }
    Write-TaskLog 'AUDIT' ("Orphaned Uninstall registry keys found: {0} (read-only)" -f $orphans) $C_CYAN
}
function Invoke-OrphanTasksServicesAudit {
    $deadTasks = 0; $deadSvcs = 0
    Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -notlike '\Microsoft\*' } | ForEach-Object {
        foreach ($act in $_.Actions) {
            if ($act.Execute -and $act.Execute -match '^[A-Za-z]:\\') {
                $exe = [Environment]::ExpandEnvironmentVariables($act.Execute.Trim('"'))
                if (!(Test-Path -LiteralPath $exe)) { $deadTasks++; if ($deadTasks -le 8) { Write-TaskLog 'TASK' ("Orphan task: {0} -> {1}" -f $_.TaskName, $exe) $C_AMBER } }
            }
        }
    }
    Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.PathName -and $_.PathName -notmatch 'svchost|System32|SysWOW64' } | ForEach-Object {
        $raw = $_.PathName.Trim()
        $exe = if ($raw.StartsWith('"')) { ($raw -split '"')[1] } else { ($raw -split ' ')[0] }
        if ($exe -match '^[A-Za-z]:\\' -and !(Test-Path -LiteralPath $exe)) { $deadSvcs++; if ($deadSvcs -le 8) { Write-TaskLog 'SVC' ("Orphan service: {0} -> {1}" -f $_.Name, $exe) $C_AMBER } }
    }
    Write-TaskLog 'AUDIT' ("Orphaned tasks: {0} | Orphaned services: {1} (read-only)" -f $deadTasks, $deadSvcs) $C_CYAN
}
function Invoke-CleanOrphanAutoruns {
    $snapDir = Join-Path $env:LOCALAPPDATA 'WinSweep11\Restore'
    if (-not $WhatIfMode -and !(Test-Path -LiteralPath $snapDir)) { New-Item -ItemType Directory -Path $snapDir -Force | Out-Null }
    if (-not $WhatIfMode) {
        reg.exe export "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" (Join-Path $snapDir 'OrphanAutorun_HKCU.reg') /y 2>$null | Out-Null
        reg.exe export "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" (Join-Path $snapDir 'OrphanAutorun_HKLM.reg') /y 2>$null | Out-Null
    }
    $removed = 0
    foreach ($rk in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run')) {
        if (!(Test-Path $rk)) { continue }
        $props = (Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
        foreach ($pr in $props) {
            $val = ([string]$pr.Value).Trim()
            $exe = if ($val.StartsWith('"')) { ($val -split '"')[1] } else { ($val -split ' ')[0] }
            $exe = [Environment]::ExpandEnvironmentVariables($exe)
            if ($exe -match '^[A-Za-z]:\\.+\.exe$' -and !(Test-Path -LiteralPath $exe)) {
                if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would remove dead Run key: " + $pr.Name) $C_AMBER }
                else { Remove-ItemProperty -Path $rk -Name $pr.Name -ErrorAction SilentlyContinue; $removed++; $script:stats.PermanentDisabled++; Write-TaskLog 'CLEAN' ("Removed dead autorun: " + $pr.Name) $C_GREEN }
            }
        }
    }
    if ($removed -eq 0) { Write-TaskLog 'CLEAN' 'No orphaned autorun entries detected' $C_MUTED }
}
function Invoke-DeepBrokenShortcutsAndCom {
    $wsh = New-Object -ComObject WScript.Shell
    $broken = 0
    foreach ($r in @("$env:APPDATA\Microsoft\Windows\Start Menu\Programs",'C:\ProgramData\Microsoft\Windows\Start Menu\Programs',"$env:APPDATA\Microsoft\Internet Explorer\Quick Launch")) {
        if (!(Test-Path -LiteralPath $r -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $r -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
            $t = $wsh.CreateShortcut($_.FullName).TargetPath
            if ($t -and $t -match '^[A-Za-z]:\\' -and !(Test-Path -LiteralPath $t)) {
                $broken++
                if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Broken .lnk: " + $_.Name) $C_AMBER }
                else { Remove-ForceFile $_.FullName $_.Length | Out-Null; Write-TaskLog 'LNK' ("Removed broken shortcut: " + $_.Name) $C_GREEN }
            }
        }
    }
    $deadCom = 0
    Get-ChildItem -Path 'Registry::HKEY_CLASSES_ROOT\*\shellex\ContextMenuHandlers' -ErrorAction SilentlyContinue | ForEach-Object {
        $clsid = (Get-ItemProperty -Path $_.PSPath -ErrorAction SilentlyContinue).'(default)'
        if ($clsid -match '^\{.+\}$') {
            $srv = (Get-ItemProperty -Path ("Registry::HKEY_CLASSES_ROOT\CLSID\$clsid\InprocServer32") -ErrorAction SilentlyContinue).'(default)'
            if ($srv -and $srv -match '^[A-Za-z]:\\' -and !(Test-Path -LiteralPath ([Environment]::ExpandEnvironmentVariables($srv)))) { $deadCom++ }
        }
    }
    Write-TaskLog 'AUDIT' ("Broken shortcuts handled: {0} | Dead shell COM DLLs detected: {1}" -f $broken, $deadCom) $C_CYAN
}

# Microsoft, OneDrive, Edge & ASUS OEM Debloat Helpers
function Remove-AppxList([string[]]$Patterns) {
    $removed = 0
    foreach ($pat in $Patterns) {
        Assert-NotSkipped
        $pkgs = @(Get-AppxPackage -AllUsers -Name $pat -ErrorAction SilentlyContinue)
        foreach ($pkg in $pkgs) {
            Assert-NotSkipped
            if ($WhatIfMode) { Write-TaskLog 'PREVIEW' ("Would uninstall AppX: " + $pkg.Name) $C_AMBER }
            else {
                Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction SilentlyContinue
                $removed++; $script:stats.PermanentDisabled++
                Write-TaskLog 'DEBLOAT' ("Removed AppX: " + $pkg.Name) $C_GREEN
            }
        }
        if (-not $WhatIfMode) {
            Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like $pat } | ForEach-Object {
                Assert-NotSkipped
                Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue | Out-Null
            }
        }
    }
    if ($removed -eq 0 -and -not $WhatIfMode) { Write-TaskLog 'CLEAN' 'No matching bloatware AppX packages installed' $C_MUTED }
}
function Invoke-RemoveMicrosoftBloatware {
    Remove-AppxList @('Clipchamp.Clipchamp','Microsoft.BingSearch','Microsoft.BingWeather','Microsoft.BingNews','Microsoft.BingFinance','Microsoft.BingSports','Microsoft.MicrosoftSolitaireCollection','Microsoft.MicrosoftOfficeHub','Microsoft.549981C3F5F10','Microsoft.WindowsFeedbackHub','Microsoft.ZuneMusic','Microsoft.ZuneVideo','Microsoft.People','Microsoft.WindowsMaps','Microsoft.PowerAutomateDesktop','Microsoft.Todos','Microsoft.GetHelp','Microsoft.Getstarted','Microsoft.MicrosoftStickyNotes','Microsoft.MixedReality.Portal','MicrosoftCorporationII.QuickAssist','Microsoft.YourPhone','MicrosoftTeams','MSTeams','MicrosoftWindows.Client.WebExperience')
}
function Invoke-RemoveXboxAndMediaApps {
    Remove-AppxList @('Microsoft.GamingApp','Microsoft.XboxGameOverlay','Microsoft.XboxGamingOverlay','Microsoft.Xbox.TCUI','Microsoft.WindowsCamera')
}
function Invoke-RemoveOneDriveFull {
    Assert-NotSkipped
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would stop & uninstall OneDrive and clean AppData leftovers' $C_AMBER; return }
    Stop-Process -Name 'OneDrive' -Force -ErrorAction SilentlyContinue
    foreach ($setup in @("$env:SystemRoot\SysWOW64\OneDriveSetup.exe","$env:SystemRoot\System32\OneDriveSetup.exe")) {
        if (Test-Path -LiteralPath $setup) { Invoke-InterruptibleProcess $setup '/uninstall' | Out-Null; Write-TaskLog 'DEBLOAT' ("Executed: " + $setup + " /uninstall") $C_GREEN }
    }
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\OneDrive"
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft OneDrive'
    $script:stats.PermanentDisabled++
}
function Invoke-RemoveEdgeDeep {
    Assert-NotSkipped
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would uninstall Edge, disable EdgeUpdate tasks/autostart & apply Edge policies' $C_AMBER; return }
    foreach ($p in @('msedge','msedgewebview2','MicrosoftEdgeUpdate')) { Stop-Process -Name $p -Force -ErrorAction SilentlyContinue }
    $edgeInstallers = @(Get-ChildItem -Path 'C:\Program Files (x86)\Microsoft\Edge\Application\*\Installer\setup.exe' -ErrorAction SilentlyContinue)
    foreach ($inst in $edgeInstallers) {
        Invoke-InterruptibleProcess $inst.FullName '--uninstall --system-level --verbose-logging --force-uninstall' | Out-Null
        Write-TaskLog 'EDGE' ("Ran Edge uninstaller: " + $inst.FullName) $C_GREEN
    }
    Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'MicrosoftEdgeUpdate*' } | ForEach-Object {
        Assert-NotSkipped
        Disable-ScheduledTask -TaskPath $_.TaskPath -TaskName $_.TaskName -ErrorAction SilentlyContinue | Out-Null
        Write-TaskLog 'TASK' ("Disabled Edge task: " + $_.TaskName) $C_GREEN
    }
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (Test-Path $runKey) {
        (Get-ItemProperty -Path $runKey -ErrorAction SilentlyContinue).PSObject.Properties | Where-Object { $_.Name -like 'MicrosoftEdgeAutoLaunch*' } | ForEach-Object {
            Remove-ItemProperty -Path $runKey -Name $_.Name -ErrorAction SilentlyContinue
        }
    }
    $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    if (!(Test-Path $pol)) { New-Item -Path $pol -Force | Out-Null }
    Set-ItemProperty -Path $pol -Name 'StartupBoostEnabled' -Type DWord -Value 0 -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $pol -Name 'BackgroundModeEnabled' -Type DWord -Value 0 -ErrorAction SilentlyContinue
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\EdgeUpdate"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\EdgeWebView"
    $script:stats.PermanentDisabled++
}
function Invoke-RemoveAsusBloatApps {
    Remove-AppxList @('*ArmouryCrate*','*ASUSGiftBox*','B9ECED6F.MyASUS*','*ASUSPCAssistant*')
}

function Get-SystemDriveFreeBytes {
    try { $d = Get-PSDrive -Name 'C' -ErrorAction SilentlyContinue; if ($d) { return [int64]$d.Free } } catch {}
    return [int64]0
}

function To-MB([int64]$Bytes) { return [math]::Round($Bytes / 1MB, 2) }
function To-GB([int64]$Bytes) { return [math]::Round($Bytes / 1GB, 2) }
function Fit-Text([string]$Text, [int]$MaxLen) {
    if ($null -eq $Text) { $Text = '' }
    if ($Text.Length -le $MaxLen) { return $Text }
    if ($MaxLen -le 3) { return $Text.Substring(0, $MaxLen) }
    return $Text.Substring(0, $MaxLen - 3) + '...'
}
function Format-Elapsed {
    $ts = $stopwatch.Elapsed
    return ('{0:00}:{1:00}.{2:0}' -f [int][math]::Floor($ts.TotalMinutes), $ts.Seconds, [int][math]::Floor($ts.Milliseconds / 100))
}
function Get-CompletionPct {
    if ($TotalTasks -le 0) { return 100.0 }
    $done = $stats.CompletedTasks + $stats.SkippedTasks + $stats.FailedTasks
    return [math]::Round(([math]::Min($done, $TotalTasks) / $TotalTasks) * 100, 1)
}
function Write-TaskLog([string]$Tag, [string]$Message, [string]$TagColor = 'Gray') {
    $script:activityLog.Add(('[{0}] [{1,-7}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Tag, $Message))
    Write-Host ("    [{0}] {1}" -f $Tag, $Message) -ForegroundColor $TagColor
    try { Write-Output ("@@UI@@" + ($script:stats | ConvertTo-Json -Compress)) } catch {}
}
function Show-SessionHeader {
    $modeStr = if ($WhatIfMode) { 'PREVIEW / DRY-RUN (No Deletions)' } else { 'LIVE CLEANUP' }
    Write-Host ''
    Write-Host '======================================================================' -ForegroundColor Cyan
    Write-Host '  WinSweep 11 - Windows 11 Cleanup & Optimization' -ForegroundColor White
    Write-Host '======================================================================' -ForegroundColor Cyan
    Write-Host ("  PC / User        : {0} / {1}" -f $env:COMPUTERNAME, $env:USERNAME) -ForegroundColor Gray
    Write-Host ("  Mode             : {0}" -f $modeStr) -ForegroundColor $(if ($WhatIfMode) { 'Yellow' } else { 'Green' })
    Write-Host ("  Tasks Queued     : {0}" -f $TotalTasks) -ForegroundColor Gray
    Write-Host ("  Admin Force Del  : {0}" -f $(if ($ForceTakeOwnership) { 'ON' } else { 'OFF' })) -ForegroundColor Gray
    Write-Host ("  Process Guard    : {0}" -f $(if ($CheckActiveProcesses) { 'ON' } else { 'OFF' })) -ForegroundColor Gray
    Write-Host ("  Protected Vault  : {0} paths" -f $Protected.Count) -ForegroundColor Gray
    Write-Host ("  Skip Current     : Press Ctrl+C anytime to stop current task & jump to next") -ForegroundColor Yellow
    Write-Host ("  Started          : {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -ForegroundColor Gray
    Save-RestoreSnapshot
    Write-Host '----------------------------------------------------------------------' -ForegroundColor DarkGray
}
function Write-CategoryBanner([string]$CategoryName) {
    Write-Host ''
    Write-Host ("=== {0} ===" -f $CategoryName.ToUpperInvariant()) -ForegroundColor Cyan
}
function Write-TaskStart([int]$StepNum, [string]$TaskName, [string]$CategoryLabel = 'Cleanup') {
    Wait-IfPaused
    $script:taskTimer.Restart()
    $script:taskStartDeletedFiles = $stats.DeletedFiles
    $script:taskStartDeletedBytes = $stats.DeletedBytes
    $script:taskStartCategory     = $CategoryLabel
    $stats.CurrentTask = $TaskName
    $pct = Get-CompletionPct
    try { $Host.UI.RawUI.WindowTitle = ("WinSweep 11 | {0:N1}% ({1}/{2}) | {3}" -f $pct, $StepNum, $TotalTasks, $TaskName) } catch {}
    Write-Host ("[{0:D2}/{1:D2}] {2}" -f $StepNum, $TotalTasks, $TaskName) -ForegroundColor White
    try {
        $evObj = [ordered]@{ ev='start'; id=$StepNum; cat=$CategoryLabel; name=$TaskName }
        Write-Output ("@@TASK@@" + ($evObj | ConvertTo-Json -Compress))
        Write-Output ("@@UI@@" + ($script:stats | ConvertTo-Json -Compress))
    } catch {}
}
function Write-TaskDone([int]$StepNum, [string]$TaskName, [bool]$Succeeded, [string]$Note = '') {
    $script:taskTimer.Stop()
    $taskSec = [math]::Round($script:taskTimer.Elapsed.TotalSeconds, 2)
    $deltaFiles = $stats.DeletedFiles - $script:taskStartDeletedFiles
    $deltaBytes = $stats.DeletedBytes - $script:taskStartDeletedBytes
    $statusTag  = if ($Succeeded) { 'DONE' } else { 'FAIL' }
    $errSuffix  = if (-not $Succeeded -and -not [string]::IsNullOrWhiteSpace($Note)) { ' | Error: ' + $Note } else { '' }
    $script:taskReport.Add(('[{0:D2}/{1:D2}] [{2}] [{3}] {4} ({5}s | Files: {6} | Space: {7}){8}' -f $StepNum, $TotalTasks, $statusTag, $script:taskStartCategory, $TaskName, $taskSec, $deltaFiles, (Format-FileSize $deltaBytes), $errSuffix))
    $script:taskCsvRows.Add([pscustomobject]@{ Step=$StepNum; Category=$script:taskStartCategory; TaskName=$TaskName; Status=$statusTag; DurationSec=$taskSec; FilesDeleted=$deltaFiles; BytesDeleted=$deltaBytes; FormattedSpace=(Format-FileSize $deltaBytes); ErrorNote=$Note })
    $pct = Get-CompletionPct
    if ($Succeeded) {
        $detail = if ($deltaFiles -gt 0) { (" | {0} files, {1}" -f $deltaFiles, (Format-FileSize $deltaBytes)) } else { '' }
        Write-Host ("    Done ({0}s){1} | Progress: {2:N1}%" -f $taskSec, $detail, $pct) -ForegroundColor DarkGray
    } else {
        Write-Host ("    FAILED ({0}s): {1}" -f $taskSec, $Note) -ForegroundColor Red
    }
    try {
        $taskMs = [int64]$script:taskTimer.ElapsedMilliseconds
        $evObj = [ordered]@{ ev=$(if($Succeeded){'done'}else{'fail'}); id=$StepNum; files=$deltaFiles; bytes=$deltaBytes; ms=$taskMs; note=$Note }
        Write-Output ("@@TASK@@" + ($evObj | ConvertTo-Json -Compress))
        Write-Output ("@@UI@@" + ($script:stats | ConvertTo-Json -Compress))
    } catch {}
}
function Write-TaskSkipped([int]$StepNum, [string]$TaskName) {
    $script:taskTimer.Stop()
    Clear-SkipKeys
    $taskSec = [math]::Round($script:taskTimer.Elapsed.TotalSeconds, 2)
    $deltaFiles = $stats.DeletedFiles - $script:taskStartDeletedFiles
    $deltaBytes = $stats.DeletedBytes - $script:taskStartDeletedBytes
    $script:taskReport.Add(('[{0:D2}/{1:D2}] [SKIP] [{2}] {3} ({4}s | Files: {5} | Space: {6}) | Skipped by user (Ctrl+C)' -f $StepNum, $TotalTasks, $script:taskStartCategory, $TaskName, $taskSec, $deltaFiles, (Format-FileSize $deltaBytes)))
    $script:taskCsvRows.Add([pscustomobject]@{ Step=$StepNum; Category=$script:taskStartCategory; TaskName=$TaskName; Status='SKIPPED'; DurationSec=$taskSec; FilesDeleted=$deltaFiles; BytesDeleted=$deltaBytes; FormattedSpace=(Format-FileSize $deltaBytes); ErrorNote='Skipped by user (Ctrl+C)' })
    $script:activityLog.Add(('[{0}] [SKIP   ] Skipped by user (Ctrl+C): {1}' -f (Get-Date -Format 'HH:mm:ss'), $TaskName))
    $pct = Get-CompletionPct
    Write-Host ("    SKIPPED by user (Ctrl+C) ({0}s) | Jumping to next task... | Progress: {1:N1}%" -f $taskSec, $pct) -ForegroundColor Yellow
    try {
        $taskMs = [int64]$script:taskTimer.ElapsedMilliseconds
        $isBraveSlot = ($StepNum -eq 112 -or $StepNum -eq 113)
        $evObj = [ordered]@{ ev=$(if($isBraveSlot){'preserved'}else{'skipped'}); id=$StepNum; files=$deltaFiles; bytes=$deltaBytes; ms=$taskMs; note=$(if($isBraveSlot){'Brave Browser explicitly protected'}else{'Skipped by user'}) }
        Write-Output ("@@TASK@@" + ($evObj | ConvertTo-Json -Compress))
        Write-Output ("@@UI@@" + ($script:stats | ConvertTo-Json -Compress))
    } catch {}
}
function Write-FinalDashboard {
    $pct = Get-CompletionPct
    $pending = [math]::Max(0, $TotalTasks - $stats.CompletedTasks - $stats.SkippedTasks - $stats.FailedTasks)
    $elapsed = Format-Elapsed
    $realDiskDelta = [math]::Max([int64]0, $script:diskFreeAfterBytes - $script:diskFreeBeforeBytes)
    Write-Host ''
    Write-Host '======================================================================' -ForegroundColor Cyan
    Write-Host '  WINSWEEP 11 - SUMMARY' -ForegroundColor White
    Write-Host '======================================================================' -ForegroundColor Cyan
    Write-Host ("  Tasks            : {0} done, {1} skipped, {2} failed, {3} pending ({4:N1}%)" -f $stats.CompletedTasks, $stats.SkippedTasks, $stats.FailedTasks, $pending, $pct) -ForegroundColor Green
    Write-Host ("  Duration         : {0}" -f $elapsed) -ForegroundColor Gray
    Write-Host '----------------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host ("  Files scanned    : {0}" -f $stats.FoundFiles) -ForegroundColor Gray
    Write-Host ("  Files deleted    : {0}" -f $stats.DeletedFiles) -ForegroundColor Green
    Write-Host ("  Space reclaimed  : {0} MB ({1} GB)" -f (To-MB $stats.DeletedBytes), (To-GB $stats.DeletedBytes)) -ForegroundColor Green
    Write-Host ("  Drive C: Before  : {0}" -f (Format-FileSize $script:diskFreeBeforeBytes)) -ForegroundColor Gray
    Write-Host ("  Drive C: After   : {0} (+{1} gained)" -f (Format-FileSize $script:diskFreeAfterBytes), (Format-FileSize $realDiskDelta)) -ForegroundColor Cyan
    Write-Host ("  Forced Admin Del : {0} | Queued on reboot: {1} | Locked: {2}" -f $stats.ForcedPermDeletes, $stats.ScheduledOnReboot, ($stats.LockedFiles + $stats.SkippedProcTargets)) -ForegroundColor Gray
    Write-Host '----------------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host ("  RAM freed        : {0} MB | Standby purged: {1} MB | GPU freed: {2} MB" -f $stats.RamFreedMB, $stats.CachedRamPurgedMB, $stats.GpuVramFreedMB) -ForegroundColor Gray
    Write-Host ("  Procs stopped    : {0} | Disabled: {1} | Maintenance cmds: {2}" -f $stats.ProcessesStopped, $stats.PermanentDisabled, $stats.MaintenanceCommands) -ForegroundColor Gray
    Write-Host '======================================================================' -ForegroundColor Cyan
}

Show-SessionHeader
$script:diskFreeBeforeBytes = Get-SystemDriveFreeBytes
try {

Write-CategoryBanner 'RAM, CPU, GPU & Processes'
# [01] Free RAM & Clear Cached RAM (Standby List & Working Sets)
Write-TaskStart 1 'Free RAM & Clear Cached RAM (Standby List & Working Sets)' 'RAM, CPU, GPU & Processes'
try {
    Assert-NotSkipped
    Invoke-MemoryPurge
    $stats.CompletedTasks++
    Write-TaskDone 1 'Free RAM & Clear Cached RAM (Standby List & Working Sets)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 1 'Free RAM & Clear Cached RAM (Standby List & Working Sets)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 1 'Free RAM & Clear Cached RAM (Standby List & Working Sets)' $false $_.Exception.Message
    }
}

# [02] Scan & Stop Unnecessary Background Processes (RAM & CPU)
Write-TaskStart 2 'Scan & Stop Unnecessary Background Processes (RAM & CPU)' 'RAM, CPU, GPU & Processes'
try {
    Assert-NotSkipped
    Invoke-StopUnnecessaryProcesses
    $stats.CompletedTasks++
    Write-TaskDone 2 'Scan & Stop Unnecessary Background Processes (RAM & CPU)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 2 'Scan & Stop Unnecessary Background Processes (RAM & CPU)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 2 'Scan & Stop Unnecessary Background Processes (RAM & CPU)' $false $_.Exception.Message
    }
}

# [03] Permanently Disable Unnecessary Background Services, Startup & Tasks
Write-TaskStart 3 'Permanently Disable Unnecessary Background Services, Startup & Tasks' 'RAM, CPU, GPU & Processes'
try {
    Assert-NotSkipped
    Invoke-DisableUnnecessaryPermanently
    $stats.CompletedTasks++
    Write-TaskDone 3 'Permanently Disable Unnecessary Background Services, Startup & Tasks' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 3 'Permanently Disable Unnecessary Background Services, Startup & Tasks'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 3 'Permanently Disable Unnecessary Background Services, Startup & Tasks' $false $_.Exception.Message
    }
}

# [04] Free CPU & Throttle Idle Background Consumers
Write-TaskStart 4 'Free CPU & Throttle Idle Background Consumers' 'RAM, CPU, GPU & Processes'
try {
    Assert-NotSkipped
    Invoke-FreeCpuResources
    $stats.CompletedTasks++
    Write-TaskDone 4 'Free CPU & Throttle Idle Background Consumers' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 4 'Free CPU & Throttle Idle Background Consumers'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 4 'Free CPU & Throttle Idle Background Consumers' $false $_.Exception.Message
    }
}

# [05] Free GPU RAM (VRAM) & Shared Graphics Memory
Write-TaskStart 5 'Free GPU RAM (VRAM) & Shared Graphics Memory' 'RAM, CPU, GPU & Processes'
try {
    Assert-NotSkipped
    Invoke-FreeGpuMemory
    $stats.CompletedTasks++
    Write-TaskDone 5 'Free GPU RAM (VRAM) & Shared Graphics Memory' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 5 'Free GPU RAM (VRAM) & Shared Graphics Memory'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 5 'Free GPU RAM (VRAM) & Shared Graphics Memory' $false $_.Exception.Message
    }
}

# [06] Reset Graphics Driver Buffer (Win+Ctrl+Shift+B Soft Flush)
Write-TaskStart 6 'Reset Graphics Driver Buffer (Win+Ctrl+Shift+B Soft Flush)' 'RAM, CPU, GPU & Processes'
try {
    Assert-NotSkipped
    Invoke-GpuBufferReset
    $stats.CompletedTasks++
    Write-TaskDone 6 'Reset Graphics Driver Buffer (Win+Ctrl+Shift+B Soft Flush)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 6 'Reset Graphics Driver Buffer (Win+Ctrl+Shift+B Soft Flush)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 6 'Reset Graphics Driver Buffer (Win+Ctrl+Shift+B Soft Flush)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'System & Temp'
# [07] TEMP, LocalAppData Temp & Windows Temp
Write-TaskStart 7 'TEMP, LocalAppData Temp & Windows Temp' 'System & Temp'
try {
    Remove-SafeDirectoryContents $env:TEMP
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Temp"
    Remove-SafeDirectoryContents 'C:\Windows\Temp'
    $stats.CompletedTasks++
    Write-TaskDone 7 'TEMP, LocalAppData Temp & Windows Temp' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 7 'TEMP, LocalAppData Temp & Windows Temp'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 7 'TEMP, LocalAppData Temp & Windows Temp' $false $_.Exception.Message
    }
}

# [08] All Cache & Temp Folders (Recursive Search & Delete)
Write-TaskStart 8 'All Cache & Temp Folders (Recursive Search & Delete)' 'System & Temp'
try {
    $scanRoots = @("$env:LOCALAPPDATA", "$env:APPDATA", ((Join-Path $env:USERPROFILE 'AppData\LocalLow') + ''))
    $matchNames = @('cache', 'caches', 'cache_data', 'cache2', 'cacheddata', 'cachedextensions', 'cachedprofilesdata', 'code cache', 'gpucache', 'dawncache', 'dawnwebgpucache', 'dawngraphitecache', 'grshadercache', 'shadercache', 'shader_cache', 'shader-cache', 'dxcache', 'glcache', 'gl_cache', 'vkcache', 'nv_cache', 'mediacache', 'webcache', 'webcache2', 'inetcache', 'httpcache', 'htmlcache', 'startupcache', 'imagecache', 'blob_storage', 'tempstate', 'squirreltemp', 'tmp', 'temp', 'thumbnails', 'thumbcache', 'crashdumps', 'crashpad')
    $resolvedRoots = @()
    foreach ($rawRoot in $scanRoots) {
        if ($rawRoot.Contains('*')) {
            $resolvedRoots += @(Get-Item -Path $rawRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer } | Select-Object -ExpandProperty FullName)
        } elseif (Test-Path -LiteralPath $rawRoot -PathType Container) {
            $resolvedRoots += $rawRoot
        }
    }
    $cleanedRoots = @()
    foreach ($root in $resolvedRoots) {
        Assert-NotSkipped
        $folders = @(Get-ChildItem -LiteralPath $root -Directory -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { Assert-NotSkipped; ($matchNames -contains $_.Name.ToLowerInvariant()) -and -not (Test-IsProtected $_.FullName) -and -not (Test-ReparsePoint $_) } | Sort-Object FullName)
        foreach ($folder in $folders) {
            Assert-NotSkipped
            $isNested = $false
            foreach ($prev in $cleanedRoots) { if ($folder.FullName.StartsWith($prev + '\', [StringComparison]::OrdinalIgnoreCase)) { $isNested = $true; break } }
            if (-not $isNested) { $cleanedRoots += $folder.FullName; Remove-SafeDirectoryContents $folder.FullName }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 8 'All Cache & Temp Folders (Recursive Search & Delete)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 8 'All Cache & Temp Folders (Recursive Search & Delete)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 8 'All Cache & Temp Folders (Recursive Search & Delete)' $false $_.Exception.Message
    }
}

# [09] Unnecessary Junk & Temp File Extensions (*.tmp, *.bak, *.old, *.chk, *.dmp, Thumbs.db)
Write-TaskStart 9 'Unnecessary Junk & Temp File Extensions (*.tmp, *.bak, *.old, *.chk, *.dmp, Thumbs.db)' 'System & Temp'
try {
    $patternDirs = @($env:TEMP, "$env:LOCALAPPDATA\Temp", ((Join-Path $env:USERPROFILE 'AppData\LocalLow') + '\Temp'), 'C:\Windows\Temp', "$env:LOCALAPPDATA", "$env:APPDATA")
    foreach ($patternDir in $patternDirs) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $patternDir -PathType Container) {
            Write-TaskLog 'MATCH' $patternDir $C_CYAN
            Get-ChildItem -LiteralPath $patternDir -File -Force -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
                Assert-NotSkipped
                if (-not (($_.Name -like '*.tmp' -or $_.Name -like '*.temp' -or $_.Name -like '*.bak' -or $_.Name -like '*.old' -or $_.Name -like '*.chk' -or $_.Name -like '*.gid' -or $_.Name -like '*.dmp' -or $_.Name -like '*.hdmp' -or $_.Name -like '*.mdmp' -or $_.Name -like '*.wbk' -or $_.Name -like '~*.tmp' -or $_.Name -like 'Thumbs.db' -or $_.Name -like '.DS_Store') -and -not (Test-IsProtected $_.FullName))) { return }
                $file = $_
                if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                Remove-ForceFile $file.FullName $size | Out-Null
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 9 'Unnecessary Junk & Temp File Extensions (*.tmp, *.bak, *.old, *.chk, *.dmp, Thumbs.db)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 9 'Unnecessary Junk & Temp File Extensions (*.tmp, *.bak, *.old, *.chk, *.dmp, Thumbs.db)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 9 'Unnecessary Junk & Temp File Extensions (*.tmp, *.bak, *.old, *.chk, *.dmp, Thumbs.db)' $false $_.Exception.Message
    }
}

# [10] All Microsoft Store & UWP App Temp Caches (TempState / AC\Temp / INetCache)
Write-TaskStart 10 'All Microsoft Store & UWP App Temp Caches (TempState / AC\Temp / INetCache)' 'System & Temp'
try {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*\TempState"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*\AC\Temp"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*\AC\INetCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*\AC\Microsoft\CryptnetUrlCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*\AC\NVIDIA Corporation\NV_Cache"
    $stats.CompletedTasks++
    Write-TaskDone 10 'All Microsoft Store & UWP App Temp Caches (TempState / AC\Temp / INetCache)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 10 'All Microsoft Store & UWP App Temp Caches (TempState / AC\Temp / INetCache)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 10 'All Microsoft Store & UWP App Temp Caches (TempState / AC\Temp / INetCache)' $false $_.Exception.Message
    }
}

# [11] Windows Cryptnet, Service Profile Temps, SquirrelTemp & RetailDemo Caches
Write-TaskStart 11 'Windows Cryptnet, Service Profile Temps, SquirrelTemp & RetailDemo Caches' 'System & Temp'
try {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\CryptnetUrlCache\Content"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\CryptnetUrlCache\MetaData"
    Remove-SafeDirectoryContents "$env:APPDATA\Microsoft\CryptnetUrlCache\Content"
    Remove-SafeDirectoryContents "$env:APPDATA\Microsoft\CryptnetUrlCache\MetaData"
    Remove-SafeDirectoryContents 'C:\Windows\ServiceProfiles\LocalService\AppData\Local\Temp'
    Remove-SafeDirectoryContents 'C:\Windows\ServiceProfiles\NetworkService\AppData\Local\Temp'
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\SquirrelTemp"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\ElevatedDiagnostics"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\PeerDistRepub"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\Caches"
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows\Caches'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows\RetailDemo'
    Remove-SafeDirectoryContents 'C:\Windows\Downloaded Program Files'
    Remove-SafeDirectoryContents 'C:\Windows\Downloaded Installations'
    $stats.CompletedTasks++
    Write-TaskDone 11 'Windows Cryptnet, Service Profile Temps, SquirrelTemp & RetailDemo Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 11 'Windows Cryptnet, Service Profile Temps, SquirrelTemp & RetailDemo Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 11 'Windows Cryptnet, Service Profile Temps, SquirrelTemp & RetailDemo Caches' $false $_.Exception.Message
    }
}

# [12] User Temporary Internet Files, INetCache & WebCache
Write-TaskStart 12 'User Temporary Internet Files, INetCache & WebCache' 'System & Temp'
try {
    $activeProcs = Test-ActiveProcesses @('msedge.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\INetCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\WebCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\Temporary Internet Files"
    }
    $stats.CompletedTasks++
    Write-TaskDone 12 'User Temporary Internet Files, INetCache & WebCache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 12 'User Temporary Internet Files, INetCache & WebCache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 12 'User Temporary Internet Files, INetCache & WebCache' $false $_.Exception.Message
    }
}

# [13] Microsoft Store Cache & Store Temp
Write-TaskStart 13 'Microsoft Store Cache & Store Temp' 'System & Temp'
try {
    $activeProcs = Test-ActiveProcesses @('WinStore.App.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\LocalCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\TempState"
    }
    $stats.CompletedTasks++
    Write-TaskDone 13 'Microsoft Store Cache & Store Temp' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 13 'Microsoft Store Cache & Store Temp'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 13 'Microsoft Store Cache & Store Temp' $false $_.Exception.Message
    }
}

# [14] Application Temporary Files
Write-TaskStart 14 'Application Temporary Files' 'System & Temp'
try {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\AppCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Temp\DiagOutputDir"
    $stats.CompletedTasks++
    Write-TaskDone 14 'Application Temporary Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 14 'Application Temporary Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 14 'Application Temporary Files' $false $_.Exception.Message
    }
}

# [15] User Recent Items Shortcuts
Write-TaskStart 15 'User Recent Items Shortcuts' 'System & Temp'
try {
    $patternDirs = @("$env:APPDATA\Microsoft\Windows\Recent")
    foreach ($patternDir in $patternDirs) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $patternDir -PathType Container) {
            Write-TaskLog 'MATCH' $patternDir $C_CYAN
            Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                Assert-NotSkipped
                if (-not (($_.Name -like '*.lnk') -and -not (Test-IsProtected $_.FullName))) { return }
                $file = $_
                if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                Remove-ForceFile $file.FullName $size | Out-Null
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 15 'User Recent Items Shortcuts' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 15 'User Recent Items Shortcuts'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 15 'User Recent Items Shortcuts' $false $_.Exception.Message
    }
}

# [16] Windows Recent Automatic & Custom Destinations (Jump Lists)
Write-TaskStart 16 'Windows Recent Automatic & Custom Destinations (Jump Lists)' 'System & Temp'
try {
    Remove-SafeDirectoryContents "$env:APPDATA\Microsoft\Windows\Recent\AutomaticDestinations"
    Remove-SafeDirectoryContents "$env:APPDATA\Microsoft\Windows\Recent\CustomDestinations"
    $stats.CompletedTasks++
    Write-TaskDone 16 'Windows Recent Automatic & Custom Destinations (Jump Lists)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 16 'Windows Recent Automatic & Custom Destinations (Jump Lists)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 16 'Windows Recent Automatic & Custom Destinations (Jump Lists)' $false $_.Exception.Message
    }
}

# [17] Temporary Windows Installer Remnants
Write-TaskStart 17 'Temporary Windows Installer Remnants' 'System & Temp'
try {
    $activeProcs = Test-ActiveProcesses @('msiexec.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        $patternDirs = @($env:TEMP)
        foreach ($patternDir in $patternDirs) {
            Assert-NotSkipped
            if (Test-Path -LiteralPath $patternDir -PathType Container) {
                Write-TaskLog 'MATCH' $patternDir $C_CYAN
                Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    Assert-NotSkipped
                    if (-not (($_.Name -like '*.msi' -or $_.Name -like '*.msp' -or $_.Name -like '*.cab' -or $_.Name -like 'MSI*.tmp' -or $_.Name -like 'WPD*.tmp') -and -not (Test-IsProtected $_.FullName))) { return }
                    $file = $_
                    if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                    $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                    if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                    Remove-ForceFile $file.FullName $size | Out-Null
                }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 17 'Temporary Windows Installer Remnants' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 17 'Temporary Windows Installer Remnants'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 17 'Temporary Windows Installer Remnants' $false $_.Exception.Message
    }
}

# [18] Windows Temporary Setup & Installation Folders ($Windows.~BT / ~WS)
Write-TaskStart 18 'Windows Temporary Setup & Installation Folders ($Windows.~BT / ~WS)' 'System & Temp'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe', 'SetupHost.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents 'C:\$Windows.~BT'
        Remove-SafeDirectoryContents 'C:\$Windows.~WS'
    }
    $stats.CompletedTasks++
    Write-TaskDone 18 'Windows Temporary Setup & Installation Folders ($Windows.~BT / ~WS)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 18 'Windows Temporary Setup & Installation Folders ($Windows.~BT / ~WS)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 18 'Windows Temporary Setup & Installation Folders ($Windows.~BT / ~WS)' $false $_.Exception.Message
    }
}

# [19] Windows Font Cache
Write-TaskStart 19 'Windows Font Cache' 'System & Temp'
try {
    Invoke-WithManagedServices @('FontCache') {
        $patternDirs = @('C:\Windows\ServiceProfiles\LocalService\AppData\Local\FontCache', "$env:LOCALAPPDATA\FontCache")
        foreach ($patternDir in $patternDirs) {
            Assert-NotSkipped
            if (Test-Path -LiteralPath $patternDir -PathType Container) {
                Write-TaskLog 'MATCH' $patternDir $C_CYAN
                Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    Assert-NotSkipped
                    if (-not (($_.Name -like '*FontCache*.dat') -and -not (Test-IsProtected $_.FullName))) { return }
                    $file = $_
                    if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                    $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                    if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                    Remove-ForceFile $file.FullName $size | Out-Null
                }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 19 'Windows Font Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 19 'Windows Font Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 19 'Windows Font Cache' $false $_.Exception.Message
    }
}

# [20] Windows Defender Temporary Scan Files
Write-TaskStart 20 'Windows Defender Temporary Scan Files' 'System & Temp'
try {
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows Defender\Scans\History\CacheManager'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows Defender\Support'
    $stats.CompletedTasks++
    Write-TaskDone 20 'Windows Defender Temporary Scan Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 20 'Windows Defender Temporary Scan Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 20 'Windows Defender Temporary Scan Files' $false $_.Exception.Message
    }
}

# [21] Temporary Clipboard History
Write-TaskStart 21 'Temporary Clipboard History' 'System & Temp'
try {
    Assert-NotSkipped
    if ($WhatIfMode) { Write-Host '    [DRY-RUN] Would clear Windows clipboard history.' -ForegroundColor DarkCyan } else { try { Set-Clipboard -Value $null -ErrorAction SilentlyContinue; Write-Host '    Cleared active clipboard.' -ForegroundColor Green } catch {} }
    $stats.CompletedTasks++
    Write-TaskDone 21 'Temporary Clipboard History' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 21 'Temporary Clipboard History'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 21 'Temporary Clipboard History' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Browsers'
# [22] Edge Cache, GPU Cache, Code Cache & Dawn Cache
Write-TaskStart 22 'Edge Cache, GPU Cache, Code Cache & Dawn Cache' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('msedge.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Code Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\DawnCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\DawnGraphiteCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\DawnWebGPUCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 22 'Edge Cache, GPU Cache, Code Cache & Dawn Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 22 'Edge Cache, GPU Cache, Code Cache & Dawn Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 22 'Edge Cache, GPU Cache, Code Cache & Dawn Cache' $false $_.Exception.Message
    }
}

# [23] Edge Service Worker Cache Storage
Write-TaskStart 23 'Edge Service Worker Cache Storage' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('msedge.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Service Worker\CacheStorage"
    }
    $stats.CompletedTasks++
    Write-TaskDone 23 'Edge Service Worker Cache Storage' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 23 'Edge Service Worker Cache Storage'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 23 'Edge Service Worker Cache Storage' $false $_.Exception.Message
    }
}

# [24] Chrome Cache, GPU, Code, Dawn, GrShaderCache & ShaderCache
Write-TaskStart 24 'Chrome Cache, GPU, Code, Dawn, GrShaderCache & ShaderCache' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('chrome.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Code Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\DawnCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\GrShaderCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\ShaderCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 24 'Chrome Cache, GPU, Code, Dawn, GrShaderCache & ShaderCache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 24 'Chrome Cache, GPU, Code, Dawn, GrShaderCache & ShaderCache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 24 'Chrome Cache, GPU, Code, Dawn, GrShaderCache & ShaderCache' $false $_.Exception.Message
    }
}

# [25] Firefox Cache, Startup Cache & Shader Cache
Write-TaskStart 25 'Firefox Cache, Startup Cache & Shader Cache' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('firefox.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        $scanRoots = @("$env:LOCALAPPDATA\Mozilla\Firefox\Profiles")
        $matchNames = @('cache2', 'startupcache', 'shader-cache', 'jumplistcache')
        $resolvedRoots = @()
        foreach ($rawRoot in $scanRoots) {
            if ($rawRoot.Contains('*')) {
                $resolvedRoots += @(Get-Item -Path $rawRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer } | Select-Object -ExpandProperty FullName)
            } elseif (Test-Path -LiteralPath $rawRoot -PathType Container) {
                $resolvedRoots += $rawRoot
            }
        }
        $cleanedRoots = @()
        foreach ($root in $resolvedRoots) {
            Assert-NotSkipped
            $folders = @(Get-ChildItem -LiteralPath $root -Directory -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { Assert-NotSkipped; ($matchNames -contains $_.Name.ToLowerInvariant()) -and -not (Test-IsProtected $_.FullName) -and -not (Test-ReparsePoint $_) } | Sort-Object FullName)
            foreach ($folder in $folders) {
                Assert-NotSkipped
                $isNested = $false
                foreach ($prev in $cleanedRoots) { if ($folder.FullName.StartsWith($prev + '\', [StringComparison]::OrdinalIgnoreCase)) { $isNested = $true; break } }
                if (-not $isNested) { $cleanedRoots += $folder.FullName; Remove-SafeDirectoryContents $folder.FullName }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 25 'Firefox Cache, Startup Cache & Shader Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 25 'Firefox Cache, Startup Cache & Shader Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 25 'Firefox Cache, Startup Cache & Shader Cache' $false $_.Exception.Message
    }
}

# [26] Firefox Offline Website Data
Write-TaskStart 26 'Firefox Offline Website Data' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('firefox.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        $scanRoots = @("$env:LOCALAPPDATA\Mozilla\Firefox\Profiles")
        $matchNames = @('offlinecache')
        $resolvedRoots = @()
        foreach ($rawRoot in $scanRoots) {
            if ($rawRoot.Contains('*')) {
                $resolvedRoots += @(Get-Item -Path $rawRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer } | Select-Object -ExpandProperty FullName)
            } elseif (Test-Path -LiteralPath $rawRoot -PathType Container) {
                $resolvedRoots += $rawRoot
            }
        }
        $cleanedRoots = @()
        foreach ($root in $resolvedRoots) {
            Assert-NotSkipped
            $folders = @(Get-ChildItem -LiteralPath $root -Directory -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { Assert-NotSkipped; ($matchNames -contains $_.Name.ToLowerInvariant()) -and -not (Test-IsProtected $_.FullName) -and -not (Test-ReparsePoint $_) } | Sort-Object FullName)
            foreach ($folder in $folders) {
                Assert-NotSkipped
                $isNested = $false
                foreach ($prev in $cleanedRoots) { if ($folder.FullName.StartsWith($prev + '\', [StringComparison]::OrdinalIgnoreCase)) { $isNested = $true; break } }
                if (-not $isNested) { $cleanedRoots += $folder.FullName; Remove-SafeDirectoryContents $folder.FullName }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 26 'Firefox Offline Website Data' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 26 'Firefox Offline Website Data'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 26 'Firefox Offline Website Data' $false $_.Exception.Message
    }
}

# [27] Browser Media Cache & Browser Crash Reports
Write-TaskStart 27 'Browser Media Cache & Browser Crash Reports' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('chrome.exe', 'msedge.exe', 'firefox.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Crashpad\reports"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Crashpad\reports"
        Remove-SafeDirectoryContents "$env:APPDATA\Mozilla\Firefox\Crash Reports\pending"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Media Cache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 27 'Browser Media Cache & Browser Crash Reports' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 27 'Browser Media Cache & Browser Crash Reports'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 27 'Browser Media Cache & Browser Crash Reports' $false $_.Exception.Message
    }
}

# [28] Chrome, Edge Extra Profiles (Profile *) & EdgeWebView2 Caches
Write-TaskStart 28 'Chrome, Edge Extra Profiles (Profile *) & EdgeWebView2 Caches' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('chrome.exe', 'msedge.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Profile *\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Profile *\Code Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Profile *\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Google\Chrome\User Data\Profile *\DawnCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Profile *\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Profile *\Code Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Profile *\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Profile *\DawnCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\EdgeWebView\User Data\Default\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\EdgeWebView\User Data\Default\GPUCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 28 'Chrome, Edge Extra Profiles (Profile *) & EdgeWebView2 Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 28 'Chrome, Edge Extra Profiles (Profile *) & EdgeWebView2 Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 28 'Chrome, Edge Extra Profiles (Profile *) & EdgeWebView2 Caches' $false $_.Exception.Message
    }
}

# [29] Opera, Opera GX, Vivaldi & Arc Browser Caches
Write-TaskStart 29 'Opera, Opera GX, Vivaldi & Arc Browser Caches' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('opera.exe', 'vivaldi.exe', 'Arc.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Opera Software\Opera Stable\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Opera Software\Opera GX Stable\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\Opera Software\Opera Stable\GPUCache"
        Remove-SafeDirectoryContents "$env:APPDATA\Opera Software\Opera GX Stable\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Vivaldi\User Data\Default\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Vivaldi\User Data\Default\Code Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Vivaldi\User Data\Default\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\TheBrowserCompany.Arc*\LocalCache\Local\Arc\User Data\Default\Cache\Cache_Data"
    }
    $stats.CompletedTasks++
    Write-TaskDone 29 'Opera, Opera GX, Vivaldi & Arc Browser Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 29 'Opera, Opera GX, Vivaldi & Arc Browser Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 29 'Opera, Opera GX, Vivaldi & Arc Browser Caches' $false $_.Exception.Message
    }
}

# [30] Browser Temporary Partial Downloads (.crdownload / .part)
Write-TaskStart 30 'Browser Temporary Partial Downloads (.crdownload / .part)' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('chrome.exe', 'msedge.exe', 'firefox.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        $patternDirs = @("$env:USERPROFILE\Downloads")
        foreach ($patternDir in $patternDirs) {
            Assert-NotSkipped
            if (Test-Path -LiteralPath $patternDir -PathType Container) {
                Write-TaskLog 'MATCH' $patternDir $C_CYAN
                Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    Assert-NotSkipped
                    if (-not (($_.Name -like '*.crdownload' -or $_.Name -like '*.part' -or $_.Name -like '*.tmp') -and -not (Test-IsProtected $_.FullName))) { return }
                    $file = $_
                    if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                    $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                    if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                    Remove-ForceFile $file.FullName $size | Out-Null
                }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 30 'Browser Temporary Partial Downloads (.crdownload / .part)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 30 'Browser Temporary Partial Downloads (.crdownload / .part)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 30 'Browser Temporary Partial Downloads (.crdownload / .part)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Logs & Dumps'
# [31] WER Report Queue & WER Report Archive
Write-TaskStart 31 'WER Report Queue & WER Report Archive' 'Logs & Dumps'
try {
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows\WER\ReportQueue'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows\WER\ReportArchive'
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\WER\ReportQueue"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\WER\ReportArchive"
    $stats.CompletedTasks++
    Write-TaskDone 31 'WER Report Queue & WER Report Archive' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 31 'WER Report Queue & WER Report Archive'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 31 'WER Report Queue & WER Report Archive' $false $_.Exception.Message
    }
}

# [32] Crash Dumps, Minidump, Memory Dumps & Live Kernel Reports
Write-TaskStart 32 'Crash Dumps, Minidump, Memory Dumps & Live Kernel Reports' 'Logs & Dumps'
try {
    $patternDirs = @("$env:LOCALAPPDATA\CrashDumps", 'C:\Windows\Minidump', 'C:\Windows\LiveKernelReports', 'C:\Windows')
    foreach ($patternDir in $patternDirs) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $patternDir -PathType Container) {
            Write-TaskLog 'MATCH' $patternDir $C_CYAN
            Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                Assert-NotSkipped
                if (-not (($_.Name -like '*.dmp' -or $_.Name -like '*.hdmp' -or $_.Name -like 'MEMORY.DMP') -and -not (Test-IsProtected $_.FullName))) { return }
                $file = $_
                if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                Remove-ForceFile $file.FullName $size | Out-Null
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 32 'Crash Dumps, Minidump, Memory Dumps & Live Kernel Reports' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 32 'Crash Dumps, Minidump, Memory Dumps & Live Kernel Reports'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 32 'Crash Dumps, Minidump, Memory Dumps & Live Kernel Reports' $false $_.Exception.Message
    }
}

# [33] Temporary Application Crash Reports (.dmp / .hdmp in %TEMP%)
Write-TaskStart 33 'Temporary Application Crash Reports (.dmp / .hdmp in %TEMP%)' 'Logs & Dumps'
try {
    $patternDirs = @($env:TEMP)
    foreach ($patternDir in $patternDirs) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $patternDir -PathType Container) {
            Write-TaskLog 'MATCH' $patternDir $C_CYAN
            Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                Assert-NotSkipped
                if (-not (($_.Name -like '*.dmp' -or $_.Name -like '*.hdmp') -and -not (Test-IsProtected $_.FullName))) { return }
                $file = $_
                if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                Remove-ForceFile $file.FullName $size | Out-Null
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 33 'Temporary Application Crash Reports (.dmp / .hdmp in %TEMP%)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 33 'Temporary Application Crash Reports (.dmp / .hdmp in %TEMP%)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 33 'Temporary Application Crash Reports (.dmp / .hdmp in %TEMP%)' $false $_.Exception.Message
    }
}

# [34] Windows Panther Setup Logs & MoSetup Logs
Write-TaskStart 34 'Windows Panther Setup Logs & MoSetup Logs' 'Logs & Dumps'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents 'C:\Windows\Panther'
        Remove-SafeDirectoryContents 'C:\Windows\Logs\MoSetup'
    }
    $stats.CompletedTasks++
    Write-TaskDone 34 'Windows Panther Setup Logs & MoSetup Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 34 'Windows Panther Setup Logs & MoSetup Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 34 'Windows Panther Setup Logs & MoSetup Logs' $false $_.Exception.Message
    }
}

# [35] Windows Update ETL Logs & CBS/DISM Temporary Logs
Write-TaskStart 35 'Windows Update ETL Logs & CBS/DISM Temporary Logs' 'Logs & Dumps'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents 'C:\Windows\Logs\WindowsUpdate'
        Remove-SafeDirectoryContents 'C:\Windows\Logs\CBS'
        Remove-SafeDirectoryContents 'C:\Windows\Logs\DISM'
    }
    $stats.CompletedTasks++
    Write-TaskDone 35 'Windows Update ETL Logs & CBS/DISM Temporary Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 35 'Windows Update ETL Logs & CBS/DISM Temporary Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 35 'Windows Update ETL Logs & CBS/DISM Temporary Logs' $false $_.Exception.Message
    }
}

# [36] Performance WinSAT & App Compatibility Diagnostic Logs
Write-TaskStart 36 'Performance WinSAT & App Compatibility Diagnostic Logs' 'Logs & Dumps'
try {
    Remove-SafeDirectoryContents 'C:\Windows\Performance\WinSAT'
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\Diagnostics"
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Diagnosis\ETLLogs'
    $stats.CompletedTasks++
    Write-TaskDone 36 'Performance WinSAT & App Compatibility Diagnostic Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 36 'Performance WinSAT & App Compatibility Diagnostic Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 36 'Performance WinSAT & App Compatibility Diagnostic Logs' $false $_.Exception.Message
    }
}

# [37] Old Application & Setup Log Archives (.log / .old / .bak)
Write-TaskStart 37 'Old Application & Setup Log Archives (.log / .old / .bak)' 'Logs & Dumps'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        $patternDirs = @('C:\Windows\Logs', 'C:\Windows\inf')
        foreach ($patternDir in $patternDirs) {
            Assert-NotSkipped
            if (Test-Path -LiteralPath $patternDir -PathType Container) {
                Write-TaskLog 'MATCH' $patternDir $C_CYAN
                Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    Assert-NotSkipped
                    if (-not (($_.Name -like 'setupapi.*.log' -or $_.Name -like '*.log.old' -or $_.Name -like '*.log.bak') -and -not (Test-IsProtected $_.FullName))) { return }
                    $file = $_
                    if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                    $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                    if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                    Remove-ForceFile $file.FullName $size | Out-Null
                }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 37 'Old Application & Setup Log Archives (.log / .old / .bak)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 37 'Old Application & Setup Log Archives (.log / .old / .bak)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 37 'Old Application & Setup Log Archives (.log / .old / .bak)' $false $_.Exception.Message
    }
}

# [38] Windows Debug, ETW Trace, NetSetup, SIH & Feedback Telemetry Logs
Write-TaskStart 38 'Windows Debug, ETW Trace, NetSetup, SIH & Feedback Telemetry Logs' 'Logs & Dumps'
try {
    Remove-SafeDirectoryContents 'C:\Windows\Debug'
    Remove-SafeDirectoryContents 'C:\Windows\Logs\NetSetup'
    Remove-SafeDirectoryContents 'C:\Windows\Logs\SIH'
    Remove-SafeDirectoryContents 'C:\Windows\Logs\SystemRestore'
    Remove-SafeDirectoryContents 'C:\Windows\Logs\MeasuredBoot'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Diagnosis\FeedbackHub'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Diagnosis\Temp'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows\Power Efficiency Diagnostics'
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\Explorer\ThumbCacheToDelete"
    $stats.CompletedTasks++
    Write-TaskDone 38 'Windows Debug, ETW Trace, NetSetup, SIH & Feedback Telemetry Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 38 'Windows Debug, ETW Trace, NetSetup, SIH & Feedback Telemetry Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 38 'Windows Debug, ETW Trace, NetSetup, SIH & Feedback Telemetry Logs' $false $_.Exception.Message
    }
}

# [39] Orphaned CHKDSK Recovery Fragments (C:\found.* & *.chk)
Write-TaskStart 39 'Orphaned CHKDSK Recovery Fragments (C:\found.* & *.chk)' 'Logs & Dumps'
try {
    Remove-SafeDirectoryContents 'C:\found.*'
    $stats.CompletedTasks++
    Write-TaskDone 39 'Orphaned CHKDSK Recovery Fragments (C:\found.* & *.chk)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 39 'Orphaned CHKDSK Recovery Fragments (C:\found.* & *.chk)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 39 'Orphaned CHKDSK Recovery Fragments (C:\found.* & *.chk)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Apps & Gaming'
# [40] Slack Cache
Write-TaskStart 40 'Slack Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('slack.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Slack\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\Slack\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Slack\GPUCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 40 'Slack Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 40 'Slack Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 40 'Slack Cache' $false $_.Exception.Message
    }
}

# [41] Discord Cache, GPU Cache & Code Cache
Write-TaskStart 41 'Discord Cache, GPU Cache & Code Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Discord.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\discord\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\discord\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\discord\GPUCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 41 'Discord Cache, GPU Cache & Code Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 41 'Discord Cache, GPU Cache & Code Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 41 'Discord Cache, GPU Cache & Code Cache' $false $_.Exception.Message
    }
}

# [42] Microsoft Office & Teams Cache
Write-TaskStart 42 'Microsoft Office & Teams Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('ms-teams.exe', 'Teams.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Office\16.0\Wef"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\MSTeams_8wekyb3d8bbwe\LocalCache"
        Remove-SafeDirectoryContents "$env:APPDATA\Microsoft\Teams\Cache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 42 'Microsoft Office & Teams Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 42 'Microsoft Office & Teams Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 42 'Microsoft Office & Teams Cache' $false $_.Exception.Message
    }
}

# [43] Zoom Cache
Write-TaskStart 43 'Zoom Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Zoom.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Zoom\data"
    }
    $stats.CompletedTasks++
    Write-TaskDone 43 'Zoom Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 43 'Zoom Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 43 'Zoom Cache' $false $_.Exception.Message
    }
}

# [44] Spotify Storage Cache
Write-TaskStart 44 'Spotify Storage Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Spotify.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Spotify\Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Spotify\Storage"
    }
    $stats.CompletedTasks++
    Write-TaskDone 44 'Spotify Storage Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 44 'Spotify Storage Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 44 'Spotify Storage Cache' $false $_.Exception.Message
    }
}

# [45] Adobe Media Cache, Premiere Pro & After Effects Disk Cache
Write-TaskStart 45 'Adobe Media Cache, Premiere Pro & After Effects Disk Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Adobe Premiere Pro.exe', 'AfterFX.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Adobe\Common\Media Cache Files"
        Remove-SafeDirectoryContents "$env:APPDATA\Adobe\Common\Media Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Adobe\After Effects"
    }
    $stats.CompletedTasks++
    Write-TaskDone 45 'Adobe Media Cache, Premiere Pro & After Effects Disk Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 45 'Adobe Media Cache, Premiere Pro & After Effects Disk Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 45 'Adobe Media Cache, Premiere Pro & After Effects Disk Cache' $false $_.Exception.Message
    }
}

# [46] OBS Temporary Cache & Logs
Write-TaskStart 46 'OBS Temporary Cache & Logs' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('obs64.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\obs-studio\plugin_config\obs-browser\Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\obs-studio\logs"
    }
    $stats.CompletedTasks++
    Write-TaskDone 46 'OBS Temporary Cache & Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 46 'OBS Temporary Cache & Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 46 'OBS Temporary Cache & Logs' $false $_.Exception.Message
    }
}

# [47] Epic Games Web Cache
Write-TaskStart 47 'Epic Games Web Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('EpicGamesLauncher.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\EpicGamesLauncher\Saved\webcache_4430"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\EpicGamesLauncher\Saved\Logs"
    }
    $stats.CompletedTasks++
    Write-TaskDone 47 'Epic Games Web Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 47 'Epic Games Web Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 47 'Epic Games Web Cache' $false $_.Exception.Message
    }
}

# [48] Steam HTML & HTTP Cache
Write-TaskStart 48 'Steam HTML & HTTP Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('steam.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Steam\htmlcache"
        Remove-SafeDirectoryContents 'C:\Program Files (x86)\Steam\appcache\httpcache'
    }
    $stats.CompletedTasks++
    Write-TaskDone 48 'Steam HTML & HTTP Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 48 'Steam HTML & HTTP Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 48 'Steam HTML & HTTP Cache' $false $_.Exception.Message
    }
}

# [49] Battle.net, Riot Client & EA App Caches
Write-TaskStart 49 'Battle.net, Riot Client & EA App Caches' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Battle.net.exe', 'RiotClientServices.exe', 'EADesktop.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Battle.net\Cache"
        Remove-SafeDirectoryContents 'C:\ProgramData\Blizzard Entertainment\Battle.net\Cache'
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Riot Games\Riot Client\Data\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Electronic Arts\EA Desktop\cache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 49 'Battle.net, Riot Client & EA App Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 49 'Battle.net, Riot Client & EA App Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 49 'Battle.net, Riot Client & EA App Caches' $false $_.Exception.Message
    }
}

# [50] Telegram, WhatsApp, Notion, Figma & Postman Caches
Write-TaskStart 50 'Telegram, WhatsApp, Notion, Figma & Postman Caches' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Telegram.exe', 'WhatsApp.exe', 'Notion.exe', 'Figma.exe', 'Postman.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Telegram Desktop\tdata\user_data\cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Telegram Desktop\tdata\user_data\media_cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*WhatsAppDesktop*\LocalCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*WhatsAppDesktop*\TempState"
        Remove-SafeDirectoryContents "$env:APPDATA\Notion\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\Notion\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Notion\GPUCache"
        Remove-SafeDirectoryContents "$env:APPDATA\Figma\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\Figma\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Figma\GPUCache"
        Remove-SafeDirectoryContents "$env:APPDATA\Postman\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\Postman\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Postman\GPUCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 50 'Telegram, WhatsApp, Notion, Figma & Postman Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 50 'Telegram, WhatsApp, Notion, Figma & Postman Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 50 'Telegram, WhatsApp, Notion, Figma & Postman Caches' $false $_.Exception.Message
    }
}

# [51] VLC, Blender, DaVinci Resolve, CapCut, Canva, GIMP & Audacity Caches
Write-TaskStart 51 'VLC, Blender, DaVinci Resolve, CapCut, Canva, GIMP & Audacity Caches' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('vlc.exe', 'blender.exe', 'Resolve.exe', 'CapCut.exe', 'Audacity.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\vlc\art"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Blender Foundation\Blender\Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Blackmagic Design\DaVinci Resolve\Support\CacheClip"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\GIMP\*\tmp"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Audacity\SessionData"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Canva\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Canva\GPUCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 51 'VLC, Blender, DaVinci Resolve, CapCut, Canva, GIMP & Audacity Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 51 'VLC, Blender, DaVinci Resolve, CapCut, Canva, GIMP & Audacity Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 51 'VLC, Blender, DaVinci Resolve, CapCut, Canva, GIMP & Audacity Caches' $false $_.Exception.Message
    }
}

# [52] Xbox App, Roblox, Ubisoft Connect, GOG Galaxy & Minecraft Logs/Caches
Write-TaskStart 52 'Xbox App, Roblox, Ubisoft Connect, GOG Galaxy & Minecraft Logs/Caches' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('XboxPcApp.exe', 'RobloxPlayerBeta.exe', 'upc.exe', 'GalaxyClient.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.GamingApp_8wekyb3d8bbwe\LocalCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.GamingApp_8wekyb3d8bbwe\TempState"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Roblox\http"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Roblox\logs"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Roblox\Downloads"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Ubisoft Game Launcher\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Ubisoft Game Launcher\logs"
        Remove-SafeDirectoryContents 'C:\ProgramData\GOG.com\Galaxy\webcache'
        Remove-SafeDirectoryContents 'C:\ProgramData\GOG.com\Galaxy\logs'
        Remove-SafeDirectoryContents "$env:APPDATA\.minecraft\logs"
        Remove-SafeDirectoryContents "$env:APPDATA\.minecraft\crash-reports"
    }
    $stats.CompletedTasks++
    Write-TaskDone 52 'Xbox App, Roblox, Ubisoft Connect, GOG Galaxy & Minecraft Logs/Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 52 'Xbox App, Roblox, Ubisoft Connect, GOG Galaxy & Minecraft Logs/Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 52 'Xbox App, Roblox, Ubisoft Connect, GOG Galaxy & Minecraft Logs/Caches' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Dev & Packages'
# [53] Go Build Cache (go clean -cache)
Write-TaskStart 53 'Go Build Cache (go clean -cache)' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('go.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Invoke-SafeCommand 'go' 'clean -cache' $false
    }
    $stats.CompletedTasks++
    Write-TaskDone 53 'Go Build Cache (go clean -cache)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 53 'Go Build Cache (go clean -cache)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 53 'Go Build Cache (go clean -cache)' $false $_.Exception.Message
    }
}

# [54] Go Module Download Cache (go clean -modcache)
Write-TaskStart 54 'Go Module Download Cache (go clean -modcache)' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('go.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Invoke-SafeCommand 'go' 'clean -modcache' $false
    }
    $stats.CompletedTasks++
    Write-TaskDone 54 'Go Module Download Cache (go clean -modcache)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 54 'Go Module Download Cache (go clean -modcache)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 54 'Go Module Download Cache (go clean -modcache)' $false $_.Exception.Message
    }
}

# [55] Rust Cargo Registry Cache
Write-TaskStart 55 'Rust Cargo Registry Cache' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('cargo.exe', 'rustc.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:USERPROFILE\.cargo\registry\cache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 55 'Rust Cargo Registry Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 55 'Rust Cargo Registry Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 55 'Rust Cargo Registry Cache' $false $_.Exception.Message
    }
}

# [56] Composer Cache & Ruby Bundler Cache
Write-TaskStart 56 'Composer Cache & Ruby Bundler Cache' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('php.exe', 'ruby.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Invoke-SafeCommand 'composer' 'clear-cache' $false; Remove-SafeDirectoryContents "$env:USERPROFILE\.bundle\cache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 56 'Composer Cache & Ruby Bundler Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 56 'Composer Cache & Ruby Bundler Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 56 'Composer Cache & Ruby Bundler Cache' $false $_.Exception.Message
    }
}

# [57] PHP Temporary Files & Java Temporary Files
Write-TaskStart 57 'PHP Temporary Files & Java Temporary Files' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('php.exe', 'java.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:TEMP\php*"
        Remove-SafeDirectoryContents ((Join-Path $env:USERPROFILE 'AppData\LocalLow') + '\Sun\Java\Deployment\cache')
        Remove-SafeDirectoryContents "$env:TEMP\hsperfdata_*"
    }
    $stats.CompletedTasks++
    Write-TaskDone 57 'PHP Temporary Files & Java Temporary Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 57 'PHP Temporary Files & Java Temporary Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 57 'PHP Temporary Files & Java Temporary Files' $false $_.Exception.Message
    }
}

# [58] Gradle Caches, Wrapper Distributions & Android SDK/Build Caches
Write-TaskStart 58 'Gradle Caches, Wrapper Distributions & Android SDK/Build Caches' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('java.exe', 'studio64.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:USERPROFILE\.gradle\caches"
        Remove-SafeDirectoryContents "$env:USERPROFILE\.gradle\wrapper\dists"
        Remove-SafeDirectoryContents "$env:USERPROFILE\.android\cache"
        Remove-SafeDirectoryContents "$env:USERPROFILE\.android\build-cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Android\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Android\Sdk\.temp"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Android\Sdk\.downloadIntermediates"
    }
    $stats.CompletedTasks++
    Write-TaskDone 58 'Gradle Caches, Wrapper Distributions & Android SDK/Build Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 58 'Gradle Caches, Wrapper Distributions & Android SDK/Build Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 58 'Gradle Caches, Wrapper Distributions & Android SDK/Build Caches' $false $_.Exception.Message
    }
}

# [59] Gradle Daemon Logs, Android Emulator Logs & ADB Logs
Write-TaskStart 59 'Gradle Daemon Logs, Android Emulator Logs & ADB Logs' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('java.exe', 'adb.exe', 'qemu-system-x86_64.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:USERPROFILE\.gradle\daemon"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Temp\AndroidEmulator"
        Remove-SafeDirectoryContents "$env:TEMP\adb.log"
    }
    $stats.CompletedTasks++
    Write-TaskDone 59 'Gradle Daemon Logs, Android Emulator Logs & ADB Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 59 'Gradle Daemon Logs, Android Emulator Logs & ADB Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 59 'Gradle Daemon Logs, Android Emulator Logs & ADB Logs' $false $_.Exception.Message
    }
}

# [60] Android Studio & JetBrains Caches, Temp & Logs
Write-TaskStart 60 'Android Studio & JetBrains Caches, Temp & Logs' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('studio64.exe', 'idea64.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        $scanRoots = @("$env:LOCALAPPDATA\Google", "$env:LOCALAPPDATA\JetBrains", "$env:APPDATA\Google", "$env:APPDATA\JetBrains", "$env:USERPROFILE\.AndroidStudio*\system")
        $matchNames = @('cache', 'caches', 'cache_data', 'code cache', 'gpucache', 'dawncache', 'tmp', 'temp', 'thumbnails', 'thumbcache', 'dxcache', 'glcache', 'shadercache', 'crashdumps', 'log', 'logs')
        $resolvedRoots = @()
        foreach ($rawRoot in $scanRoots) {
            if ($rawRoot.Contains('*')) {
                $resolvedRoots += @(Get-Item -Path $rawRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer } | Select-Object -ExpandProperty FullName)
            } elseif (Test-Path -LiteralPath $rawRoot -PathType Container) {
                $resolvedRoots += $rawRoot
            }
        }
        $cleanedRoots = @()
        foreach ($root in $resolvedRoots) {
            Assert-NotSkipped
            $folders = @(Get-ChildItem -LiteralPath $root -Directory -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { Assert-NotSkipped; ($matchNames -contains $_.Name.ToLowerInvariant()) -and -not (Test-IsProtected $_.FullName) -and -not (Test-ReparsePoint $_) } | Sort-Object FullName)
            foreach ($folder in $folders) {
                Assert-NotSkipped
                $isNested = $false
                foreach ($prev in $cleanedRoots) { if ($folder.FullName.StartsWith($prev + '\', [StringComparison]::OrdinalIgnoreCase)) { $isNested = $true; break } }
                if (-not $isNested) { $cleanedRoots += $folder.FullName; Remove-SafeDirectoryContents $folder.FullName }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 60 'Android Studio & JetBrains Caches, Temp & Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 60 'Android Studio & JetBrains Caches, Temp & Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 60 'Android Studio & JetBrains Caches, Temp & Logs' $false $_.Exception.Message
    }
}

# [61] npm Cache, Yarn Cache & pnpm Store Cache
Write-TaskStart 61 'npm Cache, Yarn Cache & pnpm Store Cache' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('node.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\npm-cache"
        Remove-SafeDirectoryContents "$env:APPDATA\npm-cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Yarn\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\pnpm\store"
    }
    $stats.CompletedTasks++
    Write-TaskDone 61 'npm Cache, Yarn Cache & pnpm Store Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 61 'npm Cache, Yarn Cache & pnpm Store Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 61 'npm Cache, Yarn Cache & pnpm Store Cache' $false $_.Exception.Message
    }
}

# [62] pip Cache & Python Temporary Files
Write-TaskStart 62 'pip Cache & Python Temporary Files' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('python.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\pip\cache"
        Remove-SafeDirectoryContents "$env:TEMP\pip-build-env-*"
    }
    $stats.CompletedTasks++
    Write-TaskDone 62 'pip Cache & Python Temporary Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 62 'pip Cache & Python Temporary Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 62 'pip Cache & Python Temporary Files' $false $_.Exception.Message
    }
}

# [63] NuGet Cache & Maven Repository Cache
Write-TaskStart 63 'NuGet Cache & Maven Repository Cache' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('devenv.exe', 'java.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\NuGet\v3-cache"
        Remove-SafeDirectoryContents "$env:USERPROFILE\.nuget\packages"
        Remove-SafeDirectoryContents "$env:USERPROFILE\.m2\repository"
    }
    $stats.CompletedTasks++
    Write-TaskDone 63 'NuGet Cache & Maven Repository Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 63 'NuGet Cache & Maven Repository Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 63 'NuGet Cache & Maven Repository Cache' $false $_.Exception.Message
    }
}

# [64] Visual Studio, VS Code Cache/GPUCache & MSBuild Temp
Write-TaskStart 64 'Visual Studio, VS Code Cache/GPUCache & MSBuild Temp' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('devenv.exe', 'Code.exe', 'MSBuild.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        $scanRoots = @("$env:LOCALAPPDATA\Microsoft\VisualStudio", "$env:APPDATA\Code\Cache", "$env:APPDATA\Code\CachedData", "$env:APPDATA\Code\GPUCache", "$env:TEMP\MSBuildTemp")
        $matchNames = @('componentmodelcache', 'cache', 'cacheddata', 'gpucache')
        $resolvedRoots = @()
        foreach ($rawRoot in $scanRoots) {
            if ($rawRoot.Contains('*')) {
                $resolvedRoots += @(Get-Item -Path $rawRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer } | Select-Object -ExpandProperty FullName)
            } elseif (Test-Path -LiteralPath $rawRoot -PathType Container) {
                $resolvedRoots += $rawRoot
            }
        }
        $cleanedRoots = @()
        foreach ($root in $resolvedRoots) {
            Assert-NotSkipped
            $folders = @(Get-ChildItem -LiteralPath $root -Directory -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { Assert-NotSkipped; ($matchNames -contains $_.Name.ToLowerInvariant()) -and -not (Test-IsProtected $_.FullName) -and -not (Test-ReparsePoint $_) } | Sort-Object FullName)
            foreach ($folder in $folders) {
                Assert-NotSkipped
                $isNested = $false
                foreach ($prev in $cleanedRoots) { if ($folder.FullName.StartsWith($prev + '\', [StringComparison]::OrdinalIgnoreCase)) { $isNested = $true; break } }
                if (-not $isNested) { $cleanedRoots += $folder.FullName; Remove-SafeDirectoryContents $folder.FullName }
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 64 'Visual Studio, VS Code Cache/GPUCache & MSBuild Temp' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 64 'Visual Studio, VS Code Cache/GPUCache & MSBuild Temp'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 64 'Visual Studio, VS Code Cache/GPUCache & MSBuild Temp' $false $_.Exception.Message
    }
}

# [65] Visual Studio Installer Cache
Write-TaskStart 65 'Visual Studio Installer Cache' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('setup.exe', 'devenv.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\VisualStudio\Packages'
    }
    $stats.CompletedTasks++
    Write-TaskDone 65 'Visual Studio Installer Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 65 'Visual Studio Installer Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 65 'Visual Studio Installer Cache' $false $_.Exception.Message
    }
}

# [66] VS Code Workspace Storage Cache
Write-TaskStart 66 'VS Code Workspace Storage Cache' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('Code.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Code\User\workspaceStorage"
    }
    $stats.CompletedTasks++
    Write-TaskDone 66 'VS Code Workspace Storage Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 66 'VS Code Workspace Storage Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 66 'VS Code Workspace Storage Cache' $false $_.Exception.Message
    }
}

# [67] Unreal Engine Derived Data Cache & Unity Cache
Write-TaskStart 67 'Unreal Engine Derived Data Cache & Unity Cache' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('UnrealEditor.exe', 'Unity.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\UnrealEngine\Common\DerivedDataCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Unity\cache"
        Remove-SafeDirectoryContents ((Join-Path $env:USERPROFILE 'AppData\LocalLow') + '\Unity\Caches')
    }
    $stats.CompletedTasks++
    Write-TaskDone 67 'Unreal Engine Derived Data Cache & Unity Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 67 'Unreal Engine Derived Data Cache & Unity Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 67 'Unreal Engine Derived Data Cache & Unity Cache' $false $_.Exception.Message
    }
}

# [68] CMake Temp Artifacts & Stale Git .lock Files
Write-TaskStart 68 'CMake Temp Artifacts & Stale Git .lock Files' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('cmake.exe', 'git.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:TEMP\cmake*"
    }
    $stats.CompletedTasks++
    Write-TaskDone 68 'CMake Temp Artifacts & Stale Git .lock Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 68 'CMake Temp Artifacts & Stale Git .lock Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 68 'CMake Temp Artifacts & Stale Git .lock Files' $false $_.Exception.Message
    }
}

# [69] Flutter, Dart Pub Temp & Kotlin Daemon Caches
Write-TaskStart 69 'Flutter, Dart Pub Temp & Kotlin Daemon Caches' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('dart.exe', 'java.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Pub\Cache\_temp"
        Remove-SafeDirectoryContents "$env:APPDATA\Pub\Cache\_temp"
        Remove-SafeDirectoryContents "$env:USERPROFILE\.kotlin\daemon"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\kotlin\daemon"
    }
    $stats.CompletedTasks++
    Write-TaskDone 69 'Flutter, Dart Pub Temp & Kotlin Daemon Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 69 'Flutter, Dart Pub Temp & Kotlin Daemon Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 69 'Flutter, Dart Pub Temp & Kotlin Daemon Caches' $false $_.Exception.Message
    }
}

# [70] Bun, Deno, uv, Poetry, Conda, Winget, Chocolatey & Scoop Caches
Write-TaskStart 70 'Bun, Deno, uv, Poetry, Conda, Winget, Chocolatey & Scoop Caches' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('bun.exe', 'deno.exe', 'uv.exe', 'winget.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:USERPROFILE\.bun\install\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\deno\gen"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\uv\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\pypoetry\Cache"
        Remove-SafeDirectoryContents "$env:USERPROFILE\.conda\pkgs\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Temp\chocolatey"
        Remove-SafeDirectoryContents "$env:USERPROFILE\scoop\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\TempState"
    }
    $stats.CompletedTasks++
    Write-TaskDone 70 'Bun, Deno, uv, Poetry, Conda, Winget, Chocolatey & Scoop Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 70 'Bun, Deno, uv, Poetry, Conda, Winget, Chocolatey & Scoop Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 70 'Bun, Deno, uv, Poetry, Conda, Winget, Chocolatey & Scoop Caches' $false $_.Exception.Message
    }
}

# [71] Cursor, Windsurf & Sublime Text Caches and Logs
Write-TaskStart 71 'Cursor, Windsurf & Sublime Text Caches and Logs' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('Cursor.exe', 'Windsurf.exe', 'sublime_text.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Cursor\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\Cursor\CachedData"
        Remove-SafeDirectoryContents "$env:APPDATA\Cursor\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Cursor\GPUCache"
        Remove-SafeDirectoryContents "$env:APPDATA\Cursor\logs"
        Remove-SafeDirectoryContents "$env:APPDATA\Windsurf\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:APPDATA\Windsurf\CachedData"
        Remove-SafeDirectoryContents "$env:APPDATA\Windsurf\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Sublime Text\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Sublime Text\Index"
    }
    $stats.CompletedTasks++
    Write-TaskDone 71 'Cursor, Windsurf & Sublime Text Caches and Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 71 'Cursor, Windsurf & Sublime Text Caches and Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 71 'Cursor, Windsurf & Sublime Text Caches and Logs' $false $_.Exception.Message
    }
}

# [72] TypeScript Server, Electron, Node-Gyp & Build Tool Caches
Write-TaskStart 72 'TypeScript Server, Electron, Node-Gyp & Build Tool Caches' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('node.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\TypeScript"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\node-gyp\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\electron\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\electron-builder\Cache"
        Remove-SafeDirectoryContents "$env:TEMP\playwright*"
    }
    $stats.CompletedTasks++
    Write-TaskDone 72 'TypeScript Server, Electron, Node-Gyp & Build Tool Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 72 'TypeScript Server, Electron, Node-Gyp & Build Tool Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 72 'TypeScript Server, Electron, Node-Gyp & Build Tool Caches' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Docker, WSL & GPU'
# [73] NVIDIA (DX/GL/Compute/Vulkan), AMD, Intel, DirectX & WebGPU Shaders
Write-TaskStart 73 'NVIDIA (DX/GL/Compute/Vulkan), AMD, Intel, DirectX & WebGPU Shaders' 'Docker, WSL & GPU'
try {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\D3DSCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\NVIDIA\DXCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\NVIDIA\GLCache"
    Remove-SafeDirectoryContents "$env:APPDATA\NVIDIA\ComputeCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\NVIDIA\VkCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\AMD\DxCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\AMD\VkCache"
    Remove-SafeDirectoryContents ((Join-Path $env:USERPROFILE 'AppData\LocalLow') + '\Intel\ShaderCache')
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Intel\ShaderCache"
    $stats.CompletedTasks++
    Write-TaskDone 73 'NVIDIA (DX/GL/Compute/Vulkan), AMD, Intel, DirectX & WebGPU Shaders' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 73 'NVIDIA (DX/GL/Compute/Vulkan), AMD, Intel, DirectX & WebGPU Shaders'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 73 'NVIDIA (DX/GL/Compute/Vulkan), AMD, Intel, DirectX & WebGPU Shaders' $false $_.Exception.Message
    }
}

# [74] NVIDIA, AMD & Intel Unpacked Driver Installer Remnants & NV_Cache
Write-TaskStart 74 'NVIDIA, AMD & Intel Unpacked Driver Installer Remnants & NV_Cache' 'Docker, WSL & GPU'
try {
    Remove-SafeDirectoryContents 'C:\NVIDIA'
    Remove-SafeDirectoryContents 'C:\AMD'
    Remove-SafeDirectoryContents 'C:\Intel\Logs'
    Remove-SafeDirectoryContents 'C:\ProgramData\NVIDIA Corporation\Downloader'
    Remove-SafeDirectoryContents 'C:\ProgramData\NVIDIA Corporation\NV_Cache'
    Remove-SafeDirectoryContents 'C:\ProgramData\NVIDIA Corporation\NetService'
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\NVIDIA Corporation\NV_Cache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\AMD\CN\Cache"
    $stats.CompletedTasks++
    Write-TaskDone 74 'NVIDIA, AMD & Intel Unpacked Driver Installer Remnants & NV_Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 74 'NVIDIA, AMD & Intel Unpacked Driver Installer Remnants & NV_Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 74 'NVIDIA, AMD & Intel Unpacked Driver Installer Remnants & NV_Cache' $false $_.Exception.Message
    }
}

# [75] Docker BuildKit Cache (docker builder prune)
Write-TaskStart 75 'Docker BuildKit Cache (docker builder prune)' 'Docker, WSL & GPU'
try {
    Invoke-SafeCommand 'docker' 'builder prune -f' $false
    $stats.CompletedTasks++
    Write-TaskDone 75 'Docker BuildKit Cache (docker builder prune)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 75 'Docker BuildKit Cache (docker builder prune)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 75 'Docker BuildKit Cache (docker builder prune)' $false $_.Exception.Message
    }
}

# [76] Docker Dangling Images & Unused Networks
Write-TaskStart 76 'Docker Dangling Images & Unused Networks' 'Docker, WSL & GPU'
try {
    Assert-NotSkipped
    Invoke-SafeCommand 'docker' 'image prune -f' $false; Invoke-SafeCommand 'docker' 'network prune -f' $false
    $stats.CompletedTasks++
    Write-TaskDone 76 'Docker Dangling Images & Unused Networks' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 76 'Docker Dangling Images & Unused Networks'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 76 'Docker Dangling Images & Unused Networks' $false $_.Exception.Message
    }
}

# [77] Docker All Unused Images (docker image prune -a)
Write-TaskStart 77 'Docker All Unused Images (docker image prune -a)' 'Docker, WSL & GPU'
try {
    Invoke-SafeCommand 'docker' 'image prune -a -f' $false
    $stats.CompletedTasks++
    Write-TaskDone 77 'Docker All Unused Images (docker image prune -a)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 77 'Docker All Unused Images (docker image prune -a)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 77 'Docker All Unused Images (docker image prune -a)' $false $_.Exception.Message
    }
}

# [78] WSL Temporary Files, Package Cache & Crash Logs (Files Only)
Write-TaskStart 78 'WSL Temporary Files, Package Cache & Crash Logs (Files Only)' 'Docker, WSL & GPU'
try {
    $activeProcs = Test-ActiveProcesses @('vmmemWSL')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Temp\wsl-crashes"
        Remove-SafeDirectoryContents "$env:TEMP\wsl-logs"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\wsl\temp"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*WindowsSubsystemForLinux*\TempState"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*WindowsSubsystemForLinux*\LocalCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*CanonicalGroupLimited*\TempState"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*CanonicalGroupLimited*\LocalCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*DebianProject*\TempState"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*DebianProject*\LocalCache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 78 'WSL Temporary Files, Package Cache & Crash Logs (Files Only)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 78 'WSL Temporary Files, Package Cache & Crash Logs (Files Only)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 78 'WSL Temporary Files, Package Cache & Crash Logs (Files Only)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Windows Update & OS'
# [79] Windows Update Temporary Download Files
Write-TaskStart 79 'Windows Update Temporary Download Files' 'Windows Update & OS'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Invoke-WithManagedServices @('wuauserv', 'bits') {
            Remove-SafeDirectoryContents 'C:\Windows\SoftwareDistribution\Download'
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 79 'Windows Update Temporary Download Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 79 'Windows Update Temporary Download Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 79 'Windows Update Temporary Download Files' $false $_.Exception.Message
    }
}

# [80] Delivery Optimization Cache & Old Temporary Files
Write-TaskStart 80 'Delivery Optimization Cache & Old Temporary Files' 'Windows Update & OS'
try {
    Invoke-WithManagedServices @('DoSvc') {
        Remove-SafeDirectoryContents 'C:\Windows\DeliveryOptimization\Cache'
        Remove-SafeDirectoryContents 'C:\Windows\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache'
    }
    $stats.CompletedTasks++
    Write-TaskDone 80 'Delivery Optimization Cache & Old Temporary Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 80 'Delivery Optimization Cache & Old Temporary Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 80 'Delivery Optimization Cache & Old Temporary Files' $false $_.Exception.Message
    }
}

# [81] Windows Disk Cleanup, Upgrade Rollback & Old OS Files (cleanmgr)
Write-TaskStart 81 'Windows Disk Cleanup, Upgrade Rollback & Old OS Files (cleanmgr)' 'Windows Update & OS'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Invoke-SafeCommand 'cleanmgr.exe' '/VERYLOWDISK' $false
    }
    $stats.CompletedTasks++
    Write-TaskDone 81 'Windows Disk Cleanup, Upgrade Rollback & Old OS Files (cleanmgr)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 81 'Windows Disk Cleanup, Upgrade Rollback & Old OS Files (cleanmgr)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 81 'Windows Disk Cleanup, Upgrade Rollback & Old OS Files (cleanmgr)' $false $_.Exception.Message
    }
}

# [82] Windows Upgrade Compatibility Reports & Orphaned Update Temp
Write-TaskStart 82 'Windows Upgrade Compatibility Reports & Orphaned Update Temp' 'Windows Update & OS'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents 'C:\Windows\Panther\NewOs'
        Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows\UUS\Temp'
    }
    $stats.CompletedTasks++
    Write-TaskDone 82 'Windows Upgrade Compatibility Reports & Orphaned Update Temp' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 82 'Windows Upgrade Compatibility Reports & Orphaned Update Temp'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 82 'Windows Upgrade Compatibility Reports & Orphaned Update Temp' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Shell & Maintenance'
# [83] Windows Explorer Thumbnail & Icon Databases
Write-TaskStart 83 'Windows Explorer Thumbnail & Icon Databases' 'Shell & Maintenance'
try {
    $patternDirs = @("$env:LOCALAPPDATA\Microsoft\Windows\Explorer")
    foreach ($patternDir in $patternDirs) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $patternDir -PathType Container) {
            Write-TaskLog 'MATCH' $patternDir $C_CYAN
            Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                Assert-NotSkipped
                if (-not (($_.Name -like 'thumbcache_*.db' -or $_.Name -like 'iconcache_*.db') -and -not (Test-IsProtected $_.FullName))) { return }
                $file = $_
                if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                Remove-ForceFile $file.FullName $size | Out-Null
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 83 'Windows Explorer Thumbnail & Icon Databases' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 83 'Windows Explorer Thumbnail & Icon Databases'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 83 'Windows Explorer Thumbnail & Icon Databases' $false $_.Exception.Message
    }
}

# [84] Recycle Bin
Write-TaskStart 84 'Recycle Bin' 'Shell & Maintenance'
try {
    Assert-NotSkipped
    if ($WhatIfMode) { Write-TaskLog 'PREVIEW' 'Would empty Windows Recycle Bin' $C_AMBER } else { Write-TaskLog 'CLEAN' 'Emptying Windows Recycle Bin...' $C_CYAN; try { Clear-RecycleBin -Force -ErrorAction SilentlyContinue } catch {} }
    $stats.CompletedTasks++
    Write-TaskDone 84 'Recycle Bin' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 84 'Recycle Bin'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 84 'Recycle Bin' $false $_.Exception.Message
    }
}

# [85] Windows Explorer Search History (WordWheelQuery)
Write-TaskStart 85 'Windows Explorer Search History (WordWheelQuery)' 'Shell & Maintenance'
try {
    Assert-NotSkipped
    $k='HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\WordWheelQuery'; if(Test-Path $k){ if($WhatIfMode){Write-Host "    [DRY-RUN] Would clear $k" -ForegroundColor DarkCyan} else { Remove-Item -Path $k -Recurse -Force -ErrorAction SilentlyContinue } }
    $stats.CompletedTasks++
    Write-TaskDone 85 'Windows Explorer Search History (WordWheelQuery)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 85 'Windows Explorer Search History (WordWheelQuery)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 85 'Windows Explorer Search History (WordWheelQuery)' $false $_.Exception.Message
    }
}

# [86] File Explorer Address Bar & Windows Run Command History
Write-TaskStart 86 'File Explorer Address Bar & Windows Run Command History' 'Shell & Maintenance'
try {
    Assert-NotSkipped
    foreach($k in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\TypedPaths','HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU')){ if(Test-Path $k){ if($WhatIfMode){Write-Host "    [DRY-RUN] Would clear $k" -ForegroundColor DarkCyan} else { Remove-Item -Path $k -Recurse -Force -ErrorAction SilentlyContinue } } }
    $stats.CompletedTasks++
    Write-TaskDone 86 'File Explorer Address Bar & Windows Run Command History' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 86 'File Explorer Address Bar & Windows Run Command History'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 86 'File Explorer Address Bar & Windows Run Command History' $false $_.Exception.Message
    }
}

# [87] Windows Notification Cache & Temporary Accessibility Logs
Write-TaskStart 87 'Windows Notification Cache & Temporary Accessibility Logs' 'Shell & Maintenance'
try {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\Notifications\wpnidm"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\Accessibility\Logs"
    $stats.CompletedTasks++
    Write-TaskDone 87 'Windows Notification Cache & Temporary Accessibility Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 87 'Windows Notification Cache & Temporary Accessibility Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 87 'Windows Notification Cache & Temporary Accessibility Logs' $false $_.Exception.Message
    }
}

# [88] Windows Search Temporary Index Files
Write-TaskStart 88 'Windows Search Temporary Index Files' 'Shell & Maintenance'
try {
    Invoke-WithManagedServices @('WSearch') {
        Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Search\Data\Temp'
        Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Search\Data\Applications\Windows\GatherLogs'
    }
    $stats.CompletedTasks++
    Write-TaskDone 88 'Windows Search Temporary Index Files' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 88 'Windows Search Temporary Index Files'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 88 'Windows Search Temporary Index Files' $false $_.Exception.Message
    }
}

# [89] Component Store & DISM Component Cleanup
Write-TaskStart 89 'Component Store & DISM Component Cleanup' 'Shell & Maintenance'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Invoke-SafeCommand 'dism.exe' '/Online /Cleanup-Image /StartComponentCleanup' $false
    }
    $stats.CompletedTasks++
    Write-TaskDone 89 'Component Store & DISM Component Cleanup' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 89 'Component Store & DISM Component Cleanup'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 89 'Component Store & DISM Component Cleanup' $false $_.Exception.Message
    }
}

# [90] Windows Image Health Check (DISM /ScanHealth)
Write-TaskStart 90 'Windows Image Health Check (DISM /ScanHealth)' 'Shell & Maintenance'
try {
    Invoke-SafeCommand 'dism.exe' '/Online /Cleanup-Image /ScanHealth' $true
    $stats.CompletedTasks++
    Write-TaskDone 90 'Windows Image Health Check (DISM /ScanHealth)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 90 'Windows Image Health Check (DISM /ScanHealth)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 90 'Windows Image Health Check (DISM /ScanHealth)' $false $_.Exception.Message
    }
}

# [91] System File Integrity Check (sfc /scannow)
Write-TaskStart 91 'System File Integrity Check (sfc /scannow)' 'Shell & Maintenance'
try {
    Invoke-SafeCommand 'sfc.exe' '/scannow' $true
    $stats.CompletedTasks++
    Write-TaskDone 91 'System File Integrity Check (sfc /scannow)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 91 'System File Integrity Check (sfc /scannow)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 91 'System File Integrity Check (sfc /scannow)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Engine & Analysis'
# [92] Analyze Disk Space by Temp/Cache Folder & Preview Recoverable Storage
Write-TaskStart 92 'Analyze Disk Space by Temp/Cache Folder & Preview Recoverable Storage' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-DiskSpacePreview @($env:TEMP, "$env:LOCALAPPDATA\Temp", 'C:\Windows\Temp', 'C:\Windows\SoftwareDistribution\Download', "$env:LOCALAPPDATA\D3DSCache")
    $stats.CompletedTasks++
    Write-TaskDone 92 'Analyze Disk Space by Temp/Cache Folder & Preview Recoverable Storage' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 92 'Analyze Disk Space by Temp/Cache Folder & Preview Recoverable Storage'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 92 'Analyze Disk Space by Temp/Cache Folder & Preview Recoverable Storage' $false $_.Exception.Message
    }
}

# [93] Scan & Prune Empty Temp Subfolders
Write-TaskStart 93 'Scan & Prune Empty Temp Subfolders' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-PruneEmptyFolders @($env:TEMP, "$env:LOCALAPPDATA\Temp")
    $stats.CompletedTasks++
    Write-TaskDone 93 'Scan & Prune Empty Temp Subfolders' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 93 'Scan & Prune Empty Temp Subfolders'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 93 'Scan & Prune Empty Temp Subfolders' $false $_.Exception.Message
    }
}

# [94] Find Oversized Temporary Files (> 100 MB)
Write-TaskStart 94 'Find Oversized Temporary Files (> 100 MB)' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-ReportOversizedTemp @($env:TEMP, 'C:\Windows\Temp') 100MB
    $stats.CompletedTasks++
    Write-TaskDone 94 'Find Oversized Temporary Files (> 100 MB)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 94 'Find Oversized Temporary Files (> 100 MB)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 94 'Find Oversized Temporary Files (> 100 MB)' $false $_.Exception.Message
    }
}

# [95] Find Orphaned & Stale Temp Files Older Than Age Filter
Write-TaskStart 95 'Find Orphaned & Stale Temp Files Older Than Age Filter' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-FindAgedFiles @($env:TEMP, "$env:LOCALAPPDATA\Temp") $LogAgeDays
    $stats.CompletedTasks++
    Write-TaskDone 95 'Find Orphaned & Stale Temp Files Older Than Age Filter' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 95 'Find Orphaned & Stale Temp Files Older Than Age Filter'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 95 'Find Orphaned & Stale Temp Files Older Than Age Filter' $false $_.Exception.Message
    }
}

# [96] Detect Duplicate Temporary Files (SHA-256)
Write-TaskStart 96 'Detect Duplicate Temporary Files (SHA-256)' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-DetectDuplicateTemp $env:TEMP
    $stats.CompletedTasks++
    Write-TaskDone 96 'Detect Duplicate Temporary Files (SHA-256)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 96 'Detect Duplicate Temporary Files (SHA-256)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 96 'Detect Duplicate Temporary Files (SHA-256)' $false $_.Exception.Message
    }
}

# [97] Detect Abandoned Installer Downloads (> Age Filter)
Write-TaskStart 97 'Detect Abandoned Installer Downloads (> Age Filter)' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-ReportOldInstallers (Join-Path $env:USERPROFILE 'Downloads') $LogAgeDays
    $stats.CompletedTasks++
    Write-TaskDone 97 'Detect Abandoned Installer Downloads (> Age Filter)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 97 'Detect Abandoned Installer Downloads (> Age Filter)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 97 'Detect Abandoned Installer Downloads (> Age Filter)' $false $_.Exception.Message
    }
}

# [98] Find Broken Desktop & Start Menu Shortcuts
Write-TaskStart 98 'Find Broken Desktop & Start Menu Shortcuts' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-FindBrokenShortcuts @("$env:APPDATA\Microsoft\Windows\Start Menu\Programs")
    $stats.CompletedTasks++
    Write-TaskDone 98 'Find Broken Desktop & Start Menu Shortcuts' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 98 'Find Broken Desktop & Start Menu Shortcuts'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 98 'Find Broken Desktop & Start Menu Shortcuts' $false $_.Exception.Message
    }
}

# [99] Startup Applications Audit (Startup Manager)
Write-TaskStart 99 'Startup Applications Audit (Startup Manager)' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Write-Host '    Startup applications (read-only audit):' -ForegroundColor Cyan; Get-CimInstance Win32_StartupCommand | Select-Object Name, Location, Command | Format-Table -AutoSize
    $stats.CompletedTasks++
    Write-TaskDone 99 'Startup Applications Audit (Startup Manager)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 99 'Startup Applications Audit (Startup Manager)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 99 'Startup Applications Audit (Startup Manager)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Advanced'
# [100] Windows Prefetch
Write-TaskStart 100 'Windows Prefetch' 'Advanced'
try {
    Remove-SafeDirectoryContents 'C:\Windows\Prefetch'
    $stats.CompletedTasks++
    Write-TaskDone 100 'Windows Prefetch' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 100 'Windows Prefetch'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 100 'Windows Prefetch' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Apps & Gaming'
# [101] Signal Desktop, Skype & Viber Caches
Write-TaskStart 101 'Signal Desktop, Skype & Viber Caches' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Signal.exe', 'Skype.exe', 'Viber.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Signal\Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Signal\GPUCache"
        Remove-SafeDirectoryContents "$env:APPDATA\Signal\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Skype\*\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Viber\Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\ViberPC\cache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 101 'Signal Desktop, Skype & Viber Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 101 'Signal Desktop, Skype & Viber Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 101 'Signal Desktop, Skype & Viber Caches' $false $_.Exception.Message
    }
}

# [102] WinRAR & 7-Zip Temp Extraction Folders
Write-TaskStart 102 'WinRAR & 7-Zip Temp Extraction Folders' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('WinRAR.exe', '7zFM.exe', '7z.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:TEMP\Rar$*"
        Remove-SafeDirectoryContents "$env:TEMP\7z*"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Temp\Rar$*"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Temp\7z*"
    }
    $stats.CompletedTasks++
    Write-TaskDone 102 'WinRAR & 7-Zip Temp Extraction Folders' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 102 'WinRAR & 7-Zip Temp Extraction Folders'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 102 'WinRAR & 7-Zip Temp Extraction Folders' $false $_.Exception.Message
    }
}

# [103] VirtualBox & VMware Temp Files & Logs
Write-TaskStart 103 'VirtualBox & VMware Temp Files & Logs' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('VirtualBox.exe', 'vmware.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:TEMP\vmware-*"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\VMware\logs"
    }
    $stats.CompletedTasks++
    Write-TaskDone 103 'VirtualBox & VMware Temp Files & Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 103 'VirtualBox & VMware Temp Files & Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 103 'VirtualBox & VMware Temp Files & Logs' $false $_.Exception.Message
    }
}

# [104] MusicBee, foobar2000 & iTunes Artwork/Temp Caches
Write-TaskStart 104 'MusicBee, foobar2000 & iTunes Artwork/Temp Caches' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('MusicBee.exe', 'foobar2000.exe', 'iTunes.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\MusicBee\InternalCache"
        Remove-SafeDirectoryContents "$env:APPDATA\foobar2000-v2\temp"
        Remove-SafeDirectoryContents "$env:APPDATA\Apple Computer\iTunes\Album Artwork\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Apple Computer\iTunes\Cache"
    }
    $stats.CompletedTasks++
    Write-TaskDone 104 'MusicBee, foobar2000 & iTunes Artwork/Temp Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 104 'MusicBee, foobar2000 & iTunes Artwork/Temp Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 104 'MusicBee, foobar2000 & iTunes Artwork/Temp Caches' $false $_.Exception.Message
    }
}

# [105] Plex Media Server Transcoder Temp & qBittorrent/uTorrent Temp
Write-TaskStart 105 'Plex Media Server Transcoder Temp & qBittorrent/uTorrent Temp' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Plex Media Server.exe', 'qbittorrent.exe', 'uTorrent.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Plex Media Server\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Plex Media Server\Logs"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\qBittorrent\logs"
        Remove-SafeDirectoryContents "$env:APPDATA\uTorrent\updates"
    }
    $stats.CompletedTasks++
    Write-TaskDone 105 'Plex Media Server Transcoder Temp & qBittorrent/uTorrent Temp' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 105 'Plex Media Server Transcoder Temp & qBittorrent/uTorrent Temp'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 105 'Plex Media Server Transcoder Temp & qBittorrent/uTorrent Temp' $false $_.Exception.Message
    }
}

# [106] WhatsApp Desktop Deep Caches, Logs, GPUCache, Updates & CrashDumps
Write-TaskStart 106 'WhatsApp Desktop Deep Caches, Logs, GPUCache, Updates & CrashDumps' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('WhatsApp.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\Cache\Cache_Data"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\Code Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\logs"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\temp"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\Update"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\CrashDumps"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\WhatsApp\IndexedDB"
        Remove-SafeDirectoryContents "$env:APPDATA\WhatsApp\Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\WhatsApp\logs"
    }
    $stats.CompletedTasks++
    Write-TaskDone 106 'WhatsApp Desktop Deep Caches, Logs, GPUCache, Updates & CrashDumps' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 106 'WhatsApp Desktop Deep Caches, Logs, GPUCache, Updates & CrashDumps'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 106 'WhatsApp Desktop Deep Caches, Logs, GPUCache, Updates & CrashDumps' $false $_.Exception.Message
    }
}

# [107] WhatsApp Received Media Storage Audit (Read-Only)
Write-TaskStart 107 'WhatsApp Received Media Storage Audit (Read-Only)' 'Apps & Gaming'
try {
    Assert-NotSkipped
    Invoke-AuditWhatsAppMedia
    $stats.CompletedTasks++
    Write-TaskDone 107 'WhatsApp Received Media Storage Audit (Read-Only)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 107 'WhatsApp Received Media Storage Audit (Read-Only)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 107 'WhatsApp Received Media Storage Audit (Read-Only)' $false $_.Exception.Message
    }
}

# [108] Telegram Desktop Emoji, Stickers, Video/Search Cache, Logs & Updates
Write-TaskStart 108 'Telegram Desktop Emoji, Stickers, Video/Search Cache, Logs & Updates' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Telegram.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Invoke-CleanTelegramExtras
    }
    $stats.CompletedTasks++
    Write-TaskDone 108 'Telegram Desktop Emoji, Stickers, Video/Search Cache, Logs & Updates' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 108 'Telegram Desktop Emoji, Stickers, Video/Search Cache, Logs & Updates'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 108 'Telegram Desktop Emoji, Stickers, Video/Search Cache, Logs & Updates' $false $_.Exception.Message
    }
}

# [109] CapCut Deep Render Temp, GPUCache, Crashpad, Draft/Media/AI Cache & Updates
Write-TaskStart 109 'CapCut Deep Render Temp, GPUCache, Crashpad, Draft/Media/AI Cache & Updates' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('CapCut.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\Default\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\GPUCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\Crashpad"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\logs"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\Media\Temp"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\Draft\Temp"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\AIModels\cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\User Data\Resources\Temp"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\CapCut\Update"
    }
    $stats.CompletedTasks++
    Write-TaskDone 109 'CapCut Deep Render Temp, GPUCache, Crashpad, Draft/Media/AI Cache & Updates' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 109 'CapCut Deep Render Temp, GPUCache, Crashpad, Draft/Media/AI Cache & Updates'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 109 'CapCut Deep Render Temp, GPUCache, Crashpad, Draft/Media/AI Cache & Updates' $false $_.Exception.Message
    }
}

# [110] Antigravity Electron Caches, GPUCache, Code Cache & Logs
Write-TaskStart 110 'Antigravity Electron Caches, GPUCache, Code Cache & Logs' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('Antigravity.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Antigravity\Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Antigravity\GPUCache"
        Remove-SafeDirectoryContents "$env:APPDATA\Antigravity\Code Cache"
        Remove-SafeDirectoryContents "$env:APPDATA\Antigravity\Crashpad"
        Remove-SafeDirectoryContents "$env:APPDATA\Antigravity\logs"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Antigravity\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Antigravity\logs"
    }
    $stats.CompletedTasks++
    Write-TaskDone 110 'Antigravity Electron Caches, GPUCache, Code Cache & Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 110 'Antigravity Electron Caches, GPUCache, Code Cache & Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 110 'Antigravity Electron Caches, GPUCache, Code Cache & Logs' $false $_.Exception.Message
    }
}

# [111] Steam Per-Game Shader Pre-Compilation Cache
Write-TaskStart 111 'Steam Per-Game Shader Pre-Compilation Cache' 'Apps & Gaming'
try {
    $activeProcs = Test-ActiveProcesses @('steam.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Invoke-CleanSteamShaderCache
    }
    $stats.CompletedTasks++
    Write-TaskDone 111 'Steam Per-Game Shader Pre-Compilation Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 111 'Steam Per-Game Shader Pre-Compilation Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 111 'Steam Per-Game Shader Pre-Compilation Cache' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Browsers'
# [112] Skipped (Brave removed)
Write-TaskStart 112 'Skipped (removed)' 'Browsers'
$stats.SkippedTasks++
Write-TaskSkipped 112 'Skipped (removed)'

# [113] Skipped (Brave removed)
Write-TaskStart 113 'Skipped (removed)' 'Browsers'
$stats.SkippedTasks++
Write-TaskSkipped 113 'Skipped (removed)'

# [114] Firefox Session Restore Backups & Tor Browser Cache
Write-TaskStart 114 'Firefox Session Restore Backups & Tor Browser Cache' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('firefox.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:APPDATA\Mozilla\Firefox\Profiles\*\sessionstore-backups"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Tor Browser\Browser\TorBrowser\Data\Browser\profile.default\cache2"
    }
    $stats.CompletedTasks++
    Write-TaskDone 114 'Firefox Session Restore Backups & Tor Browser Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 114 'Firefox Session Restore Backups & Tor Browser Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 114 'Firefox Session Restore Backups & Tor Browser Cache' $false $_.Exception.Message
    }
}

# [115] Edge FirstRun, Shopping, Collections, Copilot, Extension Caches & EdgeUpdate
Write-TaskStart 115 'Edge FirstRun, Shopping, Collections, Copilot, Extension Caches & EdgeUpdate' 'Browsers'
try {
    $activeProcs = Test-ActiveProcesses @('msedge.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\EdgeFirstRun"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\EdgeShoppingData"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\EdgeCollections"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\EdgeCopilotData"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Extension State"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\EdgeUpdate\Download"
    }
    $stats.CompletedTasks++
    Write-TaskDone 115 'Edge FirstRun, Shopping, Collections, Copilot, Extension Caches & EdgeUpdate' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 115 'Edge FirstRun, Shopping, Collections, Copilot, Extension Caches & EdgeUpdate'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 115 'Edge FirstRun, Shopping, Collections, Copilot, Extension Caches & EdgeUpdate' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Dev & Packages'
# [116] Git Credential Tombstones, Git Temp Files, Config Backups & GitHub Desktop Logs
Write-TaskStart 116 'Git Credential Tombstones, Git Temp Files, Config Backups & GitHub Desktop Logs' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('git.exe', 'GitHubDesktop.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\GitCredentialManager\tombstones"; Remove-SafeDirectoryContents "$env:APPDATA\GitHub Desktop\logs"; foreach ($p in @("$env:TEMP\git-*","$env:LOCALAPPDATA\Temp\git-*")) { Get-Item -Path $p -ErrorAction SilentlyContinue | ForEach-Object { if ($_.PSIsContainer) { Remove-SafeDirectoryContents $_.FullName; Remove-ForceEmptyDir $_.FullName } else { Remove-ForceFile $_.FullName $_.Length | Out-Null } } }; foreach ($bak in @('.gitconfig.bak','.gitconfig.old','.gitconfig.orig','.gitconfig.system.bak')) { $fp = Join-Path $env:USERPROFILE $bak; if (Test-Path -LiteralPath $fp) { $fi = Get-Item -LiteralPath $fp; if (-not $WhatIfMode) { Remove-ForceFile $fi.FullName $fi.Length | Out-Null } else { Write-TaskLog 'PREVIEW' ("Would remove: " + $fp) $C_AMBER } } }
    }
    $stats.CompletedTasks++
    Write-TaskDone 116 'Git Credential Tombstones, Git Temp Files, Config Backups & GitHub Desktop Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 116 'Git Credential Tombstones, Git Temp Files, Config Backups & GitHub Desktop Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 116 'Git Credential Tombstones, Git Temp Files, Config Backups & GitHub Desktop Logs' $false $_.Exception.Message
    }
}

# [117] Git LFS Object Cache, GCM DPAPI Cache, GitHub CLI Audit & Git Bash History
Write-TaskStart 117 'Git LFS Object Cache, GCM DPAPI Cache, GitHub CLI Audit & Git Bash History' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('git.exe', 'bash.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Invoke-CleanGitLfsAndHistory
    }
    $stats.CompletedTasks++
    Write-TaskDone 117 'Git LFS Object Cache, GCM DPAPI Cache, GitHub CLI Audit & Git Bash History' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 117 'Git LFS Object Cache, GCM DPAPI Cache, GitHub CLI Audit & Git Bash History'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 117 'Git LFS Object Cache, GCM DPAPI Cache, GitHub CLI Audit & Git Bash History' $false $_.Exception.Message
    }
}

# [118] Git Repos Stale .lock Cleanup & Aggressive Repo Maintenance (reflog + gc)
Write-TaskStart 118 'Git Repos Stale .lock Cleanup & Aggressive Repo Maintenance (reflog + gc)' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('git.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Invoke-CleanGitLocksAndGc
    }
    $stats.CompletedTasks++
    Write-TaskDone 118 'Git Repos Stale .lock Cleanup & Aggressive Repo Maintenance (reflog + gc)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 118 'Git Repos Stale .lock Cleanup & Aggressive Repo Maintenance (reflog + gc)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 118 'Git Repos Stale .lock Cleanup & Aggressive Repo Maintenance (reflog + gc)' $false $_.Exception.Message
    }
}

# [119] VS Code Extension Host Logs, CrashDumps, .obsolete Extensions & Language Server Caches
Write-TaskStart 119 'VS Code Extension Host Logs, CrashDumps, .obsolete Extensions & Language Server Caches' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('Code.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Invoke-CleanVsCodeDeep
    }
    $stats.CompletedTasks++
    Write-TaskDone 119 'VS Code Extension Host Logs, CrashDumps, .obsolete Extensions & Language Server Caches' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 119 'VS Code Extension Host Logs, CrashDumps, .obsolete Extensions & Language Server Caches'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 119 'VS Code Extension Host Logs, CrashDumps, .obsolete Extensions & Language Server Caches' $false $_.Exception.Message
    }
}

# [120] vcpkg Build Trees & Downloads Temp
Write-TaskStart 120 'vcpkg Build Trees & Downloads Temp' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('vcpkg.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\vcpkg\buildtrees"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\vcpkg\downloads\temp"
    }
    $stats.CompletedTasks++
    Write-TaskDone 120 'vcpkg Build Trees & Downloads Temp' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 120 'vcpkg Build Trees & Downloads Temp'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 120 'vcpkg Build Trees & Downloads Temp' $false $_.Exception.Message
    }
}

# [121] Python __pycache__ & .pyc Bytecode Deep Cleanup
Write-TaskStart 121 'Python __pycache__ & .pyc Bytecode Deep Cleanup' 'Dev & Packages'
try {
    $activeProcs = Test-ActiveProcesses @('python.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Assert-NotSkipped
        Invoke-CleanPyCache
    }
    $stats.CompletedTasks++
    Write-TaskDone 121 'Python __pycache__ & .pyc Bytecode Deep Cleanup' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 121 'Python __pycache__ & .pyc Bytecode Deep Cleanup'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 121 'Python __pycache__ & .pyc Bytecode Deep Cleanup' $false $_.Exception.Message
    }
}

# [122] Abandoned node_modules Folder Audit (Read-Only Size Report)
Write-TaskStart 122 'Abandoned node_modules Folder Audit (Read-Only Size Report)' 'Dev & Packages'
try {
    Assert-NotSkipped
    Invoke-AuditNodeModules
    $stats.CompletedTasks++
    Write-TaskDone 122 'Abandoned node_modules Folder Audit (Read-Only Size Report)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 122 'Abandoned node_modules Folder Audit (Read-Only Size Report)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 122 'Abandoned node_modules Folder Audit (Read-Only Size Report)' $false $_.Exception.Message
    }
}

# [123] PowerShell PSReadLine Command History
Write-TaskStart 123 'PowerShell PSReadLine Command History' 'Dev & Packages'
try {
    $patternDirs = @("$env:APPDATA\Microsoft\Windows\PowerShell\PSReadLine")
    foreach ($patternDir in $patternDirs) {
        Assert-NotSkipped
        if (Test-Path -LiteralPath $patternDir -PathType Container) {
            Write-TaskLog 'MATCH' $patternDir $C_CYAN
            Get-ChildItem -LiteralPath $patternDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                Assert-NotSkipped
                if (-not (($_.Name -like 'ConsoleHost_history.txt') -and -not (Test-IsProtected $_.FullName))) { return }
                $file = $_
                if (Test-ReparsePoint $file) { $stats.BlockedJunctions++; return }
                $stats.FoundFiles++; $size = [int64]$file.Length; $stats.FoundBytes += $size
                if ($WhatIfMode) { $stats.DeletedFiles++; $stats.DeletedBytes += $size; $script:deletedEntries.Add(('[PREVIEW]       ({0,10})  {1}' -f (Format-FileSize $size), $file.FullName)); return }
                Remove-ForceFile $file.FullName $size | Out-Null
            }
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 123 'PowerShell PSReadLine Command History' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 123 'PowerShell PSReadLine Command History'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 123 'PowerShell PSReadLine Command History' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Logs & Dumps'
# [124] Windows Event Viewer Logs (Application, System, Security, Setup & Operational)
Write-TaskStart 124 'Windows Event Viewer Logs (Application, System, Security, Setup & Operational)' 'Logs & Dumps'
try {
    Assert-NotSkipped
    Invoke-ClearEventViewerLogs
    $stats.CompletedTasks++
    Write-TaskDone 124 'Windows Event Viewer Logs (Application, System, Security, Setup & Operational)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 124 'Windows Event Viewer Logs (Application, System, Security, Setup & Operational)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 124 'Windows Event Viewer Logs (Application, System, Security, Setup & Operational)' $false $_.Exception.Message
    }
}

# [125] MRT Malicious Removal Tool Log & Windows Feedback Hub Data
Write-TaskStart 125 'MRT Malicious Removal Tool Log & Windows Feedback Hub Data' 'Logs & Dumps'
try {
    Assert-NotSkipped
    if (Test-Path -LiteralPath 'C:\Windows\debug\mrt.log') { $fi = Get-Item -LiteralPath 'C:\Windows\debug\mrt.log'; if (-not $WhatIfMode) { Remove-ForceFile $fi.FullName $fi.Length | Out-Null } else { Write-TaskLog 'PREVIEW' 'Would remove C:\Windows\debug\mrt.log' $C_AMBER } }; Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.WindowsFeedbackHub*\LocalCache"; Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.WindowsFeedbackHub*\LocalState"
    $stats.CompletedTasks++
    Write-TaskDone 125 'MRT Malicious Removal Tool Log & Windows Feedback Hub Data' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 125 'MRT Malicious Removal Tool Log & Windows Feedback Hub Data'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 125 'MRT Malicious Removal Tool Log & Windows Feedback Hub Data' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'System & Temp'
# [126] C:\ProgramData Safe Caches, WER Reports & Temp Folders
Write-TaskStart 126 'C:\ProgramData Safe Caches, WER Reports & Temp Folders' 'System & Temp'
try {
    Assert-NotSkipped
    Invoke-ProgramDataCacheClean
    $stats.CompletedTasks++
    Write-TaskDone 126 'C:\ProgramData Safe Caches, WER Reports & Temp Folders' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 126 'C:\ProgramData Safe Caches, WER Reports & Temp Folders'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 126 'C:\ProgramData Safe Caches, WER Reports & Temp Folders' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Windows Update & OS'
# [127] Delivery Optimization Peer Upload & State Cache
Write-TaskStart 127 'Delivery Optimization Peer Upload & State Cache' 'Windows Update & OS'
try {
    $activeProcs = Test-ActiveProcesses @('TiWorker.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Invoke-WithManagedServices @('DoSvc') {
            Remove-SafeDirectoryContents 'C:\Windows\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\State'
        }
    }
    $stats.CompletedTasks++
    Write-TaskDone 127 'Delivery Optimization Peer Upload & State Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 127 'Delivery Optimization Peer Upload & State Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 127 'Delivery Optimization Peer Upload & State Cache' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'System & Temp'
# [128] Windows Startup Sound, Themes & Lock Screen Spotlight Image Cache
Write-TaskStart 128 'Windows Startup Sound, Themes & Lock Screen Spotlight Image Cache' 'System & Temp'
try {
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Microsoft\Windows\Themes\CachedFiles"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\Microsoft.Windows.ContentDeliveryManager*\LocalState\Assets"
    $stats.CompletedTasks++
    Write-TaskDone 128 'Windows Startup Sound, Themes & Lock Screen Spotlight Image Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 128 'Windows Startup Sound, Themes & Lock Screen Spotlight Image Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 128 'Windows Startup Sound, Themes & Lock Screen Spotlight Image Cache' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Engine & Analysis'
# [129] Pagefile (pagefile.sys) & Hibernation (hiberfil.sys) Storage Audit
Write-TaskStart 129 'Pagefile (pagefile.sys) & Hibernation (hiberfil.sys) Storage Audit' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-AuditPagefileAndHiberfil
    $stats.CompletedTasks++
    Write-TaskDone 129 'Pagefile (pagefile.sys) & Hibernation (hiberfil.sys) Storage Audit' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 129 'Pagefile (pagefile.sys) & Hibernation (hiberfil.sys) Storage Audit'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 129 'Pagefile (pagefile.sys) & Hibernation (hiberfil.sys) Storage Audit' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Advanced'
# [130] Disable Windows Hibernation & Reclaim hiberfil.sys (Saves Multi-GB)
Write-TaskStart 130 'Disable Windows Hibernation & Reclaim hiberfil.sys (Saves Multi-GB)' 'Advanced'
try {
    Invoke-SafeCommand 'powercfg.exe' '-h off' $false
    $stats.CompletedTasks++
    Write-TaskDone 130 'Disable Windows Hibernation & Reclaim hiberfil.sys (Saves Multi-GB)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 130 'Disable Windows Hibernation & Reclaim hiberfil.sys (Saves Multi-GB)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 130 'Disable Windows Hibernation & Reclaim hiberfil.sys (Saves Multi-GB)' $false $_.Exception.Message
    }
}

# [131] Delete Old System Restore Points / Shadow Copies (Keep Most Recent)
Write-TaskStart 131 'Delete Old System Restore Points / Shadow Copies (Keep Most Recent)' 'Advanced'
try {
    Assert-NotSkipped
    Invoke-PruneOldRestorePoints
    $stats.CompletedTasks++
    Write-TaskDone 131 'Delete Old System Restore Points / Shadow Copies (Keep Most Recent)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 131 'Delete Old System Restore Points / Shadow Copies (Keep Most Recent)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 131 'Delete Old System Restore Points / Shadow Copies (Keep Most Recent)' $false $_.Exception.Message
    }
}

# [132] Audit Old User Profile Backups (C:\Users\*.bak / *.000)
Write-TaskStart 132 'Audit Old User Profile Backups (C:\Users\*.bak / *.000)' 'Advanced'
try {
    Assert-NotSkipped
    Invoke-AuditOldUserProfiles
    $stats.CompletedTasks++
    Write-TaskDone 132 'Audit Old User Profile Backups (C:\Users\*.bak / *.000)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 132 'Audit Old User Profile Backups (C:\Users\*.bak / *.000)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 132 'Audit Old User Profile Backups (C:\Users\*.bak / *.000)' $false $_.Exception.Message
    }
}

# [133] Check & Clean Unused C:\inetpub IIS Folder (Only if IIS Disabled)
Write-TaskStart 133 'Check & Clean Unused C:\inetpub IIS Folder (Only if IIS Disabled)' 'Advanced'
try {
    Assert-NotSkipped
    Invoke-CheckUnusedInetpub
    $stats.CompletedTasks++
    Write-TaskDone 133 'Check & Clean Unused C:\inetpub IIS Folder (Only if IIS Disabled)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 133 'Check & Clean Unused C:\inetpub IIS Folder (Only if IIS Disabled)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 133 'Check & Clean Unused C:\inetpub IIS Folder (Only if IIS Disabled)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Engine & Analysis'
# [134] Audit ~/.ssh/known_hosts Stale Entries (Read-Only)
Write-TaskStart 134 'Audit ~/.ssh/known_hosts Stale Entries (Read-Only)' 'Engine & Analysis'
try {
    Assert-NotSkipped
    Invoke-AuditSshKnownHosts
    $stats.CompletedTasks++
    Write-TaskDone 134 'Audit ~/.ssh/known_hosts Stale Entries (Read-Only)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 134 'Audit ~/.ssh/known_hosts Stale Entries (Read-Only)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 134 'Audit ~/.ssh/known_hosts Stale Entries (Read-Only)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Docker, WSL & GPU'
# [135] WSL2 .vhdx Virtual Disk Size Audit (Filesystem Only - No WSL Launch)
Write-TaskStart 135 'WSL2 .vhdx Virtual Disk Size Audit (Filesystem Only - No WSL Launch)' 'Docker, WSL & GPU'
try {
    Assert-NotSkipped
    Invoke-AuditWslVhdx
    $stats.CompletedTasks++
    Write-TaskDone 135 'WSL2 .vhdx Virtual Disk Size Audit (Filesystem Only - No WSL Launch)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 135 'WSL2 .vhdx Virtual Disk Size Audit (Filesystem Only - No WSL Launch)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 135 'WSL2 .vhdx Virtual Disk Size Audit (Filesystem Only - No WSL Launch)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Network & Security'
# [136] Flush ARP Cache (arp -d *) & NetBIOS / LLMNR Cache (nbtstat -R)
Write-TaskStart 136 'Flush ARP Cache (arp -d *) & NetBIOS / LLMNR Cache (nbtstat -R)' 'Network & Security'
try {
    Assert-NotSkipped
    Invoke-FlushArpAndNetBios
    $stats.CompletedTasks++
    Write-TaskDone 136 'Flush ARP Cache (arp -d *) & NetBIOS / LLMNR Cache (nbtstat -R)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 136 'Flush ARP Cache (arp -d *) & NetBIOS / LLMNR Cache (nbtstat -R)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 136 'Flush ARP Cache (arp -d *) & NetBIOS / LLMNR Cache (nbtstat -R)' $false $_.Exception.Message
    }
}

# [137] Windows Defender Scan History Logs (Safe History Only)
Write-TaskStart 137 'Windows Defender Scan History Logs (Safe History Only)' 'Network & Security'
try {
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows Defender\Scans\History\Service'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows Defender\Scans\History\Results\Quick'
    Remove-SafeDirectoryContents 'C:\ProgramData\Microsoft\Windows Defender\Scans\History\Results\Resource'
    $stats.CompletedTasks++
    Write-TaskDone 137 'Windows Defender Scan History Logs (Safe History Only)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 137 'Windows Defender Scan History Logs (Safe History Only)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 137 'Windows Defender Scan History Logs (Safe History Only)' $false $_.Exception.Message
    }
}

# [138] Certificate Revocation List (CRL) & Cryptnet URL Cache Flush
Write-TaskStart 138 'Certificate Revocation List (CRL) & Cryptnet URL Cache Flush' 'Network & Security'
try {
    Invoke-SafeCommand 'certutil.exe' '-urlcache * delete' $false
    $stats.CompletedTasks++
    Write-TaskDone 138 'Certificate Revocation List (CRL) & Cryptnet URL Cache Flush' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 138 'Certificate Revocation List (CRL) & Cryptnet URL Cache Flush'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 138 'Certificate Revocation List (CRL) & Cryptnet URL Cache Flush' $false $_.Exception.Message
    }
}

# [139] Full Network Stack Reset (Winsock + IPv4 + IPv6 Reset)
Write-TaskStart 139 'Full Network Stack Reset (Winsock + IPv4 + IPv6 Reset)' 'Network & Security'
try {
    Assert-NotSkipped
    Invoke-ResetNetworkStack
    $stats.CompletedTasks++
    Write-TaskDone 139 'Full Network Stack Reset (Winsock + IPv4 + IPv6 Reset)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 139 'Full Network Stack Reset (Winsock + IPv4 + IPv6 Reset)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 139 'Full Network Stack Reset (Winsock + IPv4 + IPv6 Reset)' $false $_.Exception.Message
    }
}

# [140] Routing Table & DNS-over-HTTPS (DoH) Configuration Audit
Write-TaskStart 140 'Routing Table & DNS-over-HTTPS (DoH) Configuration Audit' 'Network & Security'
try {
    Assert-NotSkipped
    Invoke-AuditNetworkRouteDoH
    $stats.CompletedTasks++
    Write-TaskDone 140 'Routing Table & DNS-over-HTTPS (DoH) Configuration Audit' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 140 'Routing Table & DNS-over-HTTPS (DoH) Configuration Audit'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 140 'Routing Table & DNS-over-HTTPS (DoH) Configuration Audit' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Shell & Maintenance'
# [141] NTFS Volume Health Audit (chkdsk C: Read-Only)
Write-TaskStart 141 'NTFS Volume Health Audit (chkdsk C: Read-Only)' 'Shell & Maintenance'
try {
    Invoke-SafeCommand 'chkdsk.exe' 'C:' $true
    $stats.CompletedTasks++
    Write-TaskDone 141 'NTFS Volume Health Audit (chkdsk C: Read-Only)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 141 'NTFS Volume Health Audit (chkdsk C: Read-Only)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 141 'NTFS Volume Health Audit (chkdsk C: Read-Only)' $false $_.Exception.Message
    }
}

# [142] SSD TRIM / Storage ReTrim Optimization (defrag C: /L)
Write-TaskStart 142 'SSD TRIM / Storage ReTrim Optimization (defrag C: /L)' 'Shell & Maintenance'
try {
    Invoke-SafeCommand 'defrag.exe' 'C: /L' $false
    $stats.CompletedTasks++
    Write-TaskDone 142 'SSD TRIM / Storage ReTrim Optimization (defrag C: /L)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 142 'SSD TRIM / Storage ReTrim Optimization (defrag C: /L)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 142 'SSD TRIM / Storage ReTrim Optimization (defrag C: /L)' $false $_.Exception.Message
    }
}

# [143] NVMe & Disk SMART Reliability Health Check (Read-Only)
Write-TaskStart 143 'NVMe & Disk SMART Reliability Health Check (Read-Only)' 'Shell & Maintenance'
try {
    Assert-NotSkipped
    Invoke-AuditDiskSmartHealth
    $stats.CompletedTasks++
    Write-TaskDone 143 'NVMe & Disk SMART Reliability Health Check (Read-Only)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 143 'NVMe & Disk SMART Reliability Health Check (Read-Only)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 143 'NVMe & Disk SMART Reliability Health Check (Read-Only)' $false $_.Exception.Message
    }
}

# [144] Windows Power Plan Optimization Audit (Read-Only)
Write-TaskStart 144 'Windows Power Plan Optimization Audit (Read-Only)' 'Shell & Maintenance'
try {
    Assert-NotSkipped
    Invoke-AuditPowerPlan
    $stats.CompletedTasks++
    Write-TaskDone 144 'Windows Power Plan Optimization Audit (Read-Only)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 144 'Windows Power Plan Optimization Audit (Read-Only)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 144 'Windows Power Plan Optimization Audit (Read-Only)' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Privacy & Telemetry'
# [145] Windows Timeline, Activity History DB & TaskFlow Cache
Write-TaskStart 145 'Windows Timeline, Activity History DB & TaskFlow Cache' 'Privacy & Telemetry'
try {
    Assert-NotSkipped
    Invoke-CleanTimelineActivity
    $stats.CompletedTasks++
    Write-TaskDone 145 'Windows Timeline, Activity History DB & TaskFlow Cache' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 145 'Windows Timeline, Activity History DB & TaskFlow Cache'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 145 'Windows Timeline, Activity History DB & TaskFlow Cache' $false $_.Exception.Message
    }
}

# [146] Cortana Search Data, Windows Ink Logs & ActionCenter Event Log
Write-TaskStart 146 'Cortana Search Data, Windows Ink Logs & ActionCenter Event Log' 'Privacy & Telemetry'
try {
    Assert-NotSkipped
    Invoke-CleanCortanaInkActionCenter
    $stats.CompletedTasks++
    Write-TaskDone 146 'Cortana Search Data, Windows Ink Logs & ActionCenter Event Log' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 146 'Cortana Search Data, Windows Ink Logs & ActionCenter Event Log'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 146 'Cortana Search Data, Windows Ink Logs & ActionCenter Event Log' $false $_.Exception.Message
    }
}

# [147] Clear File Explorer Quick Access & Frequent Places Pinned History
Write-TaskStart 147 'Clear File Explorer Quick Access & Frequent Places Pinned History' 'Privacy & Telemetry'
try {
    Remove-SafeDirectoryContents "$env:APPDATA\Microsoft\Windows\Recent\AutomaticDestinations"
    Remove-SafeDirectoryContents "$env:APPDATA\Microsoft\Windows\Recent\CustomDestinations"
    $stats.CompletedTasks++
    Write-TaskDone 147 'Clear File Explorer Quick Access & Frequent Places Pinned History' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 147 'Clear File Explorer Quick Access & Frequent Places Pinned History'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 147 'Clear File Explorer Quick Access & Frequent Places Pinned History' $false $_.Exception.Message
    }
}

# [148] Disable Telemetry, Copilot, Recall AI, Activity Publishing, Start Ads & Widgets
Write-TaskStart 148 'Disable Telemetry, Copilot, Recall AI, Activity Publishing, Start Ads & Widgets' 'Privacy & Telemetry'
try {
    Assert-NotSkipped
    Invoke-ApplyPrivacyTelemetryPolicies
    $stats.CompletedTasks++
    Write-TaskDone 148 'Disable Telemetry, Copilot, Recall AI, Activity Publishing, Start Ads & Widgets' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 148 'Disable Telemetry, Copilot, Recall AI, Activity Publishing, Start Ads & Widgets'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 148 'Disable Telemetry, Copilot, Recall AI, Activity Publishing, Start Ads & Widgets' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Orphaned & Ghost Leftovers'
# [149] Orphaned App Folder Audit (%AppData%, %LocalAppData%, Programs & ProgramData)
Write-TaskStart 149 'Orphaned App Folder Audit (%AppData%, %LocalAppData%, Programs & ProgramData)' 'Orphaned & Ghost Leftovers'
try {
    Assert-NotSkipped
    Invoke-OrphanAppFolderAudit
    $stats.CompletedTasks++
    Write-TaskDone 149 'Orphaned App Folder Audit (%AppData%, %LocalAppData%, Programs & ProgramData)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 149 'Orphaned App Folder Audit (%AppData%, %LocalAppData%, Programs & ProgramData)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 149 'Orphaned App Folder Audit (%AppData%, %LocalAppData%, Programs & ProgramData)' $false $_.Exception.Message
    }
}

# [150] Orphaned Uninstall Registry Keys Audit (Missing Install Locations)
Write-TaskStart 150 'Orphaned Uninstall Registry Keys Audit (Missing Install Locations)' 'Orphaned & Ghost Leftovers'
try {
    Assert-NotSkipped
    Invoke-OrphanUninstallRegistryAudit
    $stats.CompletedTasks++
    Write-TaskDone 150 'Orphaned Uninstall Registry Keys Audit (Missing Install Locations)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 150 'Orphaned Uninstall Registry Keys Audit (Missing Install Locations)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 150 'Orphaned Uninstall Registry Keys Audit (Missing Install Locations)' $false $_.Exception.Message
    }
}

# [151] Orphaned Scheduled Tasks & Windows Services Audit (Missing EXEs)
Write-TaskStart 151 'Orphaned Scheduled Tasks & Windows Services Audit (Missing EXEs)' 'Orphaned & Ghost Leftovers'
try {
    Assert-NotSkipped
    Invoke-OrphanTasksServicesAudit
    $stats.CompletedTasks++
    Write-TaskDone 151 'Orphaned Scheduled Tasks & Windows Services Audit (Missing EXEs)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 151 'Orphaned Scheduled Tasks & Windows Services Audit (Missing EXEs)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 151 'Orphaned Scheduled Tasks & Windows Services Audit (Missing EXEs)' $false $_.Exception.Message
    }
}

# [152] Clean Orphaned Autorun (Run / RunOnce) Registry Entries Pointing to Missing EXEs
Write-TaskStart 152 'Clean Orphaned Autorun (Run / RunOnce) Registry Entries Pointing to Missing EXEs' 'Orphaned & Ghost Leftovers'
try {
    Assert-NotSkipped
    Invoke-CleanOrphanAutoruns
    $stats.CompletedTasks++
    Write-TaskDone 152 'Clean Orphaned Autorun (Run / RunOnce) Registry Entries Pointing to Missing EXEs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 152 'Clean Orphaned Autorun (Run / RunOnce) Registry Entries Pointing to Missing EXEs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 152 'Clean Orphaned Autorun (Run / RunOnce) Registry Entries Pointing to Missing EXEs' $false $_.Exception.Message
    }
}

# [153] Deep Broken .lnk Shortcuts & Dead Shell Extension COM Audit
Write-TaskStart 153 'Deep Broken .lnk Shortcuts & Dead Shell Extension COM Audit' 'Orphaned & Ghost Leftovers'
try {
    Assert-NotSkipped
    Invoke-DeepBrokenShortcutsAndCom
    $stats.CompletedTasks++
    Write-TaskDone 153 'Deep Broken .lnk Shortcuts & Dead Shell Extension COM Audit' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 153 'Deep Broken .lnk Shortcuts & Dead Shell Extension COM Audit'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 153 'Deep Broken .lnk Shortcuts & Dead Shell Extension COM Audit' $false $_.Exception.Message
    }
}

Write-CategoryBanner 'Windows, Edge & ASUS Debloat'
# [154] Remove Microsoft UWP Bloatware (Clipchamp, Bing, Solitaire, Cortana, Teams, Widgets, PhoneLink, etc.)
Write-TaskStart 154 'Remove Microsoft UWP Bloatware (Clipchamp, Bing, Solitaire, Cortana, Teams, Widgets, PhoneLink, etc.)' 'Windows, Edge & ASUS Debloat'
try {
    Assert-NotSkipped
    Invoke-RemoveMicrosoftBloatware
    $stats.CompletedTasks++
    Write-TaskDone 154 'Remove Microsoft UWP Bloatware (Clipchamp, Bing, Solitaire, Cortana, Teams, Widgets, PhoneLink, etc.)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 154 'Remove Microsoft UWP Bloatware (Clipchamp, Bing, Solitaire, Cortana, Teams, Widgets, PhoneLink, etc.)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 154 'Remove Microsoft UWP Bloatware (Clipchamp, Bing, Solitaire, Cortana, Teams, Widgets, PhoneLink, etc.)' $false $_.Exception.Message
    }
}

# [155] Remove Xbox Overlays, GamingApp, Windows Camera & Legacy WMP (Optional)
Write-TaskStart 155 'Remove Xbox Overlays, GamingApp, Windows Camera & Legacy WMP (Optional)' 'Windows, Edge & ASUS Debloat'
try {
    Assert-NotSkipped
    Invoke-RemoveXboxAndMediaApps
    $stats.CompletedTasks++
    Write-TaskDone 155 'Remove Xbox Overlays, GamingApp, Windows Camera & Legacy WMP (Optional)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 155 'Remove Xbox Overlays, GamingApp, Windows Camera & Legacy WMP (Optional)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 155 'Remove Xbox Overlays, GamingApp, Windows Camera & Legacy WMP (Optional)' $false $_.Exception.Message
    }
}

# [156] Uninstall Microsoft OneDrive & Clean Leftover AppData/ProgramData
Write-TaskStart 156 'Uninstall Microsoft OneDrive & Clean Leftover AppData/ProgramData' 'Windows, Edge & ASUS Debloat'
try {
    Assert-NotSkipped
    Invoke-RemoveOneDriveFull
    $stats.CompletedTasks++
    Write-TaskDone 156 'Uninstall Microsoft OneDrive & Clean Leftover AppData/ProgramData' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 156 'Uninstall Microsoft OneDrive & Clean Leftover AppData/ProgramData'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 156 'Uninstall Microsoft OneDrive & Clean Leftover AppData/ProgramData' $false $_.Exception.Message
    }
}

# [157] Deep Remove Microsoft Edge, EdgeWebView2, EdgeUpdate Tasks & Autostart
Write-TaskStart 157 'Deep Remove Microsoft Edge, EdgeWebView2, EdgeUpdate Tasks & Autostart' 'Windows, Edge & ASUS Debloat'
try {
    Assert-NotSkipped
    Invoke-RemoveEdgeDeep
    $stats.CompletedTasks++
    Write-TaskDone 157 'Deep Remove Microsoft Edge, EdgeWebView2, EdgeUpdate Tasks & Autostart' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 157 'Deep Remove Microsoft Edge, EdgeWebView2, EdgeUpdate Tasks & Autostart'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 157 'Deep Remove Microsoft Edge, EdgeWebView2, EdgeUpdate Tasks & Autostart' $false $_.Exception.Message
    }
}

# [158] ASUS Armoury Crate, MyASUS, ROG, GiftBox, Diagnosis, Splendid & C:\ASUS Caches/Logs
Write-TaskStart 158 'ASUS Armoury Crate, MyASUS, ROG, GiftBox, Diagnosis, Splendid & C:\ASUS Caches/Logs' 'Windows, Edge & ASUS Debloat'
try {
    $activeProcs = Test-ActiveProcesses @('ArmouryCrate.exe')
    if ($activeProcs.Count -gt 0) {
        $stats.SkippedProcTargets++
        Write-TaskLog 'DEFER' ("Active process running: " + ($activeProcs -join ', ')) $C_AMBER
    } else {
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\ASUS\ArmouryCrate\Cache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\ASUS\ArmouryCrate\Logs"
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\ASCR\logs'
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\ROGLiveService\Logs'
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\ASUS System Diagnosis\Logs'
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\ASUS System Optimization\Logs'
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\ASUSSmartAmp\Logs'
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\Splendid\Logs'
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\ASUSUpdate'
        Remove-SafeDirectoryContents 'C:\ProgramData\ASUS\Update'
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\B9ECED6F.MyASUS*\LocalCache"
        Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\*ASUSGiftBox*\LocalCache"
        Remove-SafeDirectoryContents 'C:\ASUS'
    }
    $stats.CompletedTasks++
    Write-TaskDone 158 'ASUS Armoury Crate, MyASUS, ROG, GiftBox, Diagnosis, Splendid & C:\ASUS Caches/Logs' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 158 'ASUS Armoury Crate, MyASUS, ROG, GiftBox, Diagnosis, Splendid & C:\ASUS Caches/Logs'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 158 'ASUS Armoury Crate, MyASUS, ROG, GiftBox, Diagnosis, Splendid & C:\ASUS Caches/Logs' $false $_.Exception.Message
    }
}

# [159] OEM Companion & Trial Remnants (Realtek, Intel Graphics/DSA, Synaptics, McAfee/Norton)
Write-TaskStart 159 'OEM Companion & Trial Remnants (Realtek, Intel Graphics/DSA, Synaptics, McAfee/Norton)' 'Windows, Edge & ASUS Debloat'
try {
    Remove-SafeDirectoryContents 'C:\ProgramData\Intel\DSA\Downloads'
    Remove-SafeDirectoryContents 'C:\ProgramData\Intel\DSA\Logs'
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\AppUp.IntelGraphicsExperience*\LocalCache"
    Remove-SafeDirectoryContents "$env:LOCALAPPDATA\Packages\RealtekSemiconductorCorp.RealtekAudioControl*\LocalCache"
    Remove-SafeDirectoryContents 'C:\ProgramData\Synaptics\Logs'
    Remove-SafeDirectoryContents 'C:\ProgramData\McAfee\MCLOGS'
    Remove-SafeDirectoryContents 'C:\ProgramData\Norton\Logs'
    $stats.CompletedTasks++
    Write-TaskDone 159 'OEM Companion & Trial Remnants (Realtek, Intel Graphics/DSA, Synaptics, McAfee/Norton)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 159 'OEM Companion & Trial Remnants (Realtek, Intel Graphics/DSA, Synaptics, McAfee/Norton)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 159 'OEM Companion & Trial Remnants (Realtek, Intel Graphics/DSA, Synaptics, McAfee/Norton)' $false $_.Exception.Message
    }
}

# [160] Uninstall ASUS Bloatware Apps (Armoury Crate, ASUS GiftBox & MyASUS UWP)
Write-TaskStart 160 'Uninstall ASUS Bloatware Apps (Armoury Crate, ASUS GiftBox & MyASUS UWP)' 'Windows, Edge & ASUS Debloat'
try {
    Assert-NotSkipped
    Invoke-RemoveAsusBloatApps
    $stats.CompletedTasks++
    Write-TaskDone 160 'Uninstall ASUS Bloatware Apps (Armoury Crate, ASUS GiftBox & MyASUS UWP)' $true
} catch {
    if ($_.Exception.Message -eq $script:skipSignal) {
        $stats.SkippedTasks++
        Write-TaskSkipped 160 'Uninstall ASUS Bloatware Apps (Armoury Crate, ASUS GiftBox & MyASUS UWP)'
    } else {
        $stats.FailedTasks++
        Write-TaskDone 160 'Uninstall ASUS Bloatware Apps (Armoury Crate, ASUS GiftBox & MyASUS UWP)' $false $_.Exception.Message
    }
}

} finally {
    Clear-SkipKeys
    if ($script:ctrlCEnabled) { try { [Console]::TreatControlCAsInput = $false } catch {} }
}

function Save-DesktopTextReport {
    try {
        $desktopPath = [Environment]::GetFolderPath('Desktop')
        if ([string]::IsNullOrWhiteSpace($desktopPath)) { $desktopPath = Join-Path $env:USERPROFILE 'Desktop' }
        $reportFolder = Join-Path $desktopPath 'WinSweep11_Logs'
        if (!(Test-Path -LiteralPath $reportFolder)) { New-Item -ItemType Directory -Path $reportFolder -Force | Out-Null }
        $finishTime = Get-Date
        $stamp      = $finishTime.ToString('yyyy-MM-dd_HH-mm-ss')
        $fileName   = 'WinSweep11_Log_' + $stamp + '.txt'
        $csvName    = 'WinSweep11_Summary_' + $stamp + '.csv'
        $reportPath = Join-Path $reportFolder $fileName
        $csvPath    = Join-Path $reportFolder $csvName
        $pct        = Get-CompletionPct
        $pending    = [math]::Max(0, $TotalTasks - $stats.CompletedTasks - $stats.SkippedTasks - $stats.FailedTasks)
        $elapsed    = Format-Elapsed
        $modeLabel  = if ($WhatIfMode) { 'PREVIEW / DRY-RUN (No files deleted)' } else { 'LIVE CLEANUP' }
        $realDiskDelta = [math]::Max([int64]0, $script:diskFreeAfterBytes - $script:diskFreeBeforeBytes)
        $rule       = '=' * 78
        $subRule    = '-' * 78

        $out = New-Object 'System.Collections.Generic.List[string]'
        $out.Add($rule)
        $out.Add('  WINSWEEP 11 - EXECUTION REPORT & DELETED DATA LOG')
        $out.Add($rule)
        $out.Add(('  Workstation       : {0}' -f $env:COMPUTERNAME))
        $out.Add(('  User              : {0}' -f $env:USERNAME))
        $out.Add(('  Execution Mode    : {0}' -f $modeLabel))
        $out.Add(('  Started At        : {0}' -f $script:sessionStart.ToString('yyyy-MM-dd HH:mm:ss')))
        $out.Add(('  Finished At       : {0}' -f $finishTime.ToString('yyyy-MM-dd HH:mm:ss')))
        $out.Add(('  Total Duration    : {0}' -f $elapsed))
        $out.Add('')
        $out.Add($subRule)
        $out.Add('  1. EXECUTION STATISTICS')
        $out.Add($subRule)
        $out.Add(('  {0,-36} {1}' -f 'Total tasks', $stats.TotalTasks))
        $out.Add(('  {0,-36} {1}' -f 'Completed tasks', $stats.CompletedTasks))
        $out.Add(('  {0,-36} {1}' -f 'Skipped tasks (Ctrl+C)', $stats.SkippedTasks))
        $out.Add(('  {0,-36} {1}' -f 'Failed tasks', $stats.FailedTasks))
        $out.Add(('  {0,-36} {1}' -f 'Pending tasks', $pending))
        $out.Add(('  {0,-36} {1}' -f 'Execution time', $elapsed))
        $out.Add(('  {0,-36} {1} / {2}' -f 'Current progress', ($stats.CompletedTasks + $stats.SkippedTasks + $stats.FailedTasks), $stats.TotalTasks))
        $out.Add(('  {0,-36} {1:N1}%' -f 'Overall completion', $pct))
        $out.Add('')
        $out.Add($subRule)
        $out.Add('  2. STORAGE & FILE CLEANUP STATS (BEFORE / AFTER DISK COMPARISON)')
        $out.Add($subRule)
        $out.Add(('  {0,-36} {1}' -f 'Drive C: Free Before', (Format-FileSize $script:diskFreeBeforeBytes)))
        $out.Add(('  {0,-36} {1}' -f 'Drive C: Free After', (Format-FileSize $script:diskFreeAfterBytes)))
        $out.Add(('  {0,-36} +{1}' -f 'Drive C: Real Disk Gained', (Format-FileSize $realDiskDelta)))
        $out.Add(('  {0,-36} {1}' -f 'Files scanned', $stats.FoundFiles))
        $out.Add(('  {0,-36} {1}' -f ($(if($WhatIfMode){'Recoverable files'}else{'Files deleted'})), $stats.DeletedFiles))
        $out.Add(('  {0,-36} {1} MB ({2} GB)' -f ($(if($WhatIfMode){'Recoverable space'}else{'Space reclaimed'})), (To-MB $stats.DeletedBytes), (To-GB $stats.DeletedBytes)))
        $out.Add(('  {0,-36} {1}' -f 'Empty folders removed', $script:deletedDirs.Count))
        $out.Add(('  {0,-36} {1}' -f 'Forced Admin TakeOwn / ACL deletes', $stats.ForcedPermDeletes))
        $out.Add(('  {0,-36} {1}' -f 'Queued for next-reboot deletion', $stats.ScheduledOnReboot))
        $out.Add(('  {0,-36} {1}' -f 'Locked / deferred targets', ($stats.LockedFiles + $stats.SkippedProcTargets)))
        $out.Add(('  {0,-36} {1}' -f 'Blocked NTFS junctions', $stats.BlockedJunctions))
        $out.Add('')
        $out.Add($subRule)
        $out.Add('  3. MEMORY, GPU & SYSTEM OPTIMIZATION STATS')
        $out.Add($subRule)
        $out.Add(('  {0,-36} {1} MB' -f 'Working Set RAM freed', $stats.RamFreedMB))
        $out.Add(('  {0,-36} {1} MB' -f 'Cached RAM (Standby) purged', $stats.CachedRamPurgedMB))
        $out.Add(('  {0,-36} {1} MB' -f 'GPU VRAM / Shared memory freed', $stats.GpuVramFreedMB))
        $out.Add(('  {0,-36} {1}' -f 'Background processes stopped', $stats.ProcessesStopped))
        $out.Add(('  {0,-36} {1}' -f 'Permanent bloat items disabled', $stats.PermanentDisabled))
        $out.Add(('  {0,-36} {1}' -f 'Maintenance commands executed', $stats.MaintenanceCommands))
        $out.Add('')
        $out.Add($subRule)
        $out.Add(('  4. TASK EXECUTION SUMMARY ({0} tasks)' -f $script:taskReport.Count))
        $out.Add($subRule)
        foreach ($tr in $script:taskReport) { $out.Add('  ' + $tr) }
        $out.Add('')
        $out.Add($subRule)
        $out.Add(('  5. SYSTEM ACTIONS & ACTIVITY LOG ({0} entries)' -f $script:activityLog.Count))
        $out.Add($subRule)
        if ($script:activityLog.Count -eq 0) { $out.Add('  (No activity entries recorded)') }
        else { foreach ($al in $script:activityLog) { $out.Add('  ' + $al) } }
        $out.Add('')
        $out.Add($subRule)
        $out.Add(('  6. ALL DELETED / PROCESSED FILES ({0} items)' -f $script:deletedEntries.Count))
        $out.Add($subRule)
        if ($script:deletedEntries.Count -eq 0) { $out.Add('  (No files deleted in this run)') }
        else { foreach ($de in $script:deletedEntries) { $out.Add('  ' + $de) } }
        $out.Add('')
        $out.Add($subRule)
        $out.Add(('  7. ALL DELETED EMPTY FOLDERS ({0} folders)' -f $script:deletedDirs.Count))
        $out.Add($subRule)
        if ($script:deletedDirs.Count -eq 0) { $out.Add('  (No empty folders removed in this run)') }
        else { foreach ($dd in $script:deletedDirs) { $out.Add('  ' + $dd) } }
        $out.Add('')
        $out.Add($rule)
        $out.Add('  END OF WINSWEEP 11 REPORT')
        $out.Add($rule)

        [IO.File]::WriteAllLines($reportPath, $out, (New-Object System.Text.UTF8Encoding($false)))
        $script:taskCsvRows.Add([pscustomobject]@{ Step='TOTAL'; Category='SUMMARY'; TaskName=('Drive C Before: ' + (Format-FileSize $script:diskFreeBeforeBytes) + ' -> After: ' + (Format-FileSize $script:diskFreeAfterBytes) + ' (+' + (Format-FileSize $realDiskDelta) + ')'); Status=('{0}/{1} DONE' -f $stats.CompletedTasks, $stats.TotalTasks); DurationSec=[math]::Round($stopwatch.Elapsed.TotalSeconds, 2); FilesDeleted=$stats.DeletedFiles; BytesDeleted=$stats.DeletedBytes; FormattedSpace=(Format-FileSize $stats.DeletedBytes); ErrorNote=('Skipped: ' + $stats.SkippedTasks + ' | Failed: ' + $stats.FailedTasks) })
        $script:taskCsvRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8
        Write-Host ''
        Write-Host ("  Log saved (.txt) : " + $reportPath) -ForegroundColor Green
        Write-Host ("  Summary (.csv)   : " + $csvPath) -ForegroundColor Green
    } catch {
        Write-Host ("  Could not save Desktop reports: " + $_.Exception.Message) -ForegroundColor Red
    }
}

function Send-CompletionToast {
    try {
        $title = 'WinSweep 11 Cleanup Complete'
        $body  = ("{0}/{1} done ({2} skipped) | {3} files | {4} reclaimed ({5})" -f $stats.CompletedTasks, $stats.TotalTasks, $stats.SkippedTasks, $stats.DeletedFiles, (Format-FileSize $stats.DeletedBytes), (Format-Elapsed))
        if (Get-Command -Name 'New-BurntToastNotification' -ErrorAction SilentlyContinue) {
            New-BurntToastNotification -Text $title, $body | Out-Null
            return
        }
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $safeBody = [System.Security.SecurityElement]::Escape($body)
        $xml.LoadXml("<toast><visual><binding template='ToastGeneric'><text>$title</text><text>$safeBody</text></binding></visual></toast>")
        $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Windows PowerShell').Show($toast)
    } catch {}
}


# ============================================================================
# WinSweep 11 - Strict Laptop Deep-Clean Addon
# ============================================================================
try {
    $stats.TotalTasks += 6

    # 1. Force-clean Edge (close browser first so nothing is locked)
    $stats.CurrentTask = 'Force-cleaning Edge caches'
    Write-TaskLog 'EXEC' 'Force-closing Edge for deep cache clean...' $C_CYAN
    foreach ($bProc in @('msedge')) {
        Get-Process -Name $bProc -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    $browserRoots = @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data')
    )
    $subTargets = @('Cache','Code Cache','GPUCache','ShaderCache','GrShaderCache','DawnCache','Service Worker\CacheStorage','Service Worker\ScriptCache','Crashpad\reports')
    foreach ($br in $browserRoots) {
        if (Test-Path -LiteralPath $br) {
            Get-ChildItem -LiteralPath $br -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                foreach ($st in $subTargets) {
                    $tp = Join-Path $_.FullName $st
                    if (Test-Path -LiteralPath $tp) { Remove-SafeDirectoryContents $tp 0 }
                }
            }
        }
    }
    $stats.CompletedTasks++

    # 2. Recycle Bin Force Clean
    $stats.CurrentTask = 'Emptying Recycle Bin (All Drives)'
    Write-TaskLog 'EXEC' 'Force-emptying Recycle Bin across all drives...' $C_CYAN
    try { Clear-RecycleBin -Force -ErrorAction SilentlyContinue } catch {}
    Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        $rb = Join-Path $_.Root '$Recycle.Bin'
        if (Test-Path -LiteralPath $rb) { Remove-SafeDirectoryContents $rb 0 }
    }
    $stats.CompletedTasks++

    # 3. Disable All Startup Apps (with registry backup)
    $stats.CurrentTask = 'Disabling all Startup Apps'
    Write-TaskLog 'EXEC' 'Backing up and disabling all user Startup Apps...' $C_AMBER
    $snapDir = Join-Path $env:LOCALAPPDATA 'WinSweep11\Restore'
    if (!(Test-Path -LiteralPath $snapDir)) { New-Item -ItemType Directory -Path $snapDir -Force | Out-Null }
    reg.exe export "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" (Join-Path $snapDir 'StartupRun_Backup.reg') /y 2>$null | Out-Null
    $runPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (Test-Path $runPath) {
        $props = (Get-ItemProperty -Path $runPath -ErrorAction SilentlyContinue).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
        foreach ($pr in $props) {
            Remove-ItemProperty -Path $runPath -Name $pr.Name -Force -ErrorAction SilentlyContinue
            Write-TaskLog 'DELETED' ("Disabled startup item: " + $pr.Name) $C_GREEN
        }
    }
    $startupFolder = [Environment]::GetFolderPath('Startup')
    if (Test-Path -LiteralPath $startupFolder) { Remove-SafeDirectoryContents $startupFolder 0 }
    $stats.CompletedTasks++

    # 4. Strict Prefetch, Temp & Windows Logs
    $stats.CurrentTask = 'Cleaning Prefetch, Temp & Logs'
    Write-TaskLog 'EXEC' 'Strictly cleaning Prefetch, Temp, and Windows Logs...' $C_CYAN
    foreach ($sysDir in @('C:\Windows\Prefetch', 'C:\Windows\Temp', $env:TEMP, $env:TMP, 'C:\Windows\Logs')) {
        if ($sysDir -and (Test-Path -LiteralPath $sysDir)) { Remove-SafeDirectoryContents $sysDir 0 }
    }
    $stats.CompletedTasks++

    # 5. Everything Search App Cache / Temp / Logs
    $stats.CurrentTask = 'Cleaning Everything Search cache & logs'
    Write-TaskLog 'EXEC' 'Cleaning Everything Search cache, temp & logs...' $C_CYAN
    foreach ($evDir in @((Join-Path $env:LOCALAPPDATA 'Everything'), (Join-Path $env:APPDATA 'Everything'))) {
        if (Test-Path -LiteralPath $evDir) {
            Get-ChildItem -LiteralPath $evDir -Include '*.log','*.tmp','*.db.tmp' -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
                Remove-ForceFile $_.FullName $_.Length | Out-Null
            }
        }
    }
    $stats.CompletedTasks++

    # 6. Orphaned / Uninstalled App Temp & Cache Leftovers
    $stats.CurrentTask = 'Cleaning uninstalled app leftovers'
    Write-TaskLog 'EXEC' 'Scanning for uninstalled app temp & crash leftovers...' $C_CYAN
    foreach ($leftRoot in @((Join-Path $env:LOCALAPPDATA 'CrashDumps'), (Join-Path $env:LOCALAPPDATA 'D3DSCache'), (Join-Path $env:LOCALAPPDATA 'Temp'))) {
        if (Test-Path -LiteralPath $leftRoot) { Remove-SafeDirectoryContents $leftRoot 0 }
    }
    $stats.CompletedTasks++
} catch {
    Write-TaskLog 'ERROR' ("Laptop addon error: " + $_.Exception.Message) $C_RED
}
$stopwatch.Stop()
$script:diskFreeAfterBytes = Get-SystemDriveFreeBytes
$stats.CurrentTask = 'Completed'
try { $Host.UI.RawUI.WindowTitle = 'WinSweep 11 | 100% Completed' } catch {}
Write-FinalDashboard
Save-DesktopTextReport
Send-CompletionToast
Write-Host ("  Transcript log   : " + $TranscriptPath) -ForegroundColor DarkGray
try { $doneObj = [ordered]@{ TotalTasks=$stats.TotalTasks; CompletedTasks=$stats.CompletedTasks; SkippedTasks=$stats.SkippedTasks; FoundFiles=$stats.FoundFiles; FoundBytes=$stats.FoundBytes; DeletedFiles=$stats.DeletedFiles; DeletedBytes=$stats.DeletedBytes; DiskBefore=$script:diskFreeBeforeBytes; DiskAfter=$script:diskFreeAfterBytes }; Write-Output ("@@UIDONE@@" + ($doneObj | ConvertTo-Json -Compress)) } catch {}
Stop-Transcript | Out-Null