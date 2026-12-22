# ============================================================================
# WinSweep 11 - Safe Application Uninstaller & Artifact Scanner Module
# ============================================================================

Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue

$script:IconCache = @{}
function Get-AppRealIcon([string]$IconPathRaw, [string]$InstallLocation, [string]$UninstallString) {
    $candidates = New-Object 'System.Collections.Generic.List[string]'
    if ($IconPathRaw) {
        $ic = $IconPathRaw.Split(',')[0].Trim().Trim('"')
        if ($ic) { $candidates.Add($ic) }
    }
    if ($InstallLocation -and (Test-Path -LiteralPath $InstallLocation)) {
        $exe = Get-ChildItem -LiteralPath $InstallLocation -Filter '*.exe' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike '*unins*' -and $_.Name -notlike '*setup*' -and $_.Name -notlike '*update*' } |
            Sort-Object Length -Descending | Select-Object -First 1
        if ($exe) { $candidates.Add($exe.FullName) }
    }
    if ($UninstallString -and $UninstallString -match '^"([^"]+\.exe)"') {
        $candidates.Add($matches[1])
    }
    foreach ($c in $candidates) {
        if (-not (Test-Path -LiteralPath $c)) { continue }
        if ($script:IconCache.ContainsKey($c)) { return $script:IconCache[$c] }
        try {
            $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($c)
            if ($null -ne $icon) {
                $bs = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon(
                    $icon.Handle,
                    [System.Windows.Int32Rect]::Empty,
                    [System.Windows.Media.Imaging.BitmapSizeOptions]::FromWidthAndHeight(32, 32)
                )
                $bs.Freeze()
                $icon.Dispose()
                $script:IconCache[$c] = $bs
                return $bs
            }
        } catch { }
    }
    return $null
}

$script:UninstBadgePalette = @(
    '#0284C7', '#10B981', '#F59E0B', '#6366F1', '#E11D48',
    '#0EA5E9', '#14B8A6', '#8B5CF6', '#EC4899', '#EA580C', '#1A73E8'
)

function Format-UninstSize([int64]$Bytes) {
    if ($Bytes -le 0) { return '—' }
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function Format-UninstDate([string]$RawDate) {
    if ([string]::IsNullOrWhiteSpace($RawDate)) { return '—' }
    $d = $RawDate.Trim()
    if ($d -match '^(\d{4})(\d{2})(\d{2})$') {
        try {
            $dt = [datetime]::new([int]$matches[1], [int]$matches[2], [int]$matches[3])
            return $dt.ToString('MMM dd, yyyy')
        } catch { }
    }
    return $d
}

function Get-BadgeColor([string]$Name) {
    $sum = 0
    foreach ($ch in $Name.ToCharArray()) { $sum += [int]$ch }
    return $script:UninstBadgePalette[$sum % $script:UninstBadgePalette.Count]
}

function Get-AppRiskRating([string]$Name, [string]$Publisher, [string]$Source) {
    $n = "$Name $Publisher"
    if ($n -match 'Brave|Windows|Microsoft Visual C\+\+|Microsoft \.NET|Driver|Realtek|Intel|NVIDIA|AMD|Ryzen|Defender|WebView2|Runtime|Security|System|SDK|Service') {
        return [pscustomobject]@{ Level = 'High Risk'; Bg = '#FEE2E2'; Fg = '#DC2626' }
    }
    if ($Source -eq 'MSI' -or $n -match 'Git|Python|Node|Java|Docker|Visual Studio|VS Code|OpenCode|Antigravity|Chrome|Firefox|Edge|Steam|PowerShell') {
        return [pscustomobject]@{ Level = 'Moderate'; Bg = '#FEF3C7'; Fg = '#B45309' }
    }
    return [pscustomobject]@{ Level = 'Safe'; Bg = '#DCFCE7'; Fg = '#15803D' }
}

function Get-AppInitials([string]$Name) {
    $clean = ($Name -replace '[^A-Za-z0-9 ]', ' ').Trim()
    $parts = $clean -split '\s+' | Where-Object { $_.Length -gt 0 }
    if ($parts.Count -ge 2) { return ($parts[0].Substring(0,1) + $parts[1].Substring(0,1)).ToUpper() }
    if ($clean.Length -ge 2) { return $clean.Substring(0,2).ToUpper() }
    if ($clean.Length -eq 1) { return $clean.ToUpper() }
    return 'AP'
}

function Test-SafeDeletePath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    } catch { return $false }
    if ($full.Length -lt 10) { return $false }
    if ($full -match '^[A-Za-z]:$') { return $false }

    $blocked = @(
        'C:\Windows',
        'C:\Windows\System32',
        'C:\Windows\SysWOW64',
        'C:\Program Files',
        'C:\Program Files (x86)',
        'C:\ProgramData',
        'C:\Users',
        $env:USERPROFILE,
        $env:APPDATA,
        $env:LOCALAPPDATA,
        $env:TEMP,
        [Environment]::GetFolderPath('Desktop'),
        [Environment]::GetFolderPath('MyDocuments'),
        [Environment]::GetFolderPath('MyPictures'),
        [Environment]::GetFolderPath('MyMusic'),
        [Environment]::GetFolderPath('MyVideos'),
        (Join-Path $env:USERPROFILE 'Downloads')
    )
    foreach ($b in $blocked) {
        if ([string]::IsNullOrWhiteSpace($b)) { continue }
        $bf = [IO.Path]::GetFullPath($b).TrimEnd('\')
        if ($full.Equals($bf, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    # Protect Brave Browser user data explicitly
    if ($full -like '*\BraveSoftware*' -or $full -like '*\Brave-Browser*') { return $false }
    return $true
}

function Get-RunningProcessSnapshot {
    $map = @()
    try {
        $procs = Get-Process -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            $pPath = ''
            try { $pPath = $p.Path } catch { }
            $map += [pscustomobject]@{
                Id   = $p.Id
                Name = $p.ProcessName
                Path = if ($pPath) { $pPath } else { '' }
            }
        }
    } catch { }
    return $map
}

function Get-InstalledAppsList {
    $procSnap = Get-RunningProcessSnapshot
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $apps = New-Object 'System.Collections.Generic.List[object]'

    $regRoots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )

    foreach ($root in $regRoots) {
        $items = Get-ItemProperty -Path $root -ErrorAction SilentlyContinue
        foreach ($it in $items) {
            $name = [string]$it.DisplayName
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            $name = $name.Trim()
            if ($it.SystemComponent -eq 1) { continue }
            $uninst = [string]$it.UninstallString
            if ([string]::IsNullOrWhiteSpace($uninst)) { continue }

            $pub = if ($it.Publisher) { ([string]$it.Publisher).Trim() } else { 'Unknown Publisher' }
            $ver = if ($it.DisplayVersion) { ([string]$it.DisplayVersion).Trim() } else { '—' }
            $keyId = "$name|$ver|$pub"
            if (-not $seen.Add($keyId)) { continue }

            $sizeBytes = [int64]0
            if ($it.EstimatedSize -and [int64]$it.EstimatedSize -gt 0) {
                $sizeBytes = [int64]$it.EstimatedSize * 1024
            }

            $instLoc = ''
            if ($it.InstallLocation) {
                $instLoc = ([string]$it.InstallLocation).Trim().Trim('"').TrimEnd('\')
            }
            if ([string]::IsNullOrWhiteSpace($instLoc) -and $it.DisplayIcon) {
                $iconRaw = ([string]$it.DisplayIcon).Split(',')[0].Trim().Trim('"')
                if ($iconRaw -match '\.(exe|dll|ico)$' -and (Test-Path -LiteralPath $iconRaw)) {
                    $instLoc = Split-Path -Parent $iconRaw
                }
            }

            $source = if ($uninst -match 'msiexec') { 'MSI' } else { 'Native' }
            $dateSort = if ($it.InstallDate -match '^\d{8}$') { [int]$it.InstallDate } else { 0 }

            # Detect running processes belonging to this app
            $runList = New-Object 'System.Collections.Generic.List[object]'
            $nameToken = ($name -split '[\s\-\(\)]+')[0]
            foreach ($pr in $procSnap) {
                $hit = $false
                if ($instLoc -and $instLoc.Length -gt 6 -and $pr.Path -and $pr.Path.StartsWith($instLoc, [StringComparison]::OrdinalIgnoreCase)) {
                    $hit = $true
                } elseif ($nameToken.Length -ge 4 -and $pr.Name.Equals($nameToken, [StringComparison]::OrdinalIgnoreCase)) {
                    $hit = $true
                }
                if ($hit) { $runList.Add($pr) }
            }

            $realIcon = Get-AppRealIcon ([string]$it.DisplayIcon) $instLoc $uninst
            $risk = Get-AppRiskRating $name $pub $source
            $apps.Add([pscustomobject]@{
                IsSelected      = $false
                Name            = $name
                Initials        = (Get-AppInitials $name)
                BadgeColor      = (Get-BadgeColor $name)
                IconImage       = $realIcon
                HasRealIcon     = ($null -ne $realIcon)
                HasNoIcon       = ($null -eq $realIcon)
                RiskLevel       = $risk.Level
                RiskBg          = $risk.Bg
                RiskFg          = $risk.Fg
                Publisher       = $pub
                Version         = $ver
                InstallDateRaw  = [string]$it.InstallDate
                DateSort        = $dateSort
                InstallDateText = (Format-UninstDate ([string]$it.InstallDate))
                SizeBytes       = $sizeBytes
                SizeText        = (Format-UninstSize $sizeBytes)
                InstallLocation = $instLoc
                UninstallString = $uninst
                QuietUninstall  = [string]$it.QuietUninstallString
                RegistryPath    = [string]$it.PSPath
                Source          = $source
                PackageFullName = ''
                IsRunning       = ($runList.Count -gt 0)
                RunningCount    = $runList.Count
                RunningSummary  = if ($runList.Count -gt 0) { "$($runList.Count) running process - $($runList[0].Name).exe" } else { '' }
                RunningPids     = @($runList | ForEach-Object { $_.Id })
                MetaBadge       = if ($runList.Count -gt 0) { "$source  ·  Running" } else { $source }
                IsProtected     = ($name -like '*Brave*')
            })
        }
    }

    # Include non-framework Windows Store / AppX apps (excluding core Microsoft system shells)
    try {
        $appxList = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object {
            -not $_.IsFramework -and -not $_.NonRemovable -and $_.SignatureKind -ne 'System' -and
            $_.Name -notlike 'Microsoft.Windows.*' -and $_.Name -notlike 'Microsoft.NET.*' -and
            $_.Name -notlike 'Microsoft.VCLibs*' -and $_.Name -notlike 'Microsoft.UI.*'
        }
        foreach ($ax in $appxList) {
            $friendly = ($ax.Name -replace '^Microsoft\.', '' -replace '\.', ' ').Trim()
            if ([string]::IsNullOrWhiteSpace($friendly)) { continue }
            $keyId = "APPX|$($ax.Name)"
            if (-not $seen.Add($keyId)) { continue }

            $pub = if ($ax.Publisher -match 'CN=([^,]+)') { $matches[1] } else { 'Microsoft Store' }
            $risk = Get-AppRiskRating $friendly $pub 'Store App'
            $apps.Add([pscustomobject]@{
                IsSelected      = $false
                Name            = $friendly
                Initials        = (Get-AppInitials $friendly)
                BadgeColor      = (Get-BadgeColor $friendly)
                IconImage       = $null
                HasRealIcon     = $false
                HasNoIcon       = $true
                RiskLevel       = $risk.Level
                RiskBg          = $risk.Bg
                RiskFg          = $risk.Fg
                Publisher       = $pub
                Version         = [string]$ax.Version
                InstallDateRaw  = ''
                DateSort        = 0
                InstallDateText = '—'
                SizeBytes       = [int64]0
                SizeText        = 'Store'
                InstallLocation = [string]$ax.InstallLocation
                UninstallString = "APPX:$($ax.PackageFullName)"
                QuietUninstall  = ''
                RegistryPath    = ''
                Source          = 'Store App'
                PackageFullName = [string]$ax.PackageFullName
                IsRunning       = $false
                RunningCount    = 0
                RunningSummary  = ''
                RunningPids     = @()
                MetaBadge       = 'Store App'
                IsProtected     = $false
            })
        }
    } catch { }

    return @($apps | Sort-Object -Property SizeBytes -Descending)
}

function Get-FolderStatsSafe([string]$FolderPath, [int]$MaxFiles = 400) {
    $bytes = [int64]0
    $count = 0
    if ([string]::IsNullOrWhiteSpace($FolderPath) -or !(Test-Path -LiteralPath $FolderPath)) {
        return [pscustomobject]@{ Bytes = 0; Count = 0 }
    }
    try {
        $files = Get-ChildItem -LiteralPath $FolderPath -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First $MaxFiles
        foreach ($f in $files) {
            $bytes += $f.Length
            $count++
        }
    } catch { }
    return [pscustomobject]@{ Bytes = $bytes; Count = $count }
}

function Get-AppArtifactTree([object]$App) {
    $groups = New-Object 'System.Collections.Generic.List[object]'
    if ($null -eq $App) { return $groups }
    $seenDirs = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

    $safeToken = ($App.Name -replace '[^A-Za-z0-9 ]', ' ').Trim()
    $firstWord = ($safeToken -split '\s+' | Where-Object { $_.Length -ge 4 } | Select-Object -First 1)

    function Add-FolderNode([string]$DirPath, [string]$Label, [string]$GroupName, [int]$MaxChildren = 12) {
        if ([string]::IsNullOrWhiteSpace($DirPath) -or !(Test-Path -LiteralPath $DirPath)) { return }
        if (-not (Test-SafeDeletePath $DirPath)) { return }
        if (-not $seenDirs.Add($DirPath.TrimEnd('\'))) { return }

        $st = Get-FolderStatsSafe $DirPath 400
        $children = New-Object 'System.Collections.Generic.List[object]'
        try {
            $topFiles = Get-ChildItem -LiteralPath $DirPath -File -ErrorAction SilentlyContinue |
                Sort-Object Length -Descending | Select-Object -First $MaxChildren
            foreach ($tf in $topFiles) {
                $ext = $tf.Extension.ToLower()
                $iconTag = switch ($ext) {
                    '.exe' { 'EXE' }
                    '.dll' { 'DLL' }
                    '.pf'  { 'PF' }
                    '.log' { 'LOG' }
                    default { if ($ext -match '\.(json|ini|xml|cfg|config|yaml|toml)$') { 'CFG' } else { 'FILE' } }
                }
                $children.Add([pscustomobject]@{
                    IsChecked   = $true
                    Icon        = $iconTag
                    Name        = $tf.Name
                    KindText    = "$($ext.TrimStart('.').ToUpper()) · File"
                    Path        = $tf.FullName
                    SizeBytes   = [int64]$tf.Length
                    SizeText    = (Format-UninstSize $tf.Length)
                    FilterGroup = $GroupName
                    FileCount   = 1
                    IsFolder    = $false
                    Children    = @()
                })
            }
        } catch { }

        $groups.Add([pscustomobject]@{
            IsChecked   = $true
            Icon        = 'DIR'
            Name        = (Split-Path -Leaf $DirPath)
            KindText    = "$Label · $($st.Count) files"
            Path        = $DirPath
            SizeBytes   = $st.Bytes
            SizeText    = (Format-UninstSize $st.Bytes)
            FilterGroup = $GroupName
            FileCount   = $st.Count
            IsFolder    = $true
            Children    = $children
        })
    }

    # 1. Primary Installation Folder
    if ($App.InstallLocation) {
        Add-FolderNode $App.InstallLocation 'Install Folder' 'Installation' 14
    }

    # 2. Multi-drive deep scan (C:, D:, E:, etc.)
    if ($firstWord -and $firstWord.Length -ge 4) {
        $roots = New-Object 'System.Collections.Generic.List[object]'
        $roots.Add(@{ Path = 'C:\Program Files';       Label = 'Program Files';       Group = 'Installation' })
        $roots.Add(@{ Path = 'C:\Program Files (x86)'; Label = 'Program Files (x86)'; Group = 'Installation' })
        $roots.Add(@{ Path = 'C:\ProgramData';         Label = 'ProgramData';         Group = 'Cache' })
        $roots.Add(@{ Path = $env:APPDATA;             Label = 'Users / Roaming';     Group = 'Config' })
        $roots.Add(@{ Path = $env:LOCALAPPDATA;        Label = 'Users / Local';       Group = 'Cache' })
        $roots.Add(@{ Path = (Join-Path $env:LOCALAPPDATA 'Programs'); Label = 'Users / Programs'; Group = 'Installation' })
        $roots.Add(@{ Path = $env:TEMP;                Label = 'Temp';                Group = 'Cache' })
        $roots.Add(@{ Path = 'C:\Windows\Temp';        Label = 'Windows / Temp';      Group = 'Cache' })

        # Add other ready fixed drives (D:\, E:\, etc.)
        try {
            $drives = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
                Where-Object { $_.Free -ne $null -and $_.Root -ne 'C:\' -and $_.Name.Length -eq 1 }
            foreach ($d in $drives) {
                $r = $d.Root
                $roots.Add(@{ Path = $r; Label = "Drive $($d.Name):"; Group = 'Installation' })
                $roots.Add(@{ Path = (Join-Path $r 'Program Files'); Label = "$($d.Name):\Program Files"; Group = 'Installation' })
                $roots.Add(@{ Path = (Join-Path $r 'Program Files (x86)'); Label = "$($d.Name):\Program Files (x86)"; Group = 'Installation' })
                $roots.Add(@{ Path = (Join-Path $r 'Apps'); Label = "$($d.Name):\Apps"; Group = 'Installation' })
                $roots.Add(@{ Path = (Join-Path $r 'Games'); Label = "$($d.Name):\Games"; Group = 'Installation' })
            }
        } catch { }

        foreach ($sr in $roots) {
            if ([string]::IsNullOrWhiteSpace($sr.Path) -or !(Test-Path -LiteralPath $sr.Path)) { continue }
            try {
                $matches = Get-ChildItem -LiteralPath $sr.Path -Directory -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -like "*$firstWord*" } |
                    Select-Object -First 3
                foreach ($m in $matches) {
                    Add-FolderNode $m.FullName $sr.Label $sr.Group 8
                }
            } catch { }
        }

        # Windows Prefetch (*.pf) matches
        try {
            $pfDir = 'C:\Windows\Prefetch'
            if (Test-Path -LiteralPath $pfDir) {
                $pfs = Get-ChildItem -LiteralPath $pfDir -Filter "*$firstWord*.pf" -File -ErrorAction SilentlyContinue | Select-Object -First 5
                if ($pfs) {
                    $pfChildren = @()
                    $pfBytes = [int64]0
                    foreach ($pf in $pfs) {
                        $pfBytes += $pf.Length
                        $pfChildren += [pscustomobject]@{
                            IsChecked = $true; Icon = 'PF'; Name = $pf.Name
                            KindText = 'Windows Prefetch'; Path = $pf.FullName
                            SizeBytes = [int64]$pf.Length; SizeText = (Format-UninstSize $pf.Length)
                            FilterGroup = 'Cache'; FileCount = 1; IsFolder = $false; Children = @()
                        }
                    }
                    $groups.Add([pscustomobject]@{
                        IsChecked = $true; Icon = 'DIR'; Name = 'Windows\Prefetch'
                        KindText = "Windows Prefetch · $($pfs.Count) files"; Path = $pfDir
                        SizeBytes = $pfBytes; SizeText = (Format-UninstSize $pfBytes)
                        FilterGroup = 'Cache'; FileCount = $pfs.Count; IsFolder = $true; Children = $pfChildren
                    })
                }
            }
        } catch { }
    }

    # 3. Registry Entry + Deep Leftover Registry Keys (like Revo Uninstaller)
    if (-not [string]::IsNullOrWhiteSpace($App.RegistryPath) -and (Test-Path -LiteralPath $App.RegistryPath)) {
        $dispReg = $App.RegistryPath -replace '^Microsoft\.PowerShell\.Core\\Registry::', ''
        $regChildren = New-Object 'System.Collections.Generic.List[object]'
        try {
            $rp = Get-ItemProperty -LiteralPath $App.RegistryPath -ErrorAction SilentlyContinue
            if ($rp) {
                foreach ($prop in $rp.PSObject.Properties) {
                    if ($prop.Name -match '^PS(Path|ParentPath|ChildName|Drive|Provider)$') { continue }
                    $regChildren.Add([pscustomobject]@{
                        IsChecked = $true; Icon = 'REG'; Name = "$($prop.Name) = $($prop.Value)"
                        KindText = 'Registry Value'; Path = "$dispReg\$($prop.Name)"
                        SizeBytes = [int64]0; SizeText = 'Value'; FilterGroup = 'Installation'
                        FileCount = 1; IsFolder = $false; Children = @()
                    })
                }
            }
        } catch { }
        $groups.Add([pscustomobject]@{
            IsChecked   = $true
            Icon        = 'REG'
            Name        = (Split-Path -Leaf $dispReg)
            KindText    = "Uninstall Key · $($regChildren.Count) values"
            Path        = $dispReg
            SizeBytes   = [int64]0
            SizeText    = "$($regChildren.Count) vals"
            FilterGroup = 'Installation'
            FileCount   = $regChildren.Count
            IsFolder    = $true
            Children    = $regChildren
        })
    }

    # Scan HKCU/HKLM FeatureUsage, MuiCache, AppCompatFlags, Classes matching app token
    if ($firstWord -and $firstWord.Length -ge 4) {
        $extraRegKeys = @(
            @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FeatureUsage\AppLaunch'; Label = 'FeatureUsage\AppLaunch' },
            @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FeatureUsage\AppSwitched'; Label = 'FeatureUsage\AppSwitched' },
            @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FeatureUsage\ShowJumpView'; Label = 'FeatureUsage\ShowJumpView' },
            @{ Path = 'HKCU:\SOFTWARE\Classes\Local Settings\Software\Microsoft\Windows\Shell\MuiCache'; Label = 'MuiCache' },
            @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Compatibility Assistant\Store'; Label = 'AppCompatFlags\Store' }
        )
        foreach ($rk in $extraRegKeys) {
            if (!(Test-Path -LiteralPath $rk.Path)) { continue }
            $rkChildren = New-Object 'System.Collections.Generic.List[object]'
            try {
                $props = Get-ItemProperty -LiteralPath $rk.Path -ErrorAction SilentlyContinue
                if ($props) {
                    foreach ($prop in $props.PSObject.Properties) {
                        if ($prop.Name -match '^PS(Path|ParentPath|ChildName|Drive|Provider)$') { continue }
                        if ($prop.Name -like "*$firstWord*") {
                            $rkChildren.Add([pscustomobject]@{
                                IsChecked = $true; Icon = 'REG'; Name = $prop.Name
                                KindText = 'Registry Value'; Path = "$($rk.Path)\$($prop.Name)"
                                SizeBytes = [int64]0; SizeText = 'Value'; FilterGroup = 'Installation'
                                FileCount = 1; IsFolder = $false; Children = @()
                            })
                        }
                    }
                }
            } catch { }
            if ($rkChildren.Count -gt 0) {
                $groups.Add([pscustomobject]@{
                    IsChecked = $true; Icon = 'REG'; Name = $rk.Label
                    KindText = "HKCU Leftover · $($rkChildren.Count) values"; Path = $rk.Path
                    SizeBytes = [int64]0; SizeText = "$($rkChildren.Count) vals"; FilterGroup = 'Installation'
                    FileCount = $rkChildren.Count; IsFolder = $true; Children = $rkChildren
                })
            }
        }
    }

    return $groups
}

function Stop-AppRunningProcesses([object]$App) {
    if ($null -eq $App -or -not $App.RunningPids) { return 0 }
    $stopped = 0
    foreach ($pidVal in $App.RunningPids) {
        try {
            $p = Get-Process -Id $pidVal -ErrorAction SilentlyContinue
            if ($null -ne $p) {
                try { $null = $p.CloseMainWindow() } catch { }
                Start-Sleep -Milliseconds 350
                if (-not $p.HasExited) {
                    Stop-Process -Id $pidVal -Force -ErrorAction SilentlyContinue
                }
                $stopped++
            }
        } catch { }
    }
    return $stopped
}

function Invoke-AppUninstallAction([object]$App, [bool]$Deep, [object[]]$CheckedArtifacts) {
    $result = [pscustomobject]@{ Success = $false; Message = ''; RemovedCount = 0 }
    if ($null -eq $App) { $result.Message = 'No application selected.'; return $result }
    if ($App.IsProtected) {
        $result.Message = "$($App.Name) is marked Protected in WinSweep 11 and will not be removed."
        return $result
    }

    try {
        if ($App.Source -eq 'Store App' -and $App.PackageFullName) {
            Remove-AppxPackage -Package $App.PackageFullName -ErrorAction Stop
        } elseif ($App.Source -eq 'MSI' -and $App.UninstallString -match '(\{[A-Fa-f0-9\-]{36}\})') {
            $guid = $matches[1]
            $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList "/x $guid" -Wait -PassThru
            if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010 -and $proc.ExitCode -ne 1605) {
                $result.Message = "MSI uninstaller exited with code $($proc.ExitCode)."
                return $result
            }
        } else {
            $cmd = $App.UninstallString.Trim()
            if ($cmd -match '^"([^"]+)"\s*(.*)$') {
                $exe = $matches[1]; $arg = $matches[2]
                if ($arg) { Start-Process -FilePath $exe -ArgumentList $arg -Wait | Out-Null }
                else { Start-Process -FilePath $exe -Wait | Out-Null }
            } elseif ($cmd -match '^([^\s]+\.exe)\s*(.*)$') {
                $exe = $matches[1]; $arg = $matches[2]
                if ($arg) { Start-Process -FilePath $exe -ArgumentList $arg -Wait | Out-Null }
                else { Start-Process -FilePath $exe -Wait | Out-Null }
            } else {
                Start-Process -FilePath 'cmd.exe' -ArgumentList "/c $cmd" -Wait | Out-Null
            }
        }
        $result.Success = $true
    } catch {
        $result.Message = "Uninstall failed: $($_.Exception.Message)"
        return $result
    }

    if ($Deep -and $CheckedArtifacts) {
        foreach ($art in $CheckedArtifacts) {
            if (-not $art.IsChecked) { continue }
            if ($art.Icon -eq 'REG' -and $App.RegistryPath -and (Test-Path -LiteralPath $App.RegistryPath)) {
                try { Remove-Item -LiteralPath $App.RegistryPath -Recurse -Force -ErrorAction Stop; $result.RemovedCount++ } catch { }
            } elseif ($art.Path -and (Test-SafeDeletePath $art.Path) -and (Test-Path -LiteralPath $art.Path)) {
                try { Remove-Item -LiteralPath $art.Path -Recurse -Force -ErrorAction Stop; $result.RemovedCount++ } catch { }
            }
        }
    }

    $result.Message = if ($Deep) {
        "Deep uninstalled $($App.Name) ($($result.RemovedCount) verified leftovers removed)."
    } else {
        "Finished uninstalling $($App.Name)."
    }
    return $result
}
