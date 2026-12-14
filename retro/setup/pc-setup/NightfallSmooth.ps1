<#
Nightfall Smooth Setup
Makes Nightfall + Meteor streaming steady on a Windows PC:
  1. Host settings: virtual monitor in 1000 Hz mode, encoder at high (not realtime) GPU priority,
     and the host's own frame limiter off when RivaTuner is doing the limiting.
  2. RivaTuner frame limit set just above the stream rate (for example 72.006 for a 72 fps stream).
  3. A small background watcher (a scheduled task at sign-in, with administrator rights so it may
     change RivaTuner's limit) that
     - sets the stream's virtual monitor to its highest refresh rate whenever a stream starts
       (Windows otherwise brings it back at 60 Hz);
     - listens to the headset's timing reports, measures the headset's real refresh rate against
       this PC's clock, and keeps RivaTuner's limit 0.005 fps above it, live while you play. It
       follows the stream rate when you switch 72 / 90 / 120 Hz;
     - writes a frame report (frames.txt): frames the headset never got, per minute, and whether
       the network lost any. If it lost none, the hitch came from the game or the PC;
     - keeps a flight recorder (detail.csv), one line every 3 seconds while you stream: frames
       lost, the game's own frame rate (from RivaTuner), graphics card load / memory /
       temperature, processor speed. It shows whether a hitch was the game, the graphics card
       running out of room, heat, or the capture step.
Everything it changes is recorded and "uninstall" puts it back.

  NightfallSmooth.ps1 -Mode install [-Fps 72]
  NightfallSmooth.ps1 -Mode status
  NightfallSmooth.ps1 -Mode uninstall
  NightfallSmooth.ps1 -Mode watch        (started automatically at sign-in)
#>
param(
    [ValidateSet('install', 'uninstall', 'status', 'watch')]
    [string]$Mode = 'status',
    [double]$Fps = 0,
    [string]$DisplayMatch = 'Sunshine|SudoVDA|MONITOR\\SDD',
    [string]$Report = ''
)

$ErrorActionPreference = 'Stop'
$AppName = 'NightfallSmooth'
$Home2 = Join-Path $env:LOCALAPPDATA $AppName
$StatePath = Join-Path $Home2 'state.json'
$LogPath = Join-Path $Home2 'log.txt'
$InstalledScript = Join-Path $Home2 'NightfallSmooth.ps1'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$TaskName = 'NightfallSmooth'
$FramesPath = Join-Path $Home2 'frames.txt'
$HeadsetPort = 47951
$Margin = 0.005
# The stream monitor is never set above this: 1000 Hz is what was tested smooth. Higher modes
# (the virtual display offers 4000 Hz) make Windows composite far more often and cost frames.
$MaxMonitorHz = 1000
# Measured-refresh frame limit: on. Your headset measures 72.020-72.026 Hz in this PC's time, so a
# fixed 72.006 runs the PC slower than the headset and a frame goes missing about once a minute,
# with the frames drifting across the headset's display deadline (judder) on the way. The last
# measurement per rate is kept in measured.json and used while the headset is not reporting.
$UseMeasuredLimit = $true
$MeasuredPath = Join-Path $Home2 'measured.json'
# Flight recorder: one line every 3 s while a headset is streaming, to tell apart the three places a
# frame can go missing: the game (its own frame rate, from RivaTuner), the graphics card (load,
# memory, temperature) and the capture/encoder (the game kept its rate but the headset got fewer).
$DetailPath = Join-Path $Home2 'detail.csv'
$DetailHeader = 'time,hz,refreshes,lost,exe,game_fps_low,game_fps_last,frame_ms_max,gpu_pct,vram_used_mb,vram_total_mb,gpu_temp_c,gpu_clock_mhz,encoder_pct,decoder_pct,cpu_speed_pct,cpu_busy_pct'
$script:RtssMap = $null
$script:RtssView = $null
$script:RtssSeen = @{}
$script:SmiPath = $null
$script:SmiFields = 'utilization.gpu,memory.used,memory.total,temperature.gpu,clocks.current.graphics,utilization.encoder,utilization.decoder'
$script:CpuState = 0
$script:CpuSpeed = $null
$script:CpuBusy = $null

$Native = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class NfNative
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAY_DEVICE
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion;
        public short dmDriverVersion;
        public short dmSize;
        public short dmDriverExtra;
        public int dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public int dmDisplayOrientation;
        public int dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel;
        public int dmPelsWidth;
        public int dmPelsHeight;
        public int dmDisplayFlags;
        public int dmDisplayFrequency;
        public int dmICMMethod;
        public int dmICMIntent;
        public int dmMediaType;
        public int dmDitherType;
        public int dmReserved1;
        public int dmReserved2;
        public int dmPanningWidth;
        public int dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplayDevices(string lpDevice, uint iDevNum, ref DISPLAY_DEVICE lpDisplayDevice, uint dwFlags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int ChangeDisplaySettingsEx(string lpszDeviceName, ref DEVMODE lpDevMode, IntPtr hwnd, uint dwflags, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr LoadLibrary(string path);
    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
    static extern IntPtr GetProcAddress(IntPtr module, string name);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    public static extern bool WritePrivateProfileString(string section, string key, string value, string file);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    public static extern uint GetPrivateProfileInt(string section, string key, int fallback, string file);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate void VoidCall();

    // Each attached display as: name | adapter | monitor | monitor id
    public static List<string> Displays()
    {
        List<string> found = new List<string>();
        for (uint index = 0; index < 64; index++)
        {
            DISPLAY_DEVICE adapter = new DISPLAY_DEVICE();
            adapter.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
            if (!EnumDisplayDevices(null, index, ref adapter, 0)) break;
            if ((adapter.StateFlags & 1) == 0) continue;   // not part of the desktop
            DISPLAY_DEVICE monitor = new DISPLAY_DEVICE();
            monitor.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
            string monitorName = "", monitorId = "";
            if (EnumDisplayDevices(adapter.DeviceName, 0, ref monitor, 0))
            {
                monitorName = monitor.DeviceString;
                monitorId = monitor.DeviceID;
            }
            found.Add(adapter.DeviceName + "|" + adapter.DeviceString + "|" + monitorName + "|" + monitorId);
        }
        return found;
    }

    public static int CurrentRefresh(string device)
    {
        DEVMODE mode = new DEVMODE();
        mode.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(device, -1, ref mode)) return 0;
        return mode.dmDisplayFrequency;
    }

    // Highest refresh rate the display offers at its current size and colour depth.
    public static int HighestRefresh(string device) { return HighestRefresh(device, int.MaxValue); }

    public static int HighestRefresh(string device, int cap)
    {
        DEVMODE current = new DEVMODE();
        current.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(device, -1, ref current)) return 0;
        int best = current.dmDisplayFrequency <= cap ? current.dmDisplayFrequency : 0;
        for (int index = 0; index < 4096; index++)
        {
            DEVMODE mode = new DEVMODE();
            mode.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            if (!EnumDisplaySettings(device, index, ref mode)) break;
            if (mode.dmPelsWidth == current.dmPelsWidth && mode.dmPelsHeight == current.dmPelsHeight &&
                mode.dmBitsPerPel == current.dmBitsPerPel && mode.dmDisplayFrequency > best && mode.dmDisplayFrequency <= cap)
                best = mode.dmDisplayFrequency;
        }
        return best;
    }

    // Returns 0 on success (DISP_CHANGE_SUCCESSFUL), otherwise Windows' result code.
    public static int SetRefresh(string device, int refresh)
    {
        DEVMODE mode = new DEVMODE();
        mode.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(device, -1, ref mode)) return -100;
        mode.dmDisplayFrequency = refresh;
        mode.dmFields = 0x00040000 | 0x00080000 | 0x00100000 | 0x00400000;   // depth, width, height, frequency
        return ChangeDisplaySettingsEx(device, ref mode, IntPtr.Zero, 1, IntPtr.Zero);   // 1 = remember it
    }

    // Asks a running RivaTuner to re-read its profiles.
    public static bool RtssReload(string hooksDll)
    {
        IntPtr module = LoadLibrary(hooksDll);
        if (module == IntPtr.Zero) return false;
        IntPtr entry = GetProcAddress(module, "UpdateProfiles");
        if (entry == IntPtr.Zero) return false;
        VoidCall call = (VoidCall)Marshal.GetDelegateForFunctionPointer(entry, typeof(VoidCall));
        call();
        return true;
    }
}
'@

function Say([string]$Text) {
    [Console]::WriteLine($Text)
    if ($Report) { Add-Content -Path $Report -Value $Text -Encoding UTF8 }
}

function Use-Native {
    if (-not ('NfNative' -as [type])) { Add-Type -TypeDefinition $Native -Language CSharp }
}

function Write-Log([string]$Text) {
    if (-not (Test-Path $Home2)) { New-Item -ItemType Directory -Path $Home2 -Force | Out-Null }
    if ((Test-Path $LogPath) -and ((Get-Item $LogPath).Length -gt 200kb)) {
        Move-Item -Path $LogPath -Destination ($LogPath + '.old') -Force
    }
    Add-Content -Path $LogPath -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $Text) -Encoding UTF8
}

function Read-State {
    if (Test-Path $StatePath) {
        try { return (Get-Content $StatePath -Raw | ConvertFrom-Json) } catch { }
    }
    return $null
}

function Find-HostConfig {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Nightfall Meteor\runtime\host\config\sunshine.conf'),
        (Join-Path $env:ProgramFiles 'Nightfall Meteor\runtime\host\config\sunshine.conf')
    )
    foreach ($path in $candidates) { if (Test-Path $path) { return $path } }
    $roots = @((Join-Path $env:LOCALAPPDATA 'Programs'), $env:ProgramFiles)
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        foreach ($folder in @(Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'Meteor' })) {
            $path = Join-Path $folder.FullName 'runtime\host\config\sunshine.conf'
            if (Test-Path $path) { return $path }
        }
    }
    return $null
}

function Find-Rtss {
    foreach ($key in @('HKLM:\SOFTWARE\WOW6432Node\Unwinder\RTSS', 'HKLM:\SOFTWARE\Unwinder\RTSS')) {
        try {
            $value = (Get-ItemProperty -Path $key -ErrorAction Stop).InstallDir
            if ($value) {
                if ($value -match '\.exe$') { $value = Split-Path $value -Parent }
                if (Test-Path (Join-Path $value 'RTSS.exe')) { return $value }
            }
        } catch { }
    }
    $fallback = Join-Path ${env:ProgramFiles(x86)} 'RivaTuner Statistics Server'
    if (Test-Path (Join-Path $fallback 'RTSS.exe')) { return $fallback }
    return $null
}

# Reads "key = value" from the host's config; $null when the key is not there.
function Get-ConfValue([string]$Path, [string]$Key) {
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        if ($line -match ('^\s*' + [regex]::Escape($Key) + '\s*=\s*(.*)$')) { return $Matches[1].Trim() }
    }
    return $null
}

# Sets "key = value" in the host's config, or removes the key when $Value is $null.
function Set-ConfValue([string]$Path, [string]$Key, $Value) {
    $text = [IO.File]::ReadAllText($Path)
    $newline = "`n"
    if ($text.Contains("`r`n")) { $newline = "`r`n" }
    $kept = New-Object System.Collections.Generic.List[string]
    $done = $false
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match ('^\s*' + [regex]::Escape($Key) + '\s*=')) {
            if (($null -ne $Value) -and (-not $done)) { $kept.Add($Key + ' = ' + $Value); $done = $true }
            continue
        }
        $kept.Add($line)
    }
    while (($kept.Count -gt 0) -and ($kept[$kept.Count - 1] -eq '')) { $kept.RemoveAt($kept.Count - 1) }
    if (($null -ne $Value) -and (-not $done)) { $kept.Add($Key + ' = ' + $Value) }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, (($kept -join $newline) + $newline), $utf8)
}

# The stream rate the host last used, read from its log; 0 when unknown.
function Get-StreamFps([string]$ConfigPath) {
    $log = Join-Path (Split-Path $ConfigPath -Parent) 'meteor-host.log'
    if (-not (Test-Path $log)) { return 0 }
    try {
        $stream = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
        try {
            $take = [Math]::Min($stream.Length, 4mb)
            $stream.Seek(-$take, 'End') | Out-Null
            $buffer = New-Object byte[] $take
            $read = $stream.Read($buffer, 0, $take)
            $tail = [Text.Encoding]::UTF8.GetString($buffer, 0, $read)
        } finally { $stream.Close() }
        $found = [regex]::Matches($tail, 'effective_limit_millihz=(\d+)')
        if ($found.Count -gt 0) { return ([double]$found[$found.Count - 1].Groups[1].Value) / 1000.0 }
    } catch { }
    return 0
}

function Read-Tail([string]$Path, [int]$Bytes) {
    if (-not (Test-Path $Path)) { return '' }
    try {
        $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try {
            $take = [Math]::Min($stream.Length, $Bytes)
            $stream.Seek(-$take, 'End') | Out-Null
            $buffer = New-Object byte[] $take
            $read = $stream.Read($buffer, 0, $take)
            return [Text.Encoding]::UTF8.GetString($buffer, 0, $read)
        } finally { $stream.Close() }
    } catch { return '' }
}

function Get-MeteorLog { return (Join-Path $env:LOCALAPPDATA 'Nightfall Meteor\meteor.log') }

# Last headset address Nightfall Meteor saw (its log names each streaming headset).
function Get-HeadsetAddress {
    $tail = Read-Tail (Get-MeteorLog) 2mb
    foreach ($pattern in @('video tap \[(?:::ffff:)?([0-9.]+)\]', 'Discovery probe from \[(?:::ffff:)?([0-9.]+)\]')) {
        $found = [regex]::Matches($tail, $pattern)
        if ($found.Count -gt 0) { return $found[$found.Count - 1].Groups[1].Value }
    }
    return $null
}

# Meteor's running totals of video frames, incomplete frames and dropped packets.
function Get-StreamLoss {
    $found = [regex]::Matches((Read-Tail (Get-MeteorLog) 256kb), 'totals (\d+) / (\d+) / (\d+)')
    if ($found.Count -eq 0) { return $null }
    $last = $found[$found.Count - 1]
    return @([long]$last.Groups[1].Value, [long]$last.Groups[2].Value, [long]$last.Groups[3].Value)
}

function Register-WatcherTask {
    $command = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $InstalledScript + '" -Mode watch'
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $out = & schtasks.exe /Create /TN $TaskName /SC ONLOGON /RL HIGHEST /RU $user /IT /TR $command /F 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('Could not create the sign-in task: ' + ($out -join ' ')) }
}

function Remove-WatcherTask { & schtasks.exe /Delete /TN $TaskName /F 2>&1 | Out-Null }

function Close-Rtss {
    try { if ($null -ne $script:RtssView) { $script:RtssView.Dispose() } } catch { }
    try { if ($null -ne $script:RtssMap) { $script:RtssMap.Dispose() } } catch { }
    $script:RtssView = $null
    $script:RtssMap = $null
}

# The game's own frame rate, as RivaTuner counts the frames the game presents (RivaTuner's shared
# memory, layout from its SDK's RTSSSharedMemory.h). Returns @(exe, frames per second over the last
# second, last frame's time in ms) for the live application (Call of Duty if it is one of them,
# otherwise the fastest), or $null.
function Read-RtssGame {
    try {
        if ($null -eq $script:RtssView) {
            $script:RtssMap = [System.IO.MemoryMappedFiles.MemoryMappedFile]::OpenExisting('RTSSSharedMemoryV2', [System.IO.MemoryMappedFiles.MemoryMappedFileRights]::Read)
            $script:RtssView = $script:RtssMap.CreateViewAccessor(0, 0, [System.IO.MemoryMappedFiles.MemoryMappedFileAccess]::Read)
        }
        $view = $script:RtssView
        if ($view.ReadUInt32(0) -ne 0x52545353) { Close-Rtss; return $null }
        $entrySize = [long]$view.ReadUInt32(8)
        $offset = [long]$view.ReadUInt32(12)
        $count = [int]$view.ReadUInt32(16)
        if (($entrySize -lt 284) -or ($count -gt 1024)) { return $null }
        $nowSeconds = [Diagnostics.Stopwatch]::GetTimestamp() / [double][Diagnostics.Stopwatch]::Frequency
        $best = $null
        for ($i = 0; $i -lt $count; $i++) {
            $base = $offset + $i * $entrySize
            $processId = [long]$view.ReadUInt32($base)
            if ($processId -eq 0) { continue }
            $t0 = [long]$view.ReadUInt32($base + 268)
            $t1 = [long]$view.ReadUInt32($base + 272)
            $frames = [long]$view.ReadUInt32($base + 276)
            $seen = $script:RtssSeen[$processId]
            if (($null -eq $seen) -or ($seen[0] -ne $t1)) {
                $name = ''
                if ($null -ne $seen) { $name = $seen[2] }
                $seen = @($t1, $nowSeconds, $name)
                $script:RtssSeen[$processId] = $seen
            }
            # live: its one-second counter moved within the last 2.5 s
            if ((($nowSeconds - $seen[1]) -gt 2.5) -or ($t1 -le $t0) -or ($frames -le 0)) { continue }
            if ($seen[2] -eq '') {
                $chars = New-Object System.Text.StringBuilder
                for ($k = 0; $k -lt 260; $k++) {
                    $one = $view.ReadByte($base + 4 + $k)
                    if ($one -eq 0) { break }
                    [void]$chars.Append([char]$one)
                }
                $leaf = $chars.ToString()
                $slash = $leaf.LastIndexOf([char]92)
                if ($slash -ge 0) { $leaf = $leaf.Substring($slash + 1) }
                $seen[2] = ($leaf -replace ',', ' ')
                if ($seen[2] -eq '') { $seen[2] = 'unknown' }
            }
            $fps = 1000.0 * $frames / ($t1 - $t0)
            $score = $fps
            if ($seen[2] -match '(?i)^cod(?!e\b)[^\\]*\.exe$') { $score = $fps + 100000 }
            if (($null -eq $best) -or ($score -gt $best[0])) {
                $best = @($score, $seen[2], $fps, ($view.ReadUInt32($base + 280) / 1000.0))
            }
        }
        if ($null -eq $best) { return $null }
        return @($best[1], $best[2], $best[3])
    } catch {
        Close-Rtss
        return $null
    }
}

# Graphics card load, memory, temperature and clock from the NVIDIA driver's own tool, as seven
# comma-separated values (empty where the driver does not report one).
function Read-Gpu {
    $empty = ',,,,,,'
    try {
        $ErrorActionPreference = 'Continue'
        if ($null -eq $script:SmiPath) {
            $script:SmiPath = ''
            $candidate = Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'
            if (Test-Path $candidate) { $script:SmiPath = $candidate }
        }
        if ($script:SmiPath -eq '') { return $empty }
        $out = @(& $script:SmiPath ('--query-gpu=' + $script:SmiFields) '--format=csv,noheader,nounits' 2>$null)
        $good = ($LASTEXITCODE -eq 0) -and ($out.Count -gt 0) -and ([string]$out[0] -notmatch '(?i)valid|error|usage')
        if (-not $good) {
            if ($script:SmiFields -match 'encoder') {
                # an older driver: ask only for the basics from now on
                $script:SmiFields = 'utilization.gpu,memory.used,memory.total,temperature.gpu'
                return $empty
            }
            $script:SmiPath = ''
            return $empty
        }
        $values = @(([string]$out[0] -replace '[\[\]\s]', '') -split ',')
        while ($values.Count -lt 7) { $values += '' }
        return (($values | Select-Object -First 7) -join ',')
    } catch {
        return $empty
    }
}

# Processor speed (percent of its nominal clock: it falls when the laptop throttles for heat or
# power) and how busy it is, as two comma-separated values.
function Read-Cpu {
    if ($script:CpuState -lt 0) { return ',' }
    try {
        if ($script:CpuState -eq 0) {
            $script:CpuSpeed = New-Object System.Diagnostics.PerformanceCounter('Processor Information', '% Processor Performance', '_Total')
            $script:CpuBusy = New-Object System.Diagnostics.PerformanceCounter('Processor Information', '% Processor Utility', '_Total')
            [void]$script:CpuSpeed.NextValue()
            [void]$script:CpuBusy.NextValue()
            $script:CpuState = 1
            return ','
        }
        return ('{0:F0},{1:F0}' -f $script:CpuSpeed.NextValue(), $script:CpuBusy.NextValue())
    } catch {
        $script:CpuState = -1
        return ','
    }
}

function Get-RtssLimit([string]$RtssDir) {
    Use-Native
    $profilePath = Join-Path $RtssDir 'Profiles\Global'
    $limit = [NfNative]::GetPrivateProfileInt('Framerate', 'Limit', 0, $profilePath)
    $denominator = [NfNative]::GetPrivateProfileInt('Framerate', 'LimitDenominator', 1, $profilePath)
    if ($denominator -lt 1) { $denominator = 1 }
    return @([int]$limit, [int]$denominator)
}

function Set-RtssLimit([string]$RtssDir, [int]$Limit, [int]$Denominator) {
    Use-Native
    $profilePath = Join-Path $RtssDir 'Profiles\Global'
    if (-not [NfNative]::WritePrivateProfileString('Framerate', 'LimitDenominator', [string]$Denominator, $profilePath)) {
        throw "Could not write RivaTuner's profile ($profilePath). Run this as administrator."
    }
    [NfNative]::WritePrivateProfileString('Framerate', 'Limit', [string]$Limit, $profilePath) | Out-Null
    [NfNative]::WritePrivateProfileString($null, $null, $null, $profilePath) | Out-Null
    $now = Get-RtssLimit $RtssDir
    if (($now[0] -ne $Limit) -or ($now[1] -ne $Denominator)) { throw "RivaTuner's profile did not keep the new limit." }
    if (Get-Process -Name 'RTSS' -ErrorAction SilentlyContinue) {
        $hooks = Join-Path $RtssDir 'RTSSHooks64.dll'
        if (Test-Path $hooks) { [NfNative]::RtssReload($hooks) | Out-Null }
    }
}

function Get-StreamDisplays {
    Use-Native
    $found = @()
    foreach ($entry in [NfNative]::Displays()) {
        $parts = $entry -split '\|'
        if (($parts[1] + ' ' + $parts[2] + ' ' + $parts[3]) -match $DisplayMatch) {
            $found += [pscustomobject]@{ Name = $parts[0]; Adapter = $parts[1]; Monitor = $parts[2]; Id = $parts[3] }
        }
    }
    return $found
}

function Test-HostRunning {
    return [bool](Get-Process -Name 'nightfall-meteor', 'sunshine' -ErrorAction SilentlyContinue)
}

function Stop-Watcher {
    $me = $PID
    foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue)) {
        if (($process.ProcessId -ne $me) -and ($process.CommandLine -match 'NightfallSmooth\.ps1') -and ($process.CommandLine -match '-Mode\s+watch')) {
            Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
        }
    }
}

function Start-Watcher {
    & schtasks.exe /Run /TN $TaskName 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { return }
    $arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $InstalledScript + '" -Mode watch'
    Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WindowStyle Hidden | Out-Null
}

function Invoke-Install {
    Say 'NIGHTFALL SMOOTH SETUP'
    Say ''
    $config = Find-HostConfig
    if (-not $config) {
        Say 'Nightfall Meteor was not found on this PC. Install it and start it once, then run this again.'
        return
    }
    Say ('Host settings file: ' + $config)
    $rtss = Find-Rtss
    if ($rtss) { Say ('RivaTuner found:     ' + $rtss) }
    else { Say 'RivaTuner not found: the host will keep limiting the frame rate itself.' }

    if (-not (Test-Path $Home2)) { New-Item -ItemType Directory -Path $Home2 -Force | Out-Null }
    $state = Read-State
    if (-not $state) {
        # First install: remember how everything was, so uninstall can put it back.
        $backup = $config + '.before-nightfall-smooth'
        Copy-Item -Path $config -Destination $backup -Force
        $state = [pscustomobject]@{
            configPath   = $config
            configBackup = $backup
            host         = [pscustomobject]@{
                frame_limiter_auto_virtual_framegen = (Get-ConfValue $config 'frame_limiter_auto_virtual_framegen')
                nvenc_realtime_hags                 = (Get-ConfValue $config 'nvenc_realtime_hags')
                frame_limiter_provider              = (Get-ConfValue $config 'frame_limiter_provider')
            }
            rtssDir      = $rtss
            rtssLimit    = $null
            installed    = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        }
        if ($rtss) { $state.rtssLimit = (Get-RtssLimit $rtss) }
        $state | ConvertTo-Json -Depth 5 | Set-Content -Path $StatePath -Encoding UTF8
    }

    Set-ConfValue $config 'frame_limiter_auto_virtual_framegen' 'vrr'
    Set-ConfValue $config 'nvenc_realtime_hags' 'disabled'
    Say 'Host: virtual monitor set to 1000 Hz mode; encoder set to high GPU priority.'

    if ($rtss) {
        $rate = $Fps
        if ($rate -le 0) { $rate = Get-StreamFps $config }
        if ($rate -le 0) { $rate = 72 }
        $limit = [int][Math]::Round(($rate + 0.006) * 1000)
        Set-RtssLimit $rtss $limit 1000
        Set-ConfValue $config 'frame_limiter_provider' 'none'
        Say ('RivaTuner: frame limit set to {0:N3} fps for a {1:N0} fps stream.' -f ($limit / 1000.0), $rate)
        Say 'Host: its own frame limiter is off, so RivaTuner is the only one.'
        if (-not (Get-Process -Name 'RTSS' -ErrorAction SilentlyContinue)) {
            Say 'NOTE: RivaTuner is not running. Start it before you play, or the game is not limited.'
        }
    }

    if ((Resolve-Path $PSCommandPath).Path -ne $InstalledScript) { Copy-Item -Path $PSCommandPath -Destination $InstalledScript -Force }
    Remove-ItemProperty -Path $RunKey -Name $AppName -ErrorAction SilentlyContinue   # older versions started from here
    Register-WatcherTask
    Stop-Watcher
    Start-Watcher
    Say 'Watcher: installed (starts at sign-in). It keeps the stream monitor at its highest refresh rate,'
    Say '         measures the headset and keeps the frame limit just above its real refresh rate,'
    Say ('         and writes a frame report to ' + $FramesPath)
    Say ''
    Say 'NEXT: quit Nightfall Meteor and open it again so it reads the new settings.'
    Say 'While playing, keep other windows closed or minimised on the PC.'
    Write-Log 'installed'
}

function Invoke-Uninstall {
    Say 'NIGHTFALL SMOOTH SETUP - UNINSTALL'
    Say ''
    Stop-Watcher
    Remove-ItemProperty -Path $RunKey -Name $AppName -ErrorAction SilentlyContinue
    Remove-WatcherTask
    $state = Read-State
    if ($state) {
        if ($state.configPath -and (Test-Path $state.configPath)) {
            foreach ($key in 'frame_limiter_auto_virtual_framegen', 'nvenc_realtime_hags', 'frame_limiter_provider') {
                Set-ConfValue $state.configPath $key $state.host.$key
            }
            Say 'Host settings put back.'
        }
        if ($state.rtssDir -and $state.rtssLimit -and (Test-Path $state.rtssDir)) {
            Set-RtssLimit $state.rtssDir ([int]$state.rtssLimit[0]) ([int]$state.rtssLimit[1])
            Say "RivaTuner's frame limit put back."
        }
        Remove-Item -Path $StatePath -Force -ErrorAction SilentlyContinue
    } else {
        Say 'No record of an install was found; only the watcher was removed.'
    }
    Say 'Watcher removed. Quit Nightfall Meteor and open it again to finish.'
    Write-Log 'uninstalled'
}

function Invoke-Status {
    Say 'NIGHTFALL SMOOTH SETUP - STATUS'
    Say ''
    $config = Find-HostConfig
    if ($config) {
        Say ('Host settings file: ' + $config)
        foreach ($key in 'frame_limiter_auto_virtual_framegen', 'nvenc_realtime_hags', 'frame_limiter_provider') {
            $value = Get-ConfValue $config $key
            if ($null -eq $value) { $value = '(not set)' }
            Say ('  ' + $key + ' = ' + $value)
        }
        $rate = Get-StreamFps $config
        if ($rate -gt 0) { Say ('Last stream rate: {0:N0} fps' -f $rate) }
    } else { Say 'Nightfall Meteor: not found.' }
    $rtss = Find-Rtss
    if ($rtss) {
        $limit = Get-RtssLimit $rtss
        Say ('RivaTuner frame limit: {0:N3} fps; running: {1}' -f ($limit[0] / [double]$limit[1]), [bool](Get-Process -Name 'RTSS' -ErrorAction SilentlyContinue))
    } else { Say 'RivaTuner: not found.' }
    & schtasks.exe /Query /TN $TaskName 2>&1 | Out-Null
    Say ('Watcher starts at sign-in: ' + ($LASTEXITCODE -eq 0))
    $watching = $false
    foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue)) {
        if (($process.CommandLine -match 'NightfallSmooth\.ps1') -and ($process.CommandLine -match '-Mode\s+watch')) { $watching = $true }
    }
    Say ('Watcher running now: ' + $watching)
    Say ('Host running now: ' + (Test-HostRunning))
    Use-Native
    foreach ($entry in [NfNative]::Displays()) {
        $parts = $entry -split '\|'
        $mark = ''
        if (($parts[1] + ' ' + $parts[2] + ' ' + $parts[3]) -match $DisplayMatch) { $mark = '   <-- stream monitor' }
        Say ('Display {0}: {1} Hz now, {2} Hz highest | {3} | {4}{5}' -f $parts[0], [NfNative]::CurrentRefresh($parts[0]), [NfNative]::HighestRefresh($parts[0], $MaxMonitorHz), $parts[1], $parts[2], $mark)
    }
    if (Test-Path $FramesPath) {
        Say ''
        Say 'Frame report (last lines):'
        Get-Content $FramesPath -Tail 8 | ForEach-Object { Say ('  ' + $_) }
    }
    if (Test-Path $LogPath) {
        Say ''
        Say 'Last log lines:'
        Get-Content $LogPath -Tail 8 | ForEach-Object { Say ('  ' + $_) }
    }
}

# Measures the headset's refresh rate in this PC's time from its timing reports (NFPH1, sent by
# Nightfall's two-phase latch build 3 and later while display pacing is on). Each report carries
# the headset's clock and how many refreshes it has made. Two fits:
#   - headset clock against this PC's clock, from the earliest-arriving reports (network delay
#     only ever adds, so the lower edge follows the true clock relationship);
#   - refreshes against the headset's own clock, from the 30-second stretches with the most
#     refreshes (a missed app frame only ever removes one).
# refresh in PC time = refreshes per headset second / (PC seconds per headset second).
class HeadsetClock {
    [System.Collections.Generic.List[double[]]]$Points = (New-Object 'System.Collections.Generic.List[double[]]')
    [double]$Nominal = 0
    [long]$LastTicks = -1

    [void] Add([double]$pc, [double]$hs, [long]$ticks, [double]$periodNs) {
        $nom = [Math]::Round(1e9 / $periodNs)
        if (($nom -ne $this.Nominal) -or ($ticks -lt $this.LastTicks)) { $this.Points.Clear(); $this.Nominal = $nom }
        $this.LastTicks = $ticks
        $this.Points.Add(@($pc, $hs, [double]$ticks))
        while (($this.Points.Count -gt 0) -and (($pc - $this.Points[0][0]) -gt 600)) { $this.Points.RemoveAt(0) }
    }

    [double] Span() { if ($this.Points.Count -lt 2) { return 0 }; return $this.Points[$this.Points.Count - 1][0] - $this.Points[0][0] }

    # 0 until there is enough to measure (at least 2 minutes).
    [double] RefreshInPcTime() {
        if ($this.Span() -lt 120) { return 0 }
        # lower edge of (pc - hs) in 10-second bins, then a straight line through the bin minima
        $bins = @{}
        foreach ($p in $this.Points) {
            $key = [Math]::Floor($p[1] / 10.0)
            $off = $p[0] - $p[1]
            if ((-not $bins.ContainsKey($key)) -or ($off -lt $bins[$key][1])) { $bins[$key] = @($p[1], $off) }
        }
        if ($bins.Count -lt 8) { return 0 }
        $n = 0; $sx = 0.0; $sy = 0.0; $sxx = 0.0; $sxy = 0.0
        foreach ($v in $bins.Values) { $x = $v[0]; $y = $v[1]; $n++; $sx += $x; $sy += $y; $sxx += $x * $x; $sxy += $x * $y }
        $den = $n * $sxx - $sx * $sx
        if ([Math]::Abs($den) -lt 1e-9) { return 0 }
        $slopeOff = ($n * $sxy - $sx * $sy) / $den          # d(pc - hs)/d(hs)
        $pcPerHs = 1.0 + $slopeOff
        # refreshes per headset second, best 30-second stretches
        $rates = New-Object 'System.Collections.Generic.List[double]'
        $start = 0
        for ($i = 1; $i -lt $this.Points.Count; $i++) {
            $dt = $this.Points[$i][1] - $this.Points[$start][1]
            if ($dt -ge 30) {
                $rates.Add(($this.Points[$i][2] - $this.Points[$start][2]) / $dt)
                $start = $i
            }
        }
        if ($rates.Count -lt 3) { return 0 }
        $sorted = $rates | Sort-Object -Descending
        $take = [Math]::Max(1, [int][Math]::Floor($sorted.Count * 0.3))
        $rateHs = ($sorted | Select-Object -First $take | Measure-Object -Average).Average
        $result = $rateHs / $pcPerHs
        if ([Math]::Abs($result - $this.Nominal) -gt 0.05) { return 0 }     # implausible: ignore
        return $result
    }
}

function Invoke-Watch {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'Local\NightfallSmoothWatch', [ref]$created)
    if (-not $created) { return }
    Use-Native
    Write-Log 'watcher started'
    $retryAfter = @{}
    $rtss = Find-Rtss
    $config = Find-HostConfig
    $udp = New-Object System.Net.Sockets.UdpClient 0
    $udp.Client.Blocking = $false
    # Windows reports an unreachable headset as an error on the next receive; ignore those.
    try { [void]$udp.Client.IOControl(-1744830452, [byte[]](0, 0, 0, 0), $null) } catch { }
    $hello = [Text.Encoding]::ASCII.GetBytes('NFSUB1')
    $clock = [HeadsetClock]::new()
    $freq = [double][Diagnostics.Stopwatch]::Frequency
    $address = $null
    $lastAddressCheck = [datetime]::MinValue
    $lastHello = [datetime]::MinValue
    $lastReport = [datetime]::MinValue
    $lastDecision = Get-Date
    $lastFrames = Get-Date
    $lastHostRate = 0
    $pending = 0.0
    $lastMeasuredLogged = 0.0
    $prevCounters = $null
    $lastGpu = [datetime]::MinValue
    $minuteGameLow = -1.0
    $minuteExe = ''
    $first = $null; $latest = $null
    $lossFirst = $null
    $endpoint = New-Object System.Net.IPEndPoint ([Net.IPAddress]::Any), 0
    $buffer = New-Object byte[] 512
    while ($true) {
        try {
            if (-not (Test-HostRunning)) { Start-Sleep -Seconds 10; continue }
            $now = Get-Date
            # 1. the stream monitor's refresh rate: once each time a stream monitor appears, at
            # most $MaxMonitorHz. If Windows does not keep the mode it is left alone until the
            # monitor comes back: changing display modes during play is itself a big hitch.
            $displays = @(Get-StreamDisplays)
            $present = @{}
            foreach ($display in $displays) {
                $name = $display.Name
                $present[$name] = $true
                if ($retryAfter.ContainsKey($name)) { continue }
                $retryAfter[$name] = $true
                $cur = [NfNative]::CurrentRefresh($name)
                $best = [NfNative]::HighestRefresh($name, $MaxMonitorHz)
                if (($best -gt 0) -and ($cur -gt 0) -and ($cur -ne $best)) {
                    $result = [NfNative]::SetRefresh($name, $best)
                    if ($result -eq 0) { Write-Log ("stream monitor $name set from $cur Hz to $best Hz (once)") }
                    else { Write-Log ("stream monitor ${name}: could not set $best Hz (Windows code $result); leaving it at $cur Hz") }
                }
            }
            foreach ($gone in @($retryAfter.Keys | Where-Object { -not $present.ContainsKey($_) })) { $retryAfter.Remove($gone) }
            # 2. the headset's reports
            if (($now - $lastAddressCheck).TotalSeconds -ge 10) { $address = Get-HeadsetAddress; $lastAddressCheck = $now }
            if ($address -and (($now - $lastHello).TotalSeconds -ge 1)) {
                try { [void]$udp.Send($hello, $hello.Length, $address, $HeadsetPort) } catch { }
                $lastHello = $now
            }
            $deadline = (Get-Date).AddSeconds(3)
            $winLow = -1.0; $winLast = -1.0; $winFrame = 0.0; $winExe = ''
            $nextGame = Get-Date
            while ((Get-Date) -lt $deadline) {
                $got = $false
                if ((Get-Date) -ge $nextGame) {
                    $nextGame = (Get-Date).AddMilliseconds(500)
                    $game = Read-RtssGame
                    if ($null -ne $game) {
                        $winExe = $game[0]; $winLast = $game[1]
                        if (($winLow -lt 0) -or ($game[1] -lt $winLow)) { $winLow = $game[1] }
                        if ($game[2] -gt $winFrame) { $winFrame = $game[2] }
                    }
                }
                while ($udp.Available -gt 0) {
                    try { $data = $udp.Receive([ref]$endpoint) } catch { break }
                    $pc = [Diagnostics.Stopwatch]::GetTimestamp() / $freq
                    $text = [Text.Encoding]::ASCII.GetString($data)
                    if (-not $text.StartsWith('NFPH1 ')) { continue }
                    $parts = $text.Trim() -split '\s+'
                    if ($parts.Count -lt 9) { continue }
                    $hsNs = [double]$parts[2]; $period = [double]$parts[3]
                    $arrivals = [long]$parts[6]; $held = [long]$parts[7]; $ticks = [long]$parts[8]
                    $clock.Add($pc, $hsNs / 1e9, $ticks, $period)
                    $counters = @($arrivals, $held, $ticks)
                    if (($null -ne $latest) -and ($arrivals -lt $latest[0])) { $first = $null }
                    $latest = $counters
                    if ($null -eq $first) { $first = $counters; $lossFirst = Get-StreamLoss }
                    $lastReport = Get-Date
                    $got = $true
                }
                if (-not $got) { Start-Sleep -Milliseconds 100 }
            }
            $now = Get-Date
            $reporting = ($now - $lastReport).TotalSeconds -lt 5
            # 2b. the flight recorder: one line every 3 s while the headset reports
            try {
                if ($reporting -and ($null -ne $latest)) {
                    $refreshesNow = ''; $lostNow = ''
                    if (($null -ne $prevCounters) -and ($latest[0] -ge $prevCounters[0])) {
                        $refreshesNow = $latest[2] - $prevCounters[2]
                        $lostNow = $refreshesNow - ($latest[0] - $prevCounters[0])
                    }
                    $prevCounters = $latest
                    $gameText = ',,,'
                    if ($winLow -ge 0) {
                        if (($minuteGameLow -lt 0) -or ($winLow -lt $minuteGameLow)) { $minuteGameLow = $winLow }
                        $minuteExe = $winExe
                        $gameText = ('{0},{1:F1},{2:F1},{3:F1}' -f $winExe, $winLow, $winLast, $winFrame)
                    }
                    $gpuNow = ',,,,,,'
                    if (($now - $lastGpu).TotalSeconds -ge 15) { $gpuNow = Read-Gpu; $lastGpu = $now }
                    $cpuNow = Read-Cpu
                    if ((Test-Path $DetailPath) -and ((Get-Item $DetailPath).Length -gt 4mb)) { Move-Item $DetailPath ($DetailPath + '.old') -Force }
                    if (-not (Test-Path $DetailPath)) { Set-Content -Path $DetailPath -Value $DetailHeader -Encoding UTF8 }
                    $detail = ('{0},{1:F0},{2},{3},{4},{5},{6}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $clock.Nominal, $refreshesNow, $lostNow, $gameText, $gpuNow, $cpuNow)
                    Add-Content -Path $DetailPath -Value $detail -Encoding UTF8
                } else { $prevCounters = $null }
            } catch { }
            # 3. the frame limit
            if ($rtss -and (($now - $lastDecision).TotalSeconds -ge 30)) {
                $lastDecision = $now
                $target = 0.0
                $why = ''
                $nominal = 0
                $measured = 0.0
                if ($reporting -and ($clock.Nominal -gt 0)) {
                    $nominal = [int]$clock.Nominal
                    $measured = $clock.RefreshInPcTime()
                } elseif ($config) {
                    $nominal = [int][Math]::Round((Get-StreamFps $config))
                }
                $saved = @{}
                if (Test-Path $MeasuredPath) {
                    try { (Get-Content $MeasuredPath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $saved[$_.Name] = [double]$_.Value } } catch { }
                }
                if ($measured -gt 0) {
                    if ([Math]::Abs($measured - $lastMeasuredLogged) -ge 0.002) {
                        Write-Log ('headset measured at {0:N4} Hz' -f $measured); $lastMeasuredLogged = $measured
                        $saved[[string]$nominal] = [Math]::Round($measured, 4)
                        try { $saved | ConvertTo-Json | Set-Content -Path $MeasuredPath -Encoding UTF8 } catch { }
                    }
                }
                if ($nominal -gt 0) {
                    if (($measured -gt 0) -and $UseMeasuredLimit) {
                        $target = $measured + $Margin; $why = ('headset measured at {0:N4} Hz' -f $measured)
                    } elseif ($UseMeasuredLimit -and $saved.ContainsKey([string]$nominal) -and ([Math]::Abs($saved[[string]$nominal] - $nominal) -lt 0.05)) {
                        $target = $saved[[string]$nominal] + $Margin; $why = ('last measurement for {0} Hz: {1:N4}' -f $nominal, $saved[[string]$nominal])
                    } else {
                        $target = $nominal + 0.006; $why = ('stream rate {0} fps + 0.006' -f $nominal)
                    }
                }
                if ($target -gt 0) {
                    $limit = [int][Math]::Round($target * 1000)
                    $current = Get-RtssLimit $rtss
                    $currentFps = $current[0] / [double]$current[1]
                    if ([Math]::Abs($limit / 1000.0 - $currentFps) -ge 0.004) {
                        # change only when the new value has held for two decisions, except a new stream rate
                        $rateChange = [Math]::Abs($limit / 1000.0 - $currentFps) -gt 0.5
                        if ($rateChange -or ([Math]::Abs($pending - $limit) -lt 3)) {
                            Set-RtssLimit $rtss $limit 1000
                            Write-Log ('frame limit {0:N3} -> {1:N3} fps ({2})' -f $currentFps, ($limit / 1000.0), $why)
                            $pending = 0.0
                        } else { $pending = $limit }
                    } else { $pending = 0.0 }
                }
            }
            # 4. the frame report, every minute while the headset reports
            if ($reporting -and $first -and $latest -and (($now - $lastFrames).TotalSeconds -ge 60)) {
                $refreshes = $latest[2] - $first[2]
                $arrived = $latest[0] - $first[0]
                if ($refreshes -gt 0) {
                    $minutes = ($now - $lastFrames).TotalMinutes
                    $missing = [Math]::Max(0, $refreshes - $arrived)
                    $loss = Get-StreamLoss
                    $lossText = 'network: unknown'
                    if (($null -ne $loss) -and ($null -ne $lossFirst)) {
                        $lostPackets = $loss[2] - $lossFirst[2]; $badFrames = $loss[1] - $lossFirst[1]
                        if (($lostPackets -lt 0) -or ($badFrames -lt 0)) { $lossText = 'network: counters restarted' }
                        elseif (($lostPackets -eq 0) -and ($badFrames -eq 0)) { $lossText = 'network lost nothing, so missing frames came from the game or PC' }
                        else { $lossText = ('network lost {0} packets ({1} damaged frames)' -f $lostPackets, $badFrames) }
                    }
                    $line = ('{0}  {1:N0} Hz  missing {2:N0}/min  held {3:N0}%  limit {4:N3}  {5}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $clock.Nominal, ($missing / $minutes), (100.0 * ($latest[1] - $first[1]) / [Math]::Max(1, $arrived)), ((Get-RtssLimit $rtss)[0] / 1000.0), $lossText)
                    if ($minuteGameLow -ge 0) { $line = $line + ('  | game lowest second {0:N0} fps ({1})' -f $minuteGameLow, $minuteExe) }
                    if ((Test-Path $FramesPath) -and ((Get-Item $FramesPath).Length -gt 500kb)) { Move-Item $FramesPath ($FramesPath + '.old') -Force }
                    Add-Content -Path $FramesPath -Value $line -Encoding UTF8
                }
                $first = $latest; $lossFirst = Get-StreamLoss; $lastFrames = $now
                $minuteGameLow = -1.0
            }
        } catch {
            Write-Log ('watcher error: ' + $_.Exception.Message)
            Start-Sleep -Seconds 30
        }
    }
}

if ($Report) { Set-Content -Path $Report -Value ('Nightfall Smooth Setup  ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  mode: ' + $Mode) -Encoding UTF8 }
try {
  switch ($Mode) {
    'install' { Invoke-Install }
    'uninstall' { Invoke-Uninstall }
    'status' { Invoke-Status }
    'watch' { Invoke-Watch }
}
} catch {
    Say ('STOPPED ON AN ERROR: ' + $_.Exception.Message)
    Say ($_.ScriptStackTrace)
}
