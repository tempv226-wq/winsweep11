# ============================================================================
# WinSweep 11 - Updates, Drivers, Store Apps & Maintenance Runner
# ============================================================================
param(
    [int]$RunId = 0,
    [string]$Category = '',
    [switch]$RunAll,
    [switch]$AllowAutoReboot
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$SkipFlag = Join-Path $env:TEMP 'WinSweep11_Updates_Skip.flag'
$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$AllCommands = @(
    # 1. Windows Update
    [pscustomobject]@{ Id = 1;  Category = 'Windows Update'; Command = 'start ms-settings:windowsupdate';                           Kind = 'gui';    Admin = $false; Note = 'Opens Windows Update settings' }
    [pscustomobject]@{ Id = 2;  Category = 'Windows Update'; Command = 'UsoClient StartScan';                                       Kind = 'exe';    Admin = $true;  Note = 'Triggers update scan' }
    [pscustomobject]@{ Id = 3;  Category = 'Windows Update'; Command = 'UsoClient StartDownload';                                   Kind = 'exe';    Admin = $true;  Note = 'Starts downloading pending updates' }
    [pscustomobject]@{ Id = 4;  Category = 'Windows Update'; Command = 'UsoClient StartInstall';                                    Kind = 'exe';    Admin = $true;  Note = 'Starts installing downloaded updates' }
    [pscustomobject]@{ Id = 5;  Category = 'Windows Update'; Command = 'Get-WindowsUpdate';                                         Kind = 'pswu';   Admin = $true;  Note = 'Requires PSWindowsUpdate module' }
    [pscustomobject]@{ Id = 6;  Category = 'Windows Update'; Command = 'Install-WindowsUpdate -AcceptAll -AutoReboot';              Kind = 'pswu';   Admin = $true;  Note = 'Requires PSWindowsUpdate; AutoReboot guarded' }

    # 2. Windows Store Apps
    [pscustomobject]@{ Id = 7;  Category = 'Windows Store Apps'; Command = 'winget upgrade --all';                                  Kind = 'winget'; Admin = $false; Note = 'Supported apps only' }
    [pscustomobject]@{ Id = 8;  Category = 'Windows Store Apps'; Command = 'winget upgrade --all --include-unknown';                Kind = 'winget'; Admin = $false; Note = 'Includes unknown versions' }
    [pscustomobject]@{ Id = 9;  Category = 'Windows Store Apps'; Command = 'winget source update';                                  Kind = 'winget'; Admin = $false; Note = 'Refreshes winget catalog' }
    [pscustomobject]@{ Id = 10; Category = 'Windows Store Apps'; Command = 'wsreset.exe';                                           Kind = 'gui';    Admin = $false; Note = 'Resets Microsoft Store cache' }
    [pscustomobject]@{ Id = 11; Category = 'Windows Store Apps'; Command = 'Get-AppxPackage -AllUsers | Where-Object {$_.IsFramework -eq $false}'; Kind = 'ps'; Admin = $true; Note = 'Lists non-framework Appx packages' }
    [pscustomobject]@{ Id = 12; Category = 'Windows Store Apps'; Command = 'winget list';                                           Kind = 'winget'; Admin = $false; Note = 'Lists installed packages' }

    # 3. Device Drivers
    [pscustomobject]@{ Id = 13; Category = 'Device Drivers'; Command = 'pnputil /scan-devices';                                     Kind = 'exe';    Admin = $true;  Note = 'Scans hardware for driver changes' }
    [pscustomobject]@{ Id = 14; Category = 'Device Drivers'; Command = 'pnputil /enum-drivers';                                     Kind = 'exe';    Admin = $true;  Note = 'Lists 3rd-party driver packages' }
    [pscustomobject]@{ Id = 15; Category = 'Device Drivers'; Command = 'Get-CimInstance Win32_PnPSignedDriver';                     Kind = 'ps';     Admin = $false; Note = 'Lists signed PnP drivers' }
    [pscustomobject]@{ Id = 16; Category = 'Device Drivers'; Command = 'Get-WindowsDriver -Online -All';                            Kind = 'ps';     Admin = $true;  Note = 'Lists online driver store entries' }
    [pscustomobject]@{ Id = 17; Category = 'Device Drivers'; Command = 'winget upgrade --all';                                      Kind = 'winget'; Admin = $false; Note = 'Supported driver/tool apps' }
    [pscustomobject]@{ Id = 18; Category = 'Device Drivers'; Command = 'Start-Process devmgmt.msc';                                 Kind = 'gui';    Admin = $false; Note = 'Opens Device Manager' }

    # 4. Windows Optional Features
    [pscustomobject]@{ Id = 19; Category = 'Windows Optional Features'; Command = 'DISM /Online /Get-Features /Format:Table';       Kind = 'exe';    Admin = $true;  Note = 'Lists Windows features table' }
    [pscustomobject]@{ Id = 20; Category = 'Windows Optional Features'; Command = 'Get-WindowsOptionalFeature -Online';             Kind = 'ps';     Admin = $true;  Note = 'PowerShell feature status list' }
    [pscustomobject]@{ Id = 21; Category = 'Windows Optional Features'; Command = 'DISM /Online /Cleanup-Image /RestoreHealth';     Kind = 'exe';    Admin = $true;  Note = 'Repairs Windows component store' }
    [pscustomobject]@{ Id = 22; Category = 'Windows Optional Features'; Command = 'sfc /scannow';                                   Kind = 'exe';    Admin = $true;  Note = 'Checks & repairs system files' }

    # 5. Windows Security & Defender
    [pscustomobject]@{ Id = 23; Category = 'Windows Security & Defender'; Command = 'Update-MpSignature';                           Kind = 'ps';     Admin = $true;  Note = 'Updates Defender definitions' }
    [pscustomobject]@{ Id = 24; Category = 'Windows Security & Defender'; Command = 'Start-MpScan -ScanType QuickScan';             Kind = 'ps';     Admin = $false; Note = 'Runs Defender Quick Scan' }
    [pscustomobject]@{ Id = 25; Category = 'Windows Security & Defender'; Command = 'Get-MpComputerStatus';                         Kind = 'ps';     Admin = $false; Note = 'Shows Defender health & signatures' }

    # 6. Windows System Updates & Maintenance
    [pscustomobject]@{ Id = 26; Category = 'Windows System Updates & Maintenance'; Command = 'chkdsk C: /scan';                     Kind = 'exe';    Admin = $true;  Note = 'Online NTFS health scan' }
    [pscustomobject]@{ Id = 27; Category = 'Windows System Updates & Maintenance'; Command = 'DISM /Online /Cleanup-Image /StartComponentCleanup'; Kind = 'exe'; Admin = $true; Note = 'Cleans superseded WinSxS components' }
    [pscustomobject]@{ Id = 28; Category = 'Windows System Updates & Maintenance'; Command = 'cleanmgr /verylowdisk';               Kind = 'gui';    Admin = $true;  Note = 'Runs Disk Cleanup utility' }
    [pscustomobject]@{ Id = 29; Category = 'Windows System Updates & Maintenance'; Command = 'defrag C: /O';                        Kind = 'exe';    Admin = $true;  Note = 'Optimizes C: drive (TRIM/defrag)' }

    # 7. Check Windows Version & Build
    [pscustomobject]@{ Id = 30; Category = 'Check Windows Version & Build'; Command = 'winver';                                     Kind = 'gui';    Admin = $false; Note = 'Opens About Windows dialog' }
    [pscustomobject]@{ Id = 31; Category = 'Check Windows Version & Build'; Command = 'systeminfo';                                 Kind = 'exe';    Admin = $false; Note = 'Prints OS & hardware info' }
    [pscustomobject]@{ Id = 32; Category = 'Check Windows Version & Build'; Command = 'Get-ComputerInfo';                           Kind = 'ps';     Admin = $false; Note = 'Summarizes Windows build & hardware' }
)

function Emit-UpdEvent([hashtable]$Obj) {
    try { Write-Output ('@@UPD@@' + ($Obj | ConvertTo-Json -Compress)) } catch {}
}

function Run-SingleUpdateCommand($Item) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $id = $Item.Id
    $cmdText = $Item.Command

    if (Test-Path -LiteralPath $SkipFlag) {
        Remove-Item -LiteralPath $SkipFlag -Force -ErrorAction SilentlyContinue
        Emit-UpdEvent @{ ev = 'skip'; id = $id; ms = 0; note = 'Skipped by user' }
        Write-Output ("[SKIP] {0}" -f $cmdText)
        return
    }

    Emit-UpdEvent @{ ev = 'start'; id = $id; cat = $Item.Category; cmd = $cmdText }
    Write-Output ''
    Write-Output ("$ {0}" -f $cmdText)

    try {
        if ($Item.Admin -and -not $IsAdmin) {
            $sw.Stop()
            $msg = 'Administrator privileges required — relaunch WinSweep 11 as Administrator.'
            Write-Output ("[SKIP] {0}" -f $msg)
            Emit-UpdEvent @{ ev = 'skip'; id = $id; ms = [int64]$sw.ElapsedMilliseconds; note = 'Requires Admin' }
            return
        }

        if ($Item.Kind -eq 'pswu') {
            if (-not (Get-Module -ListAvailable -Name PSWindowsUpdate)) {
                $sw.Stop()
                $msg = 'PSWindowsUpdate module not installed. Run: Install-Module PSWindowsUpdate -Force'
                Write-Output ("[SKIP] {0}" -f $msg)
                Emit-UpdEvent @{ ev = 'skip'; id = $id; ms = [int64]$sw.ElapsedMilliseconds; note = 'PSWindowsUpdate missing' }
                return
            }
            Import-Module PSWindowsUpdate -ErrorAction Stop
        }

        if ($Item.Kind -eq 'winget') {
            if (-not (Get-Command -Name 'winget' -ErrorAction SilentlyContinue)) {
                $sw.Stop()
                Write-Output '[SKIP] winget is not installed on this system.'
                Emit-UpdEvent @{ ev = 'skip'; id = $id; ms = [int64]$sw.ElapsedMilliseconds; note = 'winget missing' }
                return
            }
        }

        switch ($id) {
            1  { Start-Process 'ms-settings:windowsupdate' | Out-Null; Write-Output '[OK] Opened Windows Update settings.' }
            2  { & UsoClient.exe StartScan 2>&1 | ForEach-Object { Write-Output "$_" } }
            3  { & UsoClient.exe StartDownload 2>&1 | ForEach-Object { Write-Output "$_" } }
            4  { & UsoClient.exe StartInstall 2>&1 | ForEach-Object { Write-Output "$_" } }
            5  { Get-WindowsUpdate 2>&1 | Format-Table -AutoSize | Out-String -Width 140 | Write-Output }
            6  {
                if ($AllowAutoReboot) {
                    Write-Output '[WARN] Running Install-WindowsUpdate -AcceptAll -AutoReboot...'
                    Install-WindowsUpdate -AcceptAll -AutoReboot 2>&1 | Out-String -Width 140 | Write-Output
                } else {
                    Write-Output '[INFO] AutoReboot checkbox is OFF — running safely with -IgnoreReboot.'
                    Install-WindowsUpdate -AcceptAll -IgnoreReboot 2>&1 | Out-String -Width 140 | Write-Output
                }
            }
            7  { & winget upgrade --all --accept-source-agreements --accept-package-agreements 2>&1 | ForEach-Object { Write-Output "$_" } }
            8  { & winget upgrade --all --include-unknown --accept-source-agreements --accept-package-agreements 2>&1 | ForEach-Object { Write-Output "$_" } }
            9  { & winget source update 2>&1 | ForEach-Object { Write-Output "$_" } }
            10 { Start-Process 'wsreset.exe' | Out-Null; Write-Output '[OK] Launched wsreset.exe (Microsoft Store cache reset).' }
            11 {
                Get-AppxPackage -AllUsers | Where-Object { $_.IsFramework -eq $false } |
                    Sort-Object Name | Select-Object Name, Version, Publisher |
                    Format-Table -AutoSize | Out-String -Width 140 | Write-Output
            }
            12 { & winget list --accept-source-agreements 2>&1 | ForEach-Object { Write-Output "$_" } }
            13 { & pnputil.exe /scan-devices 2>&1 | ForEach-Object { Write-Output "$_" } }
            14 { & pnputil.exe /enum-drivers 2>&1 | Select-Object -First 200 | ForEach-Object { Write-Output "$_" } }
            15 {
                Get-CimInstance Win32_PnPSignedDriver |
                    Where-Object { $_.DeviceName } |
                    Sort-Object DeviceName |
                    Select-Object DeviceName, DriverVersion, Manufacturer |
                    Format-Table -AutoSize | Out-String -Width 140 | Write-Output
            }
            16 {
                Get-WindowsDriver -Online -All |
                    Select-Object Driver, ClassName, ProviderName, Version |
                    Format-Table -AutoSize | Out-String -Width 140 | Write-Output
            }
            17 { & winget upgrade --all --accept-source-agreements --accept-package-agreements 2>&1 | ForEach-Object { Write-Output "$_" } }
            18 { Start-Process 'devmgmt.msc' | Out-Null; Write-Output '[OK] Opened Device Manager.' }
            19 { & dism.exe /Online /Get-Features /Format:Table 2>&1 | ForEach-Object { Write-Output "$_" } }
            20 {
                Get-WindowsOptionalFeature -Online |
                    Sort-Object FeatureName |
                    Select-Object FeatureName, State |
                    Format-Table -AutoSize | Out-String -Width 140 | Write-Output
            }
            21 { & dism.exe /Online /Cleanup-Image /RestoreHealth 2>&1 | ForEach-Object { Write-Output "$_" } }
            22 { & sfc.exe /scannow 2>&1 | ForEach-Object { Write-Output ("$_" -replace "`0", '') } }
            23 { Update-MpSignature 2>&1 | Out-String -Width 140 | Write-Output; Write-Output '[OK] Defender signatures updated.' }
            24 { Start-MpScan -ScanType QuickScan 2>&1 | Out-String -Width 140 | Write-Output; Write-Output '[OK] Defender Quick Scan finished.' }
            25 {
                Get-MpComputerStatus |
                    Select-Object AntivirusEnabled, RealTimeProtectionEnabled, AntispywareSignatureVersion, AntivirusSignatureLastUpdated, QuickScanEndTime, FullScanEndTime |
                    Format-List | Out-String -Width 140 | Write-Output
            }
            26 { & chkdsk.exe C: /scan 2>&1 | ForEach-Object { Write-Output "$_" } }
            27 { & dism.exe /Online /Cleanup-Image /StartComponentCleanup 2>&1 | ForEach-Object { Write-Output "$_" } }
            28 { Start-Process 'cleanmgr.exe' -ArgumentList '/verylowdisk' | Out-Null; Write-Output '[OK] Launched cleanmgr /verylowdisk.' }
            29 { & defrag.exe C: /O 2>&1 | ForEach-Object { Write-Output "$_" } }
            30 { Start-Process 'winver.exe' | Out-Null; Write-Output '[OK] Opened About Windows (winver).' }
            31 { & systeminfo.exe 2>&1 | ForEach-Object { Write-Output "$_" } }
            32 {
                Get-ComputerInfo |
                    Select-Object WindowsProductName, WindowsVersion, OsBuildNumber, OsArchitecture, CsManufacturer, CsModel, CsTotalPhysicalMemory |
                    Format-List | Out-String -Width 140 | Write-Output
            }
        }

        $sw.Stop()
        Write-Output ("[DONE] ({0:N1}s)" -f $sw.Elapsed.TotalSeconds)
        Emit-UpdEvent @{ ev = 'done'; id = $id; ms = [int64]$sw.ElapsedMilliseconds; note = 'Completed' }
    } catch {
        $sw.Stop()
        $err = $_.Exception.Message
        Write-Output ("[FAIL] {0}" -f $err)
        Emit-UpdEvent @{ ev = 'fail'; id = $id; ms = [int64]$sw.ElapsedMilliseconds; note = $err }
    }
}

$Targets = @()
if ($RunId -gt 0) {
    $Targets = @($AllCommands | Where-Object { $_.Id -eq $RunId })
} elseif (-not [string]::IsNullOrWhiteSpace($Category)) {
    $Targets = @($AllCommands | Where-Object { $_.Category -eq $Category })
} elseif ($RunAll) {
    $Targets = $AllCommands
}

if ($Targets.Count -eq 0) {
    Write-Output '[INFO] No matching update command selected.'
    exit 0
}

Write-Output ("WinSweep 11 Updates Runner | Admin: {0} | Commands: {1}" -f $IsAdmin, $Targets.Count)
if (-not $IsAdmin) {
    Write-Output '[NOTE] Running as Standard User — admin-only commands will be skipped safely.'
}

if (Test-Path -LiteralPath $SkipFlag) { Remove-Item -LiteralPath $SkipFlag -Force -ErrorAction SilentlyContinue }
foreach ($t in $Targets) {
    Run-SingleUpdateCommand $t
}
Write-Output ''
Write-Output '@@UPDDONE@@'
