$ErrorActionPreference = 'Stop'
$dir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$fontsDir = Join-Path $dir 'fonts'
$csc      = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$outExe   = Join-Path $dir 'WinSweep11.exe'

if (!(Test-Path -LiteralPath $csc)) {
    throw "csc.exe not found at $csc (.NET Framework 4.8 required)"
}

& $csc /nologo /target:winexe /optimize+ /platform:anycpu `
    /win32icon:"$(Join-Path $dir 'winsweep11.ico')" `
    /out:"$outExe" `
    /resource:"$(Join-Path $dir 'WinSweep11_App.ps1'),WinSweep11_App.ps1" `
    /resource:"$(Join-Path $dir 'WinSweep11_Engine.ps1'),WinSweep11_Engine.ps1" `
    /resource:"$(Join-Path $dir 'WinSweep11_Updates.ps1'),WinSweep11_Updates.ps1" `
    /resource:"$(Join-Path $fontsDir 'GoogleSans-Regular.ttf'),GoogleSans-Regular.ttf" `
    /resource:"$(Join-Path $fontsDir 'GoogleSans-Medium.ttf'),GoogleSans-Medium.ttf" `
    /resource:"$(Join-Path $fontsDir 'GoogleSans-Bold.ttf'),GoogleSans-Bold.ttf" `
    "$(Join-Path $dir 'Launcher.cs')"

if ($LASTEXITCODE -ne 0) { throw "Build failed (exit $LASTEXITCODE)" }
Write-Host "Built: $outExe ($((Get-Item $outExe).Length) bytes)"
Write-Host "SHA256: $((Get-FileHash $outExe -Algorithm SHA256).Hash)"
