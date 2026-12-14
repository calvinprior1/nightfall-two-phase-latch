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
     - keeps the power plan at full performance while you stream or play Call of Duty
       ("steady clocks"), and puts it back when the game and stream end;
     - keeps a flight recorder (detail.csv), one line every 3 seconds while you stream or play:
       frames lost, the game's own frame rate (from RivaTuner), processor speed and load, and every
       30 seconds the programs using the most processor time. It never asks the graphics driver
       for anything while you play: on this laptop, programs that poll the graphics driver have
       caused stalls.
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
$DetailHeader = 'time,stream,hz,refreshes,lost,exe,game_fps_low,game_fps_last,frame_ms_max,cap_fps,gpu_pct_max,vram_used_mb,vram_total_mb,gpu_temp_c_max,gpu_clock_mhz_min,gpu_clock_mhz_max,encoder_pct,decoder_pct,gpu_power_w_max,gpu_pstate_worst,gpu_held_back_by,cpu_speed_pct,cpu_busy_pct,steady_clocks,busiest'
# Steady clocks: while a stream or the game runs, the processor's power plan is set to full
# performance (energy preference 0, no parked cores) and the graphics clock gets a floor at
# $GpuFloor of its maximum. The previous values are written to clocklock.json first and put back
# a minute after the game and stream end (also after a crash: the next start puts them back).
$SteadyClocks = $true
# The graphics clock floor and graphics card readings are off: the card was never the limit (it ran
# at full clock with spare capacity), the floor only added heat, and asking the graphics driver for
# readings every second is the kind of polling that has caused stalls on this laptop before.
$LockGpuClocks = $false
$GpuReadings = $false
$GpuFloor = 0.6
$GamePattern = '(?i)^(cod|blackops|modernwarfare|mw\d|warzone)'
$LockPath = Join-Path $Home2 'clocklock.json'
$ProcessorSub = '54533251-82be-4824-96c1-47b60b740d00'
$ProcessorSettings = [ordered]@{
    '36687f9e-e3a5-4dbf-b1dc-15eb381c6863' = @(0, 'processor energy preference')
    '36687f9e-e3a5-4dbf-b1dc-15eb381c6864' = @(0, 'efficient-core energy preference')
    '0cc5b647-c1df-4637-891a-dec35c318583' = @(100, 'cores kept awake %')
}
$script:GpuState = 0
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

$GpuNative = @'
using System;
using System.Runtime.InteropServices;

// The graphics card's own readings and clock floor, straight from the NVIDIA driver's NVML library
// (nvml.dll, installed with the driver). Read in-process: cheap enough to sample every second.
public static class NfGpu
{
    [StructLayout(LayoutKind.Sequential)]
    struct Utilization { public uint Gpu; public uint Memory; }

    [StructLayout(LayoutKind.Sequential)]
    struct MemoryInfo { public ulong Total; public ulong Free; public ulong Used; }

    [DllImport("nvml.dll", EntryPoint = "nvmlInit_v2")] static extern int NvInit();
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetHandleByIndex_v2")] static extern int NvHandle(uint index, out IntPtr device);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetClockInfo")] static extern int NvClock(IntPtr device, int type, out uint mhz);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetMaxClockInfo")] static extern int NvMaxClock(IntPtr device, int type, out uint mhz);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetUtilizationRates")] static extern int NvUtilization(IntPtr device, out Utilization rates);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetTemperature")] static extern int NvTemperature(IntPtr device, int sensor, out uint celsius);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetPerformanceState")] static extern int NvPState(IntPtr device, out int pstate);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetPowerUsage")] static extern int NvPower(IntPtr device, out uint milliwatts);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetMemoryInfo")] static extern int NvMemory(IntPtr device, out MemoryInfo memory);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetEncoderUtilization")] static extern int NvEncoder(IntPtr device, out uint percent, out uint periodUs);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetDecoderUtilization")] static extern int NvDecoder(IntPtr device, out uint percent, out uint periodUs);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetCurrentClocksEventReasons")] static extern int NvEventReasons(IntPtr device, out ulong bits);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceGetCurrentClocksThrottleReasons")] static extern int NvThrottleReasons(IntPtr device, out ulong bits);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceSetGpuLockedClocks")] static extern int NvLock(IntPtr device, uint minMhz, uint maxMhz);
    [DllImport("nvml.dll", EntryPoint = "nvmlDeviceResetGpuLockedClocks")] static extern int NvUnlock(IntPtr device);

    static IntPtr device = IntPtr.Zero;
    static bool ready = false;
    static bool tried = false;
    static int reasonsApi = 0;   // 0 untried, 1 event reasons, 2 throttle reasons (older drivers), 3 none

    public static string Error = "";

    public static bool Open()
    {
        if (ready) return true;
        if (tried) return false;
        tried = true;
        try
        {
            int result = NvInit();
            if (result != 0) { Error = "NVML start failed (" + result + ")"; return false; }
            result = NvHandle(0, out device);
            if (result != 0) { Error = "no NVIDIA graphics card (" + result + ")"; return false; }
            ready = true;
            return true;
        }
        catch (Exception e) { Error = e.GetType().Name + ": " + e.Message; return false; }
    }

    // 0 load %, 1 memory used MB, 2 memory total MB, 3 temperature C, 4 graphics clock MHz,
    // 5 encoder %, 6 decoder %, 7 power W, 8 performance state (0 = full speed), 9 clock-limit bits.
    // -1 where the driver gives nothing.
    public static long[] Sample()
    {
        long[] v = new long[10];
        for (int i = 0; i < v.Length; i++) v[i] = -1;
        if (!Open()) return v;
        uint a, b;
        int p;
        try { Utilization u; if (NvUtilization(device, out u) == 0) v[0] = u.Gpu; } catch (Exception) { }
        try { MemoryInfo m; if (NvMemory(device, out m) == 0) { v[1] = (long)(m.Used >> 20); v[2] = (long)(m.Total >> 20); } } catch (Exception) { }
        try { if (NvTemperature(device, 0, out a) == 0) v[3] = a; } catch (Exception) { }
        try { if (NvClock(device, 0, out a) == 0) v[4] = a; } catch (Exception) { }
        try { if (NvEncoder(device, out a, out b) == 0) v[5] = a; } catch (Exception) { }
        try { if (NvDecoder(device, out a, out b) == 0) v[6] = a; } catch (Exception) { }
        try { if (NvPower(device, out a) == 0) v[7] = (a + 500) / 1000; } catch (Exception) { }
        try { if (NvPState(device, out p) == 0 && p >= 0 && p <= 15) v[8] = p; } catch (Exception) { }
        v[9] = Reasons();
        return v;
    }

    static long Reasons()
    {
        ulong bits;
        if (reasonsApi <= 1)
        {
            try { if (NvEventReasons(device, out bits) == 0) { reasonsApi = 1; return (long)bits; } }
            catch (EntryPointNotFoundException) { reasonsApi = 2; }
            catch (Exception) { }
        }
        if (reasonsApi == 2)
        {
            try { if (NvThrottleReasons(device, out bits) == 0) return (long)bits; }
            catch (Exception) { reasonsApi = 3; }
        }
        return -1;
    }

    // Keeps the graphics clock from falling below a fraction of its maximum (it can still go up
    // to the maximum). Needs administrator rights; many laptop cards refuse it ("not supported").
    public static string Lock(double floorFraction)
    {
        if (!Open()) return "no NVML: " + Error;
        uint max;
        int result;
        try { result = NvMaxClock(device, 0, out max); } catch (Exception e) { return e.GetType().Name; }
        if (result != 0 || max == 0) return "maximum clock unknown (" + result + ")";
        uint floor = (uint)(max * floorFraction);
        try { result = NvLock(device, floor, max); } catch (Exception e) { return e.GetType().Name; }
        if (result == 0) return "ok " + floor + "-" + max + " MHz";
        if (result == 3) return "not supported by this card";
        if (result == 4) return "no permission";
        return "refused (" + result + ")";
    }

    public static int Unlock()
    {
        if (!Open()) return -1;
        try { return NvUnlock(device); } catch (Exception) { return -2; }
    }
}

'@

# Compiles the NVML reader once. $false (and graphics readings off) if this PC can't load it.
function Use-Gpu {
    if ($script:GpuState -ne 0) { return ($script:GpuState -gt 0) }
    try {
        if (-not ('NfGpu' -as [type])) { Add-Type -TypeDefinition $GpuNative -Language CSharp }
        if ([NfGpu]::Open()) { $script:GpuState = 1 }
        else { $script:GpuState = -1; Write-Log ('graphics card readings off: ' + [NfGpu]::Error) }
    } catch {
        $script:GpuState = -1
        Write-Log ('graphics card readings off: ' + $_.Exception.Message)
    }
    return ($script:GpuState -gt 0)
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
    $tail = Read-Tail (Get-MeteorLog) 512kb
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
function Read-GpuSmi {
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
    if ($script:CpuState -lt 0) { return @(-1, -1) }
    try {
        if ($script:CpuState -eq 0) {
            $script:CpuSpeed = New-Object System.Diagnostics.PerformanceCounter('Processor Information', '% Processor Performance', '_Total')
            $script:CpuBusy = New-Object System.Diagnostics.PerformanceCounter('Processor Information', '% Processor Utility', '_Total')
            [void]$script:CpuSpeed.NextValue()
            [void]$script:CpuBusy.NextValue()
            $script:CpuState = 1
            return @(-1, -1)
        }
        return @([int][Math]::Round($script:CpuSpeed.NextValue()), [int][Math]::Round($script:CpuBusy.NextValue()))
    } catch {
        $script:CpuState = -1
        return @(-1, -1)
    }
}

# Runs a program without letting its error output stop this script. Returns @(exit code, output).
function Invoke-Quiet([string]$Exe, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $lines = @(& $Exe @Arguments 2>&1 | ForEach-Object { [string]$_ })
    $code = $LASTEXITCODE
    return @($code, ($lines -join "`n"))
}

function Get-ActiveScheme {
    $result = Invoke-Quiet 'powercfg.exe' @('/getactivescheme')
    $match = [regex]::Match([string]$result[1], '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
    if ($match.Success) { return $match.Value }
    return $null
}

# A processor setting's value on mains power, or $null. powercfg's labels are in the Windows
# language, but the last two hexadecimal numbers it prints are always the mains and battery values.
function Get-ProcessorValue([string]$Scheme, [string]$Setting) {
    $result = Invoke-Quiet 'powercfg.exe' @('/query', $Scheme, $ProcessorSub, $Setting)
    if ($result[0] -ne 0) { return $null }
    $found = [regex]::Matches([string]$result[1], ':\s*0x([0-9a-fA-F]{8})')
    if ($found.Count -lt 2) { return $null }
    return [Convert]::ToInt32($found[$found.Count - 2].Groups[1].Value, 16)
}

function Set-ProcessorValue([string]$Scheme, [string]$Setting, [int]$Value) {
    $result = Invoke-Quiet 'powercfg.exe' @('/setacvalueindex', $Scheme, $ProcessorSub, $Setting, [string]$Value)
    return ($result[0] -eq 0)
}

function Save-Lock($Record) {
    if (-not (Test-Path $Home2)) { New-Item -ItemType Directory -Path $Home2 -Force | Out-Null }
    $Record | ConvertTo-Json -Depth 4 | Set-Content -Path $LockPath -Encoding UTF8
}

function Enable-SteadyClocks {
    $scheme = Get-ActiveScheme
    $saved = [ordered]@{}
    if ($scheme) {
        foreach ($setting in $ProcessorSettings.Keys) {
            $old = Get-ProcessorValue $scheme $setting
            if (($null -ne $old) -and ($old -ne [int]$ProcessorSettings[$setting][0])) { $saved[$setting] = $old }
        }
    }
    # what will change is written down before it changes, so it can always be put back
    $record = [ordered]@{ scheme = $scheme; power = $saved; gpu = [bool]$LockGpuClocks; time = (Get-Date -Format 's') }
    Save-Lock $record
    $notes = @()
    foreach ($setting in @($saved.Keys)) {
        $want = [int]$ProcessorSettings[$setting][0]
        if (Set-ProcessorValue $scheme $setting $want) { $notes += ('{0} {1} -> {2}' -f $ProcessorSettings[$setting][1], $saved[$setting], $want) }
    }
    if ($saved.Count -gt 0) { [void](Invoke-Quiet 'powercfg.exe' @('/setactive', $scheme)) }
    if ($scheme -and ($saved.Count -eq 0)) { $notes += 'power plan already at full performance' }
    if (-not $scheme) { $notes += 'power plan not found' }
    if ($LockGpuClocks) {
        if (Use-Gpu) { $notes += ('graphics clock floor: ' + [NfGpu]::Lock($GpuFloor)) }
        else { $notes += 'graphics clock floor: NVML not available' }
    }
    Write-Log ('steady clocks on: ' + ($notes -join '; '))
}

function Disable-SteadyClocks([string]$Why) {
    $notes = @()
    $record = $null
    if (Test-Path $LockPath) {
        try { $record = Get-Content -Path $LockPath -Raw | ConvertFrom-Json } catch { }
    }
    if ($record -and $record.scheme -and $record.power) {
        $count = 0
        foreach ($property in @($record.power.PSObject.Properties)) {
            if (Set-ProcessorValue ([string]$record.scheme) $property.Name ([int]$property.Value)) { $count++ }
        }
        if ($count -gt 0) {
            if ((Get-ActiveScheme) -eq [string]$record.scheme) { [void](Invoke-Quiet 'powercfg.exe' @('/setactive', [string]$record.scheme)) }
            $notes += ('{0} power plan settings put back' -f $count)
        }
    }
    if ($record -and $record.gpu -and (Use-Gpu)) {
        if ([NfGpu]::Unlock() -eq 0) { $notes += 'graphics clock floor removed' }
    }
    Remove-Item -Path $LockPath -Force -ErrorAction SilentlyContinue
    $text = 'steady clocks off (' + $Why + ')'
    if ($notes.Count -gt 0) { $text = $text + ': ' + ($notes -join '; ') }
    Write-Log $text
}

# What NVML says is holding the graphics clock down (bits from nvmlClocksEventReasons).
function Format-ClockLimits([long]$Bits) {
    if ($Bits -lt 0) { return 'unknown' }
    $names = @()
    if ($Bits -band 0x1) { $names += 'idle power saving' }
    if ($Bits -band 0x4) { $names += 'power limit' }
    if ($Bits -band 0x20) { $names += 'heat' }
    if ($Bits -band 0x40) { $names += 'heat (hardware)' }
    if ($Bits -band 0x8) { $names += 'hardware slowdown' }
    if ($Bits -band 0x80) { $names += 'power brake' }
    if ($names.Count -eq 0) { return 'nothing' }
    return ($names -join ' + ')
}

function Get-Cell($Value, [string]$Format) {
    if (($null -eq $Value) -or ($Value -lt 0)) { return '' }
    return ($Format -f $Value)
}

function New-Window {
    return @{ low = -1.0; last = -1.0; frame = 0.0; exe = ''; game = $false; slow = 0; samples = 0
        util = -1; memUsed = -1; memTotal = -1; temp = -1; clockMin = -1; clockMax = -1; enc = -1; dec = -1
        power = -1; pstate = -1; reasons = [long]-1; gpuSamples = 0; cpuSpeedMin = -1; busiest = '' }
}

function Add-GpuSample($W, $G) {
    if ($G[0] -gt $W.util) { $W.util = $G[0] }
    if ($G[1] -ge 0) { $W.memUsed = $G[1] }
    if ($G[2] -ge 0) { $W.memTotal = $G[2] }
    if ($G[3] -gt $W.temp) { $W.temp = $G[3] }
    if ($G[4] -ge 0) {
        if (($W.clockMin -lt 0) -or ($G[4] -lt $W.clockMin)) { $W.clockMin = $G[4] }
        if ($G[4] -gt $W.clockMax) { $W.clockMax = $G[4] }
    }
    if ($G[5] -gt $W.enc) { $W.enc = $G[5] }
    if ($G[6] -gt $W.dec) { $W.dec = $G[6] }
    if ($G[7] -gt $W.power) { $W.power = $G[7] }
    if ($G[8] -gt $W.pstate) { $W.pstate = $G[8] }
    if ($G[9] -ge 0) {
        if ($W.reasons -lt 0) { $W.reasons = [long]0 }
        $W.reasons = $W.reasons -bor [long]$G[9]
    }
    $W.gpuSamples = $W.gpuSamples + 1
}

# Folds one 3-second window into the minute's totals (same fields).
function Add-Window($M, $W) {
    if (($W.low -ge 0) -and (($M.low -lt 0) -or ($W.low -lt $M.low))) { $M.low = $W.low; $M.exe = $W.exe }
    $M.slow = $M.slow + $W.slow
    $M.samples = $M.samples + $W.samples
    if ($W.game) { $M.game = $true }
    if (($W.clockMin -ge 0) -and (($M.clockMin -lt 0) -or ($W.clockMin -lt $M.clockMin))) { $M.clockMin = $W.clockMin }
    if ($W.clockMax -gt $M.clockMax) { $M.clockMax = $W.clockMax }
    if ($W.temp -gt $M.temp) { $M.temp = $W.temp }
    if ($W.pstate -gt $M.pstate) { $M.pstate = $W.pstate }
    if ($W.util -gt $M.util) { $M.util = $W.util }
    if ($W.memUsed -gt $M.memUsed) { $M.memUsed = $W.memUsed }
    if ($W.memTotal -gt $M.memTotal) { $M.memTotal = $W.memTotal }
    if ($W.reasons -ge 0) {
        if ($M.reasons -lt 0) { $M.reasons = [long]0 }
        $M.reasons = $M.reasons -bor $W.reasons
    }
    if (($W.cpuSpeedMin -ge 0) -and (($M.cpuSpeedMin -lt 0) -or ($W.cpuSpeedMin -lt $M.cpuSpeedMin))) { $M.cpuSpeedMin = $W.cpuSpeedMin }
    if ($W.busiest) { $M.busiest = $W.busiest }
}

function Format-Minute($M, [bool]$Steady) {
    $parts = @()
    if ($M.clockMin -ge 0) { $parts += ('graphics {0}-{1} MHz' -f $M.clockMin, $M.clockMax) }
    if ($M.pstate -ge 0) { $parts += ('P{0}' -f $M.pstate) }
    if ($M.temp -ge 0) { $parts += ('up to {0} C' -f $M.temp) }
    if ($M.memTotal -gt 0) { $parts += ('memory {0:N1} of {1:N1} GB' -f ($M.memUsed / 1024.0), ($M.memTotal / 1024.0)) }
    if ($M.reasons -ge 0) { $parts += ('held back by ' + (Format-ClockLimits $M.reasons)) }
    if ($M.cpuSpeedMin -ge 0) { $parts += ('processor speed down to {0}%' -f $M.cpuSpeedMin) }
    $parts += ('steady clocks ' + $(if ($Steady) { 'on' } else { 'off' }))
    if ($M.busiest) { $parts += ('busiest: ' + $M.busiest) }
    return ($parts -join ', ')
}

# The programs that used the most processor time since the last call, from Windows' own
# per-process counters (no program is opened, so the game is not touched). Returns text such as
# 'cod 41% sunshine 9% nightfall-meteor 6%' (percent of the whole processor), or ''.
$script:ProcPrev = $null
$script:ProcState = 0
function Read-TopProcesses([int]$Count) {
    if ($script:ProcState -lt 0) { return '' }
    try {
        $category = New-Object System.Diagnostics.PerformanceCounterCategory('Process')
        $data = $category.ReadCategory()
        $times = $data['% Processor Time']
        if ($null -eq $times) { $script:ProcState = -1; return '' }
        $values = @{}
        $stamp = [long]0
        foreach ($name in @($times.Keys)) {
            if (($name -eq '_Total') -or ($name -eq 'Idle')) { continue }
            $sample = $times[$name].Sample
            $values[[string]$name] = [long]$sample.RawValue
            $stamp = [long]$sample.TimeStamp100nSec
        }
        $text = ''
        if (($null -ne $script:ProcPrev) -and ($stamp -gt $script:ProcPrev.stamp)) {
            $span = [double]($stamp - $script:ProcPrev.stamp) * [Environment]::ProcessorCount
            $byName = @{}
            foreach ($name in $values.Keys) {
                if (-not $script:ProcPrev.values.ContainsKey($name)) { continue }
                $delta = $values[$name] - $script:ProcPrev.values[$name]
                if ($delta -le 0) { continue }
                $base = $name -replace '#\d+$', ''
                if (-not $byName.ContainsKey($base)) { $byName[$base] = 0.0 }
                $byName[$base] = $byName[$base] + (100.0 * $delta / $span)
            }
            $top = @($byName.GetEnumerator() | Where-Object { $_.Value -ge 1 } | Sort-Object Value -Descending | Select-Object -First $Count)
            $text = (($top | ForEach-Object { '{0} {1:N0}%' -f $_.Key, $_.Value }) -join ' ')
        }
        $script:ProcPrev = @{ stamp = $stamp; values = $values }
        return $text
    } catch {
        $script:ProcState = -1
        Write-Log ('per-program processor readings off: ' + $_.Exception.Message)
        return ''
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
    if (Test-Path $LockPath) {
        Disable-SteadyClocks 'uninstall'
        Say 'Power plan and graphics clock put back.'
    }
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
    Say ('Steady clocks on now: ' + (Test-Path $LockPath))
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
    # steady clocks left on by a watcher that was stopped mid-game: put them back first
    if (Test-Path $LockPath) { Disable-SteadyClocks 'left on by an earlier run' }
    # the graphics card is only read while a game or stream runs (opening NVML would keep a laptop's
    # NVIDIA chip awake on the desktop)
    $gpuReady = $false
    $gpuTried = $false
    $active = $false
    $retryAfter = @{}
    $rtss = Find-Rtss
    $config = Find-HostConfig
    $capFps = 0.0
    if ($rtss) {
        try { $limitNow = Get-RtssLimit $rtss; if ($limitNow[1] -gt 0) { $capFps = $limitNow[0] / [double]$limitNow[1] } } catch { }
    }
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
    $pending = 0.0
    $lastMeasuredLogged = 0.0
    $prevCounters = $null
    $lastSmi = [datetime]::MinValue
    $lastBusiest = [datetime]::MinValue
    $lastProcessCheck = [datetime]::MinValue
    $gameProcess = $false
    $lastVideoCheck = [datetime]::MinValue
    $lastVideoTotal = -1
    $lastVideoSeen = [datetime]::MinValue
    $steadyOn = $false
    $steadyUntil = [datetime]::MinValue
    $minute = New-Window
    $minuteStart = Get-Date
    $first = $null; $latest = $null
    $lossFirst = $null
    $endpoint = New-Object System.Net.IPEndPoint ([Net.IPAddress]::Any), 0
    while ($true) {
        try {
            $hostUp = Test-HostRunning
            $now = Get-Date
            $displays = @()
            if ($hostUp) {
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
                # 2. ask the headset for its timing reports
                if (($now - $lastAddressCheck).TotalSeconds -ge 10) { $address = Get-HeadsetAddress; $lastAddressCheck = $now }
                if ($address -and (($now - $lastHello).TotalSeconds -ge 1)) {
                    try { [void]$udp.Send($hello, $hello.Length, $address, $HeadsetPort) } catch { }
                    $lastHello = $now
                }
            }
            # video flowing to a headset: Meteor's frame total moves (it logs it every 10 s)
            if ($hostUp -and (($now - $lastVideoCheck).TotalSeconds -ge 10)) {
                $lastVideoCheck = $now
                $totals = Get-StreamLoss
                if (($null -ne $totals) -and ($totals[0] -ne $lastVideoTotal)) {
                    if ($lastVideoTotal -ge 0) { $lastVideoSeen = $now }
                    $lastVideoTotal = $totals[0]
                }
            }
            # the game by name, in case RivaTuner is not running (names only: the game is not touched)
            if (($now - $lastProcessCheck).TotalSeconds -ge 15) {
                $lastProcessCheck = $now
                $gameProcess = [bool](@(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $GamePattern }).Count)
            }
            if ($GpuReadings -and $active -and (-not $gpuTried)) { $gpuTried = $true; $gpuReady = Use-Gpu }
            # 3 seconds of listening: headset reports, the game's frame rate twice a second,
            # the graphics card once a second
            $win = New-Window
            $deadline = (Get-Date).AddSeconds(3)
            $nextGame = Get-Date
            $nextGpu = Get-Date
            while ((Get-Date) -lt $deadline) {
                $got = $false
                if ((Get-Date) -ge $nextGame) {
                    $nextGame = (Get-Date).AddMilliseconds(500)
                    $game = Read-RtssGame
                    if ($null -ne $game) {
                        $win.exe = $game[0]; $win.last = $game[1]
                        if (($win.low -lt 0) -or ($game[1] -lt $win.low)) { $win.low = $game[1] }
                        if ($game[2] -gt $win.frame) { $win.frame = $game[2] }
                        if ($game[0] -match $GamePattern) { $win.game = $true }
                        $win.samples = $win.samples + 1
                        if (($capFps -gt 0) -and ($game[1] -lt ($capFps - 1.5))) { $win.slow = $win.slow + 1 }
                    }
                }
                if ($active -and $gpuReady -and ((Get-Date) -ge $nextGpu)) {
                    $nextGpu = (Get-Date).AddSeconds(1)
                    try { Add-GpuSample $win ([NfGpu]::Sample()) } catch { }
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
            if ($gameProcess) { $win.game = $true }
            $now = Get-Date
            $reporting = ($now - $lastReport).TotalSeconds -lt 5
            $streaming = $hostUp -and ($reporting -or (($now - $lastVideoSeen).TotalSeconds -lt 30))
            $active = $win.game -or $streaming
            # 3. steady clocks while the game or a stream runs; off a minute after both stop
            if ($SteadyClocks -and ($win.game -or $streaming)) {
                $steadyUntil = $now.AddSeconds(60)
                if (-not $steadyOn) { $steadyOn = $true; Enable-SteadyClocks }
            } elseif ($steadyOn -and ($now -gt $steadyUntil)) {
                $steadyOn = $false
                Disable-SteadyClocks 'game and stream ended'
            }
            # 4. the flight recorder: one line every 3 s while the headset reports or the game runs
            try {
                if ($reporting -or $win.game) {
                    if ($GpuReadings -and $gpuTried -and (-not $gpuReady) -and (($now - $lastSmi).TotalSeconds -ge 15)) {
                        $lastSmi = $now
                        $smi = @(([string](Read-GpuSmi)) -split ',')
                        $values = New-Object 'long[]' 10
                        for ($i = 0; $i -lt 10; $i++) {
                            $values[$i] = -1
                            $number = 0.0
                            if (($i -lt $smi.Count) -and [double]::TryParse($smi[$i], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number)) { $values[$i] = [long][Math]::Round($number) }
                        }
                        Add-GpuSample $win $values
                    }
                    $cpu = Read-Cpu
                    $win.cpuSpeedMin = $cpu[0]
                    if (($now - $lastBusiest).TotalSeconds -ge 30) {
                        $lastBusiest = $now
                        $win.busiest = Read-TopProcesses 6
                    }
                    $refreshesNow = ''; $lostNow = ''
                    if ($reporting -and ($null -ne $latest)) {
                        if (($null -ne $prevCounters) -and ($latest[0] -ge $prevCounters[0])) {
                            $refreshesNow = $latest[2] - $prevCounters[2]
                            $lostNow = $refreshesNow - ($latest[0] - $prevCounters[0])
                        }
                        $prevCounters = $latest
                    } else { $prevCounters = $null }
                    $hz = ''
                    if ($reporting) { $hz = ('{0:F0}' -f $clock.Nominal) }
                    $limits = ''
                    if ($win.reasons -ge 0) { $limits = Format-ClockLimits $win.reasons }
                    $cells = @(
                        (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),
                        $(if ($streaming) { '1' } else { '0' }),
                        $hz, $refreshesNow, $lostNow,
                        ($win.exe -replace ',', ' '),
                        (Get-Cell $win.low '{0:F1}'), (Get-Cell $win.last '{0:F1}'), (Get-Cell $win.frame '{0:F1}'),
                        (Get-Cell $capFps '{0:F3}'),
                        (Get-Cell $win.util '{0}'), (Get-Cell $win.memUsed '{0}'), (Get-Cell $win.memTotal '{0}'),
                        (Get-Cell $win.temp '{0}'), (Get-Cell $win.clockMin '{0}'), (Get-Cell $win.clockMax '{0}'),
                        (Get-Cell $win.enc '{0}'), (Get-Cell $win.dec '{0}'), (Get-Cell $win.power '{0}'),
                        (Get-Cell $win.pstate 'P{0}'), $limits,
                        (Get-Cell $cpu[0] '{0}'), (Get-Cell $cpu[1] '{0}'),
                        $(if ($steadyOn) { '1' } else { '0' }),
                        ($win.busiest -replace ',', ' ')
                    )
                    # a file from an older version has other columns: start a new one
                    if (Test-Path $DetailPath) {
                        $top = Get-Content -Path $DetailPath -TotalCount 1
                        if ((([string]$top).TrimStart([char]0xFEFF)) -ne $DetailHeader) { Move-Item $DetailPath ($DetailPath + '.old') -Force }
                    }
                    if ((Test-Path $DetailPath) -and ((Get-Item $DetailPath).Length -gt 4mb)) { Move-Item $DetailPath ($DetailPath + '.old') -Force }
                    if (-not (Test-Path $DetailPath)) { Set-Content -Path $DetailPath -Value $DetailHeader -Encoding UTF8 }
                    Add-Content -Path $DetailPath -Value ($cells -join ',') -Encoding UTF8
                    Add-Window $minute $win
                } else { $prevCounters = $null }
            } catch {
                if (-not $script:RecorderErrorLogged) { $script:RecorderErrorLogged = $true; Write-Log ('recorder error: ' + $_.Exception.Message) }
            }
            # 5. the frame limit, while the host runs
            if ($hostUp -and $rtss -and (($now - $lastDecision).TotalSeconds -ge 30)) {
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
                    $capFps = $currentFps
                    if ([Math]::Abs($limit / 1000.0 - $currentFps) -ge 0.004) {
                        # change only when the new value has held for two decisions, except a new stream rate
                        $rateChange = [Math]::Abs($limit / 1000.0 - $currentFps) -gt 0.5
                        if ($rateChange -or ([Math]::Abs($pending - $limit) -lt 3)) {
                            Set-RtssLimit $rtss $limit 1000
                            $capFps = $limit / 1000.0
                            Write-Log ('frame limit {0:N3} -> {1:N3} fps ({2})' -f $currentFps, ($limit / 1000.0), $why)
                            $pending = 0.0
                        } else { $pending = $limit }
                    } else { $pending = 0.0 }
                }
            }
            # 6. the frame report, once a minute: while streaming, frames the headset never got;
            # while only the game runs, how often it fell below the limit. Both with what the
            # graphics card and processor were doing.
            if (($now - $lastFrames).TotalSeconds -ge 60) {
                $line = $null
                if ($reporting -and $first -and $latest) {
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
                            elseif (($lostPackets -eq 0) -and ($badFrames -eq 0)) { $lossText = 'network lost nothing' }
                            else { $lossText = ('network lost {0} packets ({1} damaged frames)' -f $lostPackets, $badFrames) }
                        }
                        $line = ('{0}  {1:N0} Hz  missing {2:N0}/min  held {3:N0}%  limit {4:N3}  {5}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $clock.Nominal, ($missing / $minutes), (100.0 * ($latest[1] - $first[1]) / [Math]::Max(1, $arrived)), $capFps, $lossText)
                    }
                    $first = $latest; $lossFirst = Get-StreamLoss
                } elseif ($minute.game) {
                    $line = ('{0}  game only (no stream)  limit {1:N3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $capFps)
                }
                if ($null -ne $line) {
                    if ($minute.low -ge 0) {
                        $slowPct = 0.0
                        if ($minute.samples -gt 0) { $slowPct = 100.0 * $minute.slow / $minute.samples }
                        $line = $line + ('  | game lowest second {0:N0} fps, below the limit {1:N0}% of the time ({2})' -f $minute.low, $slowPct, $minute.exe)
                    }
                    $line = $line + '  | ' + (Format-Minute $minute $steadyOn)
                    if ((Test-Path $FramesPath) -and ((Get-Item $FramesPath).Length -gt 500kb)) { Move-Item $FramesPath ($FramesPath + '.old') -Force }
                    Add-Content -Path $FramesPath -Value $line -Encoding UTF8
                }
                $lastFrames = $now
                $minute = New-Window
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
