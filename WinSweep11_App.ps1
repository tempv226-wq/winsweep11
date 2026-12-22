# ============================================================================
# WinSweep 11 - Modern Windows 11 160-Task Cleanup & Terminal UI (WPF)
# ============================================================================
param(
    [string]$PreviewDir = ''
)

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

# Thread-safe async process runner (avoids PowerShell event subscriber leaks/deadlocks)
if (-not ([System.Management.Automation.PSTypeName]'WinSweepEngineRunner').Type) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;

public class WinSweepEngineRunner
{
    private Process _proc;
    private readonly ConcurrentQueue<string> _queue = new ConcurrentQueue<string>();
    private volatile bool _running;

    public bool IsRunning { get { return _running; } }

    public void Start(string fileName, string arguments, string workingDir)
    {
        Stop();
        string dummy;
        while (_queue.TryDequeue(out dummy)) { }

        var psi = new ProcessStartInfo
        {
            FileName = fileName,
            Arguments = arguments,
            WorkingDirectory = workingDir,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };

        _proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
        _proc.OutputDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data)) _queue.Enqueue(e.Data); };
        _proc.ErrorDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data)) _queue.Enqueue("[ERR] " + e.Data); };
        _proc.Exited += (s, e) => { _running = false; _queue.Enqueue("@@PROCDONE@@"); };

        _running = true;
        try
        {
            _proc.Start();
            _proc.BeginOutputReadLine();
            _proc.BeginErrorReadLine();
        }
        catch (Exception ex)
        {
            _running = false;
            _queue.Enqueue("[ERROR] Failed to launch engine: " + ex.Message);
            _queue.Enqueue("@@PROCDONE@@");
        }
    }

    public bool TryDequeue(out string line)
    {
        return _queue.TryDequeue(out line);
    }

    public void Stop()
    {
        var p = _proc;
        _proc = null;
        _running = false;
        if (p == null) return;
        try
        {
            if (!p.HasExited)
            {
                try
                {
                    var tk = Process.Start(new ProcessStartInfo
                    {
                        FileName = "taskkill.exe",
                        Arguments = "/F /T /PID " + p.Id,
                        CreateNoWindow = true,
                        UseShellExecute = false
                    });
                    if (tk != null) tk.WaitForExit(1500);
                }
                catch { }
                try { if (!p.HasExited) p.Kill(); } catch { }
            }
        }
        catch { }
        try { p.Dispose(); } catch { }
    }
}
'@
}

# High-performance WPF 64x10 rounded square pieces progress grid
if (-not ([System.Management.Automation.PSTypeName]'PiecesGridControl').Type) {
    Add-Type -ReferencedAssemblies 'PresentationFramework', 'PresentationCore', 'WindowsBase', 'System.Xaml' -TypeDefinition @'
using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

public class PiecesGridControl : FrameworkElement
{
    private int _cols = 64;
    private int _rows = 10;
    private double _gap = 2.2;
    private bool _isDark = false;
    private int _selectedItemIndex = -1;
    private int _lastHoverPiece = -1;
    private int[] _itemStates = new int[0];
    private string[] _itemTooltips = new string[0];
    private int[] _pieceToItem = new int[0];
    private int[] _counts = new int[6];

    private static readonly SolidColorBrush BrushDone      = Freeze("#1A73E8");
    private static readonly SolidColorBrush BrushActive    = Freeze("#10B981");
    private static readonly SolidColorBrush BrushProtected = Freeze("#38BDF8");
    private static readonly SolidColorBrush BrushSkipped   = Freeze("#F59E0B");
    private static readonly SolidColorBrush BrushFailed    = Freeze("#EF4444");
    private static readonly SolidColorBrush BrushPendLight = Freeze("#E5E7EB");
    private static readonly SolidColorBrush BrushPendDark  = Freeze("#26262B");
    private static readonly Pen PenSelLight   = FreezePen("#0A0A0A", 1.4);
    private static readonly Pen PenSelDark    = FreezePen("#FFFFFF", 1.4);
    private static readonly Pen PenHoverLight = FreezePen("#3F3F46", 1.1);
    private static readonly Pen PenHoverDark  = FreezePen("#D4D4D8", 1.1);

    private double _startX;
    private double _startY;
    private double _side;
    private double _pitch;

    private static SolidColorBrush Freeze(string hex)
    {
        Color c = (Color)ColorConverter.ConvertFromString(hex);
        SolidColorBrush b = new SolidColorBrush(c);
        b.Freeze();
        return b;
    }

    private static Pen FreezePen(string hex, double thickness)
    {
        Pen p = new Pen(Freeze(hex), thickness);
        p.Freeze();
        return p;
    }

    public int Columns
    {
        get { return _cols; }
        set { _cols = Math.Max(1, value); RebuildMap(); RecomputeCounts(); InvalidateVisual(); }
    }

    public int Rows
    {
        get { return _rows; }
        set { _rows = Math.Max(1, value); RebuildMap(); RecomputeCounts(); InvalidateVisual(); }
    }

    public int TotalPieces { get { return _cols * _rows; } }

    public double Gap
    {
        get { return _gap; }
        set { _gap = Math.Max(0.0, value); InvalidateVisual(); }
    }

    public bool IsDark
    {
        get { return _isDark; }
        set { if (_isDark != value) { _isDark = value; InvalidateVisual(); } }
    }

    public int SelectedItemIndex
    {
        get { return _selectedItemIndex; }
        set { if (_selectedItemIndex != value) { _selectedItemIndex = value; InvalidateVisual(); } }
    }

    public PiecesGridControl()
    {
        SnapsToDevicePixels = true;
        UseLayoutRounding = true;
        ToolTipService.SetInitialShowDelay(this, 180);
        ToolTipService.SetShowDuration(this, 15000);
        RebuildMap();
    }

    private void RebuildMap()
    {
        int total = _cols * _rows;
        int n = _itemStates.Length;
        _pieceToItem = new int[total];
        if (n <= 0)
        {
            for (int p = 0; p < total; p++) _pieceToItem[p] = -1;
            return;
        }
        for (int p = 0; p < total; p++)
        {
            int idx = (int)Math.Floor(((double)p * n) / total);
            if (idx >= n) idx = n - 1;
            _pieceToItem[p] = idx;
        }
    }

    public void SetItems(int[] states, string[] tooltips)
    {
        int oldLen = _itemStates.Length;
        _itemStates = states ?? new int[0];
        _itemTooltips = tooltips ?? new string[0];
        if (_itemStates.Length != oldLen || _pieceToItem.Length != _cols * _rows)
        {
            RebuildMap();
        }
        RecomputeCounts();
        InvalidateVisual();
    }

    private void RecomputeCounts()
    {
        _counts = new int[6];
        int total = _pieceToItem.Length;
        int n = _itemStates.Length;
        for (int p = 0; p < total; p++)
        {
            int idx = _pieceToItem[p];
            int st = (idx >= 0 && idx < n) ? _itemStates[idx] : 0;
            if (st < 0 || st > 5) st = 0;
            _counts[st]++;
        }
    }

    public int[] GetCounts()
    {
        int[] copy = new int[6];
        Array.Copy(_counts, copy, 6);
        return copy;
    }

    public int HitTestItemIndex(Point pt)
    {
        int p = HitTestPieceIndex(pt);
        if (p < 0 || p >= _pieceToItem.Length) return -1;
        return _pieceToItem[p];
    }

    public int HitTestPieceIndex(Point pt)
    {
        if (_side <= 0.1 || _pitch <= 0.1) return -1;
        double rx = pt.X - _startX;
        double ry = pt.Y - _startY;
        if (rx < 0 || ry < 0) return -1;
        int col = (int)(rx / _pitch);
        int row = (int)(ry / _pitch);
        if (col < 0 || col >= _cols || row < 0 || row >= _rows) return -1;
        if ((rx - col * _pitch) > _side || (ry - row * _pitch) > _side) return -1;
        return row * _cols + col;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        int p = HitTestPieceIndex(e.GetPosition(this));
        if (p == _lastHoverPiece) return;
        _lastHoverPiece = p;
        if (p >= 0 && p < _pieceToItem.Length)
        {
            int idx = _pieceToItem[p];
            string info = (idx >= 0 && idx < _itemTooltips.Length) ? _itemTooltips[idx] : "";
            ToolTip = "Piece " + (p + 1) + "/" + (_cols * _rows) + (string.IsNullOrEmpty(info) ? "" : " \u00B7 " + info);
        }
        else
        {
            ToolTip = null;
        }
        InvalidateVisual();
    }

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        base.OnMouseLeave(e);
        if (_lastHoverPiece != -1)
        {
            _lastHoverPiece = -1;
            ToolTip = null;
            InvalidateVisual();
        }
    }

    protected override void OnRender(DrawingContext dc)
    {
        double w = ActualWidth;
        double h = ActualHeight;
        if (w <= 2 || h <= 2 || _cols <= 0 || _rows <= 0) return;

        dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, w, h));

        double gap = _gap;
        double cellW = (w - gap * (_cols - 1)) / _cols;
        double cellH = (h - gap * (_rows - 1)) / _rows;
        double side = Math.Min(cellW, cellH);
        if (side < 1.0)
        {
            gap = 0.5;
            cellW = (w - gap * (_cols - 1)) / _cols;
            cellH = (h - gap * (_rows - 1)) / _rows;
            side = Math.Max(0.5, Math.Min(cellW, cellH));
        }

        double pitch = side + gap;
        double gridW = _cols * side + (_cols - 1) * gap;
        double gridH = _rows * side + (_rows - 1) * gap;
        double startX = (w - gridW) / 2.0;
        double startY = (h - gridH) / 2.0;

        _startX = startX;
        _startY = startY;
        _side = side;
        _pitch = pitch;

        double radius = Math.Min(3.0, Math.Max(1.0, side * 0.24));
        SolidColorBrush pendBrush = _isDark ? BrushPendDark : BrushPendLight;
        Pen selPen = _isDark ? PenSelDark : PenSelLight;
        Pen hovPen = _isDark ? PenHoverDark : PenHoverLight;

        int n = _itemStates.Length;
        int total = _cols * _rows;
        if (_pieceToItem.Length != total) RebuildMap();

        for (int r = 0; r < _rows; r++)
        {
            double y = startY + r * pitch;
            int rowOff = r * _cols;
            for (int c = 0; c < _cols; c++)
            {
                int p = rowOff + c;
                int idx = _pieceToItem[p];
                int st = (idx >= 0 && idx < n) ? _itemStates[idx] : 0;
                Brush fill;
                switch (st)
                {
                    case 1: fill = BrushDone; break;
                    case 2: fill = BrushActive; break;
                    case 3: fill = BrushProtected; break;
                    case 4: fill = BrushSkipped; break;
                    case 5: fill = BrushFailed; break;
                    default: fill = pendBrush; break;
                }

                double x = startX + c * pitch;
                Pen pen = null;
                if (_selectedItemIndex >= 0 && idx == _selectedItemIndex) pen = selPen;
                else if (p == _lastHoverPiece) pen = hovPen;

                dc.DrawRoundedRectangle(fill, pen, new Rect(x, y, side, side), radius, radius);
            }
        }
    }
}
'@
}

$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$EnginePath = Join-Path $ScriptDir 'WinSweep11_Engine.ps1'
$UninstModPath = Join-Path $ScriptDir 'WinSweep11_Uninstaller.ps1'
if (Test-Path -LiteralPath $UninstModPath) { . $UninstModPath }
$SkipFlag   = Join-Path $env:TEMP 'WinSweep11_Skip.flag'
$PauseFlag  = Join-Path $env:TEMP 'WinSweep11_Pause.flag'
$DesktopDir = [Environment]::GetFolderPath('Desktop')
if ([string]::IsNullOrWhiteSpace($DesktopDir)) { $DesktopDir = Join-Path $env:USERPROFILE 'Desktop' }
$ReportDir  = Join-Path $DesktopDir 'WinSweep11_Logs'

$CatalogJson = @'
[{"id":1,"name":"Free RAM \u0026 Clear Cached RAM (Standby List \u0026 Working Sets)","category":"RAM, CPU, GPU \u0026 Processes","mode":"clean","target":"Win32 NtSetSystemInformation / EmptyWorkingSet / DXGI"},{"id":2,"name":"Scan \u0026 Stop Unnecessary Background Processes (RAM \u0026 CPU)","category":"RAM, CPU, GPU \u0026 Processes","mode":"clean","target":"Win32 NtSetSystemInformation / EmptyWorkingSet / DXGI"},{"id":3,"name":"Permanently Disable Unnecessary Background Services, Startup \u0026 Tasks","category":"RAM, CPU, GPU \u0026 Processes","mode":"clean","target":"Win32 NtSetSystemInformation / EmptyWorkingSet / DXGI"},{"id":4,"name":"Free CPU \u0026 Throttle Idle Background Consumers","category":"RAM, CPU, GPU \u0026 Processes","mode":"clean","target":"Win32 NtSetSystemInformation / EmptyWorkingSet / DXGI"},{"id":5,"name":"Free GPU RAM (VRAM) \u0026 Shared Graphics Memory","category":"RAM, CPU, GPU \u0026 Processes","mode":"clean","target":"Win32 NtSetSystemInformation / EmptyWorkingSet / DXGI"},{"id":6,"name":"Reset Graphics Driver Buffer (Win+Ctrl+Shift+B Soft Flush)","category":"RAM, CPU, GPU \u0026 Processes","mode":"clean","target":"Win32 NtSetSystemInformation / EmptyWorkingSet / DXGI"},{"id":7,"name":"TEMP, LocalAppData Temp \u0026 Windows Temp","category":"System \u0026 Temp","mode":"clean","target":"$env:LOCALAPPDATA\\Temp | C:\\Windows\\Temp"},{"id":8,"name":"All Cache \u0026 Temp Folders (Recursive Search \u0026 Delete)","category":"System \u0026 Temp","mode":"clean","target":"%TEMP%, %LOCALAPPDATA%\\Temp, C:\\Windows\\Temp"},{"id":9,"name":"Unnecessary Junk \u0026 Temp File Extensions (*.tmp, *.bak, *.old, *.chk, *.dmp, Thumbs.db)","category":"System \u0026 Temp","mode":"clean","target":"%TEMP%, %LOCALAPPDATA%\\Temp, C:\\Windows\\Temp"},{"id":10,"name":"All Microsoft Store \u0026 UWP App Temp Caches (TempState / AC\\Temp / INetCache)","category":"System \u0026 Temp","mode":"clean","target":"$env:LOCALAPPDATA\\Packages\\*\\TempState | $env:LOCALAPPDATA\\Packages\\*\\AC\\Temp | $env:LOCALAPPDATA\\Packages\\*\\AC\\INetCache"},{"id":11,"name":"Windows Cryptnet, Service Profile Temps, SquirrelTemp \u0026 RetailDemo Caches","category":"System \u0026 Temp","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\CryptnetUrlCache\\Content | $env:LOCALAPPDATA\\Microsoft\\CryptnetUrlCache\\MetaData | $env:APPDATA\\Microsoft\\CryptnetUrlCache\\Content"},{"id":12,"name":"User Temporary Internet Files, INetCache \u0026 WebCache","category":"System \u0026 Temp","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\Windows\\INetCache | $env:LOCALAPPDATA\\Microsoft\\Windows\\WebCache | $env:LOCALAPPDATA\\Microsoft\\Windows\\Temporary Internet Files"},{"id":13,"name":"Microsoft Store Cache \u0026 Store Temp","category":"System \u0026 Temp","mode":"clean","target":"$env:LOCALAPPDATA\\Packages\\Microsoft.WindowsStore_8wekyb3d8bbwe\\LocalCache | $env:LOCALAPPDATA\\Packages\\Microsoft.WindowsStore_8wekyb3d8bbwe\\TempState"},{"id":14,"name":"Application Temporary Files","category":"System \u0026 Temp","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\Windows\\AppCache | $env:LOCALAPPDATA\\Temp\\DiagOutputDir"},{"id":15,"name":"User Recent Items Shortcuts","category":"System \u0026 Temp","mode":"clean","target":"%TEMP%, %LOCALAPPDATA%\\Temp, C:\\Windows\\Temp"},{"id":16,"name":"Windows Recent Automatic \u0026 Custom Destinations (Jump Lists)","category":"System \u0026 Temp","mode":"clean","target":"$env:APPDATA\\Microsoft\\Windows\\Recent\\AutomaticDestinations | $env:APPDATA\\Microsoft\\Windows\\Recent\\CustomDestinations"},{"id":17,"name":"Temporary Windows Installer Remnants","category":"System \u0026 Temp","mode":"clean","target":"%TEMP%, %LOCALAPPDATA%\\Temp, C:\\Windows\\Temp"},{"id":18,"name":"Windows Temporary Setup \u0026 Installation Folders ($Windows.~BT / ~WS)","category":"System \u0026 Temp","mode":"clean","target":"C:\\$Windows.~BT | C:\\$Windows.~WS"},{"id":19,"name":"Windows Font Cache","category":"System \u0026 Temp","mode":"clean","target":"%TEMP%, %LOCALAPPDATA%\\Temp, C:\\Windows\\Temp"},{"id":20,"name":"Windows Defender Temporary Scan Files","category":"System \u0026 Temp","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Windows Defender\\Scans\\History\\CacheManager | C:\\ProgramData\\Microsoft\\Windows Defender\\Support"},{"id":21,"name":"Temporary Clipboard History","category":"System \u0026 Temp","mode":"clean","target":"%TEMP%, %LOCALAPPDATA%\\Temp, C:\\Windows\\Temp"},{"id":22,"name":"Edge Cache, GPU Cache, Code Cache \u0026 Dawn Cache","category":"Browsers","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Default\\Cache\\Cache_Data | $env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Default\\Code Cache | $env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Default\\GPUCache"},{"id":23,"name":"Edge Service Worker Cache Storage","category":"Browsers","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Default\\Service Worker\\CacheStorage"},{"id":24,"name":"Chrome Cache, GPU, Code, Dawn, GrShaderCache \u0026 ShaderCache","category":"Browsers","mode":"clean","target":"$env:LOCALAPPDATA\\Google\\Chrome\\User Data\\Default\\Cache\\Cache_Data | $env:LOCALAPPDATA\\Google\\Chrome\\User Data\\Default\\Code Cache | $env:LOCALAPPDATA\\Google\\Chrome\\User Data\\Default\\GPUCache"},{"id":25,"name":"Firefox Cache, Startup Cache \u0026 Shader Cache","category":"Browsers","mode":"clean","target":"%LOCALAPPDATA%\\Mozilla\\Firefox\\Profiles\\*\\cache2"},{"id":26,"name":"Firefox Offline Website Data","category":"Browsers","mode":"clean","target":"%LOCALAPPDATA%\\Mozilla\\Firefox\\Profiles\\*\\cache2"},{"id":27,"name":"Browser Media Cache \u0026 Browser Crash Reports","category":"Browsers","mode":"clean","target":"$env:LOCALAPPDATA\\Google\\Chrome\\User Data\\Crashpad\\reports | $env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Crashpad\\reports | $env:APPDATA\\Mozilla\\Firefox\\Crash Reports\\pending"},{"id":28,"name":"Chrome, Edge Extra Profiles (Profile *) \u0026 EdgeWebView2 Caches","category":"Browsers","mode":"clean","target":"$env:LOCALAPPDATA\\Google\\Chrome\\User Data\\Profile *\\Cache\\Cache_Data | $env:LOCALAPPDATA\\Google\\Chrome\\User Data\\Profile *\\Code Cache | $env:LOCALAPPDATA\\Google\\Chrome\\User Data\\Profile *\\GPUCache"},{"id":29,"name":"Opera, Opera GX, Vivaldi \u0026 Arc Browser Caches","category":"Browsers","mode":"clean","target":"$env:LOCALAPPDATA\\Opera Software\\Opera Stable\\Cache\\Cache_Data | $env:LOCALAPPDATA\\Opera Software\\Opera GX Stable\\Cache\\Cache_Data | $env:APPDATA\\Opera Software\\Opera Stable\\GPUCache"},{"id":30,"name":"Browser Temporary Partial Downloads (.crdownload / .part)","category":"Browsers","mode":"clean","target":"%LOCALAPPDATA%\\Microsoft\\Edge | Google\\Chrome | Mozilla\\Firefox"},{"id":31,"name":"WER Report Queue \u0026 WER Report Archive","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Windows\\WER\\ReportQueue | C:\\ProgramData\\Microsoft\\Windows\\WER\\ReportArchive | $env:LOCALAPPDATA\\Microsoft\\Windows\\WER\\ReportQueue"},{"id":32,"name":"Crash Dumps, Minidump, Memory Dumps \u0026 Live Kernel Reports","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Windows\\WER | C:\\Windows\\Minidump"},{"id":33,"name":"Temporary Application Crash Reports (.dmp / .hdmp in %TEMP%)","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Windows\\WER | C:\\Windows\\Minidump"},{"id":34,"name":"Windows Panther Setup Logs \u0026 MoSetup Logs","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\Windows\\Panther | C:\\Windows\\Logs\\MoSetup"},{"id":35,"name":"Windows Update ETL Logs \u0026 CBS/DISM Temporary Logs","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\Windows\\Logs\\WindowsUpdate | C:\\Windows\\Logs\\CBS | C:\\Windows\\Logs\\DISM"},{"id":36,"name":"Performance WinSAT \u0026 App Compatibility Diagnostic Logs","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\Windows\\Performance\\WinSAT | $env:LOCALAPPDATA\\Microsoft\\Windows\\Diagnostics | C:\\ProgramData\\Microsoft\\Diagnosis\\ETLLogs"},{"id":37,"name":"Old Application \u0026 Setup Log Archives (.log / .old / .bak)","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Windows\\WER | C:\\Windows\\Minidump"},{"id":38,"name":"Windows Debug, ETW Trace, NetSetup, SIH \u0026 Feedback Telemetry Logs","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\Windows\\Debug | C:\\Windows\\Logs\\NetSetup | C:\\Windows\\Logs\\SIH"},{"id":39,"name":"Orphaned CHKDSK Recovery Fragments (C:\\found.* \u0026 *.chk)","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\found.*"},{"id":40,"name":"Slack Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\Slack\\Cache\\Cache_Data | $env:APPDATA\\Slack\\Code Cache | $env:APPDATA\\Slack\\GPUCache"},{"id":41,"name":"Discord Cache, GPU Cache \u0026 Code Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\discord\\Cache\\Cache_Data | $env:APPDATA\\discord\\Code Cache | $env:APPDATA\\discord\\GPUCache"},{"id":42,"name":"Microsoft Office \u0026 Teams Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\Office\\16.0\\Wef | $env:LOCALAPPDATA\\Packages\\MSTeams_8wekyb3d8bbwe\\LocalCache | $env:APPDATA\\Microsoft\\Teams\\Cache"},{"id":43,"name":"Zoom Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\Zoom\\data"},{"id":44,"name":"Spotify Storage Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\Spotify\\Data | $env:LOCALAPPDATA\\Spotify\\Storage"},{"id":45,"name":"Adobe Media Cache, Premiere Pro \u0026 After Effects Disk Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\Adobe\\Common\\Media Cache Files | $env:APPDATA\\Adobe\\Common\\Media Cache | $env:LOCALAPPDATA\\Adobe\\After Effects"},{"id":46,"name":"OBS Temporary Cache \u0026 Logs","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\obs-studio\\plugin_config\\obs-browser\\Cache | $env:APPDATA\\obs-studio\\logs"},{"id":47,"name":"Epic Games Web Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\EpicGamesLauncher\\Saved\\webcache_4430 | $env:LOCALAPPDATA\\EpicGamesLauncher\\Saved\\Logs"},{"id":48,"name":"Steam HTML \u0026 HTTP Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\Steam\\htmlcache | C:\\Program Files (x86)\\Steam\\appcache\\httpcache"},{"id":49,"name":"Battle.net, Riot Client \u0026 EA App Caches","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\Battle.net\\Cache | C:\\ProgramData\\Blizzard Entertainment\\Battle.net\\Cache | $env:LOCALAPPDATA\\Riot Games\\Riot Client\\Data\\Cache"},{"id":50,"name":"Telegram, WhatsApp, Notion, Figma \u0026 Postman Caches","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\Telegram Desktop\\tdata\\user_data\\cache | $env:APPDATA\\Telegram Desktop\\tdata\\user_data\\media_cache | $env:LOCALAPPDATA\\Packages\\*WhatsAppDesktop*\\LocalCache"},{"id":51,"name":"VLC, Blender, DaVinci Resolve, CapCut, Canva, GIMP \u0026 Audacity Caches","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\vlc\\art | $env:LOCALAPPDATA\\Blender Foundation\\Blender\\Cache | $env:APPDATA\\Blackmagic Design\\DaVinci Resolve\\Support\\CacheClip"},{"id":52,"name":"Xbox App, Roblox, Ubisoft Connect, GOG Galaxy \u0026 Minecraft Logs/Caches","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\Packages\\Microsoft.GamingApp_8wekyb3d8bbwe\\LocalCache | $env:LOCALAPPDATA\\Packages\\Microsoft.GamingApp_8wekyb3d8bbwe\\TempState | $env:LOCALAPPDATA\\Roblox\\http"},{"id":53,"name":"Go Build Cache (go clean -cache)","category":"Dev \u0026 Packages","mode":"clean","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":54,"name":"Go Module Download Cache (go clean -modcache)","category":"Dev \u0026 Packages","mode":"clean","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":55,"name":"Rust Cargo Registry Cache","category":"Dev \u0026 Packages","mode":"clean","target":"$env:USERPROFILE\\.cargo\\registry\\cache"},{"id":56,"name":"Composer Cache \u0026 Ruby Bundler Cache","category":"Dev \u0026 Packages","mode":"clean","target":"$env:USERPROFILE\\.bundle\\cache"},{"id":57,"name":"PHP Temporary Files \u0026 Java Temporary Files","category":"Dev \u0026 Packages","mode":"clean","target":"$env:TEMP\\php* | $env:TEMP\\hsperfdata_*"},{"id":58,"name":"Gradle Caches, Wrapper Distributions \u0026 Android SDK/Build Caches","category":"Dev \u0026 Packages","mode":"clean","target":"$env:USERPROFILE\\.gradle\\caches | $env:USERPROFILE\\.gradle\\wrapper\\dists | $env:USERPROFILE\\.android\\cache"},{"id":59,"name":"Gradle Daemon Logs, Android Emulator Logs \u0026 ADB Logs","category":"Dev \u0026 Packages","mode":"clean","target":"$env:USERPROFILE\\.gradle\\daemon | $env:LOCALAPPDATA\\Temp\\AndroidEmulator | $env:TEMP\\adb.log"},{"id":60,"name":"Android Studio \u0026 JetBrains Caches, Temp \u0026 Logs","category":"Dev \u0026 Packages","mode":"clean","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":61,"name":"npm Cache, Yarn Cache \u0026 pnpm Store Cache","category":"Dev \u0026 Packages","mode":"clean","target":"$env:LOCALAPPDATA\\npm-cache | $env:APPDATA\\npm-cache | $env:LOCALAPPDATA\\Yarn\\Cache"},{"id":62,"name":"pip Cache \u0026 Python Temporary Files","category":"Dev \u0026 Packages","mode":"clean","target":"$env:LOCALAPPDATA\\pip\\cache | $env:TEMP\\pip-build-env-*"},{"id":63,"name":"NuGet Cache \u0026 Maven Repository Cache","category":"Dev \u0026 Packages","mode":"clean","target":"$env:LOCALAPPDATA\\NuGet\\v3-cache | $env:USERPROFILE\\.nuget\\packages | $env:USERPROFILE\\.m2\\repository"},{"id":64,"name":"Visual Studio, VS Code Cache/GPUCache \u0026 MSBuild Temp","category":"Dev \u0026 Packages","mode":"clean","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":65,"name":"Visual Studio Installer Cache","category":"Dev \u0026 Packages","mode":"clean","target":"C:\\ProgramData\\Microsoft\\VisualStudio\\Packages"},{"id":66,"name":"VS Code Workspace Storage Cache","category":"Dev \u0026 Packages","mode":"clean","target":"$env:APPDATA\\Code\\User\\workspaceStorage"},{"id":67,"name":"Unreal Engine Derived Data Cache \u0026 Unity Cache","category":"Dev \u0026 Packages","mode":"clean","target":"$env:LOCALAPPDATA\\UnrealEngine\\Common\\DerivedDataCache | $env:LOCALAPPDATA\\Unity\\cache"},{"id":68,"name":"CMake Temp Artifacts \u0026 Stale Git .lock Files","category":"Dev \u0026 Packages","mode":"clean","target":"$env:TEMP\\cmake*"},{"id":69,"name":"Flutter, Dart Pub Temp \u0026 Kotlin Daemon Caches","category":"Dev \u0026 Packages","mode":"clean","target":"$env:LOCALAPPDATA\\Pub\\Cache\\_temp | $env:APPDATA\\Pub\\Cache\\_temp | $env:USERPROFILE\\.kotlin\\daemon"},{"id":70,"name":"Bun, Deno, uv, Poetry, Conda, Winget, Chocolatey \u0026 Scoop Caches","category":"Dev \u0026 Packages","mode":"clean","target":"$env:USERPROFILE\\.bun\\install\\cache | $env:LOCALAPPDATA\\deno\\gen | $env:LOCALAPPDATA\\uv\\cache"},{"id":71,"name":"Cursor, Windsurf \u0026 Sublime Text Caches and Logs","category":"Dev \u0026 Packages","mode":"clean","target":"$env:APPDATA\\Cursor\\Cache\\Cache_Data | $env:APPDATA\\Cursor\\CachedData | $env:APPDATA\\Cursor\\Code Cache"},{"id":72,"name":"TypeScript Server, Electron, Node-Gyp \u0026 Build Tool Caches","category":"Dev \u0026 Packages","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\TypeScript | $env:LOCALAPPDATA\\node-gyp\\Cache | $env:LOCALAPPDATA\\electron\\Cache"},{"id":73,"name":"NVIDIA (DX/GL/Compute/Vulkan), AMD, Intel, DirectX \u0026 WebGPU Shaders","category":"Docker, WSL \u0026 GPU","mode":"clean","target":"$env:LOCALAPPDATA\\D3DSCache | $env:LOCALAPPDATA\\NVIDIA\\DXCache | $env:LOCALAPPDATA\\NVIDIA\\GLCache"},{"id":74,"name":"NVIDIA, AMD \u0026 Intel Unpacked Driver Installer Remnants \u0026 NV_Cache","category":"Docker, WSL \u0026 GPU","mode":"clean","target":"C:\\NVIDIA | C:\\AMD | C:\\Intel\\Logs"},{"id":75,"name":"Docker BuildKit Cache (docker builder prune)","category":"Docker, WSL \u0026 GPU","mode":"clean","target":"docker builder prune / image prune (BuildKit layers)"},{"id":76,"name":"Docker Dangling Images \u0026 Unused Networks","category":"Docker, WSL \u0026 GPU","mode":"clean","target":"docker builder prune / image prune (BuildKit layers)"},{"id":77,"name":"Docker All Unused Images (docker image prune -a)","category":"Docker, WSL \u0026 GPU","mode":"clean","target":"docker builder prune / image prune (BuildKit layers)"},{"id":78,"name":"WSL Temporary Files, Package Cache \u0026 Crash Logs (Files Only)","category":"Docker, WSL \u0026 GPU","mode":"clean","target":"$env:LOCALAPPDATA\\Temp\\wsl-crashes | $env:TEMP\\wsl-logs | $env:LOCALAPPDATA\\wsl\\temp"},{"id":79,"name":"Windows Update Temporary Download Files","category":"Windows Update \u0026 OS","mode":"clean","target":"C:\\Windows\\SoftwareDistribution\\Download"},{"id":80,"name":"Delivery Optimization Cache \u0026 Old Temporary Files","category":"Windows Update \u0026 OS","mode":"clean","target":"C:\\Windows\\DeliveryOptimization\\Cache | C:\\Windows\\ServiceProfiles\\NetworkService\\AppData\\Local\\Microsoft\\Windows\\DeliveryOptimization\\Cache"},{"id":81,"name":"Windows Disk Cleanup, Upgrade Rollback \u0026 Old OS Files (cleanmgr)","category":"Windows Update \u0026 OS","mode":"clean","target":"C:\\Windows\\SoftwareDistribution\\Download | DeliveryOptimization"},{"id":82,"name":"Windows Upgrade Compatibility Reports \u0026 Orphaned Update Temp","category":"Windows Update \u0026 OS","mode":"clean","target":"C:\\Windows\\Panther\\NewOs | C:\\ProgramData\\Microsoft\\Windows\\UUS\\Temp"},{"id":83,"name":"Windows Explorer Thumbnail \u0026 Icon Databases","category":"Shell \u0026 Maintenance","mode":"clean","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer\\thumbcache_*.db"},{"id":84,"name":"Recycle Bin","category":"Shell \u0026 Maintenance","mode":"clean","target":"C:$Recycle.Bin (Win32 SHEmptyRecycleBinW)"},{"id":85,"name":"Windows Explorer Search History (WordWheelQuery)","category":"Shell \u0026 Maintenance","mode":"clean","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":86,"name":"File Explorer Address Bar \u0026 Windows Run Command History","category":"Shell \u0026 Maintenance","mode":"clean","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":87,"name":"Windows Notification Cache \u0026 Temporary Accessibility Logs","category":"Shell \u0026 Maintenance","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\Windows\\Notifications\\wpnidm | $env:LOCALAPPDATA\\Microsoft\\Windows\\Accessibility\\Logs"},{"id":88,"name":"Windows Search Temporary Index Files","category":"Shell \u0026 Maintenance","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Search\\Data\\Temp | C:\\ProgramData\\Microsoft\\Search\\Data\\Applications\\Windows\\GatherLogs"},{"id":89,"name":"Component Store \u0026 DISM Component Cleanup","category":"Shell \u0026 Maintenance","mode":"audit","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":90,"name":"Windows Image Health Check (DISM /ScanHealth)","category":"Shell \u0026 Maintenance","mode":"audit","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":91,"name":"System File Integrity Check (sfc /scannow)","category":"Shell \u0026 Maintenance","mode":"clean","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":92,"name":"Analyze Disk Space by Temp/Cache Folder \u0026 Preview Recoverable Storage","category":"Engine \u0026 Analysis","mode":"audit","target":"Invoke-DiskSpacePreview"},{"id":93,"name":"Scan \u0026 Prune Empty Temp Subfolders","category":"Engine \u0026 Analysis","mode":"clean","target":"Invoke-PruneEmptyFolders"},{"id":94,"name":"Find Oversized Temporary Files (\u003e 100 MB)","category":"Engine \u0026 Analysis","mode":"audit","target":"Invoke-ReportOversizedTemp"},{"id":95,"name":"Find Orphaned \u0026 Stale Temp Files Older Than Age Filter","category":"Engine \u0026 Analysis","mode":"audit","target":"Invoke-FindAgedFiles"},{"id":96,"name":"Detect Duplicate Temporary Files (SHA-256)","category":"Engine \u0026 Analysis","mode":"audit","target":"Invoke-DetectDuplicateTemp"},{"id":97,"name":"Detect Abandoned Installer Downloads (\u003e Age Filter)","category":"Engine \u0026 Analysis","mode":"audit","target":"Invoke-ReportOldInstallers"},{"id":98,"name":"Find Broken Desktop \u0026 Start Menu Shortcuts","category":"Engine \u0026 Analysis","mode":"audit","target":"Invoke-FindBrokenShortcuts"},{"id":99,"name":"Startup Applications Audit (Startup Manager)","category":"Engine \u0026 Analysis","mode":"audit","target":"Read-only filesystem \u0026 SHA-256 analyzer"},{"id":100,"name":"Windows Prefetch","category":"Advanced","mode":"clean","target":"C:\\Windows\\Prefetch"},{"id":101,"name":"Signal Desktop, Skype \u0026 Viber Caches","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\Signal\\Cache | $env:APPDATA\\Signal\\GPUCache | $env:APPDATA\\Signal\\Code Cache"},{"id":102,"name":"WinRAR \u0026 7-Zip Temp Extraction Folders","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:TEMP\\Rar$* | $env:TEMP\\7z* | $env:LOCALAPPDATA\\Temp\\Rar$*"},{"id":103,"name":"VirtualBox \u0026 VMware Temp Files \u0026 Logs","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:TEMP\\vmware-* | $env:LOCALAPPDATA\\VMware\\logs"},{"id":104,"name":"MusicBee, foobar2000 \u0026 iTunes Artwork/Temp Caches","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\MusicBee\\InternalCache | $env:APPDATA\\foobar2000-v2\\temp | $env:APPDATA\\Apple Computer\\iTunes\\Album Artwork\\Cache"},{"id":105,"name":"Plex Media Server Transcoder Temp \u0026 qBittorrent/uTorrent Temp","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\Plex Media Server\\Cache | $env:LOCALAPPDATA\\Plex Media Server\\Logs | $env:LOCALAPPDATA\\qBittorrent\\logs"},{"id":106,"name":"WhatsApp Desktop Deep Caches, Logs, GPUCache, Updates \u0026 CrashDumps","category":"Apps \u0026 Gaming","mode":"audit","target":"$env:LOCALAPPDATA\\WhatsApp\\Cache\\Cache_Data | $env:LOCALAPPDATA\\WhatsApp\\GPUCache | $env:LOCALAPPDATA\\WhatsApp\\Code Cache"},{"id":107,"name":"WhatsApp Received Media Storage Audit (Read-Only)","category":"Apps \u0026 Gaming","mode":"audit","target":"%APPDATA% | %LOCALAPPDATA% (App \u0026 Shader Caches)"},{"id":108,"name":"Telegram Desktop Emoji, Stickers, Video/Search Cache, Logs \u0026 Updates","category":"Apps \u0026 Gaming","mode":"clean","target":"%APPDATA% | %LOCALAPPDATA% (App \u0026 Shader Caches)"},{"id":109,"name":"CapCut Deep Render Temp, GPUCache, Crashpad, Draft/Media/AI Cache \u0026 Updates","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:LOCALAPPDATA\\CapCut\\User Data\\Default\\Cache | $env:LOCALAPPDATA\\CapCut\\User Data\\GPUCache | $env:LOCALAPPDATA\\CapCut\\User Data\\Crashpad"},{"id":110,"name":"Antigravity Electron Caches, GPUCache, Code Cache \u0026 Logs","category":"Apps \u0026 Gaming","mode":"clean","target":"$env:APPDATA\\Antigravity\\Cache | $env:APPDATA\\Antigravity\\GPUCache | $env:APPDATA\\Antigravity\\Code Cache"},{"id":111,"name":"Steam Per-Game Shader Pre-Compilation Cache","category":"Apps \u0026 Gaming","mode":"clean","target":"C:\\Program Files (x86)\\Steam\\htmlcache, shadercache"},{"id":112,"name":"Brave Browser Cache \u0026 Profiles — Preserved (Slot #112)","category":"Browsers","mode":"preserved","target":"Protected: %LOCALAPPDATA%\\BraveSoftware (explicitly skipped)"},{"id":113,"name":"Brave Browser Cache \u0026 Profiles — Preserved (Slot #113)","category":"Browsers","mode":"preserved","target":"Protected: %LOCALAPPDATA%\\BraveSoftware (explicitly skipped)"},{"id":114,"name":"Firefox Session Restore Backups \u0026 Tor Browser Cache","category":"Browsers","mode":"clean","target":"$env:APPDATA\\Mozilla\\Firefox\\Profiles\\*\\sessionstore-backups | $env:LOCALAPPDATA\\Tor Browser\\Browser\\TorBrowser\\Data\\Browser\\profile.default\\cache2"},{"id":115,"name":"Edge FirstRun, Shopping, Collections, Copilot, Extension Caches \u0026 EdgeUpdate","category":"Browsers","mode":"clean","target":"$env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Default\\EdgeFirstRun | $env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Default\\EdgeShoppingData | $env:LOCALAPPDATA\\Microsoft\\Edge\\User Data\\Default\\EdgeCollections"},{"id":116,"name":"Git Credential Tombstones, Git Temp Files, Config Backups \u0026 GitHub Desktop Logs","category":"Dev \u0026 Packages","mode":"audit","target":"$env:LOCALAPPDATA\\GitCredentialManager\\tombstones | $env:APPDATA\\GitHub Desktop\\logs"},{"id":117,"name":"Git LFS Object Cache, GCM DPAPI Cache, GitHub CLI Audit \u0026 Git Bash History","category":"Dev \u0026 Packages","mode":"audit","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":118,"name":"Git Repos Stale .lock Cleanup \u0026 Aggressive Repo Maintenance (reflog + gc)","category":"Dev \u0026 Packages","mode":"clean","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":119,"name":"VS Code Extension Host Logs, CrashDumps, .obsolete Extensions \u0026 Language Server Caches","category":"Dev \u0026 Packages","mode":"clean","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":120,"name":"vcpkg Build Trees \u0026 Downloads Temp","category":"Dev \u0026 Packages","mode":"clean","target":"$env:LOCALAPPDATA\\vcpkg\\buildtrees | $env:LOCALAPPDATA\\vcpkg\\downloads\\temp"},{"id":121,"name":"Python __pycache__ \u0026 .pyc Bytecode Deep Cleanup","category":"Dev \u0026 Packages","mode":"audit","target":"%LOCALAPPDATA%\\pip\\Cache, **\\__pycache__"},{"id":122,"name":"Abandoned node_modules Folder Audit (Read-Only Size Report)","category":"Dev \u0026 Packages","mode":"audit","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":123,"name":"PowerShell PSReadLine Command History","category":"Dev \u0026 Packages","mode":"clean","target":"%USERPROFILE%\\.cargo | .npm | .gradle | .nuget | __pycache__"},{"id":124,"name":"Windows Event Viewer Logs (Application, System, Security, Setup \u0026 Operational)","category":"Logs \u0026 Dumps","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Windows\\WER | C:\\Windows\\Minidump"},{"id":125,"name":"MRT Malicious Removal Tool Log \u0026 Windows Feedback Hub Data","category":"Logs \u0026 Dumps","mode":"clean","target":"$env:LOCALAPPDATA\\Packages\\Microsoft.WindowsFeedbackHub*\\LocalCache | $env:LOCALAPPDATA\\Packages\\Microsoft.WindowsFeedbackHub*\\LocalState"},{"id":126,"name":"C:\\ProgramData Safe Caches, WER Reports \u0026 Temp Folders","category":"System \u0026 Temp","mode":"clean","target":"%TEMP%, %LOCALAPPDATA%\\Temp, C:\\Windows\\Temp"},{"id":127,"name":"Delivery Optimization Peer Upload \u0026 State Cache","category":"Windows Update \u0026 OS","mode":"clean","target":"C:\\Windows\\ServiceProfiles\\NetworkService\\AppData\\Local\\Microsoft\\Windows\\DeliveryOptimization\\State"},{"id":128,"name":"Windows Startup Sound, Themes \u0026 Lock Screen Spotlight Image Cache","category":"System \u0026 Temp","mode":"audit","target":"$env:LOCALAPPDATA\\Microsoft\\Windows\\Themes\\CachedFiles | $env:LOCALAPPDATA\\Packages\\Microsoft.Windows.ContentDeliveryManager*\\LocalState\\Assets"},{"id":129,"name":"Pagefile (pagefile.sys) \u0026 Hibernation (hiberfil.sys) Storage Audit","category":"Engine \u0026 Analysis","mode":"audit","target":"C:\\hiberfil.sys (powercfg /h off)"},{"id":130,"name":"Disable Windows Hibernation \u0026 Reclaim hiberfil.sys (Saves Multi-GB)","category":"Advanced","mode":"clean","target":"C:\\hiberfil.sys (powercfg /h off)"},{"id":131,"name":"Delete Old System Restore Points / Shadow Copies (Keep Most Recent)","category":"Advanced","mode":"audit","target":"C:\\Windows\\Prefetch | Volume Shadow Copy | hiberfil.sys"},{"id":132,"name":"Audit Old User Profile Backups (C:\\Users\\*.bak / *.000)","category":"Advanced","mode":"audit","target":"C:\\Windows\\Prefetch | Volume Shadow Copy | hiberfil.sys"},{"id":133,"name":"Check \u0026 Clean Unused C:\\inetpub IIS Folder (Only if IIS Disabled)","category":"Advanced","mode":"audit","target":"C:\\Windows\\Prefetch | Volume Shadow Copy | hiberfil.sys"},{"id":134,"name":"Audit ~/.ssh/known_hosts Stale Entries (Read-Only)","category":"Engine \u0026 Analysis","mode":"audit","target":"Invoke-AuditSshKnownHosts"},{"id":135,"name":"WSL2 .vhdx Virtual Disk Size Audit (Filesystem Only - No WSL Launch)","category":"Docker, WSL \u0026 GPU","mode":"audit","target":"%LOCALAPPDATA%\\Packages\\*\\LocalState\\ext4.vhdx"},{"id":136,"name":"Flush ARP Cache (arp -d *) \u0026 NetBIOS / LLMNR Cache (nbtstat -R)","category":"Network \u0026 Security","mode":"clean","target":"Win32 ARP / NetBIOS / Winsock / Cryptnet URL cache"},{"id":137,"name":"Windows Defender Scan History Logs (Safe History Only)","category":"Network \u0026 Security","mode":"clean","target":"C:\\ProgramData\\Microsoft\\Windows Defender\\Scans\\History\\Service | C:\\ProgramData\\Microsoft\\Windows Defender\\Scans\\History\\Results\\Quick | C:\\ProgramData\\Microsoft\\Windows Defender\\Scans\\History\\Results\\Resource"},{"id":138,"name":"Certificate Revocation List (CRL) \u0026 Cryptnet URL Cache Flush","category":"Network \u0026 Security","mode":"clean","target":"Win32 ARP / NetBIOS / Winsock / Cryptnet URL cache"},{"id":139,"name":"Full Network Stack Reset (Winsock + IPv4 + IPv6 Reset)","category":"Network \u0026 Security","mode":"audit","target":"Win32 ARP / NetBIOS / Winsock / Cryptnet URL cache"},{"id":140,"name":"Routing Table \u0026 DNS-over-HTTPS (DoH) Configuration Audit","category":"Network \u0026 Security","mode":"audit","target":"Win32 ARP / NetBIOS / Winsock / Cryptnet URL cache"},{"id":141,"name":"NTFS Volume Health Audit (chkdsk C: Read-Only)","category":"Shell \u0026 Maintenance","mode":"audit","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":142,"name":"SSD TRIM / Storage ReTrim Optimization (defrag C: /L)","category":"Shell \u0026 Maintenance","mode":"audit","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":143,"name":"NVMe \u0026 Disk SMART Reliability Health Check (Read-Only)","category":"Shell \u0026 Maintenance","mode":"audit","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":144,"name":"Windows Power Plan Optimization Audit (Read-Only)","category":"Shell \u0026 Maintenance","mode":"audit","target":"%LOCALAPPDATA%\\Microsoft\\Windows\\Explorer | Recycle Bin"},{"id":145,"name":"Windows Timeline, Activity History DB \u0026 TaskFlow Cache","category":"Privacy \u0026 Telemetry","mode":"clean","target":"HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Policies"},{"id":146,"name":"Cortana Search Data, Windows Ink Logs \u0026 ActionCenter Event Log","category":"Privacy \u0026 Telemetry","mode":"clean","target":"HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Policies"},{"id":147,"name":"Clear File Explorer Quick Access \u0026 Frequent Places Pinned History","category":"Privacy \u0026 Telemetry","mode":"clean","target":"$env:APPDATA\\Microsoft\\Windows\\Recent\\AutomaticDestinations | $env:APPDATA\\Microsoft\\Windows\\Recent\\CustomDestinations"},{"id":148,"name":"Disable Telemetry, Copilot, Recall AI, Activity Publishing, Start Ads \u0026 Widgets","category":"Privacy \u0026 Telemetry","mode":"audit","target":"HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Policies"},{"id":149,"name":"Orphaned App Folder Audit (%AppData%, %LocalAppData%, Programs \u0026 ProgramData)","category":"Orphaned \u0026 Ghost Leftovers","mode":"audit","target":"HKLM/HKCU Uninstall \u0026 Run registry + .lnk targets"},{"id":150,"name":"Orphaned Uninstall Registry Keys Audit (Missing Install Locations)","category":"Orphaned \u0026 Ghost Leftovers","mode":"audit","target":"HKLM/HKCU Uninstall \u0026 Run registry + .lnk targets"},{"id":151,"name":"Orphaned Scheduled Tasks \u0026 Windows Services Audit (Missing EXEs)","category":"Orphaned \u0026 Ghost Leftovers","mode":"audit","target":"HKLM/HKCU Uninstall \u0026 Run registry + .lnk targets"},{"id":152,"name":"Clean Orphaned Autorun (Run / RunOnce) Registry Entries Pointing to Missing EXEs","category":"Orphaned \u0026 Ghost Leftovers","mode":"audit","target":"HKLM/HKCU Uninstall \u0026 Run registry + .lnk targets"},{"id":153,"name":"Deep Broken .lnk Shortcuts \u0026 Dead Shell Extension COM Audit","category":"Orphaned \u0026 Ghost Leftovers","mode":"audit","target":"HKLM/HKCU Uninstall \u0026 Run registry + .lnk targets"},{"id":154,"name":"Remove Microsoft UWP Bloatware (Clipchamp, Bing, Solitaire, Cortana, Teams, Widgets, PhoneLink, etc.)","category":"Windows, Edge \u0026 ASUS Debloat","mode":"debloat","target":"AppX Package Manager / OneDrive / ASUS OEM paths"},{"id":155,"name":"Remove Xbox Overlays, GamingApp, Windows Camera \u0026 Legacy WMP (Optional)","category":"Windows, Edge \u0026 ASUS Debloat","mode":"debloat","target":"AppX Package Manager / OneDrive / ASUS OEM paths"},{"id":156,"name":"Uninstall Microsoft OneDrive \u0026 Clean Leftover AppData/ProgramData","category":"Windows, Edge \u0026 ASUS Debloat","mode":"debloat","target":"AppX Package Manager / OneDrive / ASUS OEM paths"},{"id":157,"name":"Deep Remove Microsoft Edge, EdgeWebView2, EdgeUpdate Tasks \u0026 Autostart","category":"Windows, Edge \u0026 ASUS Debloat","mode":"debloat","target":"%LOCALAPPDATA%\\Microsoft\\Edge\\User Data\\Default\\Cache"},{"id":158,"name":"ASUS Armoury Crate, MyASUS, ROG, GiftBox, Diagnosis, Splendid \u0026 C:\\ASUS Caches/Logs","category":"Windows, Edge \u0026 ASUS Debloat","mode":"debloat","target":"$env:LOCALAPPDATA\\ASUS\\ArmouryCrate\\Cache | $env:LOCALAPPDATA\\ASUS\\ArmouryCrate\\Logs | C:\\ProgramData\\ASUS\\ASCR\\logs"},{"id":159,"name":"OEM Companion \u0026 Trial Remnants (Realtek, Intel Graphics/DSA, Synaptics, McAfee/Norton)","category":"Windows, Edge \u0026 ASUS Debloat","mode":"debloat","target":"C:\\ProgramData\\Intel\\DSA\\Downloads | C:\\ProgramData\\Intel\\DSA\\Logs | $env:LOCALAPPDATA\\Packages\\AppUp.IntelGraphicsExperience*\\LocalCache"},{"id":160,"name":"Uninstall ASUS Bloatware Apps (Armoury Crate, ASUS GiftBox \u0026 MyASUS UWP)","category":"Windows, Edge \u0026 ASUS Debloat","mode":"debloat","target":"C:\\ASUS, %PROGRAMDATA%\\ASUS, Armoury Crate caches"}]
'@
$RawCatalog = $CatalogJson | ConvertFrom-Json

# Helper formatters
function Format-Bytes([double]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f [Math]::Max(0, $Bytes))
}

function Format-Stopwatch([double]$Ms) {
    if ($Ms -lt 0) { $Ms = 0 }
    $totalSec = [Math]::Floor($Ms / 1000.0)
    $mins = [int][Math]::Floor($totalSec / 60.0)
    $secs = [int]($totalSec % 60.0)
    $tenths = [int]([Math]::Floor($Ms / 100.0) % 10)
    return ('{0:00}:{1:00}.{2:0}' -f $mins, $secs, $tenths)
}

function Format-CompactMs([double]$Ms) {
    if ($Ms -le 0) { return [string][char]0x2014 }
    if ($Ms -lt 1000) { return ('{0:N0}ms' -f $Ms) }
    if ($Ms -lt 60000) { return ('{0:N1}s' -f ($Ms / 1000.0)) }
    return (Format-Stopwatch $Ms)
}

function Get-SafetyRule([string]$Mode) {
    switch ($Mode) {
        'preserved' { return 'Brave Browser is explicitly guarded and skipped on every run. No cache, profile, or session files under %LOCALAPPDATA%\BraveSoftware are modified.' }
        'audit'     { return 'Read-only inspection. Counts items and reports findings without deleting files or changing system settings.' }
        'debloat'   { return 'Optional Windows/OEM debloat step targeting preinstalled bloatware packages, telemetry, or OEM companions.' }
        default     { return 'Traverses safely without following NTFS junctions or reparse points, and guards protected OS, user, and Brave Browser paths.' }
    }
}

function Get-ModeBadge([string]$Mode) {
    switch ($Mode) {
        'preserved' { return 'PROTECTED' }
        'audit'     { return 'AUDIT' }
        'debloat'   { return 'DEBLOAT' }
        default     { return 'CLEAN' }
    }
}

# Build dynamic theme dictionary + WPF XAML
[xml]$XAML = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WinSweep 11"
        Height="800" Width="1280" MinHeight="640" MinWidth="980"
        WindowStartupLocation="CenterScreen"
        UseLayoutRounding="True"
        SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Ideal"
        TextOptions.TextRenderingMode="ClearType"
        Background="{DynamicResource PageBg}"
        Foreground="{DynamicResource TextPrimary}"
        FontFamily="Segoe UI Variable Text, Segoe UI">

    <Window.Resources>
        <!-- Default Pure White Light Theme Brushes -->
        <SolidColorBrush x:Key="PageBg" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="SidebarBg" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="CardBg" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="CardBorder" Color="#E5E7EB"/>
        <SolidColorBrush x:Key="DividerBrush" Color="#ECEEF2"/>
        <SolidColorBrush x:Key="TableHeaderBg" Color="#FAFAFA"/>
        <SolidColorBrush x:Key="InputBg" Color="#FAFAFA"/>
        <SolidColorBrush x:Key="SegmentedBg" Color="#F4F4F5"/>
        <SolidColorBrush x:Key="SegmentedActiveBg" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="SegmentedActiveBorder" Color="#E4E4E7"/>
        <SolidColorBrush x:Key="TextPrimary" Color="#0A0A0A"/>
        <SolidColorBrush x:Key="TextSecondary" Color="#3F3F46"/>
        <SolidColorBrush x:Key="TextMuted" Color="#71717A"/>
        <SolidColorBrush x:Key="NavActiveBg" Color="#0A0A0A"/>
        <SolidColorBrush x:Key="NavActiveFg" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="NavHoverBg" Color="#F4F4F5"/>
        <SolidColorBrush x:Key="RowHoverBg" Color="#FAFAFA"/>
        <SolidColorBrush x:Key="RowSelectedBg" Color="#F4F4F5"/>
        <SolidColorBrush x:Key="RowRunningBg" Color="#ECFDF5"/>
        <SolidColorBrush x:Key="ProgressTrackBg" Color="#F4F4F5"/>
        <SolidColorBrush x:Key="ActiveTimerBg" Color="#F0F9FF"/>
        <SolidColorBrush x:Key="ActiveTimerBorder" Color="#38BDF8"/>
        <SolidColorBrush x:Key="BtnSecHover" Color="#F4F4F5"/>
        <SolidColorBrush x:Key="AutoOnBg" Color="#EFF6FF"/>
        <SolidColorBrush x:Key="AutoOnBorder" Color="#60A5FA"/>
        <SolidColorBrush x:Key="AutoOnFg" Color="#1D4ED8"/>
        <SolidColorBrush x:Key="CodeBoxBg" Color="#FAFAFA"/>
        <SolidColorBrush x:Key="ScrollThumb" Color="#D4D4D8"/>
        <SolidColorBrush x:Key="ProgBoxBg" Color="#F0FDF4"/>
        <SolidColorBrush x:Key="ProgBoxBorder" Color="#86EFAC"/>
        <SolidColorBrush x:Key="ProgTrackGreen" Color="#DCFCE7"/>
        <SolidColorBrush x:Key="ProgPctGreen" Color="#15803D"/>
        <SolidColorBrush x:Key="PiecesWellBg" Color="#FAFAFA"/>
        <SolidColorBrush x:Key="PiecePending" Color="#E5E7EB"/>
        <SolidColorBrush x:Key="PiecesBtnBg" Color="#0A0A0A"/>
        <SolidColorBrush x:Key="PiecesBtnFg" Color="#FFFFFF"/>

        <!-- Clean slim vertical ScrollBar with proper minimum thumb height (prevents WPF LayoutClip) -->
        <Style TargetType="{x:Type ScrollBar}">
            <Style.Resources>
                <sys:Double xmlns:sys="clr-namespace:System;assembly=mscorlib" x:Key="{x:Static SystemParameters.VerticalScrollBarButtonHeightKey}">72</sys:Double>
            </Style.Resources>
            <Setter Property="Stylus.IsFlicksEnabled" Value="False"/>
            <Setter Property="OverridesDefaultStyle" Value="True"/>
            <Setter Property="Width" Value="10"/>
            <Setter Property="MinWidth" Value="10"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="{x:Type ScrollBar}">
                        <Grid Background="Transparent" Margin="0,2,2,2">
                            <Track x:Name="PART_Track" Orientation="Vertical" IsDirectionReversed="True">
                                <Track.DecreaseRepeatButton>
                                    <RepeatButton Command="{x:Static ScrollBar.PageUpCommand}" Focusable="False">
                                        <RepeatButton.Template>
                                            <ControlTemplate TargetType="{x:Type RepeatButton}">
                                                <Border Background="Transparent"/>
                                            </ControlTemplate>
                                        </RepeatButton.Template>
                                    </RepeatButton>
                                </Track.DecreaseRepeatButton>
                                <Track.IncreaseRepeatButton>
                                    <RepeatButton Command="{x:Static ScrollBar.PageDownCommand}" Focusable="False">
                                        <RepeatButton.Template>
                                            <ControlTemplate TargetType="{x:Type RepeatButton}">
                                                <Border Background="Transparent"/>
                                            </ControlTemplate>
                                        </RepeatButton.Template>
                                    </RepeatButton>
                                </Track.IncreaseRepeatButton>
                                <Track.Thumb>
                                    <Thumb MinHeight="36">
                                        <Thumb.Template>
                                            <ControlTemplate TargetType="{x:Type Thumb}">
                                                <Border Background="{DynamicResource ScrollThumb}" CornerRadius="3" Margin="2,0,1,0"/>
                                            </ControlTemplate>
                                        </Thumb.Template>
                                    </Thumb>
                                </Track.Thumb>
                            </Track>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Primary Blue Button -->
        <Style x:Key="PrimaryBtn" TargetType="Button">
            <Setter Property="Background" Value="#1A73E8"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="14,0"/>
            <Setter Property="Height" Value="36"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#1557B0"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#174EA6"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bd" Property="Opacity" Value="0.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Secondary Outlined Button -->
        <Style x:Key="SecondaryBtn" TargetType="Button">
            <Setter Property="Background" Value="{DynamicResource CardBg}"/>
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource CardBorder}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,0"/>
            <Setter Property="Height" Value="36"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="{DynamicResource BtnSecHover}"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="bd" Property="Opacity" Value="0.78"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bd" Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Sidebar Nav Button -->
        <Style x:Key="NavBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
            <Setter Property="BorderBrush" Value="Transparent"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Height" Value="38"/>
            <Setter Property="Padding" Value="11,0"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="HorizontalContentAlignment" Value="Left"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="7" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Opacity" Value="0.88"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.4"/>
                                <Setter Property="Cursor" Value="Arrow"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Segmented Filter Pill Button -->
        <Style x:Key="SegBtn" TargetType="Button">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
            <Setter Property="BorderBrush" Value="Transparent"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Height" Value="28"/>
            <Setter Property="Padding" Value="11,0"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="5" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Card Surface Style -->
        <Style x:Key="SurfaceCard" TargetType="Border">
            <Setter Property="Background" Value="{DynamicResource CardBg}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource CardBorder}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="10"/>
        </Style>

        <!-- Dark Terminal KPI Card -->
        <Style x:Key="TermStatCard" TargetType="Border">
            <Setter Property="Background" Value="#0F1622"/>
            <Setter Property="BorderBrush" Value="#1E293B"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="6"/>
            <Setter Property="Padding" Value="18,14"/>
        </Style>

        <!-- Modern ComboBox -->
        <Style x:Key="ModernCombo" TargetType="ComboBox">
            <Setter Property="Height" Value="34"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
            <Setter Property="Background" Value="{DynamicResource InputBg}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource CardBorder}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="10,0,26,0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBox">
                        <Grid>
                            <ToggleButton Name="ToggleButton"
                                          IsChecked="{Binding Path=IsDropDownOpen,Mode=TwoWay,RelativeSource={RelativeSource TemplatedParent}}"
                                          Focusable="False" ClickMode="Press" Cursor="Hand">
                                <ToggleButton.Template>
                                    <ControlTemplate TargetType="ToggleButton">
                                        <Border Background="{DynamicResource InputBg}"
                                                BorderBrush="{DynamicResource CardBorder}"
                                                BorderThickness="1" CornerRadius="6">
                                            <Grid>
                                                <Path HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0"
                                                      Data="M 0 0 L 4 4 L 8 0" Stroke="{DynamicResource TextMuted}"
                                                      StrokeThickness="1.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
                                            </Grid>
                                        </Border>
                                    </ControlTemplate>
                                </ToggleButton.Template>
                            </ToggleButton>
                            <ContentPresenter Name="ContentSite" IsHitTestVisible="False"
                                              Content="{TemplateBinding SelectionBoxItem}"
                                              ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                                              Margin="11,0,28,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                            <Popup Name="Popup" Placement="Bottom" IsOpen="{TemplateBinding IsDropDownOpen}"
                                   AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
                                <Border Margin="0,4,0,0" MinWidth="{TemplateBinding ActualWidth}" MaxHeight="340"
                                        Background="{DynamicResource CardBg}"
                                        BorderBrush="{DynamicResource CardBorder}"
                                        BorderThickness="1" CornerRadius="7" Padding="4">
                                    <ScrollViewer VerticalScrollBarVisibility="Auto">
                                        <StackPanel IsItemsHost="True"/>
                                    </ScrollViewer>
                                </Border>
                            </Popup>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Setter Property="ItemContainerStyle">
                <Setter.Value>
                    <Style TargetType="ComboBoxItem">
                        <Setter Property="Padding" Value="9,6"/>
                        <Setter Property="FontSize" Value="12"/>
                        <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
                        <Setter Property="Cursor" Value="Hand"/>
                        <Setter Property="Template">
                            <Setter.Value>
                                <ControlTemplate TargetType="ComboBoxItem">
                                    <Border x:Name="ib" Background="Transparent" CornerRadius="4" Padding="{TemplateBinding Padding}">
                                        <ContentPresenter/>
                                    </Border>
                                    <ControlTemplate.Triggers>
                                        <Trigger Property="IsHighlighted" Value="True">
                                            <Setter TargetName="ib" Property="Background" Value="{DynamicResource RowSelectedBg}"/>
                                        </Trigger>
                                        <Trigger Property="IsSelected" Value="True">
                                            <Setter TargetName="ib" Property="Background" Value="{DynamicResource RowSelectedBg}"/>
                                            <Setter Property="FontWeight" Value="SemiBold"/>
                                        </Trigger>
                                    </ControlTemplate.Triggers>
                                </ControlTemplate>
                            </Setter.Value>
                        </Setter>
                    </Style>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Clean Dashboard Task Row Item -->
        <Style x:Key="TaskRowContainer" TargetType="ListBoxItem">
            <Setter Property="Padding" Value="0"/>
            <Setter Property="Margin" Value="0"/>
            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ListBoxItem">
                        <Border x:Name="rowBd" Background="{Binding RowBg}"
                                BorderBrush="{DynamicResource DividerBrush}" BorderThickness="0,0,0,1">
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="4"/>
                                    <ColumnDefinition Width="*"/>
                                </Grid.ColumnDefinitions>
                                <Rectangle Grid.Column="0" Fill="{Binding RowAccent}"/>
                                <Border Grid.Column="1" Padding="12,6.5,14,6.5">
                                    <ContentPresenter/>
                                </Border>
                            </Grid>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="rowBd" Property="Opacity" Value="0.92"/>
                            </Trigger>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="rowBd" Property="BorderBrush" Value="#10B981"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Terminal Log Row Container -->
        <Style x:Key="TermRowContainer" TargetType="ListBoxItem">
            <Setter Property="Padding" Value="0"/>
            <Setter Property="Margin" Value="0"/>
            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
            <Setter Property="Focusable" Value="False"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ListBoxItem">
                        <Border Background="{Binding TermBg}" BorderBrush="{Binding TermAccent}" BorderThickness="3,0,0,0" Padding="10,3.5,12,3.5">
                            <ContentPresenter/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Grid x:Name="RootZoomHost" Background="{DynamicResource PageBg}">
        <Grid.LayoutTransform>
            <ScaleTransform x:Name="RootZoom" ScaleX="1" ScaleY="1"/>
        </Grid.LayoutTransform>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="162"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <!-- LEFT SIDEBAR -->
        <Border Grid.Column="0" Background="{DynamicResource SidebarBg}"
                BorderBrush="{DynamicResource CardBorder}" BorderThickness="0,0,1,0"
                Padding="14,20,14,16">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <StackPanel Grid.Row="0">
                    <TextBlock Text="WinSweep 11" FontSize="15" FontWeight="Bold"
                               Foreground="{DynamicResource TextPrimary}" Margin="4,0,0,22"/>

                    <Button x:Name="BtnNavDashboard" Style="{StaticResource NavBtn}" Margin="0,0,0,4">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Path x:Name="IconNavDashboard" Width="15" Height="15" Margin="0,0,10,0" Stretch="Uniform"
                                  Stroke="#FFFFFF" StrokeThickness="1.7" StrokeLineJoin="Round"
                                  Data="M1,1 H6 V6 H1 Z M9,1 H14 V6 H9 Z M1,9 H6 V14 H1 Z M9,9 H14 V14 H9 Z"/>
                            <TextBlock Text="Dashboard" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>

                    <Button x:Name="BtnNavLiveTasks" Style="{StaticResource NavBtn}" Margin="0,0,0,4">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Path x:Name="IconNavLiveTasks" Width="15" Height="15" Margin="0,0,10,0" Stretch="Uniform"
                                  Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.7"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                  Data="M5,3 H15 M5,8 H15 M5,13 H15 M1,3 H2 M1,8 H2 M1,13 H2"/>
                            <TextBlock Text="Live Tasks" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>

                    <Button x:Name="BtnNavTerminal" Style="{StaticResource NavBtn}" Margin="0,0,0,4">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Path x:Name="IconNavTerminal" Width="15" Height="15" Margin="0,0,10,0" Stretch="Uniform"
                                  Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.8"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                  Data="M2,3 L7,8 L2,13 M8,13 L14,13"/>
                            <TextBlock Text="Terminal UI" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>

                    <Button x:Name="BtnNavUpdates" Style="{StaticResource NavBtn}" Margin="0,0,0,4">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Path x:Name="IconNavUpdates" Width="15" Height="15" Margin="0,0,10,0" Stretch="Uniform"
                                  Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.7"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                  Data="M13,6 A5.5,5.5 0 0,0 3,4.2 L1.5,5.5 M1.5,2 V5.5 H5 M3,10 A5.5,5.5 0 0,0 13,11.8 L14.5,10.5 M14.5,14 V10.5 H11"/>
                            <TextBlock Text="Updates" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>

                    <Button x:Name="BtnNavUninstaller" Style="{StaticResource NavBtn}" Margin="0,0,0,4">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Path x:Name="IconNavUninstaller" Width="15" Height="15" Margin="0,0,10,0" Stretch="Uniform"
                                  Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.7"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                  Data="M2,4 H14 M5,4 V2.5 A1,1 0 0,1 6,1.5 H10 A1,1 0 0,1 11,2.5 V4 M3.5,4 L4.2,13.5 A1,1 0 0,0 5.2,14.5 H10.8 A1,1 0 0,0 11.8,13.5 L12.5,4 M6.5,7 V11.5 M9.5,7 V11.5"/>
                            <TextBlock Text="Uninstaller" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>

                    <Button x:Name="BtnNavSkip" Style="{StaticResource NavBtn}" IsEnabled="False" Margin="0,0,0,4">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Path x:Name="IconNavSkip" Width="14" Height="14" Margin="0,0,11,0" Stretch="Uniform"
                                  Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.8"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                  Data="M2,2 L9,8 L2,14 Z M12,2 L12,14"/>
                            <TextBlock Text="Skip Task" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>
                </StackPanel>

                <!-- Bottom Theme Toggle -->
                <Button x:Name="BtnThemeToggle" Grid.Row="2" Style="{StaticResource SecondaryBtn}"
                        Height="36" HorizontalContentAlignment="Left" Padding="12,0">
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                        <Path x:Name="IconTheme" Width="14" Height="14" Margin="0,0,9,0" Stretch="Uniform"
                              Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.7"
                              StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                              Data="M13.5,9.5 A6,6 0 1,1 5.5,1.5 A4.7,4.7 0 0,0 13.5,9.5 Z"/>
                        <TextBlock x:Name="TxtThemeLabel" Text="Dark Mode" FontSize="12.5" FontWeight="Medium"
                                   Foreground="{DynamicResource TextPrimary}" VerticalAlignment="Center"/>
                    </StackPanel>
                </Button>
            </Grid>
        </Border>

        <!-- MAIN CONTENT HOST -->
        <Grid Grid.Column="1" Background="{DynamicResource PageBg}" Margin="22,16,22,14">

            <!-- ============================================================ -->
            <!-- VIEW 1: LIVE TASKS (Task list + Green bar + Inspector)       -->
            <!-- ============================================================ -->
            <Grid x:Name="ViewDashboard" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <!-- Top Progress Banner Card (Green bar in a box) -->
                <Border Grid.Row="0" Style="{StaticResource SurfaceCard}" Padding="18,12" Margin="0,0,0,12">
                    <StackPanel>
                        <Grid Margin="0,0,0,8">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock x:Name="DashStatusTitle" Text="Ready to start cleanup"
                                       FontSize="15" FontWeight="SemiBold"
                                       Foreground="{DynamicResource TextPrimary}"
                                       TextTrimming="CharacterEllipsis"/>
                            <TextBlock x:Name="DashStatusBadge" Grid.Column="1" Text=""
                                       FontSize="11.5" FontWeight="SemiBold"
                                       Foreground="#059669" VerticalAlignment="Center" Margin="12,0,0,0"/>
                        </Grid>
                        <Border Background="{DynamicResource ProgBoxBg}"
                                BorderBrush="{DynamicResource ProgBoxBorder}"
                                BorderThickness="1" CornerRadius="7" Padding="10,7">
                            <Grid>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="52"/>
                                </Grid.ColumnDefinitions>
                                <Border x:Name="DashProgTrack" Grid.Column="0" Height="10" CornerRadius="5"
                                        Background="{DynamicResource ProgTrackGreen}" VerticalAlignment="Center" ClipToBounds="True">
                                    <Border x:Name="DashProgFill" HorizontalAlignment="Left" Width="0" Height="10"
                                            CornerRadius="5" Background="#10B981"/>
                                </Border>
                                <TextBlock x:Name="DashProgPct" Grid.Column="1" Text="0.0%"
                                           FontSize="12" FontWeight="Bold"
                                           Foreground="{DynamicResource ProgPctGreen}"
                                           HorizontalAlignment="Right" VerticalAlignment="Center"/>
                            </Grid>
                        </Border>
                    </StackPanel>
                </Border>

                <!-- KPI Grid (Bigger boxes, same 2 rows x 3 cols, last card split) -->
                <Grid Grid.Row="1" Margin="0,0,0,12">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="12"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>

                    <!-- Row 1, Col 1 -->
                    <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource SurfaceCard}" Padding="20,17">
                        <StackPanel>
                            <TextBlock Text="Total File Count" FontSize="13" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="DashStatFiles" Text="0"
                                       FontSize="28" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,6,0,5"/>
                            <TextBlock x:Name="DashStatFilesSub" Text="Files processed" FontSize="12" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>

                    <!-- Row 1, Col 2 -->
                    <Border Grid.Row="0" Grid.Column="2" Style="{StaticResource SurfaceCard}" Padding="20,17">
                        <StackPanel>
                            <TextBlock Text="File Size Freed" FontSize="13" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="DashStatSize" Text="0 B"
                                       FontSize="28" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,6,0,5"/>
                            <TextBlock Text="Brave excluded" FontSize="12" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>

                    <!-- Row 1, Col 3 -->
                    <Border Grid.Row="0" Grid.Column="4" Style="{StaticResource SurfaceCard}" Padding="20,17">
                        <StackPanel>
                            <TextBlock Text="Tasks Done" FontSize="13" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="DashStatDone" Text="0/158"
                                       FontSize="28" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,6,0,5"/>
                            <TextBlock x:Name="DashStatDoneSub" Text="0% of queue" FontSize="12" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>

                    <!-- Row 2, Col 1 -->
                    <Border Grid.Row="2" Grid.Column="0" Style="{StaticResource SurfaceCard}" Padding="20,17">
                        <StackPanel>
                            <TextBlock Text="Total Time" FontSize="13" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="DashStatTime" Text="00:00.0"
                                       FontSize="28" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,6,0,5"/>
                            <TextBlock x:Name="DashStatTimeSub" Text="Ready to start" FontSize="12" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>

                    <!-- Row 2, Col 2 -->
                    <Border x:Name="DashTimerCard" Grid.Row="2" Grid.Column="2" Style="{StaticResource SurfaceCard}" Padding="20,17">
                        <StackPanel>
                            <TextBlock Text="Task Timer" FontSize="13" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="DashStatTaskTimer" Text="00:00.0"
                                       FontSize="28" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,6,0,5"/>
                            <TextBlock x:Name="DashStatTaskTimerSub" Text="Resets for every task" FontSize="12" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>

                    <!-- Row 2, Col 3 (Split: Blocked to Delete | Skipped Tasks) -->
                    <Border Grid.Row="2" Grid.Column="4" Style="{StaticResource SurfaceCard}" Padding="0">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="1"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0" Margin="18,17,12,17">
                                <TextBlock Text="Blocked to Delete" FontSize="12.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                <TextBlock x:Name="DashStatBlocked" Text="2"
                                           FontSize="28" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,6,0,5"/>
                                <TextBlock x:Name="DashStatBlockedSub" Text="2 Brave · locked" FontSize="11.5" Foreground="{DynamicResource TextMuted}"/>
                            </StackPanel>
                            <Rectangle Grid.Column="1" Fill="{DynamicResource DividerBrush}" Margin="0,12,0,12"/>
                            <StackPanel Grid.Column="2" Margin="16,17,16,17">
                                <TextBlock Text="Skipped Tasks" FontSize="12.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                <TextBlock x:Name="DashStatSkipped" Text="0"
                                           FontSize="28" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,6,0,5"/>
                                <TextBlock x:Name="DashStatSkippedSub" Text="None skipped" FontSize="11.5" Foreground="{DynamicResource TextMuted}"/>
                            </StackPanel>
                        </Grid>
                    </Border>
                </Grid>

                <!-- Action Toolbar -->
                <Grid Grid.Row="2" Margin="0,0,0,12">
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                        <Button x:Name="BtnDashStart" Style="{StaticResource PrimaryBtn}" Margin="0,0,8,0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Path x:Name="IconDashStart" Width="11" Height="11" Margin="0,0,8,0" Stretch="Uniform"
                                      Stroke="#FFFFFF" StrokeThickness="1.8" StrokeLineJoin="Round" Fill="Transparent"
                                      Data="M2,1 L12,7 L2,13 Z"/>
                                <TextBlock x:Name="TxtDashStart" Text="Start Cleanup" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="BtnDashReset" Style="{StaticResource SecondaryBtn}">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Path Width="13" Height="13" Margin="0,0,7,0" Stretch="Uniform"
                                      Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.7"
                                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Data="M1,4 V9 H6 M2.5,12 A6,6 0 1,0 1.5,5.5 L1,9"/>
                                <TextBlock Text="Reset" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <TextBlock x:Name="TxtToastDash" Text="" FontSize="12" Foreground="#059669"
                                   FontWeight="Medium" VerticalAlignment="Center" Margin="14,0,0,0"/>
                    </StackPanel>

                    <Button x:Name="BtnDashExport" Style="{StaticResource SecondaryBtn}" HorizontalAlignment="Right">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Path Width="13" Height="13" Margin="0,0,7,0" Stretch="Uniform"
                                  Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.6"
                                  StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                  Data="M3,1 H9 L13,5 V15 H3 Z M9,1 V5 H13 M6,9 H10 M6,12 H10"/>
                            <TextBlock Text="Export Report" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>
                </Grid>

                <!-- Search & Category Filter Bar Card -->
                <Border Grid.Row="3" Style="{StaticResource SurfaceCard}" CornerRadius="8" Padding="12,9" Margin="0,0,0,10">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="10"/>
                            <ColumnDefinition Width="260"/>
                        </Grid.ColumnDefinitions>

                        <!-- Search Input -->
                        <Border Grid.Column="0" Height="34" CornerRadius="6"
                                Background="{DynamicResource InputBg}"
                                BorderBrush="{DynamicResource CardBorder}" BorderThickness="1">
                            <Grid>
                                <Path Width="13" Height="13" Stretch="Uniform" HorizontalAlignment="Left"
                                      VerticalAlignment="Center" Margin="11,0,0,0"
                                      Stroke="#94A3B8" StrokeThickness="1.8" StrokeStartLineCap="Round"
                                      Data="M6,1 A5,5 0 1,0 6,11 A5,5 0 1,0 6,1 M9.8,9.8 L14,14"/>
                                <TextBox x:Name="TxtSearch" Background="Transparent" BorderThickness="0"
                                         VerticalContentAlignment="Center" Padding="32,0,10,0"
                                         FontSize="12" Foreground="{DynamicResource TextPrimary}"
                                         CaretBrush="{DynamicResource TextPrimary}"/>
                                <TextBlock x:Name="TxtSearchHint" Text="Search tasks, IDs, or paths"
                                           IsHitTestVisible="False" FontSize="12" Foreground="#94A3B8"
                                           VerticalAlignment="Center" Margin="32,0,0,0"/>
                            </Grid>
                        </Border>

                        <!-- Category Dropdown -->
                        <ComboBox x:Name="CmbCategory" Grid.Column="2" Style="{StaticResource ModernCombo}"/>
                    </Grid>
                </Border>

                <!-- Task Table + Optional Right Inspector -->
                <Grid Grid.Row="4">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>

                    <!-- Task Table Card -->
                    <Border Grid.Column="0" Style="{StaticResource SurfaceCard}" CornerRadius="8" ClipToBounds="True">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                            </Grid.RowDefinitions>

                            <!-- Showing X of 160 bar -->
                            <Border Grid.Row="0" BorderBrush="{DynamicResource DividerBrush}" BorderThickness="0,0,0,1"
                                    Padding="16,10">
                                <Grid>
                                    <TextBlock FontSize="12" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center">
                                        <Run Text="Showing "/>
                                        <Run x:Name="RunShownCount" Text="160" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                        <Run Text=" of 160 tasks"/>
                                    </TextBlock>
                                    <TextBlock Text="Click any row to inspect Windows path &amp; safety rule"
                                               FontSize="11.5" Foreground="{DynamicResource TextMuted}"
                                               HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                </Grid>
                            </Border>

                            <!-- Table Column Headers -->
                            <Border Grid.Row="1" Background="{DynamicResource TableHeaderBg}"
                                    BorderBrush="{DynamicResource CardBorder}" BorderThickness="0,0,0,1"
                                    Padding="16,7,24,7">
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="48"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="92"/>
                                        <ColumnDefinition Width="72"/>
                                        <ColumnDefinition Width="88"/>
                                        <ColumnDefinition Width="72"/>
                                    </Grid.ColumnDefinitions>
                                    <TextBlock Grid.Column="0" Text="ID" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                    <TextBlock Grid.Column="1" Text="Task" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                    <TextBlock Grid.Column="2" Text="State" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                    <TextBlock Grid.Column="3" Text="Files" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Right"/>
                                    <TextBlock Grid.Column="4" Text="Size" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Right"/>
                                    <TextBlock Grid.Column="5" Text="Time" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Right"/>
                                </Grid>
                            </Border>

                            <!-- Virtualized Scrollable Task List -->
                            <ListBox x:Name="TaskList" Grid.Row="2"
                                     Background="Transparent" BorderThickness="0"
                                     ItemContainerStyle="{StaticResource TaskRowContainer}"
                                     ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                                     ScrollViewer.VerticalScrollBarVisibility="Auto"
                                     VirtualizingStackPanel.IsVirtualizing="True"
                                     VirtualizingStackPanel.VirtualizationMode="Recycling">
                                <ListBox.ItemTemplate>
                                    <DataTemplate>
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="48"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="92"/>
                                                <ColumnDefinition Width="72"/>
                                                <ColumnDefinition Width="88"/>
                                                <ColumnDefinition Width="72"/>
                                            </Grid.ColumnDefinitions>
                                            <TextBlock Grid.Column="0" Text="{Binding IdStr}"
                                                       FontSize="11.5" FontWeight="Medium"
                                                       Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center"/>
                                            <StackPanel Grid.Column="1" Margin="0,0,12,0" VerticalAlignment="Center" ToolTip="{Binding Name}">
                                                <TextBlock Text="{Binding Name}" FontSize="12" FontWeight="{Binding NameWeight}"
                                                           Foreground="{Binding NameColor}"
                                                           TextTrimming="CharacterEllipsis"/>
                                                <TextBlock Text="{Binding Category}" FontSize="10.5"
                                                           Foreground="{DynamicResource TextMuted}"
                                                           TextTrimming="CharacterEllipsis" Margin="0,1.5,0,0"/>
                                            </StackPanel>
                                            <TextBlock Grid.Column="2" Text="{Binding StateText}" FontSize="11.5"
                                                       FontWeight="{Binding StateWeight}"
                                                       Foreground="{Binding StateColor}" VerticalAlignment="Center"/>
                                            <TextBlock Grid.Column="3" Text="{Binding FilesText}"
                                                       FontSize="11.5"
                                                       Foreground="{DynamicResource TextSecondary}"
                                                       HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                            <TextBlock Grid.Column="4" Text="{Binding SizeText}"
                                                       FontSize="11.5"
                                                       Foreground="{DynamicResource TextSecondary}"
                                                       HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                            <TextBlock Grid.Column="5" Text="{Binding TimeText}"
                                                       FontSize="11.5"
                                                       Foreground="{Binding TimeColor}"
                                                       HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                        </Grid>
                                    </DataTemplate>
                                </ListBox.ItemTemplate>
                            </ListBox>

                            <!-- Empty Filter Overlay -->
                            <StackPanel x:Name="EmptyStatePanel" Grid.Row="2" Visibility="Collapsed"
                                        VerticalAlignment="Center" HorizontalAlignment="Center" Margin="24">
                                <TextBlock Text="No tasks match your search or filters." FontSize="12.5"
                                           Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Center"/>
                                <Button x:Name="BtnClearFilters" Content="Clear filters" Style="{StaticResource SecondaryBtn}"
                                        Height="30" Padding="12,0" Margin="0,10,0,0" HorizontalAlignment="Center"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <!-- Slide-in Task Inspector Drawer -->
                    <Border x:Name="InspectorPanel" Grid.Column="1" Width="274" Visibility="Collapsed"
                            Style="{StaticResource SurfaceCard}" CornerRadius="8" Margin="10,0,0,0"
                            Padding="13,11" VerticalAlignment="Stretch">
                        <ScrollViewer VerticalScrollBarVisibility="Auto">
                            <StackPanel>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="Auto"/>
                                    </Grid.ColumnDefinitions>
                                    <StackPanel Grid.Column="0">
                                        <TextBlock x:Name="InspMeta" Text="Task #001"
                                                   FontSize="11" FontWeight="Medium"
                                                   Foreground="{DynamicResource TextMuted}"/>
                                        <TextBlock x:Name="InspTitle" Text="" FontSize="12.5" FontWeight="SemiBold"
                                                   Foreground="{DynamicResource TextPrimary}" TextWrapping="Wrap" Margin="0,3,0,0"/>
                                    </StackPanel>
                                    <Button x:Name="BtnCloseInsp" Grid.Column="1" Background="Transparent" BorderThickness="0"
                                            Width="24" Height="24" Cursor="Hand" VerticalAlignment="Top">
                                        <Path Width="10" Height="10" Stretch="Uniform"
                                              Stroke="{DynamicResource TextMuted}" StrokeThickness="2"
                                              StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                              Data="M1,1 L11,11 M11,1 L1,11"/>
                                    </Button>
                                </Grid>

                                <Border x:Name="InspBadge" HorizontalAlignment="Left" CornerRadius="4"
                                        Padding="7,2" Margin="0,8,0,0" Background="#E0F2FE">
                                    <TextBlock x:Name="InspBadgeText" Text="CLEAN" FontSize="9.5" FontWeight="Bold" Foreground="#0369A1"/>
                                </Border>

                                <Rectangle Height="1" Fill="{DynamicResource DividerBrush}" Margin="0,8,0,8"/>

                                <TextBlock Text="Windows target path" FontSize="11" FontWeight="Medium"
                                           Foreground="{DynamicResource TextMuted}"/>
                                <Border Background="{DynamicResource CodeBoxBg}"
                                        BorderBrush="{DynamicResource CardBorder}" BorderThickness="1"
                                        CornerRadius="5" Padding="8,6" Margin="0,4,0,0">
                                    <TextBox x:Name="InspPath" Background="Transparent" BorderThickness="0"
                                             IsReadOnly="True" TextWrapping="Wrap"
                                             FontFamily="Cascadia Mono, Consolas" FontSize="10.5"
                                             Foreground="{DynamicResource TextPrimary}"/>
                                </Border>

                                <Rectangle Height="1" Fill="{DynamicResource DividerBrush}" Margin="0,8,0,8"/>

                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <StackPanel Grid.Column="0">
                                        <TextBlock Text="Files" FontSize="10.5" Foreground="{DynamicResource TextMuted}"/>
                                        <TextBlock x:Name="InspFiles" Text="—"
                                                   FontSize="12.5" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,2,0,0"/>
                                    </StackPanel>
                                    <StackPanel Grid.Column="1">
                                        <TextBlock Text="Size" FontSize="10.5" Foreground="{DynamicResource TextMuted}"/>
                                        <TextBlock x:Name="InspSize" Text="—"
                                                   FontSize="12.5" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,2,0,0"/>
                                    </StackPanel>
                                    <StackPanel Grid.Column="2">
                                        <TextBlock Text="Time" FontSize="10.5" Foreground="{DynamicResource TextMuted}"/>
                                        <TextBlock x:Name="InspTime" Text="—"
                                                   FontSize="12.5" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,2,0,0"/>
                                    </StackPanel>
                                </Grid>

                                <Rectangle Height="1" Fill="{DynamicResource DividerBrush}" Margin="0,8,0,8"/>

                                <TextBlock Text="Safety rule" FontSize="10.5" FontWeight="Medium"
                                           Foreground="{DynamicResource TextMuted}"/>
                                <TextBlock x:Name="InspRule" Text="" FontSize="10.5" LineHeight="14.5"
                                           Foreground="{DynamicResource TextSecondary}" TextWrapping="Wrap" Margin="0,3,0,0"/>
                                <TextBlock x:Name="InspNote" Text="" FontSize="10" FontStyle="Italic"
                                           Foreground="{DynamicResource TextMuted}" TextWrapping="Wrap" Margin="0,4,0,0"/>
                            </StackPanel>
                        </ScrollViewer>
                    </Border>
                </Grid>
            </Grid>

            <!-- ============================================================ -->
            <!-- VIEW 2: TERMINAL UI                                          -->
            <!-- ============================================================ -->
            <Grid x:Name="ViewTerminal" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <!-- Terminal Action Toolbar -->
                <Grid Grid.Row="0" Margin="0,0,0,12">
                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                        <Button x:Name="BtnTermStart" Style="{StaticResource PrimaryBtn}" Margin="0,0,8,0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Path x:Name="IconTermStart" Width="11" Height="11" Margin="0,0,8,0" Stretch="Uniform"
                                      Stroke="#FFFFFF" StrokeThickness="1.8" StrokeLineJoin="Round" Fill="Transparent"
                                      Data="M2,1 L12,7 L2,13 Z"/>
                                <TextBlock x:Name="TxtTermStart" Text="Start Terminal Run" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="BtnTermReset" Style="{StaticResource SecondaryBtn}">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Path Width="13" Height="13" Margin="0,0,7,0" Stretch="Uniform"
                                      Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.7"
                                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Data="M1,4 V9 H6 M2.5,12 A6,6 0 1,0 1.5,5.5 L1,9"/>
                                <TextBlock Text="Reset" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </StackPanel>

                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                        <Button x:Name="BtnAutoScroll" Style="{StaticResource SecondaryBtn}"
                                Background="{DynamicResource AutoOnBg}"
                                BorderBrush="{DynamicResource AutoOnBorder}"
                                Foreground="{DynamicResource AutoOnFg}"
                                Margin="0,0,8,0">
                            <TextBlock x:Name="TxtAutoScroll" Text="Auto-scroll: On" VerticalAlignment="Center"/>
                        </Button>

                        <Button x:Name="BtnLogFilter" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,0">
                            <TextBlock x:Name="TxtLogFilter" Text="All Logged" VerticalAlignment="Center"/>
                        </Button>

                        <Button x:Name="BtnCopyLog" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Path Width="13" Height="13" Margin="0,0,7,0" Stretch="Uniform"
                                      Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.6"
                                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Data="M5,4 H13 V14 H5 Z M3,11 H2 V1 H10 V2"/>
                                <TextBlock x:Name="TxtCopyLog" Text="Copy Log" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="BtnTermExport" Style="{StaticResource SecondaryBtn}">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Path Width="13" Height="13" Margin="0,0,7,0" Stretch="Uniform"
                                      Stroke="{DynamicResource TextSecondary}" StrokeThickness="1.6"
                                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"
                                      Data="M3,1 H9 L13,5 V15 H3 Z M9,1 V5 H13 M6,9 H10 M6,12 H10"/>
                                <TextBlock Text="Export TXT" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </StackPanel>
                </Grid>

                <!-- Dark Terminal Shell -->
                <Border Grid.Row="1" Background="#070B11" BorderBrush="#1E293B" BorderThickness="1"
                        CornerRadius="9" ClipToBounds="True">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                        </Grid.RowDefinitions>

                        <!-- Terminal Chrome Bar -->
                        <Border Grid.Row="0" Background="#111827" BorderBrush="#1E293B" BorderThickness="0,0,0,1"
                                Padding="16,9">
                            <Grid>
                                <TextBlock FontFamily="Cascadia Mono, Consolas" FontSize="11.5" VerticalAlignment="Center">
                                    <Run Text="Windows Terminal" FontWeight="SemiBold" Foreground="#F1F5F9"/>
                                    <Run Text="  ·  " Foreground="#475569"/>
                                    <Run Text="WinSweep11_Engine.ps1" Foreground="#38BDF8"/>
                                </TextBlock>
                                <TextBlock Text="WPF engine · 160 tasks · Brave preserved"
                                           FontFamily="Cascadia Mono, Consolas" FontSize="11"
                                           Foreground="#64748B" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                            </Grid>
                        </Border>

                        <!-- Terminal Inner Body -->
                        <Grid Grid.Row="1" Margin="16,12,16,10">
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>

                            <!-- Status & Green Progress Box -->
                            <Border Grid.Row="0" Background="#081711" BorderBrush="#166534" BorderThickness="1"
                                    CornerRadius="5" Padding="14,10" Margin="0,0,0,10">
                                <StackPanel>
                                    <Grid>
                                        <TextBlock x:Name="TermStatusText"
                                                   FontSize="12.5" FontWeight="Medium" Foreground="#ECFDF5" TextTrimming="CharacterEllipsis" Margin="0,0,56,0">
                                            <Run x:Name="TermSpinner" Text="· " Foreground="#22C55E"/>
                                            <Run x:Name="TermStatusLabel" Text="Ready to run terminal cleanup"/>
                                        </TextBlock>
                                        <TextBlock x:Name="TermProgPct" Text="0.0%"
                                                   FontSize="12.5" FontWeight="Bold" Foreground="#4ADE80"
                                                   HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                    </Grid>
                                    <Border Background="#0C241A" BorderBrush="#14532D" BorderThickness="1"
                                            CornerRadius="4" Padding="8,6" Margin="0,7,0,0" ClipToBounds="True">
                                        <Border x:Name="TermProgTrack" Height="9" CornerRadius="4.5" Background="#123325" ClipToBounds="True">
                                            <Border x:Name="TermProgFill" HorizontalAlignment="Left" Width="0" Height="9" CornerRadius="4.5" Background="#22C55E"/>
                                        </Border>
                                    </Border>
                                </StackPanel>
                            </Border>

                            <!-- 2x3 Terminal KPI Cards (Bigger boxes, same columns) -->
                            <Grid Grid.Row="1" Margin="0,0,0,10">
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="Auto"/>
                                    <RowDefinition Height="10"/>
                                    <RowDefinition Height="Auto"/>
                                </Grid.RowDefinitions>
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="10"/>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="10"/>
                                    <ColumnDefinition Width="*"/>
                                </Grid.ColumnDefinitions>

                                <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource TermStatCard}">
                                    <StackPanel>
                                        <TextBlock Text="Total File Count" FontSize="11.5" FontWeight="Medium" Foreground="#A1A1AA"/>
                                        <TextBlock x:Name="TermStatFiles" Text="0" FontSize="22" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,5,0,0"/>
                                    </StackPanel>
                                </Border>
                                <Border Grid.Row="0" Grid.Column="2" Style="{StaticResource TermStatCard}">
                                    <StackPanel>
                                        <TextBlock Text="File Size Freed" FontSize="11.5" FontWeight="Medium" Foreground="#A1A1AA"/>
                                        <TextBlock x:Name="TermStatSize" Text="0 B" FontSize="22" FontWeight="Bold" Foreground="#4ADE80" Margin="0,5,0,0"/>
                                    </StackPanel>
                                </Border>
                                <Border Grid.Row="0" Grid.Column="4" Style="{StaticResource TermStatCard}">
                                    <StackPanel>
                                        <TextBlock Text="Tasks Done" FontSize="11.5" FontWeight="Medium" Foreground="#A1A1AA"/>
                                        <TextBlock x:Name="TermStatDone" Text="0/158" FontSize="22" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,5,0,0"/>
                                    </StackPanel>
                                </Border>

                                <Border Grid.Row="2" Grid.Column="0" Style="{StaticResource TermStatCard}">
                                    <StackPanel>
                                        <TextBlock Text="Total Time" FontSize="11.5" FontWeight="Medium" Foreground="#A1A1AA"/>
                                        <TextBlock x:Name="TermStatTime" Text="00:00.0" FontSize="22" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,5,0,0"/>
                                    </StackPanel>
                                </Border>
                                <Border x:Name="TermTimerCard" Grid.Row="2" Grid.Column="2" Style="{StaticResource TermStatCard}">
                                    <StackPanel>
                                        <TextBlock Text="Task Timer" FontSize="11.5" FontWeight="Medium" Foreground="#A1A1AA"/>
                                        <TextBlock x:Name="TermStatTaskTimer" Text="00:00.0" FontSize="22" FontWeight="Bold" Foreground="#FBBF24" Margin="0,5,0,0"/>
                                    </StackPanel>
                                </Border>
                                <Border Grid.Row="2" Grid.Column="4" Style="{StaticResource TermStatCard}" Padding="0">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="1"/>
                                            <ColumnDefinition Width="*"/>
                                        </Grid.ColumnDefinitions>
                                        <StackPanel Grid.Column="0" Margin="16,14,8,14">
                                            <TextBlock Text="Blocked to Delete" FontSize="11" FontWeight="Medium" Foreground="#A1A1AA"/>
                                            <TextBlock x:Name="TermStatBlocked" Text="2" FontSize="22" FontWeight="Bold" Foreground="#FBBF24" Margin="0,5,0,0"/>
                                        </StackPanel>
                                        <Rectangle Grid.Column="1" Fill="#27272A" Margin="0,10,0,10"/>
                                        <StackPanel Grid.Column="2" Margin="14,14,12,14">
                                            <TextBlock Text="Skipped Tasks" FontSize="11" FontWeight="Medium" Foreground="#A1A1AA"/>
                                            <TextBlock x:Name="TermStatSkipped" Text="0" FontSize="22" FontWeight="Bold" Foreground="#FFFFFF" Margin="0,5,0,0"/>
                                        </StackPanel>
                                    </Grid>
                                </Border>
                            </Grid>

                            <!-- Terminal Output Table -->
                            <Border Grid.Row="2" Background="#04070C" BorderBrush="#1E293B" BorderThickness="1"
                                    CornerRadius="5" ClipToBounds="True">
                                <Grid>
                                    <Grid.RowDefinitions>
                                        <RowDefinition Height="Auto"/>
                                        <RowDefinition Height="*"/>
                                        <RowDefinition Height="Auto"/>
                                    </Grid.RowDefinitions>

                                    <Border Grid.Row="0" Background="#0F1622" BorderBrush="#1E293B" BorderThickness="0,0,0,1"
                                            Padding="12,6">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="46"/>
                                                <ColumnDefinition Width="68"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="86"/>
                                                <ColumnDefinition Width="96"/>
                                                <ColumnDefinition Width="74"/>
                                            </Grid.ColumnDefinitions>
                                            <TextBlock Grid.Column="0" Text="ID" FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B"/>
                                            <TextBlock Grid.Column="1" Text="STATE" FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B"/>
                                            <TextBlock Grid.Column="2" Text="TASK" FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B"/>
                                            <TextBlock Grid.Column="3" Text="FILES" FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B" HorizontalAlignment="Right"/>
                                            <TextBlock Grid.Column="4" Text="SIZE" FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B" HorizontalAlignment="Right"/>
                                            <TextBlock Grid.Column="5" Text="TIME" FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B" HorizontalAlignment="Right"/>
                                        </Grid>
                                    </Border>

                                    <!-- Welcome Screen (when idle and nothing logged yet) -->
                                    <StackPanel x:Name="TermWelcome" Grid.Row="1" Margin="16,28,16,16" VerticalAlignment="Top">
                                        <TextBlock Text="$ WinSweep11_Engine.ps1" FontFamily="Cascadia Mono, Consolas"
                                                   FontSize="12" Foreground="#CBD5E1"/>
                                        <TextBlock Text="Loaded 160 tasks across 15 categories · Brave Browser paths protected."
                                                   FontFamily="Cascadia Mono, Consolas" FontSize="11.5" Foreground="#64748B" Margin="0,9,0,0"/>
                                        <TextBlock Text="Each task starts a fresh stopwatch at 00:00.0 and logs total files, size freed, and time taken."
                                                   FontFamily="Cascadia Mono, Consolas" FontSize="11.5" Foreground="#64748B" Margin="0,6,0,0"/>
                                        <StackPanel Orientation="Horizontal" Margin="0,14,0,0">
                                            <TextBlock Text="Ready to run" FontFamily="Cascadia Mono, Consolas"
                                                       FontSize="12" Foreground="#38BDF8"/>
                                            <Rectangle x:Name="TermCursor" Width="7" Height="13" Fill="#38BDF8" Margin="3,1,0,0"/>
                                        </StackPanel>
                                    </StackPanel>

                                    <!-- Live Terminal Rows -->
                                    <ListBox x:Name="TermLogList" Grid.Row="1" Visibility="Collapsed"
                                             Background="Transparent" BorderThickness="0"
                                             ItemContainerStyle="{StaticResource TermRowContainer}"
                                             ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                                             ScrollViewer.VerticalScrollBarVisibility="Auto">
                                        <ListBox.ItemTemplate>
                                            <DataTemplate>
                                                <Grid>
                                                    <Grid.ColumnDefinitions>
                                                        <ColumnDefinition Width="46"/>
                                                        <ColumnDefinition Width="68"/>
                                                        <ColumnDefinition Width="*"/>
                                                        <ColumnDefinition Width="86"/>
                                                        <ColumnDefinition Width="96"/>
                                                        <ColumnDefinition Width="74"/>
                                                    </Grid.ColumnDefinitions>
                                                    <TextBlock Grid.Column="0" Text="{Binding IdStr}"
                                                               FontFamily="Cascadia Mono, Consolas" FontSize="11.5" Foreground="#64748B"/>
                                                    <TextBlock Grid.Column="1" Text="{Binding Tag}"
                                                               FontFamily="Cascadia Mono, Consolas" FontSize="11.5" FontWeight="SemiBold"
                                                               Foreground="{Binding TagColor}"/>
                                                    <TextBlock Grid.Column="2" Text="{Binding Text}"
                                                               FontFamily="Cascadia Mono, Consolas" FontSize="11.5"
                                                               Foreground="{Binding TextColor}" TextTrimming="CharacterEllipsis" Margin="0,0,8,0"/>
                                                    <TextBlock Grid.Column="3" Text="{Binding FilesStr}"
                                                               FontFamily="Cascadia Mono, Consolas" FontSize="11.5"
                                                               Foreground="#94A3B8" HorizontalAlignment="Right"/>
                                                    <TextBlock Grid.Column="4" Text="{Binding SizeStr}"
                                                               FontFamily="Cascadia Mono, Consolas" FontSize="11.5"
                                                               Foreground="#38BDF8" HorizontalAlignment="Right"/>
                                                    <TextBlock Grid.Column="5" Text="{Binding TimeStr}"
                                                               FontFamily="Cascadia Mono, Consolas" FontSize="11.5"
                                                               Foreground="{Binding TimeColor}" HorizontalAlignment="Right"/>
                                                </Grid>
                                            </DataTemplate>
                                        </ListBox.ItemTemplate>
                                    </ListBox>

                                    <!-- Live Engine Activity Tail -->
                                    <Border x:Name="TermActivityBar" Grid.Row="2" Visibility="Collapsed"
                                            Background="#0B1018" BorderBrush="#1E293B" BorderThickness="0,1,0,0"
                                            Padding="12,5">
                                        <TextBlock x:Name="TermActivityText" Text=""
                                                   FontFamily="Cascadia Mono, Consolas" FontSize="10.5"
                                                   Foreground="#64748B" TextTrimming="CharacterEllipsis"/>
                                    </Border>
                                </Grid>
                            </Border>

                            <!-- Terminal Footer Hint -->
                            <Grid Grid.Row="3" Margin="2,8,2,0">
                                <TextBlock Text="Space: Pause/Resume · S: Skip current task · R: Reset"
                                           FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B"/>
                                <TextBlock Text="Brave Browser (%LOCALAPPDATA%\BraveSoftware) protected"
                                           FontFamily="Cascadia Mono, Consolas" FontSize="10.5" Foreground="#64748B"
                                           HorizontalAlignment="Right"/>
                            </Grid>
                        </Grid>
                    </Grid>
                </Border>
            </Grid>

            <!-- ============================================================ -->
            <!-- VIEW 3: DASHBOARD (Fixed-Space Pieces Grid + 12 Stat Boxes)  -->
            <!-- ============================================================ -->
            <Grid x:Name="ViewPieces" Visibility="Visible">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <!-- Fixed-Space Pieces Progress Card -->
                <Border Grid.Row="0" Style="{StaticResource SurfaceCard}" CornerRadius="12" Padding="22,16">
                    <StackPanel>
                        <!-- Header & Controls -->
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0" Margin="0,0,16,0" VerticalAlignment="Center">
                                <TextBlock x:Name="PiecesMeta" Text="Ready · 160 tasks · Brave preserved"
                                           FontSize="12" Foreground="{DynamicResource TextMuted}"
                                           TextTrimming="CharacterEllipsis"/>
                                <TextBlock x:Name="PiecesTitle" Text="Ready to start cleanup"
                                           FontSize="19" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"
                                           TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                            </StackPanel>

                            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                                <Button x:Name="BtnPiecesStart" Height="38" Padding="18,0" Margin="0,0,8,0" Cursor="Hand"
                                        Background="{DynamicResource PiecesBtnBg}" Foreground="{DynamicResource PiecesBtnFg}"
                                        BorderThickness="0" FontSize="12.5" FontWeight="SemiBold">
                                    <Button.Template>
                                        <ControlTemplate TargetType="Button">
                                            <Border Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                                                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                            </Border>
                                        </ControlTemplate>
                                    </Button.Template>
                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <Path x:Name="IconPiecesStart" Width="11" Height="11" Margin="0,0,8,0" Stretch="Uniform"
                                              Stroke="{DynamicResource PiecesBtnFg}" StrokeThickness="1.8" StrokeLineJoin="Round" Fill="Transparent"
                                              Data="M2,1 L12,7 L2,13 Z"/>
                                        <TextBlock x:Name="TxtPiecesStart" Text="Start" VerticalAlignment="Center"/>
                                    </StackPanel>
                                </Button>

                                <Button x:Name="BtnPiecesReset" Style="{StaticResource SecondaryBtn}" Height="38" Padding="16,0" Margin="0,0,8,0">
                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <Path Width="10" Height="10" Margin="0,0,7,0" Stretch="Uniform"
                                              Stroke="{DynamicResource TextPrimary}" StrokeThickness="1.8"
                                              StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                              Data="M1,1 L11,11 M11,1 L1,11"/>
                                        <TextBlock Text="Reset" VerticalAlignment="Center"/>
                                    </StackPanel>
                                </Button>

                                <Button x:Name="BtnPiecesSkip" Style="{StaticResource SecondaryBtn}" Height="38" Padding="16,0" IsEnabled="False">
                                    <TextBlock Text="Skip Task" VerticalAlignment="Center"/>
                                </Button>
                            </StackPanel>
                        </Grid>

                        <Rectangle Height="1" Fill="{DynamicResource DividerBrush}" Margin="0,14,0,12"/>

                        <!-- Big Percentage Row -->
                        <Grid Margin="0,0,0,10">
                            <TextBlock x:Name="PiecesBigPct" Text="0.0%"
                                       FontSize="36" FontWeight="Bold"
                                       Foreground="{DynamicResource TextPrimary}" VerticalAlignment="Bottom"/>
                            <TextBlock x:Name="PiecesCountLabel" Text="640 pieces · 64 × 10"
                                       FontSize="13" FontWeight="Medium"
                                       Foreground="{DynamicResource TextMuted}"
                                       HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,0,6"/>
                        </Grid>

                        <!-- FIXED SPACE Pieces Grid Box (64 cols x 10 rows = 640 crisp rounded square pieces) -->
                        <Border x:Name="PiecesGridHost" Height="182" Background="{DynamicResource PiecesWellBg}"
                                BorderBrush="{DynamicResource CardBorder}" BorderThickness="1"
                                CornerRadius="10" Padding="10,8"/>

                        <!-- Legend Row -->
                        <Grid Margin="0,12,0,0">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Border Width="11" Height="11" CornerRadius="3" Background="#1A73E8" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock FontSize="12" VerticalAlignment="Center" Margin="0,0,16,0">
                                    <Run Text="Done " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="LegDone" Text="0" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>

                                <Border Width="11" Height="11" CornerRadius="3" Background="#38BDF8" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock FontSize="12" VerticalAlignment="Center" Margin="0,0,16,0">
                                    <Run Text="Protected " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="LegProtected" Text="8" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>

                                <Border Width="11" Height="11" CornerRadius="3" Background="{DynamicResource PiecePending}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock FontSize="12" VerticalAlignment="Center" Margin="0,0,16,0">
                                    <Run Text="Pending " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="LegPending" Text="632" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>

                                <Border Width="11" Height="11" CornerRadius="3" Background="#10B981" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock FontSize="12" VerticalAlignment="Center" Margin="0,0,16,0">
                                    <Run Text="Active " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="LegActive" Text="0" FontWeight="Bold" Foreground="#059669"/>
                                </TextBlock>

                                <Border Width="11" Height="11" CornerRadius="3" Background="#F59E0B" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock FontSize="12" VerticalAlignment="Center" Margin="0,0,16,0">
                                    <Run Text="Skipped " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="LegSkipped" Text="0" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>

                                <Border Width="11" Height="11" CornerRadius="3" Background="#EF4444" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                <TextBlock FontSize="12" VerticalAlignment="Center">
                                    <Run Text="Failed " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="LegFailed" Text="0" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>
                            </StackPanel>

                            <TextBlock x:Name="PiecesDetailText" Text="4 pieces / task"
                                       FontSize="12" FontWeight="Medium"
                                       Foreground="{DynamicResource TextMuted}"
                                       HorizontalAlignment="Right" VerticalAlignment="Center"
                                       MaxWidth="340" TextTrimming="CharacterEllipsis"/>
                        </Grid>
                    </StackPanel>
                </Border>

                <!-- ALL WinSweep 11 Cleaner Stats — Each in its Own Individual Box (3 rows x 4 cols) -->
                <Grid Grid.Row="1" Margin="0,12,0,0" VerticalAlignment="Top">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="10"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="10"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="10"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="10"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="10"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>

                    <!-- Row 1 -->
                    <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Total File Count" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatFiles" Text="0" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock Text="Files scanned" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="0" Grid.Column="2" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Files Deleted" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatDeleted" Text="0" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock Text="Safely removed" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="0" Grid.Column="4" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="File Size Freed" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatSize" Text="0 B" FontSize="22" FontWeight="Bold" Foreground="#059669" Margin="0,4,0,2"/>
                            <TextBlock Text="Brave excluded" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="0" Grid.Column="6" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Tasks Done" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatDone" Text="0/158" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock x:Name="PStatDoneSub" Text="0% of queue" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>

                    <!-- Row 2 -->
                    <Border Grid.Row="2" Grid.Column="0" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Total Time" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatTime" Text="00:00.0" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock x:Name="PStatTimeSub" Text="Ready to start" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border x:Name="PiecesTimerCard" Grid.Row="2" Grid.Column="2" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Task Timer" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatTaskTimer" Text="00:00.0" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock x:Name="PStatTaskTimerSub" Text="Resets per task" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="2" Grid.Column="4" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Blocked to Delete" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatBlocked" Text="2" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock x:Name="PStatBlockedSub" Text="2 Brave · locked" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="2" Grid.Column="6" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Skipped Tasks" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatSkipped" Text="0" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock x:Name="PStatSkippedSub" Text="None skipped" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>

                    <!-- Row 3 -->
                    <Border Grid.Row="4" Grid.Column="0" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="RAM Freed" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatRam" Text="0 MB" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock Text="Working set + standby" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="4" Grid.Column="2" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="GPU VRAM Freed" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatGpu" Text="0 MB" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock Text="Shared + dedicated" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="4" Grid.Column="4" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Processes Stopped" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatProcs" Text="0" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock Text="Background bloat" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                    <Border Grid.Row="4" Grid.Column="6" Style="{StaticResource SurfaceCard}" Padding="16,12">
                        <StackPanel>
                            <TextBlock Text="Failed Tasks" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                            <TextBlock x:Name="PStatFailed" Text="0" FontSize="22" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Margin="0,4,0,2"/>
                            <TextBlock x:Name="PStatFailedSub" Text="No errors" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                        </StackPanel>
                    </Border>
                </Grid>
            </Grid>

            <!-- ============================================================ -->
            <!-- VIEW 4: UPDATES (32 commands across 7 categories + live log) -->
            <!-- ============================================================ -->
            <Grid x:Name="ViewUpdates" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <!-- Top Header, 100x20 Small-Square Pieces Grid & Controls Card -->
                <Border Grid.Row="0" Style="{StaticResource SurfaceCard}" CornerRadius="10" Padding="18,12" Margin="0,0,0,12">
                    <StackPanel>
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0">
                                <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                    <TextBlock Text="Windows Updates &amp; Maintenance" FontSize="16" FontWeight="Bold"
                                               Foreground="{DynamicResource TextPrimary}" VerticalAlignment="Center"/>
                                    <Border x:Name="UpdAdminBadge" CornerRadius="5" Padding="7,2" Margin="10,0,0,0"
                                            Background="#ECFDF5" VerticalAlignment="Center">
                                        <TextBlock x:Name="UpdAdminText" Text="ADMIN" FontSize="10" FontWeight="Bold" Foreground="#047857"/>
                                    </Border>
                                </StackPanel>
                                <TextBlock Text="Run as Administrator for DISM, sfc, chkdsk, drivers &amp; Defender. Get/Install-WindowsUpdate require PSWindowsUpdate. winget upgrade --all updates supported apps, not every Store or Windows component."
                                           FontSize="10.8" Foreground="{DynamicResource TextMuted}" TextWrapping="Wrap" Margin="0,2,12,0"/>
                            </StackPanel>
                            <TextBlock x:Name="UpdStatusSummary" Grid.Column="1" Text="32 commands · 7 groups"
                                       FontSize="11.5" FontWeight="Medium"
                                       Foreground="{DynamicResource TextMuted}" VerticalAlignment="Top" Margin="0,2,0,0"/>
                        </Grid>

                        <!-- Percentage Row -->
                        <Grid Margin="0,8,0,5">
                            <TextBlock x:Name="UpdProgPct" Text="0.0%"
                                       FontSize="26" FontWeight="Bold"
                                       Foreground="{DynamicResource TextPrimary}" VerticalAlignment="Bottom"/>
                            <TextBlock Text="640 pieces · 64 × 10"
                                       FontSize="11.5" FontWeight="Medium"
                                       Foreground="{DynamicResource TextMuted}"
                                       HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,0,4"/>
                        </Grid>

                        <!-- FIXED SPACE 64 columns x 10 rows = 640 crisp rounded square pieces -->
                        <Border x:Name="UpdPiecesGridHost" Height="178" Background="{DynamicResource PiecesWellBg}"
                                BorderBrush="{DynamicResource CardBorder}" BorderThickness="1"
                                CornerRadius="9" Padding="10,8"/>

                        <!-- Legend Row -->
                        <Grid Margin="0,9,0,10">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Border Width="10" Height="10" CornerRadius="2.5" Background="#1A73E8" VerticalAlignment="Center" Margin="0,0,5,0"/>
                                <TextBlock FontSize="11.5" VerticalAlignment="Center" Margin="0,0,14,0">
                                    <Run Text="Done " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="UpdLegDone" Text="0" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>
                                <Border Width="10" Height="10" CornerRadius="2.5" Background="#10B981" VerticalAlignment="Center" Margin="0,0,5,0"/>
                                <TextBlock FontSize="11.5" VerticalAlignment="Center" Margin="0,0,14,0">
                                    <Run Text="Active " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="UpdLegActive" Text="0" FontWeight="Bold" Foreground="#059669"/>
                                </TextBlock>
                                <Border Width="10" Height="10" CornerRadius="2.5" Background="#F59E0B" VerticalAlignment="Center" Margin="0,0,5,0"/>
                                <TextBlock FontSize="11.5" VerticalAlignment="Center" Margin="0,0,14,0">
                                    <Run Text="Skipped " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="UpdLegSkipped" Text="0" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>
                                <Border Width="10" Height="10" CornerRadius="2.5" Background="#EF4444" VerticalAlignment="Center" Margin="0,0,5,0"/>
                                <TextBlock FontSize="11.5" VerticalAlignment="Center" Margin="0,0,14,0">
                                    <Run Text="Failed " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="UpdLegFailed" Text="0" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>
                                <Border Width="10" Height="10" CornerRadius="2.5" Background="{DynamicResource PiecePending}" VerticalAlignment="Center" Margin="0,0,5,0"/>
                                <TextBlock FontSize="11.5" VerticalAlignment="Center">
                                    <Run Text="Pending " Foreground="{DynamicResource TextMuted}"/>
                                    <Run x:Name="UpdLegPending" Text="640" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}"/>
                                </TextBlock>
                            </StackPanel>
                            <TextBlock x:Name="UpdLastLine" Text="32 update commands"
                                       FontSize="11.5" FontWeight="Medium"
                                       Foreground="{DynamicResource TextMuted}"
                                       HorizontalAlignment="Right" VerticalAlignment="Center"
                                       MaxWidth="360" TextTrimming="CharacterEllipsis"/>
                        </Grid>

                        <!-- Action Toolbar -->
                        <Grid>
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Button x:Name="BtnUpdRunAll" Style="{StaticResource PrimaryBtn}" Height="34" Margin="0,0,8,0">
                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <Path x:Name="IconUpdRunAll" Width="11" Height="11" Margin="0,0,7,0" Stretch="Uniform"
                                              Stroke="#FFFFFF" StrokeThickness="1.8" StrokeLineJoin="Round" Fill="Transparent"
                                              Data="M2,1 L12,7 L2,13 Z"/>
                                        <TextBlock x:Name="TxtUpdRunAll" Text="Run All Updates" VerticalAlignment="Center"/>
                                    </StackPanel>
                                </Button>
                                <Button x:Name="BtnUpdReset" Style="{StaticResource SecondaryBtn}" Height="34" Margin="0,0,8,0">
                                    <TextBlock Text="Reset Status" VerticalAlignment="Center"/>
                                </Button>
                                <Button x:Name="BtnUpdCopyLog" Style="{StaticResource SecondaryBtn}" Height="34">
                                    <TextBlock x:Name="TxtUpdCopyLog" Text="Copy Log" VerticalAlignment="Center"/>
                                </Button>
                            </StackPanel>

                            <CheckBox x:Name="ChkAllowAutoReboot" Content="Allow Auto-Reboot (Install-WindowsUpdate)"
                                      FontSize="11.5" Foreground="{DynamicResource TextSecondary}"
                                      HorizontalAlignment="Right" VerticalAlignment="Center" Cursor="Hand"/>
                        </Grid>
                    </StackPanel>
                </Border>

                <!-- Full-Width Categorized Command List (no right-side terminal) -->
                <Border Grid.Row="1" Style="{StaticResource SurfaceCard}" CornerRadius="8" Padding="0" ClipToBounds="True">
                    <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="10,10">
                        <StackPanel x:Name="UpdatesCategoriesHost"/>
                    </ScrollViewer>
                </Border>
            </Grid>

            <!-- ============================================================ -->
            <!-- VIEW 5: UNINSTALLER (Revo-inspired App Manager & File Tree)  -->
            <!-- ============================================================ -->
            <Grid x:Name="ViewUninstaller" Visibility="Collapsed">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*" MinWidth="360"/>
                    <ColumnDefinition Width="6"/>
                    <ColumnDefinition x:Name="UninstDrawerCol" Width="420" MinWidth="260" MaxWidth="760"/>
                </Grid.ColumnDefinitions>

                <!-- LEFT: App List Pane -->
                <Grid Grid.Column="0">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <!-- Top Bar -->
                    <Grid Grid.Row="0" Margin="0,0,0,10">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="220"/>
                            <ColumnDefinition Width="8"/>
                            <ColumnDefinition Width="120"/>
                            <ColumnDefinition Width="8"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>

                        <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                            <TextBlock Text="All Items" FontSize="15" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" VerticalAlignment="Center"/>
                            <TextBlock x:Name="UninstSummaryText" Text="0 items · 0 B" FontSize="12" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center" Margin="10,0,0,0"/>
                        </StackPanel>

                        <Border Grid.Column="2" Height="34" CornerRadius="7" Background="{DynamicResource InputBg}"
                                BorderBrush="{DynamicResource CardBorder}" BorderThickness="1">
                            <Grid>
                                <TextBlock x:Name="TxtUninstSearchHint" Text="Search apps..." FontSize="12" Foreground="{DynamicResource TextMuted}"
                                           VerticalAlignment="Center" Margin="10,0,0,0" IsHitTestVisible="False"/>
                                <TextBox x:Name="TxtUninstSearch" Background="Transparent" BorderThickness="0" FontSize="12"
                                         Foreground="{DynamicResource TextPrimary}" VerticalContentAlignment="Center" Margin="8,0,8,0"/>
                            </Grid>
                        </Border>

                        <ComboBox x:Name="CmbUninstSort" Grid.Column="4" Height="34" FontSize="12" VerticalContentAlignment="Center">
                            <ComboBoxItem Content="Size ↓" IsSelected="True"/>
                            <ComboBoxItem Content="Size ↑"/>
                            <ComboBoxItem Content="Name A-Z"/>
                            <ComboBoxItem Content="Name Z-A"/>
                            <ComboBoxItem Content="Date ↓"/>
                        </ComboBox>

                        <Button x:Name="BtnUninstScan" Grid.Column="6" Style="{StaticResource SecondaryBtn}" Height="34" Padding="14,0">
                            <TextBlock x:Name="TxtUninstScan" Text="Scan" VerticalAlignment="Center"/>
                        </Button>
                    </Grid>

                    <!-- Filter Chips + Animated Scan Progress Strip -->
                    <Grid Grid.Row="1" Margin="0,0,0,10">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <Button x:Name="BtnUninstFilterAll" Style="{StaticResource SecondaryBtn}" Height="28" Padding="12,0" Margin="0,0,6,0" Content="All"/>
                            <Button x:Name="BtnUninstFilterNative" Style="{StaticResource SecondaryBtn}" Height="28" Padding="12,0" Margin="0,0,6,0" Content="Native"/>
                            <Button x:Name="BtnUninstFilterMsi" Style="{StaticResource SecondaryBtn}" Height="28" Padding="12,0" Margin="0,0,6,0" Content="MSI"/>
                            <Button x:Name="BtnUninstFilterStore" Style="{StaticResource SecondaryBtn}" Height="28" Padding="12,0" Margin="0,0,6,0" Content="Store App"/>
                            <Button x:Name="BtnUninstFilterRun" Style="{StaticResource SecondaryBtn}" Height="28" Padding="12,0" Content="Running"/>
                        </StackPanel>

                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                            <TextBlock x:Name="UninstCheckedText" Text="" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center" Margin="0,0,10,0"/>
                            <Button x:Name="BtnUninstBatch" Style="{StaticResource PrimaryBtn}" Height="28" Padding="12,0" Visibility="Collapsed" Background="#E11D48">
                                <TextBlock x:Name="TxtUninstBatch" Text="Uninstall Selected" FontSize="11.5"/>
                            </Button>
                        </StackPanel>
                    </Grid>

                    <!-- App Table Card -->
                    <Border Grid.Row="2" Style="{StaticResource SurfaceCard}" CornerRadius="9" Padding="0" ClipToBounds="True">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                            </Grid.RowDefinitions>

                            <ProgressBar x:Name="UninstProgress" Grid.Row="0" Height="3" IsIndeterminate="False" Value="0" Maximum="100"
                                         Visibility="Collapsed" Foreground="#1A73E8" Background="{DynamicResource ProgressTrackBg}" BorderThickness="0"/>

                            <!-- Table Header -->
                            <Border Grid.Row="1" Background="{DynamicResource TableHeaderBg}" BorderBrush="{DynamicResource CardBorder}"
                                    BorderThickness="0,0,0,1" Padding="12,8,20,8">
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="32"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="165"/>
                                        <ColumnDefinition Width="105"/>
                                        <ColumnDefinition Width="82"/>
                                    </Grid.ColumnDefinitions>
                                    <CheckBox x:Name="ChkUninstSelectAll" VerticalAlignment="Center" HorizontalAlignment="Center"/>
                                    <TextBlock Grid.Column="1" Text="Name" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                    <TextBlock Grid.Column="2" Text="Publisher" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                    <TextBlock Grid.Column="3" Text="Date" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}"/>
                                    <TextBlock Grid.Column="4" Text="Size" FontSize="11.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Right"/>
                                </Grid>
                            </Border>

                            <!-- App ListBox -->
                            <ListBox x:Name="UninstAppList" Grid.Row="2" Background="Transparent" BorderThickness="0"
                                     ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                                     ScrollViewer.VerticalScrollBarVisibility="Auto"
                                     VirtualizingStackPanel.IsVirtualizing="True"
                                     VirtualizingStackPanel.VirtualizationMode="Recycling">
                                <ListBox.ItemContainerStyle>
                                    <Style TargetType="ListBoxItem">
                                        <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
                                        <Setter Property="Padding" Value="0"/>
                                        <Setter Property="Margin" Value="0"/>
                                        <Setter Property="Background" Value="Transparent"/>
                                        <Setter Property="BorderThickness" Value="0"/>
                                        <Setter Property="Template">
                                            <Setter.Value>
                                                <ControlTemplate TargetType="ListBoxItem">
                                                    <Border x:Name="rowBd" Background="Transparent" BorderBrush="{DynamicResource DividerBrush}"
                                                            BorderThickness="0,0,0,1" Padding="12,8,12,8">
                                                        <ContentPresenter/>
                                                    </Border>
                                                    <ControlTemplate.Triggers>
                                                        <Trigger Property="IsMouseOver" Value="True">
                                                            <Setter TargetName="rowBd" Property="Background" Value="{DynamicResource RowHoverBg}"/>
                                                        </Trigger>
                                                        <Trigger Property="IsSelected" Value="True">
                                                            <Setter TargetName="rowBd" Property="Background" Value="{DynamicResource RowSelectedBg}"/>
                                                        </Trigger>
                                                    </ControlTemplate.Triggers>
                                                </ControlTemplate>
                                            </Setter.Value>
                                        </Setter>
                                    </Style>
                                </ListBox.ItemContainerStyle>
                                <ListBox.ItemTemplate>
                                    <DataTemplate>
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="32"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="165"/>
                                                <ColumnDefinition Width="105"/>
                                                <ColumnDefinition Width="82"/>
                                            </Grid.ColumnDefinitions>
                                            <CheckBox Grid.Column="0" IsChecked="{Binding IsSelected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                                      VerticalAlignment="Center" HorizontalAlignment="Center" Cursor="Hand"/>
                                            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,10,0">
                                                <Grid Width="30" Height="30" Margin="0,0,10,0" VerticalAlignment="Center">
                                                    <Border Width="30" Height="30" CornerRadius="7" Background="{Binding BadgeColor}">
                                                        <TextBlock Text="{Binding Initials}" FontSize="11" FontWeight="Bold" Foreground="#FFFFFF"
                                                                   HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                                    </Border>
                                                    <Border Width="30" Height="30" CornerRadius="6" Background="{DynamicResource CardBg}">
                                                        <Border.Style>
                                                            <Style TargetType="Border">
                                                                <Setter Property="Visibility" Value="Collapsed"/>
                                                                <Style.Triggers>
                                                                    <DataTrigger Binding="{Binding HasRealIcon}" Value="True">
                                                                        <Setter Property="Visibility" Value="Visible"/>
                                                                    </DataTrigger>
                                                                </Style.Triggers>
                                                            </Style>
                                                        </Border.Style>
                                                        <Image Source="{Binding IconImage}" Width="26" Height="26" RenderOptions.BitmapScalingMode="HighQuality"/>
                                                    </Border>
                                                </Grid>
                                                <StackPanel VerticalAlignment="Center">
                                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                                        <TextBlock Text="{Binding Name}" FontSize="12.5" FontWeight="Medium" Foreground="{DynamicResource TextPrimary}" TextTrimming="CharacterEllipsis" MaxWidth="200"/>
                                                        <Border CornerRadius="4" Padding="5,1" Margin="6,0,0,0" Background="{Binding RiskBg}" VerticalAlignment="Center">
                                                            <TextBlock Text="{Binding RiskLevel}" FontSize="9.5" FontWeight="Bold" Foreground="{Binding RiskFg}"/>
                                                        </Border>
                                                    </StackPanel>
                                                    <TextBlock Text="{Binding MetaBadge}" FontSize="10.5" Foreground="{DynamicResource TextMuted}"/>
                                                </StackPanel>
                                            </StackPanel>
                                            <TextBlock Grid.Column="2" Text="{Binding Publisher}" FontSize="11.5" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,0,8,0"/>
                                            <TextBlock Grid.Column="3" Text="{Binding InstallDateText}" FontSize="11.5" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center"/>
                                            <TextBlock Grid.Column="4" Text="{Binding SizeText}" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextPrimary}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                                        </Grid>
                                    </DataTemplate>
                                </ListBox.ItemTemplate>
                            </ListBox>
                        </Grid>
                    </Border>
                </Grid>

                <!-- Draggable Splitter for Manual Right Pane Resizing -->
                <GridSplitter x:Name="UninstSplitter" Grid.Column="1" Width="6" HorizontalAlignment="Center"
                              VerticalAlignment="Stretch" Background="Transparent" Cursor="SizeWE"
                              ResizeBehavior="PreviousAndNext" Visibility="Collapsed"/>

                <!-- RIGHT: Revo-Inspired Detail & Expandable File Tree Drawer -->
                <Border x:Name="UninstDrawer" Grid.Column="2" Visibility="Collapsed"
                        Style="{StaticResource SurfaceCard}" CornerRadius="10" Margin="4,0,0,0" Padding="14,12">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>

                        <!-- Header -->
                        <Grid Grid.Row="0">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <Grid Grid.Column="0" Width="38" Height="38" Margin="0,0,10,0">
                                <Border x:Name="UninstDetBadge" Width="38" Height="38" CornerRadius="9" Background="#0284C7">
                                    <TextBlock x:Name="UninstDetInitials" Text="AP" FontSize="13" FontWeight="Bold" Foreground="#FFFFFF"
                                               HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                </Border>
                                <Border x:Name="UninstDetIconWrap" Width="38" Height="38" CornerRadius="8" Background="{DynamicResource CardBg}" Visibility="Collapsed">
                                    <Image x:Name="UninstDetIconImg" Width="34" Height="34" RenderOptions.BitmapScalingMode="HighQuality"/>
                                </Border>
                            </Grid>
                            <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                <TextBlock x:Name="UninstDetName" Text="Application" FontSize="14" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" TextTrimming="CharacterEllipsis"/>
                                <TextBlock x:Name="UninstDetMeta" Text="Publisher · Version" FontSize="11" Foreground="{DynamicResource TextMuted}" TextTrimming="CharacterEllipsis"/>
                            </StackPanel>
                            <Button x:Name="BtnUninstCloseDrawer" Grid.Column="2" Background="Transparent" BorderThickness="0" Width="26" Height="26" Cursor="Hand" VerticalAlignment="Top">
                                <Path Width="10" Height="10" Stretch="Uniform" Stroke="{DynamicResource TextMuted}" StrokeThickness="2" Data="M1,1 L11,11 M11,1 L1,11"/>
                            </Button>
                        </Grid>

                        <!-- Running Process Banner -->
                        <Border x:Name="UninstRunBanner" Grid.Row="1" Visibility="Collapsed" CornerRadius="7" Padding="10,7" Margin="0,10,0,0"
                                Background="#FFFBEB" BorderBrush="#FCD34D" BorderThickness="1">
                            <Grid>
                                <TextBlock x:Name="UninstRunBannerText" Text="1 running process" FontSize="11" Foreground="#92400E" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,0,58,0"/>
                                <Button x:Name="BtnUninstCloseProc" Content="Close" Height="24" Padding="10,0" FontSize="11" FontWeight="Bold"
                                        Background="#D97706" Foreground="#FFFFFF" BorderThickness="0" Cursor="Hand" HorizontalAlignment="Right">
                                    <Button.Template>
                                        <ControlTemplate TargetType="Button">
                                            <Border Background="{TemplateBinding Background}" CornerRadius="5" Padding="{TemplateBinding Padding}">
                                                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                            </Border>
                                        </ControlTemplate>
                                    </Button.Template>
                                </Button>
                            </Grid>
                        </Border>

                        <!-- Open Folder / View Files buttons -->
                        <Grid Grid.Row="2" Margin="0,10,0,0">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="8"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Button x:Name="BtnUninstOpenFolder" Grid.Column="0" Style="{StaticResource SecondaryBtn}" Height="32" Content="Open Folder"/>
                            <Button x:Name="BtnUninstViewFiles" Grid.Column="2" Style="{StaticResource SecondaryBtn}" Height="32" Content="View Files"/>
                        </Grid>

                        <!-- Tabs & Expand/Collapse -->
                        <Grid Grid.Row="3" Margin="0,10,0,6">
                            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                <Button x:Name="BtnUninstTabDetails" Background="Transparent" BorderThickness="0" FontSize="12" FontWeight="Medium" Foreground="{DynamicResource TextMuted}" Cursor="Hand" Content="Details" Margin="0,0,14,0"/>
                                <Button x:Name="BtnUninstTabFiles" Background="Transparent" BorderThickness="0" FontSize="12" FontWeight="Bold" Foreground="{DynamicResource TextPrimary}" Cursor="Hand" Content="Files"/>
                            </StackPanel>
                            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                                <Button x:Name="BtnUninstExpandAll" Background="Transparent" BorderThickness="0" FontSize="11" Foreground="{DynamicResource TextMuted}" Cursor="Hand" Content="Expand"/>
                                <TextBlock Text=" / " FontSize="11" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center"/>
                                <Button x:Name="BtnUninstCollapseAll" Background="Transparent" BorderThickness="0" FontSize="11" Foreground="{DynamicResource TextMuted}" Cursor="Hand" Content="Collapse"/>
                            </StackPanel>
                        </Grid>

                        <!-- Content Area: Minimal Revo-style Tree with Top Summary & Delete Option -->
                        <Grid Grid.Row="4">
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                            </Grid.RowDefinitions>

                            <!-- Top Actions Bar: Select All / Clear / Delete Selected -->
                            <Border Grid.Row="0" Background="{DynamicResource InputBg}" BorderBrush="{DynamicResource CardBorder}"
                                    BorderThickness="1" CornerRadius="6" Padding="6,4" Margin="0,0,0,6">
                                <Grid>
                                    <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                                        <Button x:Name="BtnUninstTreeSelAll" Content="Select All" Background="Transparent" BorderThickness="0"
                                                FontSize="10.5" FontWeight="Medium" Foreground="{DynamicResource TextSecondary}" Cursor="Hand" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnUninstTreeSelNone" Content="Deselect All" Background="Transparent" BorderThickness="0"
                                                FontSize="10.5" FontWeight="Medium" Foreground="{DynamicResource TextMuted}" Cursor="Hand"/>
                                    </StackPanel>
                                    <Button x:Name="BtnUninstDeleteTop" Content="Delete Selected" Height="22" Padding="8,0" FontSize="10.5" FontWeight="Bold"
                                            Background="#E11D48" Foreground="#FFFFFF" BorderThickness="0" Cursor="Hand" HorizontalAlignment="Right">
                                        <Button.Template>
                                            <ControlTemplate TargetType="Button">
                                                <Border Background="{TemplateBinding Background}" CornerRadius="4" Padding="{TemplateBinding Padding}">
                                                    <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                                </Border>
                                            </ControlTemplate>
                                        </Button.Template>
                                    </Button>
                                </Grid>
                            </Border>

                            <ScrollViewer x:Name="UninstFilesScroll" Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                                <TreeView x:Name="UninstFileTree" Background="Transparent" BorderThickness="0"/>
                            </ScrollViewer>

                            <ScrollViewer x:Name="UninstDetailsScroll" Grid.Row="1" Visibility="Collapsed" VerticalScrollBarVisibility="Auto">
                                <StackPanel x:Name="UninstDetailsStack" Margin="0,4,0,0"/>
                            </ScrollViewer>
                        </Grid>

                        <!-- Bottom Uninstall / Deep Uninstall Bar -->
                        <Grid Grid.Row="5" Margin="0,12,0,0">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="8"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Button x:Name="BtnUninstNormal" Grid.Column="0" Style="{StaticResource SecondaryBtn}" Height="36" Content="Uninstall"/>
                            <Button x:Name="BtnUninstDeep" Grid.Column="2" Height="36" Background="#E11D48" Foreground="#FFFFFF" BorderThickness="0" FontSize="12.5" FontWeight="Bold" Cursor="Hand" Content="Deep Uninstall">
                                <Button.Template>
                                    <ControlTemplate TargetType="Button">
                                        <Border Background="{TemplateBinding Background}" CornerRadius="7">
                                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                        </Border>
                                    </ControlTemplate>
                                </Button.Template>
                            </Button>
                        </Grid>
                    </Grid>
                </Border>
            </Grid>
        </Grid>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $XAML
$Window = [Windows.Markup.XamlReader]::Load($reader)

# Load bundled Google Sans static TTF font family (Regular 400 / Medium 500 / Bold 700)
$FontsDir = Join-Path $ScriptDir 'fonts'
if (Test-Path -LiteralPath (Join-Path $FontsDir 'GoogleSans-Regular.ttf')) {
    try {
        $fontUri = ([Uri]($FontsDir + '\')).AbsoluteUri
        $googleSans = New-Object System.Windows.Media.FontFamily("$fontUri#Google Sans, Segoe UI Variable Text, Segoe UI")
        $Window.FontFamily = $googleSans
    } catch { }
}

# Bind UI elements
$RootZoom        = $Window.FindName('RootZoom')
$BtnNavDashboard = $Window.FindName('BtnNavDashboard')
$BtnNavLiveTasks = $Window.FindName('BtnNavLiveTasks')
$BtnNavTerminal  = $Window.FindName('BtnNavTerminal')
$BtnNavUpdates   = $Window.FindName('BtnNavUpdates')
$BtnNavUninstaller = $Window.FindName('BtnNavUninstaller')
$IconNavUninstaller = $Window.FindName('IconNavUninstaller')
$ViewUninstaller  = $Window.FindName('ViewUninstaller')
$UninstSummaryText = $Window.FindName('UninstSummaryText')
$TxtUninstSearchHint = $Window.FindName('TxtUninstSearchHint')
$TxtUninstSearch  = $Window.FindName('TxtUninstSearch')
$CmbUninstSort    = $Window.FindName('CmbUninstSort')
$BtnUninstScan    = $Window.FindName('BtnUninstScan')
$TxtUninstScan    = $Window.FindName('TxtUninstScan')
$BtnUninstFilterAll = $Window.FindName('BtnUninstFilterAll')
$BtnUninstFilterNative = $Window.FindName('BtnUninstFilterNative')
$BtnUninstFilterMsi = $Window.FindName('BtnUninstFilterMsi')
$BtnUninstFilterStore = $Window.FindName('BtnUninstFilterStore')
$BtnUninstFilterRun = $Window.FindName('BtnUninstFilterRun')
$UninstCheckedText = $Window.FindName('UninstCheckedText')
$BtnUninstBatch   = $Window.FindName('BtnUninstBatch')
$TxtUninstBatch   = $Window.FindName('TxtUninstBatch')
$UninstProgress   = $Window.FindName('UninstProgress')
$ChkUninstSelectAll = $Window.FindName('ChkUninstSelectAll')
$UninstAppList    = $Window.FindName('UninstAppList')
$UninstDrawer     = $Window.FindName('UninstDrawer')
$UninstSplitter   = $Window.FindName('UninstSplitter')
$UninstDrawerCol  = $Window.FindName('UninstDrawerCol')
$UninstDetBadge   = $Window.FindName('UninstDetBadge')
$UninstDetInitials = $Window.FindName('UninstDetInitials')
$UninstDetIconWrap = $Window.FindName('UninstDetIconWrap')
$UninstDetIconImg  = $Window.FindName('UninstDetIconImg')
$UninstDetName    = $Window.FindName('UninstDetName')
$UninstDetMeta    = $Window.FindName('UninstDetMeta')
$BtnUninstCloseDrawer = $Window.FindName('BtnUninstCloseDrawer')
$UninstRunBanner  = $Window.FindName('UninstRunBanner')
$UninstRunBannerText = $Window.FindName('UninstRunBannerText')
$BtnUninstCloseProc = $Window.FindName('BtnUninstCloseProc')
$BtnUninstOpenFolder = $Window.FindName('BtnUninstOpenFolder')
$BtnUninstViewFiles = $Window.FindName('BtnUninstViewFiles')
$BtnUninstTabDetails = $Window.FindName('BtnUninstTabDetails')
$BtnUninstTabFiles = $Window.FindName('BtnUninstTabFiles')
$BtnUninstExpandAll = $Window.FindName('BtnUninstExpandAll')
$BtnUninstCollapseAll = $Window.FindName('BtnUninstCollapseAll')
$BtnUninstTreeSelAll = $Window.FindName('BtnUninstTreeSelAll')
$BtnUninstTreeSelNone = $Window.FindName('BtnUninstTreeSelNone')
$BtnUninstDeleteTop = $Window.FindName('BtnUninstDeleteTop')
$UninstFilesScroll = $Window.FindName('UninstFilesScroll')
$UninstFileTree   = $Window.FindName('UninstFileTree')
$UninstDetailsScroll = $Window.FindName('UninstDetailsScroll')
$UninstDetailsStack = $Window.FindName('UninstDetailsStack')
$BtnUninstNormal  = $Window.FindName('BtnUninstNormal')
$BtnUninstDeep    = $Window.FindName('BtnUninstDeep')
$BtnNavSkip      = $Window.FindName('BtnNavSkip')
$IconNavDashboard= $Window.FindName('IconNavDashboard')
$IconNavLiveTasks= $Window.FindName('IconNavLiveTasks')
$IconNavTerminal = $Window.FindName('IconNavTerminal')
$IconNavUpdates  = $Window.FindName('IconNavUpdates')
$IconNavSkip     = $Window.FindName('IconNavSkip')
$BtnThemeToggle  = $Window.FindName('BtnThemeToggle')
$IconTheme       = $Window.FindName('IconTheme')
$TxtThemeLabel   = $Window.FindName('TxtThemeLabel')

$ViewDashboard   = $Window.FindName('ViewDashboard')
$ViewTerminal    = $Window.FindName('ViewTerminal')
$ViewPieces      = $Window.FindName('ViewPieces')
$ViewUpdates     = $Window.FindName('ViewUpdates')

$UpdAdminBadge         = $Window.FindName('UpdAdminBadge')
$UpdAdminText          = $Window.FindName('UpdAdminText')
$UpdStatusSummary      = $Window.FindName('UpdStatusSummary')
$UpdProgPct            = $Window.FindName('UpdProgPct')
$UpdPiecesGridHost     = $Window.FindName('UpdPiecesGridHost')
$UpdLegDone            = $Window.FindName('UpdLegDone')
$UpdLegActive          = $Window.FindName('UpdLegActive')
$UpdLegSkipped         = $Window.FindName('UpdLegSkipped')
$UpdLegFailed          = $Window.FindName('UpdLegFailed')
$UpdLegPending         = $Window.FindName('UpdLegPending')
$UpdLastLine           = $Window.FindName('UpdLastLine')
$BtnUpdRunAll          = $Window.FindName('BtnUpdRunAll')
$IconUpdRunAll         = $Window.FindName('IconUpdRunAll')
$TxtUpdRunAll          = $Window.FindName('TxtUpdRunAll')
$BtnUpdReset           = $Window.FindName('BtnUpdReset')
$ChkAllowAutoReboot    = $Window.FindName('ChkAllowAutoReboot')
$UpdatesCategoriesHost = $Window.FindName('UpdatesCategoriesHost')
$BtnUpdCopyLog         = $Window.FindName('BtnUpdCopyLog')
$TxtUpdCopyLog         = $Window.FindName('TxtUpdCopyLog')

$PiecesMeta       = $Window.FindName('PiecesMeta')
$PiecesTitle      = $Window.FindName('PiecesTitle')
$BtnPiecesStart   = $Window.FindName('BtnPiecesStart')
$IconPiecesStart  = $Window.FindName('IconPiecesStart')
$TxtPiecesStart   = $Window.FindName('TxtPiecesStart')
$BtnPiecesReset   = $Window.FindName('BtnPiecesReset')
$BtnPiecesSkip    = $Window.FindName('BtnPiecesSkip')
$PiecesBigPct     = $Window.FindName('PiecesBigPct')
$PiecesCountLabel = $Window.FindName('PiecesCountLabel')
$PiecesGridHost   = $Window.FindName('PiecesGridHost')
$LegDone          = $Window.FindName('LegDone')
$LegProtected     = $Window.FindName('LegProtected')
$LegPending       = $Window.FindName('LegPending')
$LegActive        = $Window.FindName('LegActive')
$LegSkipped       = $Window.FindName('LegSkipped')
$LegFailed        = $Window.FindName('LegFailed')
$PiecesDetailText = $Window.FindName('PiecesDetailText')
$PiecesTimerCard  = $Window.FindName('PiecesTimerCard')
$PStatFiles       = $Window.FindName('PStatFiles')
$PStatDeleted     = $Window.FindName('PStatDeleted')
$PStatSize        = $Window.FindName('PStatSize')
$PStatDone        = $Window.FindName('PStatDone')
$PStatDoneSub     = $Window.FindName('PStatDoneSub')
$PStatTime        = $Window.FindName('PStatTime')
$PStatTimeSub     = $Window.FindName('PStatTimeSub')
$PStatTaskTimer   = $Window.FindName('PStatTaskTimer')
$PStatTaskTimerSub= $Window.FindName('PStatTaskTimerSub')
$PStatBlocked     = $Window.FindName('PStatBlocked')
$PStatBlockedSub  = $Window.FindName('PStatBlockedSub')
$PStatSkipped     = $Window.FindName('PStatSkipped')
$PStatSkippedSub  = $Window.FindName('PStatSkippedSub')
$PStatRam         = $Window.FindName('PStatRam')
$PStatGpu         = $Window.FindName('PStatGpu')
$PStatProcs       = $Window.FindName('PStatProcs')
$PStatFailed      = $Window.FindName('PStatFailed')
$PStatFailedSub   = $Window.FindName('PStatFailedSub')

$DashStatusTitle = $Window.FindName('DashStatusTitle')
$DashStatusBadge = $Window.FindName('DashStatusBadge')
$DashProgTrack   = $Window.FindName('DashProgTrack')
$DashProgFill    = $Window.FindName('DashProgFill')
$DashProgPct     = $Window.FindName('DashProgPct')

$DashStatFiles        = $Window.FindName('DashStatFiles')
$DashStatFilesSub     = $Window.FindName('DashStatFilesSub')
$DashStatSize         = $Window.FindName('DashStatSize')
$DashStatDone         = $Window.FindName('DashStatDone')
$DashStatDoneSub      = $Window.FindName('DashStatDoneSub')
$DashStatTime         = $Window.FindName('DashStatTime')
$DashStatTimeSub      = $Window.FindName('DashStatTimeSub')
$DashTimerCard        = $Window.FindName('DashTimerCard')
$DashStatTaskTimer    = $Window.FindName('DashStatTaskTimer')
$DashStatTaskTimerSub = $Window.FindName('DashStatTaskTimerSub')
$DashStatBlocked      = $Window.FindName('DashStatBlocked')
$DashStatBlockedSub   = $Window.FindName('DashStatBlockedSub')
$DashStatSkipped      = $Window.FindName('DashStatSkipped')
$DashStatSkippedSub   = $Window.FindName('DashStatSkippedSub')

$BtnDashStart  = $Window.FindName('BtnDashStart')
$IconDashStart = $Window.FindName('IconDashStart')
$TxtDashStart  = $Window.FindName('TxtDashStart')
$BtnDashReset  = $Window.FindName('BtnDashReset')
$BtnDashExport = $Window.FindName('BtnDashExport')
$TxtToastDash  = $Window.FindName('TxtToastDash')

$TxtSearch        = $Window.FindName('TxtSearch')
$TxtSearchHint    = $Window.FindName('TxtSearchHint')
$CmbCategory      = $Window.FindName('CmbCategory')

$RunShownCount   = $Window.FindName('RunShownCount')
$TaskList        = $Window.FindName('TaskList')
$EmptyStatePanel = $Window.FindName('EmptyStatePanel')
$BtnClearFilters = $Window.FindName('BtnClearFilters')

$InspectorPanel = $Window.FindName('InspectorPanel')
$InspMeta       = $Window.FindName('InspMeta')
$InspTitle      = $Window.FindName('InspTitle')
$BtnCloseInsp   = $Window.FindName('BtnCloseInsp')
$InspBadge      = $Window.FindName('InspBadge')
$InspBadgeText  = $Window.FindName('InspBadgeText')
$InspPath       = $Window.FindName('InspPath')
$InspFiles      = $Window.FindName('InspFiles')
$InspSize       = $Window.FindName('InspSize')
$InspTime       = $Window.FindName('InspTime')
$InspRule       = $Window.FindName('InspRule')
$InspNote       = $Window.FindName('InspNote')

$BtnTermStart     = $Window.FindName('BtnTermStart')
$IconTermStart    = $Window.FindName('IconTermStart')
$TxtTermStart     = $Window.FindName('TxtTermStart')
$BtnTermReset     = $Window.FindName('BtnTermReset')
$BtnAutoScroll    = $Window.FindName('BtnAutoScroll')
$TxtAutoScroll    = $Window.FindName('TxtAutoScroll')
$BtnLogFilter     = $Window.FindName('BtnLogFilter')
$TxtLogFilter     = $Window.FindName('TxtLogFilter')
$BtnCopyLog       = $Window.FindName('BtnCopyLog')
$TxtCopyLog       = $Window.FindName('TxtCopyLog')
$BtnTermExport    = $Window.FindName('BtnTermExport')

$TermSpinner      = $Window.FindName('TermSpinner')
$TermStatusLabel  = $Window.FindName('TermStatusLabel')
$TermProgPct      = $Window.FindName('TermProgPct')
$TermProgTrack    = $Window.FindName('TermProgTrack')
$TermProgFill     = $Window.FindName('TermProgFill')
$TermStatFiles    = $Window.FindName('TermStatFiles')
$TermStatSize     = $Window.FindName('TermStatSize')
$TermStatDone     = $Window.FindName('TermStatDone')
$TermStatTime     = $Window.FindName('TermStatTime')
$TermTimerCard    = $Window.FindName('TermTimerCard')
$TermStatTaskTimer= $Window.FindName('TermStatTaskTimer')
$TermStatBlocked  = $Window.FindName('TermStatBlocked')
$TermStatSkipped  = $Window.FindName('TermStatSkipped')
$TermWelcome      = $Window.FindName('TermWelcome')
$TermCursor       = $Window.FindName('TermCursor')
$TermLogList      = $Window.FindName('TermLogList')
$TermActivityBar  = $Window.FindName('TermActivityBar')
$TermActivityText = $Window.FindName('TermActivityText')

$bc = New-Object System.Windows.Media.BrushConverter
function New-Brush([string]$Hex) {
    $b = $bc.ConvertFromString($Hex)
    $b.Freeze()
    return $b
}

# Pre-created palette brushes
$Brushes = @{
    Transparent   = [System.Windows.Media.Brushes]::Transparent
    White         = (New-Brush '#FFFFFF')
    Sky           = (New-Brush '#0284C7')
    SkyLight      = (New-Brush '#38BDF8')
    SkyDark       = (New-Brush '#0369A1')
    Emerald       = (New-Brush '#059669')
    EmeraldDark   = (New-Brush '#047857')
    EmeraldInk    = (New-Brush '#064E3B')
    EmeraldLight  = (New-Brush '#34D399')
    EmeraldBright = (New-Brush '#4ADE80')
    EmeraldBar    = (New-Brush '#10B981')
    EmeraldMint   = (New-Brush '#ECFDF5')
    Amber         = (New-Brush '#D97706')
    AmberLight    = (New-Brush '#FBBF24')
    Red           = (New-Brush '#DC2626')
    RedLight      = (New-Brush '#F87171')
    Slate500      = (New-Brush '#64748B')
    Slate400      = (New-Brush '#94A3B8')
    Slate300      = (New-Brush '#CBD5E1')
    Slate200      = (New-Brush '#E2E8F0')
    Slate100      = (New-Brush '#F1F5F9')
    Slate700      = (New-Brush '#334155')
    Slate900      = (New-Brush '#0F172A')
    TermRowRunBg  = (New-Brush '#082B1E')
    TermCatBg     = (New-Brush '#0C121D')
    RowRunLight   = (New-Brush '#DCFCE7')
    RowRunDark    = (New-Brush '#0B2E22')
    PieceDone     = (New-Brush '#1A73E8')
    PieceActive   = (New-Brush '#10B981')
    PieceProtect  = (New-Brush '#38BDF8')
    PieceSkip     = (New-Brush '#F59E0B')
    PieceFail     = (New-Brush '#EF4444')
    PiecePendLt   = (New-Brush '#E5E7EB')
    PiecePendDk   = (New-Brush '#26262B')
}

# App State
$script:isDark          = $false
$script:zoomLevel       = 1.0
$script:activeView      = 'dashboard'
$script:selectedCat     = 'All'
$script:autoScroll      = $true
$script:completedOnly   = $false
$script:isRunning       = $false
$script:isPaused        = $false
$script:isFinished      = $false
$script:activeTaskId    = 0
$script:activeTaskName  = ''
$script:totalFiles      = [int64]0
$script:deletedFiles    = [int64]0
$script:totalBytes      = [int64]0
$script:lockedCount     = [int64]0
$script:ramFreedMB      = [double]0
$script:gpuFreedMB      = [double]0
$script:procsStopped    = [int64]0
$script:selectedPieceId = 0
$script:pieceBorders    = @{}

# Updates runner state (separate from cleanup engine runner)
$UpdatesScriptPath = Join-Path $ScriptDir 'WinSweep11_Updates.ps1'
$UpdatesSkipFlag   = Join-Path $env:TEMP 'WinSweep11_Updates_Skip.flag'
$script:isAdmin    = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$script:updRunner  = New-Object WinSweepEngineRunner
$script:updRunning = $false
$script:updTotal   = 32
$script:updBatch   = 0
$script:updDoneCnt = 0
$script:updCopiedUntil = [DateTime]::MinValue
$script:updRowsById = @{}
$script:updStatesById = @{}
$script:updPieceTotal = 640
$script:updLogLines = New-Object 'System.Collections.Generic.List[string]'

$script:updateItems = @(
    [pscustomobject]@{ Id = 1;  Category = 'Windows Update'; Command = 'start ms-settings:windowsupdate';                           Badge = 'GUI' }
    [pscustomobject]@{ Id = 2;  Category = 'Windows Update'; Command = 'UsoClient StartScan';                                       Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 3;  Category = 'Windows Update'; Command = 'UsoClient StartDownload';                                   Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 4;  Category = 'Windows Update'; Command = 'UsoClient StartInstall';                                    Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 5;  Category = 'Windows Update'; Command = 'Get-WindowsUpdate';                                         Badge = 'PSWU' }
    [pscustomobject]@{ Id = 6;  Category = 'Windows Update'; Command = 'Install-WindowsUpdate -AcceptAll -AutoReboot';              Badge = 'PSWU · REBOOT' }

    [pscustomobject]@{ Id = 7;  Category = 'Windows Store Apps'; Command = 'winget upgrade --all';                                  Badge = 'WINGET' }
    [pscustomobject]@{ Id = 8;  Category = 'Windows Store Apps'; Command = 'winget upgrade --all --include-unknown';                Badge = 'WINGET' }
    [pscustomobject]@{ Id = 9;  Category = 'Windows Store Apps'; Command = 'winget source update';                                  Badge = 'WINGET' }
    [pscustomobject]@{ Id = 10; Category = 'Windows Store Apps'; Command = 'wsreset.exe';                                           Badge = 'GUI' }
    [pscustomobject]@{ Id = 11; Category = 'Windows Store Apps'; Command = 'Get-AppxPackage -AllUsers | Where-Object {$_.IsFramework -eq $false}'; Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 12; Category = 'Windows Store Apps'; Command = 'winget list';                                           Badge = 'WINGET' }

    [pscustomobject]@{ Id = 13; Category = 'Device Drivers'; Command = 'pnputil /scan-devices';                                     Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 14; Category = 'Device Drivers'; Command = 'pnputil /enum-drivers';                                     Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 15; Category = 'Device Drivers'; Command = 'Get-CimInstance Win32_PnPSignedDriver';                     Badge = 'INFO' }
    [pscustomobject]@{ Id = 16; Category = 'Device Drivers'; Command = 'Get-WindowsDriver -Online -All';                            Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 17; Category = 'Device Drivers'; Command = 'winget upgrade --all';                                      Badge = 'WINGET' }
    [pscustomobject]@{ Id = 18; Category = 'Device Drivers'; Command = 'Start-Process devmgmt.msc';                                 Badge = 'GUI' }

    [pscustomobject]@{ Id = 19; Category = 'Windows Optional Features'; Command = 'DISM /Online /Get-Features /Format:Table';       Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 20; Category = 'Windows Optional Features'; Command = 'Get-WindowsOptionalFeature -Online';             Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 21; Category = 'Windows Optional Features'; Command = 'DISM /Online /Cleanup-Image /RestoreHealth';     Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 22; Category = 'Windows Optional Features'; Command = 'sfc /scannow';                                   Badge = 'ADMIN' }

    [pscustomobject]@{ Id = 23; Category = 'Windows Security & Defender'; Command = 'Update-MpSignature';                           Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 24; Category = 'Windows Security & Defender'; Command = 'Start-MpScan -ScanType QuickScan';             Badge = 'SCAN' }
    [pscustomobject]@{ Id = 25; Category = 'Windows Security & Defender'; Command = 'Get-MpComputerStatus';                         Badge = 'INFO' }

    [pscustomobject]@{ Id = 26; Category = 'Windows System Updates & Maintenance'; Command = 'chkdsk C: /scan';                     Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 27; Category = 'Windows System Updates & Maintenance'; Command = 'DISM /Online /Cleanup-Image /StartComponentCleanup'; Badge = 'ADMIN' }
    [pscustomobject]@{ Id = 28; Category = 'Windows System Updates & Maintenance'; Command = 'cleanmgr /verylowdisk';               Badge = 'GUI · ADMIN' }
    [pscustomobject]@{ Id = 29; Category = 'Windows System Updates & Maintenance'; Command = 'defrag C: /O';                        Badge = 'ADMIN' }

    [pscustomobject]@{ Id = 30; Category = 'Check Windows Version & Build'; Command = 'winver';                                     Badge = 'GUI' }
    [pscustomobject]@{ Id = 31; Category = 'Check Windows Version & Build'; Command = 'systeminfo';                                 Badge = 'INFO' }
    [pscustomobject]@{ Id = 32; Category = 'Check Windows Version & Build'; Command = 'Get-ComputerInfo';                           Badge = 'INFO' }
)

if (-not $script:isAdmin) {
    $UpdAdminText.Text = 'STANDARD USER'
    $UpdAdminBadge.Background = New-Brush '#FFFBEB'
    $UpdAdminText.Foreground  = New-Brush '#B45309'
}

$UpdPiecesGrid = New-Object PiecesGridControl
$UpdPiecesGrid.Columns = 64
$UpdPiecesGrid.Rows    = 10
$UpdPiecesGrid.Gap     = 2.2
$UpdPiecesGrid.IsDark  = $script:isDark
$UpdPiecesGridHost.Child = $UpdPiecesGrid

function Get-UpdStateCode([string]$State) {
    switch ($State) {
        'done'    { return 1 }
        'running' { return 2 }
        'skip'    { return 4 }
        'fail'    { return 5 }
        default   { return 0 }
    }
}

function Refresh-UpdatesPieces {
    $cmdCount = $script:updateItems.Count
    if ($cmdCount -eq 0) { return }
    $states = New-Object 'int[]' $cmdCount
    $tips   = New-Object 'string[]' $cmdCount
    for ($ci = 0; $ci -lt $cmdCount; $ci++) {
        $item = $script:updateItems[$ci]
        $st = if ($script:updStatesById.ContainsKey($item.Id)) { $script:updStatesById[$item.Id] } else { 'ready' }
        $states[$ci] = Get-UpdStateCode $st
        $stLabel = switch ($st) { 'done' { 'Done' } 'running' { 'Running' } 'skip' { 'Skipped' } 'fail' { 'Failed' } default { 'Ready' } }
        $tips[$ci] = ("#{0:D2} {1} ({2})" -f $item.Id, $item.Command, $stLabel)
    }
    $UpdPiecesGrid.IsDark = $script:isDark
    $UpdPiecesGrid.SetItems($states, $tips)
    $cnt = $UpdPiecesGrid.GetCounts()
    $UpdLegPending.Text = [string]$cnt[0]
    $UpdLegDone.Text    = [string]$cnt[1]
    $UpdLegActive.Text  = [string]$cnt[2]
    $UpdLegSkipped.Text = [string]$cnt[4]
    $UpdLegFailed.Text  = [string]$cnt[5]
}

Refresh-UpdatesPieces

function Update-UpdatesProgressUI {
    $denom = if ($script:updBatch -gt 0) { $script:updBatch } else { $script:updTotal }
    $pct = if ($denom -gt 0) { [Math]::Min(100.0, ($script:updDoneCnt / [double]$denom) * 100.0) } else { 0.0 }
    $UpdProgPct.Text = ('{0:N1}%' -f $pct)
    Refresh-UpdatesPieces
    if ($script:updRunning) {
        $TxtUpdRunAll.Text = 'Stop Updates'
        $IconUpdRunAll.Data = [System.Windows.Media.Geometry]::Parse('M2,2 H12 V12 H2 Z')
        $IconUpdRunAll.Fill = $Brushes.White
    } else {
        $TxtUpdRunAll.Text = 'Run All Updates'
        $IconUpdRunAll.Data = [System.Windows.Media.Geometry]::Parse('M2,1 L12,7 L2,13 Z')
        $IconUpdRunAll.Fill = $Brushes.Transparent
    }
}

function Set-UpdRowState([int]$Id, [string]$State) {
    $script:updStatesById[$Id] = $State
    if (-not $script:updRowsById.ContainsKey($Id)) { return }
    $ref = $script:updRowsById[$Id]
    switch ($State) {
        'running' {
            $ref.StatusText.Text = 'Running'
            $ref.StatusText.Foreground = if ($script:isDark) { $Brushes.EmeraldBright } else { $Brushes.EmeraldDark }
            $ref.RowBorder.Background  = if ($script:isDark) { $Brushes.RowRunDark } else { $Brushes.RowRunLight }
        }
        'done' {
            $ref.StatusText.Text = 'Done'
            $ref.StatusText.Foreground = if ($script:isDark) { $Brushes.SkyLight } else { $Brushes.PieceDone }
            $ref.RowBorder.Background  = $Brushes.Transparent
        }
        'skip' {
            $ref.StatusText.Text = 'Skipped'
            $ref.StatusText.Foreground = if ($script:isDark) { $Brushes.AmberLight } else { $Brushes.Amber }
            $ref.RowBorder.Background  = $Brushes.Transparent
        }
        'fail' {
            $ref.StatusText.Text = 'Failed'
            $ref.StatusText.Foreground = if ($script:isDark) { $Brushes.RedLight } else { $Brushes.Red }
            $ref.RowBorder.Background  = $Brushes.Transparent
        }
        default {
            $ref.StatusText.Text = 'Ready'
            $ref.StatusText.Foreground = $Window.Resources['TextMuted']
            $ref.RowBorder.Background  = $Brushes.Transparent
        }
    }
}

function Start-UpdatesRunner([string]$ModeArgs, [int]$ExpectedCount, [string]$Label) {
    if ($script:updRunning) {
        $script:updRunner.Stop()
        try { New-Item -ItemType File -Path $UpdatesSkipFlag -Force | Out-Null } catch {}
        $script:updRunning = $false
        $UpdStatusSummary.Text = 'Stopped'
        Update-UpdatesProgressUI
        return
    }
    if (!(Test-Path -LiteralPath $UpdatesScriptPath)) {
        [System.Windows.MessageBox]::Show("Updates script not found:`n$UpdatesScriptPath", 'WinSweep 11', 'OK', 'Error') | Out-Null
        return
    }
    if (Test-Path -LiteralPath $UpdatesSkipFlag) { Remove-Item -LiteralPath $UpdatesSkipFlag -Force -ErrorAction SilentlyContinue }
    $script:updRunning = $true
    $script:updBatch   = $ExpectedCount
    $script:updDoneCnt = 0
    $UpdStatusSummary.Text = $Label
    $UpdLastLine.Text = $Label
    $rebootFlag = if ($ChkAllowAutoReboot.IsChecked -eq $true) { ' -AllowAutoReboot' } else { '' }
    $updArgs = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$UpdatesScriptPath`" $ModeArgs$rebootFlag"
    Update-UpdatesProgressUI
    $script:updRunner.Start('powershell.exe', $updArgs, $ScriptDir)
}

function Process-UpdateLine([string]$Line) {
    if ($Line -eq '@@PROCDONE@@' -or $Line -eq '@@UPDDONE@@') {
        $script:updRunning = $false
        if (Test-Path -LiteralPath $UpdatesSkipFlag) { Remove-Item -LiteralPath $UpdatesSkipFlag -Force -ErrorAction SilentlyContinue }
        $UpdStatusSummary.Text = ("Finished {0}/{1}" -f $script:updDoneCnt, $(if($script:updBatch -gt 0){$script:updBatch}else{$script:updTotal}))
        Update-UpdatesProgressUI
        return
    }
    if ($Line.StartsWith('@@UPD@@')) {
        try {
            $ev = $Line.Substring(7) | ConvertFrom-Json
            $id = [int]$ev.id
            switch ([string]$ev.ev) {
                'start' { Set-UpdRowState $id 'running'; $UpdLastLine.Text = [string]$ev.cmd; Refresh-UpdatesPieces }
                'done'  { Set-UpdRowState $id 'done'; $script:updDoneCnt++; Update-UpdatesProgressUI }
                'skip'  { Set-UpdRowState $id 'skip'; $script:updDoneCnt++; Update-UpdatesProgressUI }
                'fail'  { Set-UpdRowState $id 'fail'; $script:updDoneCnt++; Update-UpdatesProgressUI }
            }
        } catch {}
        return
    }
    $script:updLogLines.Add($Line)
    if ($script:updLogLines.Count -gt 1500) { $script:updLogLines.RemoveAt(0) }
    $trimmed = $Line.Trim()
    if ($trimmed.Length -gt 0) { $UpdLastLine.Text = $trimmed }
}

# Build the 7 category groups & 32 command rows dynamically
$updGroups = New-Object 'System.Collections.Generic.List[string]'
$updGroupSet = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($u in $script:updateItems) {
    if ($updGroupSet.Add($u.Category)) { $updGroups.Add($u.Category) }
}

foreach ($catName in $updGroups) {
    $catItems = @($script:updateItems | Where-Object { $_.Category -eq $catName })
    $catCard = New-Object System.Windows.Controls.Border
    $catCard.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'TableHeaderBg')
    $catCard.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'CardBorder')
    $catCard.BorderThickness = [System.Windows.Thickness]::new(1)
    $catCard.CornerRadius = [System.Windows.CornerRadius]::new(7)
    $catCard.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)

    $outerStack = New-Object System.Windows.Controls.StackPanel

    # Category Header
    $hdr = New-Object System.Windows.Controls.Border
    $hdr.Padding = [System.Windows.Thickness]::new(12, 8, 10, 8)
    $hdr.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'CardBorder')
    $hdr.BorderThickness = [System.Windows.Thickness]::new(0, 0, 0, 1)
    $hdrGrid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
    $hdrGrid.ColumnDefinitions.Add($c0); $hdrGrid.ColumnDefinitions.Add($c1)

    $hdrTextStack = New-Object System.Windows.Controls.StackPanel
    $hdrTextStack.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $hdrTextStack.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $hdrTitle = New-Object System.Windows.Controls.TextBlock
    $hdrTitle.Text = $catName
    $hdrTitle.FontSize = 12.5
    $hdrTitle.FontWeight = [System.Windows.FontWeights]::SemiBold
    $hdrTitle.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextPrimary')
    $hdrCnt = New-Object System.Windows.Controls.TextBlock
    $hdrCnt.Text = ("  ·  {0}" -f $catItems.Count)
    $hdrCnt.FontSize = 11.5
    $hdrCnt.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMuted')
    $hdrTextStack.Children.Add($hdrTitle) | Out-Null
    $hdrTextStack.Children.Add($hdrCnt) | Out-Null
    [System.Windows.Controls.Grid]::SetColumn($hdrTextStack, 0)
    $hdrGrid.Children.Add($hdrTextStack) | Out-Null

    $btnGroup = New-Object System.Windows.Controls.Button
    $btnGroup.Content = 'Run Group'
    $btnGroup.Style = $Window.Resources['SecondaryBtn']
    $btnGroup.Height = 25
    $btnGroup.Padding = [System.Windows.Thickness]::new(10, 0, 10, 0)
    $btnGroup.FontSize = 11
    $btnGroup.Tag = $catName
    $btnGroup.Add_Click({
        param($s, $e)
        $cn = [string]$s.Tag
        $cnt = @($script:updateItems | Where-Object { $_.Category -eq $cn }).Count
        Start-UpdatesRunner ("-Category `"$cn`"") $cnt ("Running group: $cn")
    })
    [System.Windows.Controls.Grid]::SetColumn($btnGroup, 1)
    $hdrGrid.Children.Add($btnGroup) | Out-Null
    $hdr.Child = $hdrGrid
    $outerStack.Children.Add($hdr) | Out-Null

    # Command rows
    foreach ($u in $catItems) {
        $rowBd = New-Object System.Windows.Controls.Border
        $rowBd.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'DividerBrush')
        $rowBd.BorderThickness = [System.Windows.Thickness]::new(0, 0, 0, 1)
        $rowBd.Padding = [System.Windows.Thickness]::new(12, 7, 10, 7)

        $rg = New-Object System.Windows.Controls.Grid
        $rc0 = New-Object System.Windows.Controls.ColumnDefinition; $rc0.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $rc1 = New-Object System.Windows.Controls.ColumnDefinition; $rc1.Width = [System.Windows.GridLength]::new(66)
        $rc2 = New-Object System.Windows.Controls.ColumnDefinition; $rc2.Width = [System.Windows.GridLength]::Auto
        $rg.ColumnDefinitions.Add($rc0); $rg.ColumnDefinitions.Add($rc1); $rg.ColumnDefinitions.Add($rc2)

        $leftStack = New-Object System.Windows.Controls.StackPanel
        $leftStack.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $leftStack.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
        $cmdTb = New-Object System.Windows.Controls.TextBlock
        $cmdTb.Text = $u.Command
        $cmdTb.FontFamily = [System.Windows.Media.FontFamily]::new('Cascadia Mono, Consolas')
        $cmdTb.FontSize = 11.2
        $cmdTb.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
        $cmdTb.ToolTip = $u.Command
        $cmdTb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextPrimary')
        $badgeTb = New-Object System.Windows.Controls.TextBlock
        $badgeTb.Text = $u.Badge
        $badgeTb.FontSize = 9.5
        $badgeTb.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
        $badgeTb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMuted')
        $leftStack.Children.Add($cmdTb) | Out-Null
        $leftStack.Children.Add($badgeTb) | Out-Null
        [System.Windows.Controls.Grid]::SetColumn($leftStack, 0)
        $rg.Children.Add($leftStack) | Out-Null

        $stTb = New-Object System.Windows.Controls.TextBlock
        $stTb.Text = 'Ready'
        $stTb.FontSize = 11
        $stTb.FontWeight = [System.Windows.FontWeights]::Medium
        $stTb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $stTb.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
        $stTb.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
        $stTb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMuted')
        [System.Windows.Controls.Grid]::SetColumn($stTb, 1)
        $rg.Children.Add($stTb) | Out-Null

        $btnRun = New-Object System.Windows.Controls.Button
        $btnRun.Content = 'Run'
        $btnRun.Style = $Window.Resources['SecondaryBtn']
        $btnRun.Height = 24
        $btnRun.Padding = [System.Windows.Thickness]::new(10, 0, 10, 0)
        $btnRun.FontSize = 11
        $btnRun.Tag = $u.Id
        $btnRun.Add_Click({
            param($s, $e)
            $rid = [int]$s.Tag
            $item = $script:updateItems | Where-Object { $_.Id -eq $rid } | Select-Object -First 1
            if ($item) {
                Start-UpdatesRunner ("-RunId $rid") 1 ("Running: " + $item.Command)
            }
        })
        [System.Windows.Controls.Grid]::SetColumn($btnRun, 2)
        $rg.Children.Add($btnRun) | Out-Null

        $rowBd.Child = $rg
        $outerStack.Children.Add($rowBd) | Out-Null
        $script:updRowsById[$u.Id] = @{ RowBorder = $rowBd; StatusText = $stTb; State = 'ready' }
    }

    $catCard.Child = $outerStack
    $UpdatesCategoriesHost.Children.Add($catCard) | Out-Null
}
$script:completedCount  = 0
$script:skippedCount    = 0
$script:failedCount     = 0
$script:braveCount      = 2
$script:actionableTotal = 158
$script:sessionWatch    = New-Object System.Diagnostics.Stopwatch
$script:taskWatch       = New-Object System.Diagnostics.Stopwatch
$script:toastUntil      = [DateTime]::MinValue
$script:copiedUntil     = [DateTime]::MinValue
$script:spinIdx         = 0
$script:spinFrames      = @([string][char]0x280B,[string][char]0x2819,[string][char]0x2839,[string][char]0x2838,[string][char]0x283C,[string][char]0x2834,[string][char]0x2826,[string][char]0x2827,[string][char]0x2807,[string][char]0x280F)
$script:runner          = New-Object WinSweepEngineRunner
$script:selectedTaskId  = 0
$script:rawLogLines     = New-Object 'System.Collections.Generic.List[string]'
$script:termDirty       = $false
$script:filterDirty     = $false

# Create Task items (plain PSObjects + ObservableCollections for silky WPF virtualization)
$script:allTasks = New-Object 'System.Collections.Generic.List[object]'
$script:taskById = @{}
$catSet = New-Object 'System.Collections.Generic.HashSet[string]'
$catList = New-Object 'System.Collections.Generic.List[string]'

foreach ($item in $RawCatalog) {
    $id = [int]$item.id
    $mode = [string]$item.mode
    $cat = [string]$item.category
    if ($catSet.Add($cat)) { $catList.Add($cat) }

    $initStatus = if ($mode -eq 'preserved') { 'preserved' } else { 'pending' }
    $obj = [pscustomobject]@{
        Id          = $id
        IdStr       = ('{0:D3}' -f $id)
        Name        = [string]$item.name
        Category    = $cat
        Mode        = $mode
        Target      = [string]$item.target
        Status      = $initStatus
        Files       = [int64]0
        Bytes       = [int64]0
        ElapsedMs   = [double]0
        Note        = if ($mode -eq 'preserved') { 'Brave Browser explicitly protected' } else { '' }
        # Display fields
        StateText   = if ($mode -eq 'preserved') { 'Protected' } else { 'Pending' }
        StateColor  = if ($mode -eq 'preserved') { $Brushes.SkyDark } else { $Brushes.Slate500 }
        StateWeight = if ($mode -eq 'preserved') { 'Medium' } else { 'Normal' }
        FilesText   = [string][char]0x2014
        SizeText    = [string][char]0x2014
        TimeText    = [string][char]0x2014
        TimeColor   = $Brushes.Slate500
        RowBg       = $Brushes.Transparent
        RowAccent   = $Brushes.Transparent
        NameColor   = $Brushes.Slate900
        NameWeight  = 'Medium'
    }
    $script:allTasks.Add($obj)
    $script:taskById[$id] = $obj
}

$script:visibleTasks = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
$TaskList.ItemsSource = $script:visibleTasks

$script:termRows = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
$TermLogList.ItemsSource = $script:termRows

# Build 64 columns x 10 rows = 640 crisp rounded square pieces for Dashboard
$PiecesGrid = New-Object PiecesGridControl
$PiecesGrid.Columns = 64
$PiecesGrid.Rows    = 10
$PiecesGrid.Gap     = 2.2
$PiecesGrid.IsDark  = $script:isDark
$PiecesGrid.Cursor  = [System.Windows.Input.Cursors]::Hand
$PiecesGridHost.Child = $PiecesGrid

function Get-PieceStateCode($t) {
    switch ($t.Status) {
        'done'      { return 1 }
        'running'   { return 2 }
        'preserved' { return 3 }
        'skipped'   { return 4 }
        'fail'      { return 5 }
        default     { return 0 }
    }
}

function Update-PieceTile($t) {
    # Batch rendered by PiecesGridControl via Refresh-AllPieces
}

function Refresh-AllPieces {
    $n = $script:allTasks.Count
    if ($n -eq 0) { return }
    $states = New-Object 'int[]' $n
    $tips   = New-Object 'string[]' $n
    $selIdx = -1
    for ($ti = 0; $ti -lt $n; $ti++) {
        $t = $script:allTasks[$ti]
        $states[$ti] = Get-PieceStateCode $t
        $tips[$ti]   = ("#{0} {1}`n{2}  |  {3}  |  {4}  |  {5}" -f $t.IdStr, $t.Name, $t.StateText, $t.FilesText, $t.SizeText, $t.TimeText)
        if ($script:selectedPieceId -eq $t.Id) { $selIdx = $ti }
    }
    $PiecesGrid.IsDark = $script:isDark
    $PiecesGrid.SelectedItemIndex = $selIdx
    $PiecesGrid.SetItems($states, $tips)
    $cnt = $PiecesGrid.GetCounts()
    $LegPending.Text   = [string]$cnt[0]
    $LegDone.Text      = [string]$cnt[1]
    $LegActive.Text    = [string]$cnt[2]
    $LegProtected.Text = [string]$cnt[3]
    $LegSkipped.Text   = [string]$cnt[4]
    $LegFailed.Text    = [string]$cnt[5]
    if ($script:selectedPieceId -gt 0 -and $script:taskById.ContainsKey($script:selectedPieceId)) {
        $selT = $script:taskById[$script:selectedPieceId]
        $PiecesDetailText.Text = ("#{0} {1} ({2})" -f $selT.IdStr, $selT.Name, $selT.StateText)
        $PiecesDetailText.ToolTip = ("#{0} {1} — {2}" -f $selT.IdStr, $selT.Name, $selT.Target)
    } else {
        $PiecesDetailText.Text = '4 pieces / task'
        $PiecesDetailText.ToolTip = $null
    }
}

$PiecesGrid.Add_MouseLeftButtonUp({
    param($s, $e)
    $idx = $PiecesGrid.HitTestItemIndex($e.GetPosition($PiecesGrid))
    if ($idx -ge 0 -and $idx -lt $script:allTasks.Count) {
        $clickedId = $script:allTasks[$idx].Id
        $script:selectedPieceId = if ($script:selectedPieceId -eq $clickedId) { 0 } else { $clickedId }
        Refresh-AllPieces
    }
})

Refresh-AllPieces

# Populate Category ComboBox
$CmbCategory.Items.Add("All categories ($($script:allTasks.Count))") | Out-Null
foreach ($c in $catList) { $CmbCategory.Items.Add($c) | Out-Null }
$CmbCategory.SelectedIndex = 0

function Update-TaskDisplayProps($t) {
    $emDash = [string][char]0x2014
    $t.RowAccent  = $Brushes.Transparent
    $t.NameColor  = if ($script:isDark) { $Brushes.Slate100 } else { $Brushes.Slate900 }
    $t.NameWeight = 'Medium'
    switch ($t.Status) {
        'running' {
            $t.StateText = 'Running'
            $t.StateColor = if ($script:isDark) { $Brushes.EmeraldBright } else { $Brushes.EmeraldDark }
            $t.StateWeight = 'Bold'
            $t.FilesText = if ($t.Files -gt 0) { ('{0:N0}' -f $t.Files) } else { $emDash }
            $t.SizeText  = if ($t.Bytes -gt 0) { Format-Bytes $t.Bytes } else { $emDash }
            $t.TimeText  = Format-Stopwatch $t.ElapsedMs
            $t.TimeColor = if ($script:isDark) { $Brushes.EmeraldBright } else { $Brushes.EmeraldDark }
            $t.RowBg     = if ($script:isDark) { $Brushes.RowRunDark } else { $Brushes.RowRunLight }
            $t.RowAccent = $Brushes.EmeraldBar
            $t.NameColor = if ($script:isDark) { $Brushes.EmeraldMint } else { $Brushes.EmeraldInk }
            $t.NameWeight = 'SemiBold'
        }
        'done' {
            $t.StateText = if ($t.Mode -eq 'audit') { 'Audited' } else { 'Done' }
            $t.StateColor = if ($script:isDark) { $Brushes.EmeraldLight } else { $Brushes.Emerald }
            $t.StateWeight = 'Medium'
            $t.FilesText = ('{0:N0}' -f $t.Files)
            $t.SizeText  = if ($t.Bytes -gt 0) { Format-Bytes $t.Bytes } elseif ($t.Mode -eq 'audit') { 'Audit' } else { '0 B' }
            $t.TimeText  = Format-CompactMs $t.ElapsedMs
            $t.TimeColor = if ($script:isDark) { $Brushes.Slate400 } else { $Brushes.Slate500 }
            $t.RowBg     = $Brushes.Transparent
        }
        'skipped' {
            $t.StateText = 'Skipped'
            $t.StateColor = if ($script:isDark) { $Brushes.AmberLight } else { $Brushes.Amber }
            $t.StateWeight = 'Medium'
            $t.FilesText = ('{0:N0}' -f $t.Files)
            $t.SizeText  = if ($t.Bytes -gt 0) { Format-Bytes $t.Bytes } else { $emDash }
            $t.TimeText  = Format-CompactMs $t.ElapsedMs
            $t.TimeColor = if ($script:isDark) { $Brushes.Slate400 } else { $Brushes.Slate500 }
            $t.RowBg     = $Brushes.Transparent
        }
        'fail' {
            $t.StateText = 'Failed'
            $t.StateColor = if ($script:isDark) { $Brushes.RedLight } else { $Brushes.Red }
            $t.StateWeight = 'SemiBold'
            $t.FilesText = ('{0:N0}' -f $t.Files)
            $t.SizeText  = if ($t.Bytes -gt 0) { Format-Bytes $t.Bytes } else { $emDash }
            $t.TimeText  = Format-CompactMs $t.ElapsedMs
            $t.TimeColor = if ($script:isDark) { $Brushes.RedLight } else { $Brushes.Red }
            $t.RowBg     = $Brushes.Transparent
        }
        'preserved' {
            $t.StateText = 'Protected'
            $t.StateColor = if ($script:isDark) { $Brushes.SkyLight } else { $Brushes.SkyDark }
            $t.StateWeight = 'Medium'
            $t.FilesText = $emDash
            $t.SizeText  = $emDash
            $t.TimeText  = $emDash
            $t.TimeColor = if ($script:isDark) { $Brushes.Slate400 } else { $Brushes.Slate500 }
            $t.RowBg     = $Brushes.Transparent
        }
        default {
            $t.StateText = 'Pending'
            $t.StateColor = if ($script:isDark) { $Brushes.Slate400 } else { $Brushes.Slate500 }
            $t.StateWeight = 'Normal'
            $t.FilesText = $emDash
            $t.SizeText  = $emDash
            $t.TimeText  = $emDash
            $t.TimeColor = if ($script:isDark) { $Brushes.Slate400 } else { $Brushes.Slate500 }
            $t.RowBg     = $Brushes.Transparent
        }
    }
}

function Refresh-TaskFilter {
    $q = $TxtSearch.Text.Trim().ToLowerInvariant()
    $TxtSearchHint.Visibility = if ([string]::IsNullOrEmpty($TxtSearch.Text)) { 'Visible' } else { 'Collapsed' }

    $runningItem = $null
    $others = New-Object 'System.Collections.Generic.List[object]'
    foreach ($t in $script:allTasks) {
        if ($script:selectedCat -ne 'All' -and $t.Category -ne $script:selectedCat) { continue }
        if ($q.Length -gt 0) {
            if (-not $t.Name.ToLowerInvariant().Contains($q) -and
                -not $t.Category.ToLowerInvariant().Contains($q) -and
                -not $t.Target.ToLowerInvariant().Contains($q) -and
                -not $t.IdStr.Contains($q)) {
                continue
            }
        }
        if ($t.Status -eq 'running') {
            $runningItem = $t
        } else {
            $others.Add($t)
        }
    }

    $script:visibleTasks.Clear()
    if ($null -ne $runningItem) { $script:visibleTasks.Add($runningItem) }
    foreach ($t in $others) { $script:visibleTasks.Add($t) }

    $RunShownCount.Text = [string]$script:visibleTasks.Count
    $EmptyStatePanel.Visibility = if ($script:visibleTasks.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    if ($null -ne $runningItem -and $script:visibleTasks.Count -gt 0) {
        $TaskList.ScrollIntoView($script:visibleTasks[0])
    }
}

function Refresh-Inspector {
    if ($script:selectedTaskId -le 0 -or -not $script:taskById.ContainsKey($script:selectedTaskId)) {
        $InspectorPanel.Visibility = 'Collapsed'
        return
    }
    $t = $script:taskById[$script:selectedTaskId]
    $InspectorPanel.Visibility = 'Visible'
    $InspMeta.Text  = ("Task #{0} · {1}" -f $t.IdStr, $t.Category)
    $InspTitle.Text = $t.Name
    $InspPath.Text  = $t.Target
    $InspFiles.Text = $t.FilesText
    $InspSize.Text  = $t.SizeText
    $InspTime.Text  = $t.TimeText
    $InspRule.Text  = Get-SafetyRule $t.Mode
    $InspNote.Text  = $t.Note
    $InspBadgeText.Text = Get-ModeBadge $t.Mode

    switch ($t.Mode) {
        'preserved' {
            $InspBadge.Background = if ($script:isDark) { New-Brush '#0C4A6E' } else { New-Brush '#E0F2FE' }
            $InspBadgeText.Foreground = if ($script:isDark) { New-Brush '#7DD3FC' } else { New-Brush '#0369A1' }
        }
        'audit' {
            $InspBadge.Background = if ($script:isDark) { New-Brush '#064E3B' } else { New-Brush '#ECFDF5' }
            $InspBadgeText.Foreground = if ($script:isDark) { New-Brush '#6EE7B7' } else { New-Brush '#047857' }
        }
        'debloat' {
            $InspBadge.Background = if ($script:isDark) { New-Brush '#451A03' } else { New-Brush '#FFFBEB' }
            $InspBadgeText.Foreground = if ($script:isDark) { New-Brush '#FCD34D' } else { New-Brush '#B45309' }
        }
        default {
            $InspBadge.Background = if ($script:isDark) { New-Brush '#1E293B' } else { New-Brush '#F1F5F9' }
            $InspBadgeText.Foreground = if ($script:isDark) { New-Brush '#CBD5E1' } else { New-Brush '#334155' }
        }
    }
}

function Rebuild-TerminalRows {
    $logged = New-Object 'System.Collections.Generic.List[object]'
    $runningTask = $null
    foreach ($t in $script:allTasks) {
        if ($t.Status -eq 'running') {
            $runningTask = $t
            continue
        }
        if ($script:completedOnly) {
            if ($t.Status -in @('done','skipped','fail')) { $logged.Add($t) }
            elseif ($t.Status -eq 'preserved' -and ($script:isFinished -or ($script:activeTaskId -ge $t.Id))) { $logged.Add($t) }
        } else {
            if ($t.Mode -eq 'preserved') {
                if ($script:isFinished -or ($script:isRunning -and $script:activeTaskId -ge $t.Id)) { $logged.Add($t) }
            } elseif ($t.Status -ne 'pending') {
                $logged.Add($t)
            }
        }
    }

    if ($null -eq $runningTask -and $logged.Count -eq 0) {
        $TermWelcome.Visibility = 'Visible'
        $TermLogList.Visibility = 'Collapsed'
        return
    }

    $TermWelcome.Visibility = 'Collapsed'
    $TermLogList.Visibility = 'Visible'
    $script:termRows.Clear()

    # Pin currently running task at the very TOP in green!
    if ($null -ne $runningTask) {
        $script:termRows.Add([pscustomobject]@{
            IdStr      = $runningTask.IdStr
            Tag        = 'RUN'
            TagColor   = $Brushes.EmeraldBright
            Text       = $runningTask.Name
            TextColor  = $Brushes.EmeraldMint
            FilesStr   = ('{0:N0} files' -f $runningTask.Files)
            SizeStr    = if ($runningTask.Bytes -gt 0) { Format-Bytes $runningTask.Bytes } else { '0 B' }
            TimeStr    = Format-Stopwatch $runningTask.ElapsedMs
            TimeColor  = $Brushes.EmeraldBright
            TermBg     = $Brushes.TermRowRunBg
            TermAccent = $Brushes.EmeraldBar
        })
    }

    $lastCat = ''
    foreach ($t in $logged) {
        if ($t.Category -ne $lastCat) {
            $lastCat = $t.Category
            $script:termRows.Add([pscustomobject]@{
                IdStr      = ''
                Tag        = ''
                TagColor   = $Brushes.Slate500
                Text       = ("── " + $t.Category)
                TextColor  = $Brushes.Slate400
                FilesStr   = ''
                SizeStr    = ''
                TimeStr    = ''
                TimeColor  = $Brushes.Slate500
                TermBg     = $Brushes.TermCatBg
                TermAccent = $Brushes.Transparent
            })
        }

        $tag = 'WAIT'; $tagCol = $Brushes.Slate500; $rowBg = $Brushes.Transparent; $timeCol = $Brushes.Slate400
        switch ($t.Status) {
            'done'      {
                if ($t.Mode -eq 'audit') { $tag = 'AUDIT'; $tagCol = $Brushes.SkyLight }
                else { $tag = 'OK'; $tagCol = $Brushes.EmeraldLight }
            }
            'skipped'   { $tag = 'SKIP';  $tagCol = $Brushes.AmberLight }
            'preserved' { $tag = 'BRAVE'; $tagCol = $Brushes.SkyLight }
            'fail'      { $tag = 'FAIL';  $tagCol = $Brushes.RedLight }
        }

        $filesStr = if ($t.Status -eq 'preserved') { 'locked' } else { ('{0:N0} files' -f $t.Files) }
        $sizeStr  = if ($t.Bytes -gt 0) { Format-Bytes $t.Bytes } elseif ($t.Mode -eq 'audit' -and $t.Status -eq 'done') { 'read-only' } elseif ($t.Status -eq 'preserved') { 'preserved' } else { '0 B' }
        $timeStr  = if ($t.ElapsedMs -gt 0) { Format-CompactMs $t.ElapsedMs } else { [string][char]0x2014 }

        $script:termRows.Add([pscustomobject]@{
            IdStr      = $t.IdStr
            Tag        = $tag
            TagColor   = $tagCol
            Text       = $t.Name
            TextColor  = $Brushes.Slate200
            FilesStr   = $filesStr
            SizeStr    = $sizeStr
            TimeStr    = $timeStr
            TimeColor  = $timeCol
            TermBg     = $rowBg
            TermAccent = $Brushes.Transparent
        })
    }

    if ($null -ne $runningTask -and $script:termRows.Count -gt 0) {
        $TermLogList.ScrollIntoView($script:termRows[0])
    } elseif ($script:autoScroll -and $script:termRows.Count -gt 0) {
        $TermLogList.ScrollIntoView($script:termRows[$script:termRows.Count - 1])
    }
}

function Set-Toast([string]$Msg) {
    $TxtToastDash.Text = $Msg
    $script:toastUntil = (Get-Date).AddSeconds(4)
}

function Build-AsciiBar([double]$Pct, [int]$Width = 40) {
    $filled = [int][Math]::Round(([Math]::Max(0, [Math]::Min(100, $Pct)) / 100.0) * $Width)
    $empty  = [Math]::Max(0, $Width - $filled)
    return (([string][char]0x2588) * $filled) + (([string][char]0x2591) * $empty)
}

function Update-MetricsUI {
    $doneActionable = [Math]::Min($script:actionableTotal, ($script:completedCount + $script:skippedCount + $script:failedCount))
    $pct = if ($script:actionableTotal -gt 0) { [Math]::Min(100.0, ($doneActionable / [double]$script:actionableTotal) * 100.0) } else { 0.0 }
    $pctStr = ('{0:N1}%' -f $pct)
    $queuePct = [int][Math]::Round($pct)

    # Progress bar width (always green inside box!)
    $trackW = $DashProgTrack.ActualWidth
    if ($trackW -le 0) { $trackW = 900 }
    $DashProgFill.Width = [Math]::Max(0, ($trackW * $pct / 100.0))
    $DashProgFill.Background = $Brushes.EmeraldBar
    $DashProgPct.Text = $pctStr
    $DashStatusTitle.ToolTip = $DashStatusTitle.Text

    $filesFormatted = ('{0:N0}' -f $script:totalFiles)
    $sizeFormatted  = Format-Bytes $script:totalBytes
    $doneFormatted  = ("{0}/{1}" -f $doneActionable, $script:actionableTotal)
    $totalTimeStr   = Format-Stopwatch $script:sessionWatch.Elapsed.TotalMilliseconds
    $taskTimeStr    = if ($script:isRunning) { Format-Stopwatch $script:taskWatch.Elapsed.TotalMilliseconds } else { '00:00.0' }
    $blockedTotal   = $script:braveCount + $script:lockedCount

    # Dashboard KPIs
    $DashStatFiles.Text     = $filesFormatted
    $DashStatFilesSub.Text  = if ($script:isRunning -and $script:activeTaskId -gt 0) { ("Scanning task #{0:D3}" -f $script:activeTaskId) } else { 'Files processed' }
    $DashStatSize.Text      = $sizeFormatted
    $DashStatDone.Text      = $doneFormatted
    $DashStatDoneSub.Text   = ("{0}% of queue" -f $queuePct)
    $DashStatTime.Text      = $totalTimeStr
    $DashStatTaskTimer.Text = $taskTimeStr
    $DashStatBlocked.Text   = [string]$blockedTotal
    $DashStatBlockedSub.Text= if ($script:lockedCount -gt 0) { ("{0} Brave · {1} locked" -f $script:braveCount, $script:lockedCount) } else { ("{0} Brave · locked" -f $script:braveCount) }
    $DashStatSkipped.Text   = [string]$script:skippedCount
    $DashStatSkippedSub.Text= if ($script:skippedCount -eq 0) { 'None skipped' } else { ("{0} skipped by user" -f $script:skippedCount) }

    if ($script:isRunning) {
        if ($script:isPaused) {
            $DashStatusTitle.Text = if ($script:activeTaskName) { $script:activeTaskName } else { 'Cleanup paused' }
            $DashStatusBadge.Text = 'Paused'
            $DashStatusBadge.Foreground = $Brushes.Amber
            $DashStatTimeSub.Text = 'Paused'
            $DashStatTaskTimerSub.Text = ("Task #{0:D3} paused" -f $script:activeTaskId)
        } else {
            $DashStatusTitle.Text = if ($script:activeTaskName) { $script:activeTaskName } else { 'Running cleanup...' }
            $DashStatusBadge.Text = ("Task #{0:D3} running" -f $script:activeTaskId)
            $DashStatusBadge.Foreground = if ($script:isDark) { $Brushes.EmeraldBright } else { $Brushes.EmeraldDark }
            if ($doneActionable -gt 0 -and $script:sessionWatch.Elapsed.TotalSeconds -gt 0.4) {
                $rate = $script:sessionWatch.Elapsed.TotalMilliseconds / $doneActionable
                $etaMs = ($script:actionableTotal - $doneActionable) * $rate
                $DashStatTimeSub.Text = ("ETA {0}" -f (Format-Stopwatch $etaMs))
            } else {
                $DashStatTimeSub.Text = 'Running...'
            }
            $DashStatTaskTimerSub.Text = ("Task #{0:D3} live" -f $script:activeTaskId)
        }
        $DashTimerCard.Background  = $Window.Resources['ActiveTimerBg']
        $DashTimerCard.BorderBrush = $Window.Resources['ActiveTimerBorder']
        $TermTimerCard.BorderBrush = $Brushes.AmberLight
    } elseif ($script:isFinished) {
        $DashStatusTitle.Text = 'Cleanup completed'
        $DashStatusBadge.Text = 'Complete'
        $DashStatusBadge.Foreground = if ($script:isDark) { $Brushes.EmeraldLight } else { $Brushes.Emerald }
        $DashStatTimeSub.Text = 'Complete'
        $DashStatTaskTimerSub.Text = 'Resets for every task'
        $DashTimerCard.Background  = $Window.Resources['CardBg']
        $DashTimerCard.BorderBrush = $Window.Resources['CardBorder']
        $TermTimerCard.BorderBrush = New-Brush '#1E293B'
    } else {
        $DashStatusTitle.Text = 'Ready to start cleanup'
        $DashStatusBadge.Text = ''
        $DashStatTimeSub.Text = 'Ready to start'
        $DashStatTaskTimerSub.Text = 'Resets for every task'
        $DashTimerCard.Background  = $Window.Resources['CardBg']
        $DashTimerCard.BorderBrush = $Window.Resources['CardBorder']
        $TermTimerCard.BorderBrush = New-Brush '#1E293B'
    }

    # Terminal KPIs & Status
    $TermStatFiles.Text     = $filesFormatted
    $TermStatSize.Text      = $sizeFormatted
    $TermStatDone.Text      = $doneFormatted
    $TermStatTime.Text      = $totalTimeStr
    $TermStatTaskTimer.Text = $taskTimeStr
    $TermStatBlocked.Text   = [string]$blockedTotal
    $TermStatSkipped.Text   = [string]$script:skippedCount
    $TermProgPct.Text       = $pctStr
    $tTrackW = $TermProgTrack.ActualWidth
    if ($tTrackW -le 0) { $tTrackW = 900 }
    $tFillW = ($tTrackW * $pct / 100.0)
    if ($pct -gt 0 -and $tFillW -lt 6) { $tFillW = 6 }
    $TermProgFill.Width     = [Math]::Max(0, $tFillW)

    if ($script:isRunning -and -not $script:isPaused) {
        $TermSpinner.Text = $script:spinFrames[$script:spinIdx % $script:spinFrames.Count] + ' '
        $TermStatusLabel.Text = ("Task #{0:D3} · {1}" -f $script:activeTaskId, $script:activeTaskName)
    } elseif ($script:isPaused) {
        $TermSpinner.Text = '|| '
        $TermStatusLabel.Text = ("Paused at Task #{0:D3} · {1}" -f $script:activeTaskId, $script:activeTaskName)
    } elseif ($script:isFinished) {
        $TermSpinner.Text = ([string][char]0x2713) + ' '
        $TermStatusLabel.Text = 'Session complete — ready to export report'
    } else {
        $TermSpinner.Text = '· '
        $TermStatusLabel.Text = 'Ready to run terminal cleanup'
    }

    # Pieces view sync (Big %, meta/title, buttons, and ALL 12 individual stat boxes)
    $PiecesBigPct.Text = $pctStr
    $PiecesCountLabel.Text = '640 pieces · 64 × 10'
    $PStatFiles.Text       = $filesFormatted
    $PStatDeleted.Text     = ('{0:N0}' -f $script:deletedFiles)
    $PStatSize.Text        = $sizeFormatted
    $PStatDone.Text        = $doneFormatted
    $PStatDoneSub.Text     = ("{0}% of queue" -f $queuePct)
    $PStatTime.Text        = $totalTimeStr
    $PStatTimeSub.Text     = $DashStatTimeSub.Text
    $PStatTaskTimer.Text   = $taskTimeStr
    $PStatTaskTimerSub.Text= $DashStatTaskTimerSub.Text
    $PStatBlocked.Text     = [string]$blockedTotal
    $PStatBlockedSub.Text  = $DashStatBlockedSub.Text
    $PStatSkipped.Text     = [string]$script:skippedCount
    $PStatSkippedSub.Text  = $DashStatSkippedSub.Text
    $PStatRam.Text         = ('{0:N1} MB' -f $script:ramFreedMB)
    $PStatGpu.Text         = ('{0:N1} MB' -f $script:gpuFreedMB)
    $PStatProcs.Text       = ('{0:N0}' -f $script:procsStopped)
    $PStatFailed.Text      = [string]$script:failedCount
    $PStatFailedSub.Text   = if ($script:failedCount -eq 0) { 'No errors' } else { ("{0} failed" -f $script:failedCount) }

    if ($script:isRunning) {
        if ($script:isPaused) {
            $PiecesMeta.Text  = ("Paused · {0} tasks · Task #{1:D3}" -f $script:allTasks.Count, $script:activeTaskId)
            $PiecesTitle.Text = if ($script:activeTaskName) { $script:activeTaskName } else { 'Cleanup paused' }
        } else {
            $PiecesMeta.Text  = ("Cleaning · {0} tasks · Task #{1:D3} active" -f $script:allTasks.Count, $script:activeTaskId)
            $PiecesTitle.Text = if ($script:activeTaskName) { $script:activeTaskName } else { 'Running cleanup...' }
        }
        $PiecesTimerCard.Background  = $Window.Resources['ActiveTimerBg']
        $PiecesTimerCard.BorderBrush = $Window.Resources['ActiveTimerBorder']
    } elseif ($script:isFinished) {
        $PiecesMeta.Text  = ("Completed · {0} tasks · Brave preserved" -f $script:allTasks.Count)
        $PiecesTitle.Text = 'Cleanup completed'
        $PiecesTimerCard.Background  = $Window.Resources['CardBg']
        $PiecesTimerCard.BorderBrush = $Window.Resources['CardBorder']
    } else {
        $PiecesMeta.Text  = ("Ready · {0} tasks · Brave preserved" -f $script:allTasks.Count)
        $PiecesTitle.Text = 'Ready to start cleanup'
        $PiecesTimerCard.Background  = $Window.Resources['CardBg']
        $PiecesTimerCard.BorderBrush = $Window.Resources['CardBorder']
    }
    $PiecesTitle.ToolTip = $PiecesTitle.Text

    # Sync primary buttons & Skip nav state
    $playGeo  = [System.Windows.Media.Geometry]::Parse('M2,1 L12,7 L2,13 Z')
    $pauseGeo = [System.Windows.Media.Geometry]::Parse('M3,1 H5.5 V13 H3 Z M8.5,1 H11 V13 H8.5 Z')

    if (-not $script:isRunning) {
        $TxtDashStart.Text = if ($script:isFinished) { 'Run Again' } else { 'Start Cleanup' }
        $TxtTermStart.Text = if ($script:isFinished) { 'Replay Terminal Run' } else { 'Start Terminal Run' }
        $TxtPiecesStart.Text = if ($script:isFinished) { 'Run Again' } else { 'Start' }
        $IconDashStart.Data = $playGeo; $IconDashStart.Fill = $Brushes.Transparent
        $IconTermStart.Data = $playGeo; $IconTermStart.Fill = $Brushes.Transparent
        $IconPiecesStart.Data = $playGeo; $IconPiecesStart.Fill = $Brushes.Transparent
        $BtnNavSkip.IsEnabled = $false
        $BtnPiecesSkip.IsEnabled = $false
    } elseif ($script:isPaused) {
        $TxtDashStart.Text = 'Resume'
        $TxtTermStart.Text = 'Resume'
        $TxtPiecesStart.Text = 'Resume'
        $IconDashStart.Data = $playGeo; $IconDashStart.Fill = $Brushes.Transparent
        $IconTermStart.Data = $playGeo; $IconTermStart.Fill = $Brushes.Transparent
        $IconPiecesStart.Data = $playGeo; $IconPiecesStart.Fill = $Brushes.Transparent
        $BtnNavSkip.IsEnabled = $true
        $BtnPiecesSkip.IsEnabled = $true
    } else {
        $TxtDashStart.Text = 'Pause'
        $TxtTermStart.Text = 'Pause'
        $TxtPiecesStart.Text = 'Pause'
        $IconDashStart.Data = $pauseGeo; $IconDashStart.Fill = $Brushes.White
        $IconTermStart.Data = $pauseGeo; $IconTermStart.Fill = $Brushes.White
        $IconPiecesStart.Data = $pauseGeo; $IconPiecesStart.Fill = $Window.Resources['PiecesBtnFg']
        $BtnNavSkip.IsEnabled = $true
        $BtnPiecesSkip.IsEnabled = $true
    }
}

function Set-ActiveView([string]$ViewName) {
    $script:activeView = $ViewName
    $ViewPieces.Visibility    = if ($ViewName -eq 'dashboard') { 'Visible' } else { 'Collapsed' }
    $ViewDashboard.Visibility = if ($ViewName -eq 'livetasks') { 'Visible' } else { 'Collapsed' }
    $ViewTerminal.Visibility  = if ($ViewName -eq 'terminal')  { 'Visible' } else { 'Collapsed' }
    $ViewUpdates.Visibility   = if ($ViewName -eq 'updates')   { 'Visible' } else { 'Collapsed' }
    $ViewUninstaller.Visibility = if ($ViewName -eq 'uninstaller') { 'Visible' } else { 'Collapsed' }

    $activeBg = $Window.Resources['NavActiveBg']
    $activeFg = $Window.Resources['NavActiveFg']
    $idleFg   = $Window.Resources['TextSecondary']

    $BtnNavDashboard.Background = if ($ViewName -eq 'dashboard') { $activeBg } else { $Brushes.Transparent }
    $BtnNavDashboard.Foreground = if ($ViewName -eq 'dashboard') { $activeFg } else { $idleFg }
    $BtnNavDashboard.FontWeight = if ($ViewName -eq 'dashboard') { 'SemiBold' } else { 'Medium' }
    $IconNavDashboard.Stroke    = if ($ViewName -eq 'dashboard') { $activeFg } else { $idleFg }

    $BtnNavLiveTasks.Background = if ($ViewName -eq 'livetasks') { $activeBg } else { $Brushes.Transparent }
    $BtnNavLiveTasks.Foreground = if ($ViewName -eq 'livetasks') { $activeFg } else { $idleFg }
    $BtnNavLiveTasks.FontWeight = if ($ViewName -eq 'livetasks') { 'SemiBold' } else { 'Medium' }
    $IconNavLiveTasks.Stroke    = if ($ViewName -eq 'livetasks') { $activeFg } else { $idleFg }

    $BtnNavTerminal.Background  = if ($ViewName -eq 'terminal')  { $activeBg } else { $Brushes.Transparent }
    $BtnNavTerminal.Foreground  = if ($ViewName -eq 'terminal')  { $activeFg } else { $idleFg }
    $BtnNavTerminal.FontWeight  = if ($ViewName -eq 'terminal')  { 'SemiBold' } else { 'Medium' }
    $IconNavTerminal.Stroke     = if ($ViewName -eq 'terminal')  { $activeFg } else { $idleFg }

    $BtnNavUpdates.Background   = if ($ViewName -eq 'updates')   { $activeBg } else { $Brushes.Transparent }
    $BtnNavUpdates.Foreground   = if ($ViewName -eq 'updates')   { $activeFg } else { $idleFg }
    $BtnNavUpdates.FontWeight   = if ($ViewName -eq 'updates')   { 'SemiBold' } else { 'Medium' }
    $IconNavUpdates.Stroke      = if ($ViewName -eq 'updates')   { $activeFg } else { $idleFg }

    $BtnNavUninstaller.Background = if ($ViewName -eq 'uninstaller') { $activeBg } else { $Brushes.Transparent }
    $BtnNavUninstaller.Foreground = if ($ViewName -eq 'uninstaller') { $activeFg } else { $idleFg }
    $BtnNavUninstaller.FontWeight = if ($ViewName -eq 'uninstaller') { 'SemiBold' } else { 'Medium' }
    $IconNavUninstaller.Stroke    = if ($ViewName -eq 'uninstaller') { $activeFg } else { $idleFg }

    if ($ViewName -eq 'dashboard') { Refresh-AllPieces }
    if ($ViewName -eq 'livetasks') { Refresh-TaskFilter; $TaskList.Items.Refresh(); if ($script:selectedTaskId -gt 0) { Refresh-Inspector } }
    if ($ViewName -eq 'terminal')  { Rebuild-TerminalRows }
    if ($ViewName -eq 'updates')   { Update-UpdatesProgressUI }
    if ($ViewName -eq 'uninstaller' -and $script:uninstAllApps.Count -eq 0 -and (Get-Command Get-InstalledAppsList -ErrorAction SilentlyContinue)) {
        Invoke-UninstScan
    }
}

function Apply-Theme([bool]$Dark) {
    $script:isDark = $Dark
    $r = $Window.Resources
    if ($Dark) {
        $r['PageBg']                = New-Brush '#09090B'
        $r['SidebarBg']             = New-Brush '#0C0C0E'
        $r['CardBg']                = New-Brush '#121215'
        $r['CardBorder']            = New-Brush '#27272A'
        $r['DividerBrush']          = New-Brush '#202024'
        $r['TableHeaderBg']         = New-Brush '#18181B'
        $r['InputBg']               = New-Brush '#18181B'
        $r['SegmentedBg']           = New-Brush '#18181B'
        $r['SegmentedActiveBg']     = New-Brush '#27272A'
        $r['SegmentedActiveBorder'] = New-Brush '#3F3F46'
        $r['TextPrimary']           = New-Brush '#FFFFFF'
        $r['TextSecondary']         = New-Brush '#D4D4D8'
        $r['TextMuted']             = New-Brush '#A1A1AA'
        $r['NavActiveBg']           = New-Brush '#27272A'
        $r['NavActiveFg']           = New-Brush '#FFFFFF'
        $r['NavHoverBg']            = New-Brush '#18181B'
        $r['RowHoverBg']            = New-Brush '#18181B'
        $r['RowSelectedBg']         = New-Brush '#202024'
        $r['RowRunningBg']          = New-Brush '#052E1C'
        $r['ProgressTrackBg']       = New-Brush '#27272A'
        $r['ActiveTimerBg']         = New-Brush '#082F49'
        $r['ActiveTimerBorder']     = New-Brush '#38BDF8'
        $r['BtnSecHover']           = New-Brush '#1E1E22'
        $r['AutoOnBg']              = New-Brush '#082F49'
        $r['AutoOnBorder']          = New-Brush '#38BDF8'
        $r['AutoOnFg']              = New-Brush '#7DD3FC'
        $r['CodeBoxBg']             = New-Brush '#09090B'
        $r['ScrollThumb']           = New-Brush '#3F3F46'
        $r['ProgBoxBg']             = New-Brush '#052E1C'
        $r['ProgBoxBorder']         = New-Brush '#16A34A'
        $r['ProgTrackGreen']        = New-Brush '#14532D'
        $r['ProgPctGreen']          = New-Brush '#4ADE80'
        $r['PiecesWellBg']          = New-Brush '#09090B'
        $r['PiecePending']          = New-Brush '#26262B'
        $r['PiecesBtnBg']           = New-Brush '#FFFFFF'
        $r['PiecesBtnFg']           = New-Brush '#09090B'
        if (-not $script:isAdmin) {
            $UpdAdminBadge.Background = New-Brush '#451A03'
            $UpdAdminText.Foreground  = New-Brush '#FBBF24'
        } else {
            $UpdAdminBadge.Background = New-Brush '#052E1C'
            $UpdAdminText.Foreground  = New-Brush '#4ADE80'
        }
        $TxtThemeLabel.Text = 'Light Mode'
        $IconTheme.Data = [System.Windows.Media.Geometry]::Parse('M7,1 V3 M7,11 V13 M1,7 H3 M11,7 H13 M2.8,2.8 L4.2,4.2 M9.8,9.8 L11.2,11.2 M11.2,2.8 L9.8,4.2 M4.2,9.8 L2.8,11.2 M7,4 A3,3 0 1,0 7,10 A3,3 0 1,0 7,4')
    } else {
        $r['PageBg']                = New-Brush '#FFFFFF'
        $r['SidebarBg']             = New-Brush '#FFFFFF'
        $r['CardBg']                = New-Brush '#FFFFFF'
        $r['CardBorder']            = New-Brush '#E5E7EB'
        $r['DividerBrush']          = New-Brush '#ECEEF2'
        $r['TableHeaderBg']         = New-Brush '#FAFAFA'
        $r['InputBg']               = New-Brush '#FAFAFA'
        $r['SegmentedBg']           = New-Brush '#F4F4F5'
        $r['SegmentedActiveBg']     = New-Brush '#FFFFFF'
        $r['SegmentedActiveBorder'] = New-Brush '#E4E4E7'
        $r['TextPrimary']           = New-Brush '#0A0A0A'
        $r['TextSecondary']         = New-Brush '#3F3F46'
        $r['TextMuted']             = New-Brush '#71717A'
        $r['NavActiveBg']           = New-Brush '#0A0A0A'
        $r['NavActiveFg']           = New-Brush '#FFFFFF'
        $r['NavHoverBg']            = New-Brush '#F4F4F5'
        $r['RowHoverBg']            = New-Brush '#FAFAFA'
        $r['RowSelectedBg']         = New-Brush '#F4F4F5'
        $r['RowRunningBg']          = New-Brush '#ECFDF5'
        $r['ProgressTrackBg']       = New-Brush '#F4F4F5'
        $r['ActiveTimerBg']         = New-Brush '#F0F9FF'
        $r['ActiveTimerBorder']     = New-Brush '#38BDF8'
        $r['BtnSecHover']           = New-Brush '#F4F4F5'
        $r['AutoOnBg']              = New-Brush '#EFF6FF'
        $r['AutoOnBorder']          = New-Brush '#60A5FA'
        $r['AutoOnFg']              = New-Brush '#1D4ED8'
        $r['CodeBoxBg']             = New-Brush '#FAFAFA'
        $r['ScrollThumb']           = New-Brush '#D4D4D8'
        $r['ProgBoxBg']             = New-Brush '#F0FDF4'
        $r['ProgBoxBorder']         = New-Brush '#86EFAC'
        $r['ProgTrackGreen']        = New-Brush '#DCFCE7'
        $r['ProgPctGreen']          = New-Brush '#15803D'
        $r['PiecesWellBg']          = New-Brush '#FAFAFA'
        $r['PiecePending']          = New-Brush '#E5E7EB'
        $r['PiecesBtnBg']           = New-Brush '#0A0A0A'
        $r['PiecesBtnFg']           = New-Brush '#FFFFFF'
        if (-not $script:isAdmin) {
            $UpdAdminBadge.Background = New-Brush '#FFFBEB'
            $UpdAdminText.Foreground  = New-Brush '#B45309'
        } else {
            $UpdAdminBadge.Background = New-Brush '#ECFDF5'
            $UpdAdminText.Foreground  = New-Brush '#047857'
        }
        $TxtThemeLabel.Text = 'Dark Mode'
        $IconTheme.Data = [System.Windows.Media.Geometry]::Parse('M13.5,9.5 A6,6 0 1,1 5.5,1.5 A4.7,4.7 0 0,0 13.5,9.5 Z')
    }

    foreach ($t in $script:allTasks) { Update-TaskDisplayProps $t }
    $TaskList.Items.Refresh()
    Refresh-TaskFilter
    Refresh-Inspector
    Refresh-AllPieces
    Refresh-UpdatesPieces
    Set-ActiveView $script:activeView
    Update-MetricsUI
}

function Build-ReportText {
    $sb = New-Object System.Text.StringBuilder
    $null = $sb.AppendLine('WinSweep 11 - Cleanup Report')
    $null = $sb.AppendLine('============================')
    $null = $sb.AppendLine(('Generated      : {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')))
    $null = $sb.AppendLine(('Files Processed: {0:N0}' -f $script:totalFiles))
    $null = $sb.AppendLine(('Size Freed     : {0}' -f (Format-Bytes $script:totalBytes)))
    $null = $sb.AppendLine(('Tasks Done     : {0}/{1}' -f ($script:completedCount + $script:skippedCount + $script:failedCount), $script:actionableTotal))
    $null = $sb.AppendLine(('Skipped        : {0}' -f $script:skippedCount))
    $null = $sb.AppendLine(('Blocked/Brave  : {0} ({1} Brave, {2} locked)' -f ($script:braveCount + $script:lockedCount), $script:braveCount, $script:lockedCount))
    $null = $sb.AppendLine(('Total Time     : {0}' -f (Format-Stopwatch $script:sessionWatch.Elapsed.TotalMilliseconds)))
    $null = $sb.AppendLine('')
    foreach ($t in $script:allTasks) {
        $null = $sb.AppendLine(('{0} | {1,-9} | {2,7} | {3,10} | {4,7} | {5}' -f $t.IdStr, $t.StateText, $t.FilesText, $t.SizeText, $t.TimeText, $t.Name))
    }
    return $sb.ToString()
}

function Export-ReportFile {
    try {
        if (!(Test-Path -LiteralPath $ReportDir)) { New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null }
        $fileName = 'WinSweep11_' + (Get-Date -Format 'yyyyMMdd_HHmm') + '.txt'
        $fullPath = Join-Path $ReportDir $fileName
        [IO.File]::WriteAllText($fullPath, (Build-ReportText), (New-Object System.Text.UTF8Encoding($false)))
        Set-Toast ("Saved " + $fileName)
        if ($script:activeView -eq 'terminal') {
            $TermActivityBar.Visibility = 'Visible'
            $TermActivityText.Text = ("Exported report to " + $fullPath)
        }
    } catch {
        Set-Toast ('Export failed: ' + $_.Exception.Message)
    }
}

function Reset-Session {
    $script:runner.Stop()
    if (Test-Path -LiteralPath $SkipFlag)  { Remove-Item -LiteralPath $SkipFlag -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $PauseFlag) { Remove-Item -LiteralPath $PauseFlag -Force -ErrorAction SilentlyContinue }

    $script:isRunning      = $false
    $script:isPaused       = $false
    $script:isFinished     = $false
    $script:activeTaskId   = 0
    $script:activeTaskName = ''
    $script:totalFiles     = [int64]0
    $script:deletedFiles   = [int64]0
    $script:totalBytes     = [int64]0
    $script:lockedCount    = [int64]0
    $script:ramFreedMB     = [double]0
    $script:gpuFreedMB     = [double]0
    $script:procsStopped   = [int64]0
    $script:completedCount = 0
    $script:skippedCount   = 0
    $script:failedCount    = 0
    $script:sessionWatch.Reset()
    $script:taskWatch.Reset()
    $script:rawLogLines.Clear()
    $TermActivityBar.Visibility = 'Collapsed'
    $TermActivityText.Text = ''

    foreach ($t in $script:allTasks) {
        $t.Status    = if ($t.Mode -eq 'preserved') { 'preserved' } else { 'pending' }
        $t.Files     = [int64]0
        $t.Bytes     = [int64]0
        $t.ElapsedMs = [double]0
        $t.Note      = if ($t.Mode -eq 'preserved') { 'Brave Browser explicitly protected' } else { '' }
        Update-TaskDisplayProps $t
    }
    $TaskList.Items.Refresh()
    Refresh-Inspector
    Rebuild-TerminalRows
    Refresh-AllPieces
    Update-MetricsUI
    Set-Toast 'Queue reset'
}

function Start-OrTogglePause {
    if ($script:isRunning) {
        $script:isPaused = -not $script:isPaused
        if ($script:isPaused) {
            try { New-Item -ItemType File -Path $PauseFlag -Force | Out-Null } catch {}
            $script:sessionWatch.Stop()
            $script:taskWatch.Stop()
            Set-Toast 'Cleanup paused'
        } else {
            if (Test-Path -LiteralPath $PauseFlag) { Remove-Item -LiteralPath $PauseFlag -Force -ErrorAction SilentlyContinue }
            $script:sessionWatch.Start()
            $script:taskWatch.Start()
            Set-Toast 'Cleanup resumed'
        }
        Update-MetricsUI
        return
    }

    if (!(Test-Path -LiteralPath $EnginePath)) {
        [System.Windows.MessageBox]::Show("Engine script not found:`n$EnginePath", 'WinSweep 11', 'OK', 'Error') | Out-Null
        return
    }

    # Reset state first cleanly
    if (Test-Path -LiteralPath $SkipFlag)  { Remove-Item -LiteralPath $SkipFlag -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $PauseFlag) { Remove-Item -LiteralPath $PauseFlag -Force -ErrorAction SilentlyContinue }

    $script:isRunning      = $true
    $script:isPaused       = $false
    $script:isFinished     = $false
    $script:activeTaskId   = 1
    $script:activeTaskName = $script:allTasks[0].Name
    $script:totalFiles     = [int64]0
    $script:deletedFiles   = [int64]0
    $script:totalBytes     = [int64]0
    $script:lockedCount    = [int64]0
    $script:ramFreedMB     = [double]0
    $script:gpuFreedMB     = [double]0
    $script:procsStopped   = [int64]0
    $script:completedCount = 0
    $script:skippedCount   = 0
    $script:failedCount    = 0
    $script:rawLogLines.Clear()

    foreach ($t in $script:allTasks) {
        $t.Status    = if ($t.Mode -eq 'preserved') { 'preserved' } else { 'pending' }
        $t.Files     = [int64]0
        $t.Bytes     = [int64]0
        $t.ElapsedMs = [double]0
        $t.Note      = if ($t.Mode -eq 'preserved') { 'Brave Browser explicitly protected' } else { '' }
        Update-TaskDisplayProps $t
    }

    $script:sessionWatch.Restart()
    $script:taskWatch.Restart()
    $script:allTasks[0].Status = 'running'
    Update-TaskDisplayProps $script:allTasks[0]
    $TermActivityBar.Visibility = 'Visible'
    $TermActivityText.Text = 'Starting WinSweep11_Engine.ps1...'
    Refresh-TaskFilter
    Rebuild-TerminalRows
    Refresh-AllPieces
    Update-MetricsUI
    Set-Toast 'Cleanup started'

    $engineArgs = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$EnginePath`""
    $script:runner.Start('powershell.exe', $engineArgs, $ScriptDir)
}

function Skip-CurrentTask {
    if (-not $script:isRunning) { return }
    try { New-Item -ItemType File -Path $SkipFlag -Force | Out-Null } catch {}
    if ($script:isPaused) {
        $script:isPaused = $false
        if (Test-Path -LiteralPath $PauseFlag) { Remove-Item -LiteralPath $PauseFlag -Force -ErrorAction SilentlyContinue }
        $script:sessionWatch.Start()
        $script:taskWatch.Start()
    }
    Set-Toast ("Skipping task #{0:D3}..." -f $script:activeTaskId)
}

# Handle events from engine runner on UI thread (zero deadlocks!)
function Process-EngineLine([string]$Line) {
    if ($Line -eq '@@PROCDONE@@') {
        $script:isRunning = $false
        $script:isPaused  = $false
        $script:isFinished = $true
        $script:sessionWatch.Stop()
        $script:taskWatch.Stop()
        $script:activeTaskId = 0
        if (Test-Path -LiteralPath $PauseFlag) { Remove-Item -LiteralPath $PauseFlag -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $SkipFlag)  { Remove-Item -LiteralPath $SkipFlag -Force -ErrorAction SilentlyContinue }
        $script:termDirty = $true
        $script:filterDirty = $true
        $TaskList.Items.Refresh()
        Refresh-Inspector
        Refresh-AllPieces
        Update-MetricsUI
        Set-Toast 'Cleanup completed'
        return
    }

    if ($Line.StartsWith('@@TASK@@')) {
        try {
            $ev = $Line.Substring(8) | ConvertFrom-Json
            $id = [int]$ev.id
            if (-not $script:taskById.ContainsKey($id)) { return }
            $t = $script:taskById[$id]
            switch ([string]$ev.ev) {
                'start' {
                    $script:activeTaskId = $id
                    $script:activeTaskName = [string]$ev.name
                    $script:taskWatch.Restart()
                    if ($t.Mode -ne 'preserved') { $t.Status = 'running' }
                    Update-TaskDisplayProps $t
                    $script:termDirty = $true
                    $script:filterDirty = $true
                }
                'done' {
                    $t.Status    = 'done'
                    $t.Files     = [int64]$ev.files
                    $t.Bytes     = [int64]$ev.bytes
                    $t.ElapsedMs = [double]$ev.ms
                    $t.Note      = if ($ev.note) { [string]$ev.note } elseif ($t.Mode -eq 'audit') { 'Audit complete' } else { 'Cleaned safely' }
                    $script:completedCount++
                    Update-TaskDisplayProps $t
                    $script:termDirty = $true
                    $script:filterDirty = $true
                }
                'fail' {
                    $t.Status    = 'fail'
                    $t.Files     = [int64]$ev.files
                    $t.Bytes     = [int64]$ev.bytes
                    $t.ElapsedMs = [double]$ev.ms
                    $t.Note      = if ($ev.note) { [string]$ev.note } else { 'Task reported an error' }
                    $script:failedCount++
                    Update-TaskDisplayProps $t
                    $script:termDirty = $true
                    $script:filterDirty = $true
                }
                'skipped' {
                    $t.Status    = 'skipped'
                    $t.Files     = [int64]$ev.files
                    $t.Bytes     = [int64]$ev.bytes
                    $t.ElapsedMs = [double]$ev.ms
                    $t.Note      = 'Skipped by user'
                    $script:skippedCount++
                    Update-TaskDisplayProps $t
                    $script:termDirty = $true
                    $script:filterDirty = $true
                }
                'preserved' {
                    $t.Status    = 'preserved'
                    $t.ElapsedMs = [double]$ev.ms
                    $t.Note      = 'Brave Browser explicitly protected'
                    Update-TaskDisplayProps $t
                    $script:termDirty = $true
                }
            }
        } catch {}
        return
    }

    if ($Line.StartsWith('@@UI@@')) {
        try {
            $d = $Line.Substring(6) | ConvertFrom-Json
            if ($null -ne $d.FoundFiles)       { $script:totalFiles   = [int64][Math]::Max($d.DeletedFiles, $d.FoundFiles) }
            if ($null -ne $d.DeletedFiles)     { $script:deletedFiles = [int64]$d.DeletedFiles }
            if ($null -ne $d.DeletedBytes)     { $script:totalBytes   = [int64]$d.DeletedBytes }
            if ($null -ne $d.LockedFiles)      { $script:lockedCount  = [int64]$d.LockedFiles }
            if ($null -ne $d.RamFreedMB)       { $script:ramFreedMB   = [double]$d.RamFreedMB + [double]($(if($null -ne $d.CachedRamPurgedMB){$d.CachedRamPurgedMB}else{0})) }
            if ($null -ne $d.GpuVramFreedMB)   { $script:gpuFreedMB   = [double]$d.GpuVramFreedMB }
            if ($null -ne $d.ProcessesStopped) { $script:procsStopped = [int64]$d.ProcessesStopped }
            if ($script:activeTaskId -gt 0 -and $script:taskById.ContainsKey($script:activeTaskId)) {
                $tCur = $script:taskById[$script:activeTaskId]
                if ($tCur.Status -eq 'running') {
                    $tCur.ElapsedMs = $script:taskWatch.Elapsed.TotalMilliseconds
                    Update-TaskDisplayProps $tCur
                }
            }
            if ($d.CurrentTask -and $script:completedCount -ge 158) {
                $script:activeTaskName = [string]$d.CurrentTask
            }
        } catch {}
        return
    }

    if ($Line.StartsWith('@@UIDONE@@')) {
        try {
            $d = $Line.Substring(10) | ConvertFrom-Json
            if ($null -ne $d.FoundFiles)   { $script:totalFiles = [int64][Math]::Max($d.DeletedFiles, $d.FoundFiles) }
            if ($null -ne $d.DeletedBytes) { $script:totalBytes = [int64]$d.DeletedBytes }
        } catch {}
        return
    }

    # Raw activity line
    $script:rawLogLines.Add($Line)
    if ($script:rawLogLines.Count -gt 500) { $script:rawLogLines.RemoveAt(0) }
    $TermActivityBar.Visibility = 'Visible'
    $TermActivityText.Text = $Line
}

# UI Timer (60ms tick: drains async queue + ticks stopwatches + blinks terminal cursor)
$script:uiTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:uiTimer.Interval = [TimeSpan]::FromMilliseconds(60)
$script:tickCounter = 0

$script:uiTimer.Add_Tick({
    $script:tickCounter++
    $line = $null
    $count = 0
    $listDirty = $false
    while ($count -lt 120 -and $script:runner.TryDequeue([ref]$line)) {
        Process-EngineLine $line
        $count++
        $listDirty = $true
    }
    $uLine = $null
    $uCount = 0
    while ($uCount -lt 120 -and $script:updRunner.TryDequeue([ref]$uLine)) {
        Process-UpdateLine $uLine
        $uCount++
    }

    if ($script:isRunning -and -not $script:isPaused) {
        if (($script:tickCounter % 2) -eq 0) { $script:spinIdx++ }
        if ($script:activeTaskId -gt 0 -and $script:taskById.ContainsKey($script:activeTaskId)) {
            $cur = $script:taskById[$script:activeTaskId]
            if ($cur.Status -eq 'running') {
                $cur.ElapsedMs = $script:taskWatch.Elapsed.TotalMilliseconds
                Update-TaskDisplayProps $cur
                $listDirty = $true
            }
        }
        Update-MetricsUI
    } elseif ($listDirty) {
        Update-MetricsUI
    }

    if ($script:filterDirty -and $script:activeView -eq 'livetasks') {
        Refresh-TaskFilter
        $script:filterDirty = $false
    }
    if ($listDirty -and $script:activeView -eq 'livetasks') {
        $TaskList.Items.Refresh()
        if ($script:selectedTaskId -gt 0) { Refresh-Inspector }
    }
    if ($script:termDirty -and $script:activeView -eq 'terminal') {
        Rebuild-TerminalRows
        $script:termDirty = $false
    }
    if ($listDirty -and $script:activeView -eq 'dashboard') {
        Refresh-AllPieces
    }

    # Blink cursor in idle Terminal view
    if ($TermWelcome.Visibility -eq 'Visible' -and ($script:tickCounter % 9) -eq 0) {
        $TermCursor.Visibility = if ($TermCursor.Visibility -eq 'Visible') { 'Hidden' } else { 'Visible' }
    }

    # Expire toast & Copied label
    if ($TxtToastDash.Text -ne '' -and (Get-Date) -gt $script:toastUntil) {
        $TxtToastDash.Text = ''
    }
    if ($TxtCopyLog.Text -eq 'Copied' -and (Get-Date) -gt $script:copiedUntil) {
        $TxtCopyLog.Text = 'Copy Log'
    }
    if ($TxtUpdCopyLog.Text -eq 'Copied' -and (Get-Date) -gt $script:updCopiedUntil) {
        $TxtUpdCopyLog.Text = 'Copy Log'
    }
})

# Wire up UI interactions
$BtnNavDashboard.Add_Click({ Set-ActiveView 'dashboard' })
$BtnNavLiveTasks.Add_Click({ Set-ActiveView 'livetasks' })
$BtnNavTerminal.Add_Click({ Set-ActiveView 'terminal' })
$BtnNavUpdates.Add_Click({ Set-ActiveView 'updates' })
$BtnNavUninstaller.Add_Click({ Set-ActiveView 'uninstaller' })

# ============================================================================
# UNINSTALLER UI STATE & HANDLERS
# ============================================================================
$script:uninstAllApps = @()
$script:uninstFilter = 'All'
$script:uninstSelectedApp = $null
$script:uninstArtifacts = @()

function Update-UninstFilterUI {
    $q = if ($TxtUninstSearch.Text) { $TxtUninstSearch.Text.Trim() } else { '' }
    $TxtUninstSearchHint.Visibility = if ($q.Length -gt 0) { 'Collapsed' } else { 'Visible' }

    $items = $script:uninstAllApps | Where-Object {
        $ok = $true
        if ($script:uninstFilter -eq 'Native')    { $ok = ($_.Source -eq 'Native') }
        elseif ($script:uninstFilter -eq 'MSI')   { $ok = ($_.Source -eq 'MSI') }
        elseif ($script:uninstFilter -eq 'Store') { $ok = ($_.Source -eq 'Store App') }
        elseif ($script:uninstFilter -eq 'Running') { $ok = ($_.IsRunning -eq $true) }
        if ($ok -and $q) {
            $ok = ($_.Name -like "*$q*" -or $_.Publisher -like "*$q*" -or $_.Source -like "*$q*")
        }
        $ok
    }

    $sortItem = if ($CmbUninstSort.SelectedItem) { [string]$CmbUninstSort.SelectedItem.Content } else { 'Size ↓' }
    if ($sortItem -eq 'Size ↑')      { $items = $items | Sort-Object SizeBytes }
    elseif ($sortItem -eq 'Name A-Z') { $items = $items | Sort-Object Name }
    elseif ($sortItem -eq 'Name Z-A') { $items = $items | Sort-Object Name -Descending }
    elseif ($sortItem -eq 'Date ↓')   { $items = $items | Sort-Object DateSort -Descending }
    else                              { $items = $items | Sort-Object SizeBytes -Descending }

    $UninstAppList.ItemsSource = @($items)
    $totBytes = [int64]0
    foreach ($it in $items) { $totBytes += [int64]$it.SizeBytes }
    $sizeStr = if (Get-Command Format-UninstSize -ErrorAction SilentlyContinue) { Format-UninstSize $totBytes } else { "$totBytes B" }
    $UninstSummaryText.Text = ("{0} items · {1}" -f @($items).Count, $sizeStr)
}

function Invoke-UninstScan {
    if (-not (Get-Command Get-InstalledAppsList -ErrorAction SilentlyContinue)) { return }
    $UninstProgress.Visibility = 'Visible'
    $UninstProgress.IsIndeterminate = $true
    $TxtUninstScan.Text = 'Scanning...'
    $Window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
    try {
        $script:uninstAllApps = @(Get-InstalledAppsList)
        Update-UninstFilterUI
    } finally {
        $UninstProgress.IsIndeterminate = $false
        $UninstProgress.Visibility = 'Collapsed'
        $TxtUninstScan.Text = 'Scan'
    }
}

function New-UninstTreeNodeUI($node, [string]$Prefix = '') {
    $tvi = New-Object System.Windows.Controls.TreeViewItem
    $tvi.IsExpanded = $true
    $hdr = New-Object System.Windows.Controls.Grid
    $hdr.Margin = [System.Windows.Thickness]::new(0, 2.5, 0, 2.5)
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
    $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::new(1, 'Star')
    $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = [System.Windows.GridLength]::Auto
    $hdr.ColumnDefinitions.Add($c1); $hdr.ColumnDefinitions.Add($c2); $hdr.ColumnDefinitions.Add($c3)

    $chk = New-Object System.Windows.Controls.CheckBox
    $chk.IsChecked = [bool]$node.IsChecked
    $chk.VerticalAlignment = 'Top'
    $chk.Margin = [System.Windows.Thickness]::new(0, 2, 6, 0)
    $chk.Tag = $node
    $chk.Add_Checked({ param($s,$e) $s.Tag.IsChecked = $true })
    $chk.Add_Unchecked({ param($s,$e) $s.Tag.IsChecked = $false })
    [System.Windows.Controls.Grid]::SetColumn($chk, 0)
    $hdr.Children.Add($chk) | Out-Null

    $sp = New-Object System.Windows.Controls.StackPanel
    $topLine = New-Object System.Windows.Controls.StackPanel
    $topLine.Orientation = 'Horizontal'
    if ($Prefix) {
        $pfxTb = New-Object System.Windows.Controls.TextBlock
        $pfxTb.Text = $Prefix; $pfxTb.FontFamily = [System.Windows.Media.FontFamily]::new('Consolas')
        $pfxTb.FontSize = 10.5; $pfxTb.VerticalAlignment = 'Center'; $pfxTb.Margin = [System.Windows.Thickness]::new(0,0,3,0)
        $pfxTb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMuted')
        $topLine.Children.Add($pfxTb) | Out-Null
    }
    $tagBd = New-Object System.Windows.Controls.Border
    $tagBd.CornerRadius = [System.Windows.CornerRadius]::new(3)
    $tagBd.Padding = [System.Windows.Thickness]::new(4, 1, 4, 1)
    $tagBd.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $tagBd.Background = switch ($node.Icon) {
        'DIR' { New-Brush '#FEF3C7' }
        'EXE' { New-Brush '#DBEAFE' }
        'DLL' { New-Brush '#E0E7FF' }
        'REG' { New-Brush '#E0F2FE' }
        default { New-Brush '#F4F4F5' }
    }
    $tagTxt = New-Object System.Windows.Controls.TextBlock
    $tagTxt.Text = $node.Icon; $tagTxt.FontSize = 8.5; $tagTxt.FontWeight = 'Bold'
    $tagTxt.Foreground = switch ($node.Icon) {
        'DIR' { New-Brush '#B45309' }
        'EXE' { New-Brush '#1D4ED8' }
        'DLL' { New-Brush '#4338CA' }
        'REG' { New-Brush '#0369A1' }
        default { New-Brush '#52525B' }
    }
    $tagBd.Child = $tagTxt
    $topLine.Children.Add($tagBd) | Out-Null

    $nameTb = New-Object System.Windows.Controls.TextBlock
    $nameTb.Text = $node.Name; $nameTb.FontSize = 11.5; $nameTb.FontWeight = 'Medium'
    $nameTb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextPrimary')
    $nameTb.MaxWidth = 140; $nameTb.TextTrimming = 'CharacterEllipsis'
    $topLine.Children.Add($nameTb) | Out-Null
    $sp.Children.Add($topLine) | Out-Null

    $kindTb = New-Object System.Windows.Controls.TextBlock
    $kindTb.Text = $node.KindText; $kindTb.FontSize = 10; $kindTb.Foreground = (New-Brush '#059669')
    $sp.Children.Add($kindTb) | Out-Null

    $pathTb = New-Object System.Windows.Controls.TextBlock
    $pathTb.Text = $node.Path; $pathTb.FontSize = 9.5; $pathTb.MaxWidth = 180; $pathTb.TextTrimming = 'CharacterEllipsis'
    $pathTb.ToolTip = $node.Path
    $pathTb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMuted')
    $sp.Children.Add($pathTb) | Out-Null
    [System.Windows.Controls.Grid]::SetColumn($sp, 1)
    $hdr.Children.Add($sp) | Out-Null

    $szTb = New-Object System.Windows.Controls.TextBlock
    $szTb.Text = $node.SizeText; $szTb.FontSize = 10.5; $szTb.FontWeight = 'Medium'
    $szTb.Margin = [System.Windows.Thickness]::new(6, 1, 8, 0)
    $szTb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextPrimary')
    [System.Windows.Controls.Grid]::SetColumn($szTb, 2)
    $hdr.Children.Add($szTb) | Out-Null

    $tvi.Header = $hdr
    $chCount = @($node.Children).Count
    for ($ci = 0; $ci -lt $chCount; $ci++) {
        $conn = if ($ci -eq ($chCount - 1)) { '└── ' } else { '├── ' }
        $tvi.Items.Add((New-UninstTreeNodeUI $node.Children[$ci] $conn)) | Out-Null
    }
    return $tvi
}

function Show-UninstAppDrawer($app) {
    $script:uninstSelectedApp = $app
    if ($null -eq $app) {
        $UninstDrawer.Visibility = 'Collapsed'
        $UninstSplitter.Visibility = 'Collapsed'
        return
    }
    $UninstDrawer.Visibility = 'Visible'
    $UninstSplitter.Visibility = 'Visible'
    $UninstDetBadge.Background = New-Brush $app.BadgeColor
    $UninstDetInitials.Text = $app.Initials
    if ($app.HasRealIcon -and $null -ne $app.IconImage) {
        $UninstDetIconImg.Source = $app.IconImage
        $UninstDetIconWrap.Visibility = 'Visible'
    } else {
        $UninstDetIconImg.Source = $null
        $UninstDetIconWrap.Visibility = 'Collapsed'
    }
    $UninstDetName.Text = $app.Name
    $UninstDetMeta.Text = "$($app.RiskLevel) · $($app.Source) · App Size: $($app.SizeText)"

    if ($app.IsRunning) {
        $UninstRunBanner.Visibility = 'Visible'
        $UninstRunBannerText.Text = $app.RunningSummary
    } else {
        $UninstRunBanner.Visibility = 'Collapsed'
    }

    # Build Details view
    $UninstDetailsStack.Children.Clear()
    $pairs = @(
        @('Publisher', $app.Publisher),
        @('Version', $app.Version),
        @('Install Date', $app.InstallDateText),
        @('Size', $app.SizeText),
        @('Source', $app.Source),
        @('Location', $(if($app.InstallLocation){$app.InstallLocation}else{'—'})),
        @('Uninstall Command', $app.UninstallString)
    )
    foreach ($pr in $pairs) {
        $lb = New-Object System.Windows.Controls.TextBlock
        $lb.Text = $pr[0]; $lb.FontSize = 10.5; $lb.FontWeight = 'Medium'
        $lb.Margin = [System.Windows.Thickness]::new(0, 6, 0, 1)
        $lb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMuted')
        $vl = New-Object System.Windows.Controls.TextBlock
        $vl.Text = $pr[1]; $vl.FontSize = 11.5; $vl.TextWrapping = 'Wrap'
        $vl.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextPrimary')
        $UninstDetailsStack.Children.Add($lb) | Out-Null
        $UninstDetailsStack.Children.Add($vl) | Out-Null
    }

    # Build expandable Linux-style File TreeView
    $UninstFileTree.Items.Clear()
    if (Get-Command Get-AppArtifactTree -ErrorAction SilentlyContinue) {
        $script:uninstArtifacts = @(Get-AppArtifactTree $app)
        $totArtBytes = [int64]0
        $totFileCnt  = 0
        foreach ($ar in $script:uninstArtifacts) {
            $totArtBytes += [int64]$ar.SizeBytes
            if ($ar.FileCount) { $totFileCnt += [int]$ar.FileCount }
        }
        $artSizeStr = if (Get-Command Format-UninstSize -ErrorAction SilentlyContinue) { Format-UninstSize $totArtBytes } else { "$totArtBytes B" }
        $BtnUninstTabFiles.Content = "Files: $totFileCnt · $artSizeStr · $($script:uninstArtifacts.Count) nodes"
        for ($ai = 0; $ai -lt $script:uninstArtifacts.Count; $ai++) {
            $conn = if ($ai -eq ($script:uninstArtifacts.Count - 1)) { '└── ' } else { '├── ' }
            $UninstFileTree.Items.Add((New-UninstTreeNodeUI $script:uninstArtifacts[$ai] $conn)) | Out-Null
        }
    }
}

$BtnUninstScan.Add_Click({ Invoke-UninstScan })
$TxtUninstSearch.Add_TextChanged({ Update-UninstFilterUI })
$CmbUninstSort.Add_SelectionChanged({ if ($script:uninstAllApps.Count -gt 0) { Update-UninstFilterUI } })
$BtnUninstFilterAll.Add_Click({ $script:uninstFilter = 'All'; Update-UninstFilterUI })
$BtnUninstFilterNative.Add_Click({ $script:uninstFilter = 'Native'; Update-UninstFilterUI })
$BtnUninstFilterMsi.Add_Click({ $script:uninstFilter = 'MSI'; Update-UninstFilterUI })
$BtnUninstFilterStore.Add_Click({ $script:uninstFilter = 'Store'; Update-UninstFilterUI })
$BtnUninstFilterRun.Add_Click({ $script:uninstFilter = 'Running'; Update-UninstFilterUI })
$ChkUninstSelectAll.Add_Checked({
    foreach ($it in $UninstAppList.ItemsSource) { $it.IsSelected = $true }
    $UninstAppList.Items.Refresh()
})
$ChkUninstSelectAll.Add_Unchecked({
    foreach ($it in $UninstAppList.ItemsSource) { $it.IsSelected = $false }
    $UninstAppList.Items.Refresh()
})
$UninstAppList.Add_SelectionChanged({
    if ($UninstAppList.SelectedItem) { Show-UninstAppDrawer $UninstAppList.SelectedItem }
})
$BtnUninstCloseDrawer.Add_Click({
    $UninstDrawer.Visibility = 'Collapsed'
    $UninstSplitter.Visibility = 'Collapsed'
})
$BtnUninstTabDetails.Add_Click({
    $UninstDetailsScroll.Visibility = 'Visible'; $UninstFilesScroll.Visibility = 'Collapsed'
    $BtnUninstTabDetails.FontWeight = 'Bold'; $BtnUninstTabFiles.FontWeight = 'Medium'
})
$BtnUninstTabFiles.Add_Click({
    $UninstDetailsScroll.Visibility = 'Collapsed'; $UninstFilesScroll.Visibility = 'Visible'
    $BtnUninstTabFiles.FontWeight = 'Bold'; $BtnUninstTabDetails.FontWeight = 'Medium'
})
$BtnUninstExpandAll.Add_Click({ foreach ($it in $UninstFileTree.Items) { $it.IsExpanded = $true } })
$BtnUninstCollapseAll.Add_Click({ foreach ($it in $UninstFileTree.Items) { $it.IsExpanded = $false } })
$BtnUninstTreeSelAll.Add_Click({
    foreach ($ar in $script:uninstArtifacts) { $ar.IsChecked = $true }
    if ($script:uninstSelectedApp) { Show-UninstAppDrawer $script:uninstSelectedApp }
})
$BtnUninstTreeSelNone.Add_Click({
    foreach ($ar in $script:uninstArtifacts) { $ar.IsChecked = $false }
    if ($script:uninstSelectedApp) { Show-UninstAppDrawer $script:uninstSelectedApp }
})
$BtnUninstDeleteTop.Add_Click({
    $a = $script:uninstSelectedApp
    if (-not $a) { return }
    $checked = @($script:uninstArtifacts | Where-Object { $_.IsChecked })
    if ($checked.Count -eq 0) {
        [System.Windows.MessageBox]::Show('No leftover items selected.', 'WinSweep 11', 'OK', 'Information') | Out-Null
        return
    }
    $confirm = [System.Windows.MessageBox]::Show("Delete $($checked.Count) checked leftover item(s) for $($a.Name)?`n`nSystem roots, personal folders, and Brave Browser data are always protected.", 'Confirm Delete Leftovers', 'YesNo', 'Warning')
    if ($confirm -ne 'Yes') { return }
    $removed = 0
    foreach ($art in $checked) {
        if ($art.Icon -eq 'REG' -and $a.RegistryPath -and (Test-Path -LiteralPath $a.RegistryPath)) {
            try { Remove-Item -LiteralPath $a.RegistryPath -Recurse -Force -ErrorAction Stop; $removed++ } catch { }
        } elseif ($art.Path -and (Test-SafeDeletePath $art.Path) -and (Test-Path -LiteralPath $art.Path)) {
            try { Remove-Item -LiteralPath $art.Path -Recurse -Force -ErrorAction Stop; $removed++ } catch { }
        }
    }
    [System.Windows.MessageBox]::Show("Deleted $removed leftover item(s).", 'WinSweep 11', 'OK', 'Information') | Out-Null
    Show-UninstAppDrawer $a
})
$BtnUninstOpenFolder.Add_Click({
    $a = $script:uninstSelectedApp
    if ($a -and $a.InstallLocation -and (Test-Path -LiteralPath $a.InstallLocation)) {
        Start-Process explorer.exe -ArgumentList "`"$($a.InstallLocation)`""
    }
})
$BtnUninstViewFiles.Add_Click({
    $UninstDetailsScroll.Visibility = 'Collapsed'; $UninstFilesScroll.Visibility = 'Visible'
    $BtnUninstTabFiles.FontWeight = 'Bold'; $BtnUninstTabDetails.FontWeight = 'Medium'
})
$BtnUninstCloseProc.Add_Click({
    $a = $script:uninstSelectedApp
    if ($a -and $a.IsRunning) {
        $confirm = [System.Windows.MessageBox]::Show("Close running process(es) for $($a.Name)?", 'WinSweep 11', 'YesNo', 'Question')
        if ($confirm -eq 'Yes') {
            Stop-AppRunningProcesses $a | Out-Null
            Invoke-UninstScan
        }
    }
})
$BtnUninstNormal.Add_Click({
    $a = $script:uninstSelectedApp
    if (-not $a) { return }
    $confirm = [System.Windows.MessageBox]::Show("Uninstall $($a.Name) ($($a.Publisher))?", 'Confirm Uninstall', 'YesNo', 'Warning')
    if ($confirm -ne 'Yes') { return }
    $res = Invoke-AppUninstallAction $a $false @()
    [System.Windows.MessageBox]::Show($res.Message, 'WinSweep 11', 'OK', 'Information') | Out-Null
    Invoke-UninstScan
})
$BtnUninstDeep.Add_Click({
    $a = $script:uninstSelectedApp
    if (-not $a) { return }
    $cnt = @($script:uninstArtifacts | Where-Object { $_.IsChecked }).Count
    $confirm = [System.Windows.MessageBox]::Show("Deep Uninstall $($a.Name) and remove $cnt verified leftover item(s)?`n`nUnrelated personal files and Brave Browser data are always protected.", 'Confirm Deep Uninstall', 'YesNo', 'Warning')
    if ($confirm -ne 'Yes') { return }
    $res = Invoke-AppUninstallAction $a $true $script:uninstArtifacts
    [System.Windows.MessageBox]::Show($res.Message, 'WinSweep 11', 'OK', 'Information') | Out-Null
    $UninstDrawer.Visibility = 'Collapsed'
    Invoke-UninstScan
})
$BtnNavSkip.Add_Click({ Skip-CurrentTask })
$BtnThemeToggle.Add_Click({ Apply-Theme (-not $script:isDark) })

$BtnUpdRunAll.Add_Click({ Start-UpdatesRunner '-RunAll' $script:updTotal 'Running all 32 update commands...' })
$BtnUpdReset.Add_Click({
    $script:updRunner.Stop()
    $script:updRunning = $false
    $script:updBatch = 0
    $script:updDoneCnt = 0
    $script:updLogLines.Clear()
    $UpdLastLine.Text = '32 update commands'
    foreach ($id in $script:updRowsById.Keys) { Set-UpdRowState $id 'ready' }
    $UpdStatusSummary.Text = '32 commands · 7 groups'
    Update-UpdatesProgressUI
})
$BtnUpdCopyLog.Add_Click({
    try {
        $txt = if ($script:updLogLines.Count -gt 0) { $script:updLogLines -join "`r`n" } else { 'No update output captured yet.' }
        [System.Windows.Clipboard]::SetText($txt)
        $TxtUpdCopyLog.Text = 'Copied'
        $script:updCopiedUntil = (Get-Date).AddSeconds(2)
    } catch {}
})

$BtnDashStart.Add_Click({ Start-OrTogglePause })
$BtnDashReset.Add_Click({ Reset-Session })
$BtnDashExport.Add_Click({ Export-ReportFile })

$BtnTermStart.Add_Click({ Start-OrTogglePause })
$BtnTermReset.Add_Click({ Reset-Session })
$BtnTermExport.Add_Click({ Export-ReportFile })

$BtnPiecesStart.Add_Click({ Start-OrTogglePause })
$BtnPiecesReset.Add_Click({ Reset-Session })
$BtnPiecesSkip.Add_Click({ Skip-CurrentTask })

$BtnAutoScroll.Add_Click({
    $script:autoScroll = -not $script:autoScroll
    if ($script:autoScroll) {
        $TxtAutoScroll.Text = 'Auto-scroll: On'
        $BtnAutoScroll.Background  = $Window.Resources['AutoOnBg']
        $BtnAutoScroll.BorderBrush = $Window.Resources['AutoOnBorder']
        $BtnAutoScroll.Foreground  = $Window.Resources['AutoOnFg']
    } else {
        $TxtAutoScroll.Text = 'Auto-scroll: Off'
        $BtnAutoScroll.Background  = $Window.Resources['CardBg']
        $BtnAutoScroll.BorderBrush = $Window.Resources['CardBorder']
        $BtnAutoScroll.Foreground  = $Window.Resources['TextPrimary']
    }
})

$BtnLogFilter.Add_Click({
    $script:completedOnly = -not $script:completedOnly
    $TxtLogFilter.Text = if ($script:completedOnly) { 'Completed Only' } else { 'All Logged' }
    Rebuild-TerminalRows
})

$BtnCopyLog.Add_Click({
    try {
        [System.Windows.Clipboard]::SetText((Build-ReportText))
        $TxtCopyLog.Text = 'Copied'
        $script:copiedUntil = (Get-Date).AddSeconds(2)
        Set-Toast 'Log copied to clipboard'
    } catch {
        Set-Toast 'Clipboard copy failed'
    }
})

$TxtSearch.Add_TextChanged({ Refresh-TaskFilter })
$CmbCategory.Add_SelectionChanged({
    if ($CmbCategory.SelectedIndex -le 0) { $script:selectedCat = 'All' }
    else { $script:selectedCat = [string]$CmbCategory.SelectedItem }
    Refresh-TaskFilter
})

$BtnClearFilters.Add_Click({
    $TxtSearch.Text = ''
    $CmbCategory.SelectedIndex = 0
    $script:selectedCat = 'All'
    Refresh-TaskFilter
})

$TaskList.Add_SelectionChanged({
    $sel = $TaskList.SelectedItem
    if ($null -eq $sel) { return }
    if ($script:selectedTaskId -eq $sel.Id) {
        $script:selectedTaskId = 0
        $TaskList.SelectedItem = $null
    } else {
        $script:selectedTaskId = $sel.Id
    }
    Refresh-Inspector
})

$BtnCloseInsp.Add_Click({
    $script:selectedTaskId = 0
    $TaskList.SelectedItem = $null
    Refresh-Inspector
})

function Set-Zoom([double]$NextZoom) {
    $z = [Math]::Round([Math]::Max(0.7, [Math]::Min(1.8, $NextZoom)), 2)
    $script:zoomLevel = $z
    $RootZoom.ScaleX = $z
    $RootZoom.ScaleY = $z
    Set-Toast ("Zoom: {0:N0}%" -f ($z * 100.0))
}

# Keyboard shortcuts (Ctrl+/Ctrl-/Ctrl+0 Zoom; Space: Pause/Resume/Start, S: Skip, R: Reset)
$Window.Add_PreviewKeyDown({
    param($s, $e)
    $mods = [System.Windows.Input.Keyboard]::Modifiers
    $hasCtrl = (($mods -band [System.Windows.Input.ModifierKeys]::Control) -ne 0)
    $hasAlt  = (($mods -band [System.Windows.Input.ModifierKeys]::Alt) -ne 0)
    if ($hasCtrl -and -not $hasAlt) {
        if ($e.Key -eq 'OemPlus' -or $e.Key -eq 'Add') {
            $e.Handled = $true
            Set-Zoom ($script:zoomLevel + 0.1)
            return
        } elseif ($e.Key -eq 'OemMinus' -or $e.Key -eq 'Subtract') {
            $e.Handled = $true
            Set-Zoom ($script:zoomLevel - 0.1)
            return
        } elseif ($e.Key -eq 'D0' -or $e.Key -eq 'NumPad0') {
            $e.Handled = $true
            Set-Zoom 1.0
            return
        }
    }
    if ($TxtSearch.IsKeyboardFocused) { return }
    if ($mods -ne [System.Windows.Input.ModifierKeys]::None) { return }
    switch ($e.Key) {
        'Space' {
            $e.Handled = $true
            Start-OrTogglePause
        }
        'S' {
            if ($script:isRunning) {
                $e.Handled = $true
                Skip-CurrentTask
            }
        }
        'R' {
            $e.Handled = $true
            Reset-Session
        }
    }
})

$Window.Add_PreviewMouseWheel({
    param($s, $e)
    $mods = [System.Windows.Input.Keyboard]::Modifiers
    if (($mods -band [System.Windows.Input.ModifierKeys]::Control) -ne 0) {
        $e.Handled = $true
        $step = if ($e.Delta -gt 0) { 0.1 } else { -0.1 }
        Set-Zoom ($script:zoomLevel + $step)
    }
})

$DashProgTrack.Add_SizeChanged({ Update-MetricsUI })
$TermProgTrack.Add_SizeChanged({ Update-MetricsUI })

$Window.Add_Loaded({
    Apply-Theme $false
    Refresh-TaskFilter
    Update-MetricsUI
    $script:uiTimer.Start()

    if (-not [string]::IsNullOrWhiteSpace($PreviewDir)) {
        try {
            if (!(Test-Path -LiteralPath $PreviewDir)) { New-Item -ItemType Directory -Path $PreviewDir -Force | Out-Null }
            $Window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)

            function Save-Shot([string]$FileName) {
                $Window.UpdateLayout()
                $Window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
                $w = [int][Math]::Ceiling($Window.Content.ActualWidth)
                $h = [int][Math]::Ceiling($Window.Content.ActualHeight)
                $dpi = 96
                $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, $dpi, $dpi, [System.Windows.Media.PixelFormats]::Pbgra32)
                $rtb.Render($Window.Content)
                $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
                $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
                $fs = [IO.File]::Create((Join-Path $PreviewDir $FileName))
                $enc.Save($fs)
                $fs.Close()
            }

            # 1. Dashboard Light (idle — Pieces Grid + 12 stat boxes)
            Set-ActiveView 'dashboard'
            Apply-Theme $false
            Save-Shot '01_dashboard_pieces_light.png'

            # 2. Live Tasks Light (idle — green progress box + 160 task table)
            Set-ActiveView 'livetasks'
            Apply-Theme $false
            Save-Shot '02_livetasks_light.png'

            # 3. Terminal UI Light shell (idle)
            Set-ActiveView 'terminal'
            Apply-Theme $false
            Save-Shot '03_terminal_light.png'

            # 4. Simulated live state matching user's screenshot (142 done, 1 skip, 7 fail, 1 active, 2 protected)
            foreach ($i in 1..152) {
                if ($i -eq 112 -or $i -eq 113) { continue }
                $tk = $script:taskById[$i]
                $tk.Status = 'done'; $tk.Files = 6; $tk.Bytes = 470000; $tk.ElapsedMs = 340
                Update-TaskDisplayProps $tk
            }
            $script:taskById[9].Status = 'skipped'; Update-TaskDisplayProps $script:taskById[9]
            foreach ($fid in @(11, 19, 20, 60, 68, 128, 137)) {
                $script:taskById[$fid].Status = 'fail'; Update-TaskDisplayProps $script:taskById[$fid]
            }
            $script:taskById[153].Status = 'running'; Update-TaskDisplayProps $script:taskById[153]
            $script:isRunning = $true; $script:isPaused = $false
            $script:completedCount = 142; $script:skippedCount = 1; $script:failedCount = 7
            $script:activeTaskId = 153; $script:activeTaskName = $script:taskById[153].Name
            $script:totalFiles = 976; $script:deletedFiles = 845; $script:totalBytes = 70988595
            $script:ramFreedMB = 2077.0; $script:gpuFreedMB = 0.0; $script:procsStopped = 0; $script:lockedCount = 131
            Apply-Theme $false
            Set-ActiveView 'dashboard'
            Refresh-AllPieces
            Update-MetricsUI
            $PStatTime.Text = '01:35.9'; $PStatTaskTimer.Text = '00:29.9'
            Save-Shot '04_dashboard_running_light.png'

            # 5. Dashboard Dark mid-run
            Apply-Theme $true
            Set-ActiveView 'dashboard'
            Refresh-AllPieces
            Update-MetricsUI
            $PStatTime.Text = '01:35.9'; $PStatTaskTimer.Text = '00:29.9'
            Save-Shot '05_dashboard_running_dark.png'

            # 6. Live Tasks Light mid-run (running task #153 pinned at top in GREEN)
            Apply-Theme $false
            Set-ActiveView 'livetasks'
            Refresh-TaskFilter
            Update-MetricsUI
            $DashStatTime.Text = '01:35.9'; $DashStatTaskTimer.Text = '00:29.9'
            Save-Shot '06_livetasks_running_light.png'

            # 7. Updates Light
            Apply-Theme $false
            Set-ActiveView 'updates'
            Save-Shot '07_updates_light.png'

            # 8. Updates Dark (simulated mid-run: 14 done, 1 active, 1 skip, 1 fail)
            Apply-Theme $true
            Set-ActiveView 'updates'
            foreach ($i in 1..14) { Set-UpdRowState $i 'done' }
            Set-UpdRowState 15 'skip'
            Set-UpdRowState 16 'fail'
            Set-UpdRowState 17 'running'
            $script:updDoneCnt = 16; $script:updBatch = 32
            $UpdLastLine.Text = 'winget upgrade --all'
            Update-UpdatesProgressUI
            Save-Shot '08_updates_dark.png'

            # 9. Uninstaller Light (with real scanned apps + first app drawer open)
            Apply-Theme $false
            Set-ActiveView 'uninstaller'
            if ($script:uninstAllApps.Count -gt 0) {
                $UninstAppList.SelectedItem = $script:uninstAllApps[0]
                Show-UninstAppDrawer $script:uninstAllApps[0]
            }
            Save-Shot '09_uninstaller_light.png'

            # 10. Uninstaller Dark
            Apply-Theme $true
            Set-ActiveView 'uninstaller'
            Save-Shot '10_uninstaller_dark.png'
        } finally {
            $script:uiTimer.Stop()
            $Window.Close()
        }
    }
})

$Window.Add_Closing({
    $script:uiTimer.Stop()
    $script:runner.Stop()
    $script:updRunner.Stop()
    if (Test-Path -LiteralPath $PauseFlag) { Remove-Item -LiteralPath $PauseFlag -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $SkipFlag)  { Remove-Item -LiteralPath $SkipFlag -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $UpdatesSkipFlag) { Remove-Item -LiteralPath $UpdatesSkipFlag -Force -ErrorAction SilentlyContinue }
})

[void]$Window.ShowDialog()
