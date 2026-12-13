<#
Nightfall Smooth Setup
Makes Nightfall + Meteor streaming steady on a Windows PC:
  1. Host settings: virtual monitor in 1000 Hz mode, encoder at high (not realtime) GPU priority,
     and the host's own frame limiter off when RivaTuner is doing the limiting.
  2. RivaTuner frame limit set just above the stream rate (for example 72.006 for a 72 fps stream).
  3. A small background watcher that sets the stream's virtual monitor to its highest refresh rate
     every time a stream starts (Windows otherwise brings it back at 60 Hz).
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
    public static int HighestRefresh(string device)
    {
        DEVMODE current = new DEVMODE();
        current.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(device, -1, ref current)) return 0;
        int best = current.dmDisplayFrequency;
        for (int index = 0; index < 4096; index++)
        {
            DEVMODE mode = new DEVMODE();
            mode.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
            if (!EnumDisplaySettings(device, index, ref mode)) break;
            if (mode.dmPelsWidth == current.dmPelsWidth && mode.dmPelsHeight == current.dmPelsHeight &&
                mode.dmBitsPerPel == current.dmBitsPerPel && mode.dmDisplayFrequency > best)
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
    $command = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $InstalledScript + '" -Mode watch'
    Set-ItemProperty -Path $RunKey -Name $AppName -Value $command
    Stop-Watcher
    Start-Watcher
    Say 'Watcher: installed. It sets the stream monitor to its highest refresh rate whenever a stream starts.'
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
    $run = (Get-ItemProperty -Path $RunKey -ErrorAction SilentlyContinue).$AppName
    Say ('Watcher starts at sign-in: ' + [bool]$run)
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
        Say ('Display {0}: {1} Hz now, {2} Hz highest | {3} | {4}{5}' -f $parts[0], [NfNative]::CurrentRefresh($parts[0]), [NfNative]::HighestRefresh($parts[0]), $parts[1], $parts[2], $mark)
    }
    if (Test-Path $LogPath) {
        Say ''
        Say 'Last log lines:'
        Get-Content $LogPath -Tail 8 | ForEach-Object { Say ('  ' + $_) }
    }
}

function Invoke-Watch {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'Local\NightfallSmoothWatch', [ref]$created)
    if (-not $created) { return }
    Use-Native
    Write-Log 'watcher started'
    $retryAfter = @{}
    while ($true) {
        try {
            if (-not (Test-HostRunning)) { Start-Sleep -Seconds 10; continue }
            foreach ($display in @(Get-StreamDisplays)) {
                $name = $display.Name
                if ($retryAfter.ContainsKey($name) -and ((Get-Date) -lt $retryAfter[$name])) { continue }
                $now = [NfNative]::CurrentRefresh($name)
                $best = [NfNative]::HighestRefresh($name)
                if (($best -gt 0) -and ($now -gt 0) -and ($now -lt $best)) {
                    $result = [NfNative]::SetRefresh($name, $best)
                    if ($result -eq 0) { Write-Log ("stream monitor $name set from $now Hz to $best Hz") }
                    else {
                        Write-Log ("stream monitor ${name}: could not set $best Hz (Windows code $result); trying again in a minute")
                        $retryAfter[$name] = (Get-Date).AddSeconds(60)
                    }
                }
            }
        } catch {
            Write-Log ('watcher error: ' + $_.Exception.Message)
            Start-Sleep -Seconds 30
        }
        Start-Sleep -Seconds 3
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
