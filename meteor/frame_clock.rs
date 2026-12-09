//! Places the game's frames a few milliseconds before the headset's refresh.
//!
//! Nightfall (two-phase latch build 3 and later) reports where decoded frames
//! land within each XR refresh. A frame landing at position p (0 = just after
//! the headset picked a frame, 1 = just before the next pick) waits (1 - p)
//! refreshes before it is shown, so late positions mean less delay; inside the
//! last ~22% the headset's latch starts holding frames, which costs a whole
//! refresh. This keeps arrivals at 0.52-0.74 by restarting RivaTuner's frame
//! limiter until it lands there, and leaves it alone while it stays in 0.42-0.76.
//!
//! RivaTuner's profile can only be changed by an administrator, and Meteor runs
//! without those rights, so the work is done by a second copy of Meteor started
//! with `--frame-clock` from an elevated scheduled task. The normal copy only
//! writes the streaming headset's address to a file for it.

use std::net::IpAddr;
use std::path::PathBuf;

fn client_file() -> PathBuf {
    crate::config::cache_dir().join("frame-clock-client.txt")
}

/// Called by the proxy when a headset's video flow opens or closes.
pub fn note_client(ip: IpAddr, streaming: bool) {
    if !cfg!(windows) {
        return;
    }
    let ip = ip.to_canonical().to_string();
    let path = client_file();
    if streaming {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let _ = std::fs::write(&path, &ip);
    } else if std::fs::read_to_string(&path).is_ok_and(|text| text.trim() == ip) {
        let _ = std::fs::remove_file(&path);
    }
}

fn wrap_half(value: f64) -> f64 {
    value - value.round()
}

/// Mean of positions on a circle, or None when they are scattered all round it.
fn circular_mean(values: &[f64]) -> Option<f64> {
    if values.is_empty() {
        return None;
    }
    let (mut x, mut y) = (0.0, 0.0);
    for value in values {
        x += (std::f64::consts::TAU * value).cos();
        y += (std::f64::consts::TAU * value).sin();
    }
    if x.hypot(y) / (values.len() as f64) < 0.5 {
        return None;
    }
    Some((y.atan2(x) / std::f64::consts::TAU).rem_euclid(1.0))
}

const LAND: (f64, f64) = (0.52, 0.74);
const STAY: (f64, f64) = (0.42, 0.76);
const STEP: f64 = 0.001;
const SETTLE_S: f64 = 1.6;
const PATIENCE_S: f64 = 4.0;
const REST_S: f64 = 8.0;

struct Placer {
    cap: f64,
    home: f64,
    nominal: f64,
    changed_at: f64,
    out_since: Option<f64>,
    placed: bool,
    tries: u32,
    restarts: u32,
    rest_until: f64,
    track: Vec<(f64, f64)>,
    good_s: f64,
    total_s: f64,
    wait_sum: f64,
    last_time: Option<f64>,
}

impl Placer {
    fn new(cap: f64, nominal: f64, now: f64) -> Self {
        Self {
            cap,
            home: cap,
            nominal,
            changed_at: now,
            out_since: None,
            placed: false,
            tries: 0,
            restarts: 0,
            rest_until: f64::MIN,
            track: Vec::new(),
            good_s: 0.0,
            total_s: 0.0,
            wait_sum: 0.0,
            last_time: None,
        }
    }

    fn quantise(value: f64) -> f64 {
        (value / STEP).round() * STEP
    }

    /// Drift in refreshes per second over the current track, when it is long enough to trust.
    fn slope(&self) -> Option<f64> {
        let (first, last) = (self.track.first()?, self.track.last()?);
        if self.track.len() < 15 || last.0 - first.0 < 20.0 {
            return None;
        }
        let count = self.track.len() as f64;
        let mean_t = self.track.iter().map(|p| p.0).sum::<f64>() / count;
        let mean_p = self.track.iter().map(|p| p.1).sum::<f64>() / count;
        let spread: f64 = self.track.iter().map(|p| (p.0 - mean_t).powi(2)).sum();
        if spread <= 0.0 {
            return None;
        }
        Some(self.track.iter().map(|p| (p.0 - mean_t) * (p.1 - mean_p)).sum::<f64>() / spread)
    }

    fn next_cap(&mut self) -> f64 {
        if let Some(slope) = self.slope().filter(|slope| slope.abs() < 0.05) {
            // Arrivals sliding later means the game is slower than the headset: raise the cap by the drift.
            self.home = Self::quantise(self.cap + slope).clamp(self.nominal - 0.02, self.nominal + 0.02);
        }
        if (self.cap - self.home).abs() > STEP / 2.0 {
            self.home
        } else {
            Self::quantise(self.home + STEP) // same value: one step away, purely to restart the limiter
        }
    }

    fn wait_ms(&self, position: f64) -> f64 {
        (1.0 - position) * 1000.0 / self.nominal
    }

    fn restart(&mut self, now: f64, note: String) -> (Option<f64>, String) {
        self.cap = self.next_cap();
        self.changed_at = now;
        self.tries += 1;
        self.restarts += 1;
        self.track.clear();
        self.out_since = None;
        (Some(self.cap), note)
    }

    fn update(&mut self, now: f64, position: Option<f64>, on_rate: bool) -> (Option<f64>, String) {
        let usable = position.filter(|_| on_rate);
        if let (Some(last), Some(position)) = (self.last_time, usable) {
            let span = (now - last).min(3.0);
            self.total_s += span;
            if (STAY.0..=STAY.1).contains(&position) {
                self.good_s += span;
            }
            self.wait_sum += span * (1.0 - position);
        }
        self.last_time = Some(now);
        let Some(position) = usable else {
            self.out_since = None;
            return (None, "no steady picture (menu, loading or a dip): waiting".into());
        };
        if now - self.changed_at < SETTLE_S {
            return (None, "restarted the limiter: waiting to see where it landed".into());
        }
        let unwrapped = match self.track.last() {
            Some(previous) => previous.1 + wrap_half(position - previous.1.rem_euclid(1.0)),
            None => position,
        };
        self.track.push((now, unwrapped));
        if self.track.len() > 600 {
            self.track.remove(0);
        }
        if !self.placed {
            if (LAND.0..=LAND.1).contains(&position) {
                self.placed = true;
                self.tries = 0;
                self.out_since = None;
                return (None, format!("placed: frames arrive {:.1} ms before the refresh", self.wait_ms(position)));
            }
            if now < self.rest_until {
                return (None, "resting between attempts".into());
            }
            if self.tries >= 6 {
                self.tries = 0;
                self.rest_until = now + REST_S;
                return (None, "six restarts did not land well: pausing".into());
            }
            return self.restart(now, format!("landed at {position:.2} (want {:.2}-{:.2}): restarting the limiter", LAND.0, LAND.1));
        }
        if (STAY.0..=STAY.1).contains(&position) {
            self.out_since = None;
            return (None, format!("holding: frames arrive {:.1} ms before the refresh", self.wait_ms(position)));
        }
        let since = *self.out_since.get_or_insert(now);
        if now - since < PATIENCE_S {
            return (None, format!("arrivals moved to {position:.2}: watching"));
        }
        self.placed = false;
        self.restart(now, format!("arrivals drifted to {position:.2}: restarting the limiter"))
    }

    fn summary(&self) -> String {
        if self.total_s <= 0.0 {
            return "no steady play measured".into();
        }
        format!(
            "{:.0}% of play in the low-delay zone, average wait {:.1} ms, {} restarts",
            100.0 * self.good_s / self.total_s,
            1000.0 * self.wait_sum / self.total_s / self.nominal,
            self.restarts
        )
    }
}

#[cfg(windows)]
mod worker {
    use super::*;
    use std::collections::HashMap;
    use std::ffi::{CString, c_char, c_void};
    use std::io::Write;
    use std::net::UdpSocket;
    use std::os::windows::ffi::OsStrExt;
    use std::os::windows::process::CommandExt;
    use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

    const HEADSET_PORT: u16 = 47951;
    const LOCAL_PORT: u16 = 47952;
    const NO_WINDOW: u32 = 0x0800_0000;
    const DENOMINATOR: u32 = 1000;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn WritePrivateProfileStringW(app: *const u16, key: *const u16, value: *const u16, file: *const u16) -> i32;
        fn GetPrivateProfileIntW(app: *const u16, key: *const u16, default: i32, file: *const u16) -> u32;
    }

    fn wide(text: &std::path::Path) -> Vec<u16> {
        text.as_os_str().encode_wide().chain(std::iter::once(0)).collect()
    }

    fn wide_str(text: &str) -> Vec<u16> {
        text.encode_utf16().chain(std::iter::once(0)).collect()
    }

    struct Log(Option<std::fs::File>);

    impl Log {
        fn open() -> Self {
            let path = crate::config::cache_dir().join("frame-clock.log");
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            if std::fs::metadata(&path).is_ok_and(|meta| meta.len() > 4_000_000) {
                let _ = std::fs::rename(&path, path.with_extension("old.log"));
            }
            Self(std::fs::OpenOptions::new().create(true).append(true).open(path).ok())
        }

        fn say(&mut self, text: &str) {
            let seconds = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
            let day = seconds % 86_400;
            if let Some(file) = &mut self.0 {
                let _ = writeln!(file, "{:02}:{:02}:{:02}Z  {text}", day / 3600, day % 3600 / 60, day % 60);
                let _ = file.flush();
            }
        }
    }

    type ProfileFn = unsafe extern "C" fn(*const c_char);
    type SetFn = unsafe extern "C" fn(*const c_char, *const c_void, u32) -> i32;
    type UpdateFn = unsafe extern "C" fn();

    struct Rtss {
        library: libloading::Library,
        profiles: PathBuf,
        originals: HashMap<String, (u32, u32)>,
        use_api: bool,
        running: (Instant, Vec<String>),
    }

    impl Rtss {
        fn folder() -> PathBuf {
            for key in [r"HKLM\SOFTWARE\WOW6432Node\Unwinder\RTSS", r"HKLM\SOFTWARE\Unwinder\RTSS"] {
                let output = std::process::Command::new("reg").args(["query", key, "/v", "InstallDir"]).creation_flags(NO_WINDOW).output();
                let Ok(output) = output else { continue };
                let text = String::from_utf8_lossy(&output.stdout);
                if let Some(value) = text.lines().find_map(|line| line.split_once("REG_SZ").map(|(_, value)| value.trim().to_string())) {
                    let mut path = PathBuf::from(value);
                    if path.extension().is_some_and(|ext| ext.eq_ignore_ascii_case("exe")) {
                        path.pop();
                    }
                    if path.is_dir() {
                        return path;
                    }
                }
            }
            PathBuf::from(r"C:\Program Files (x86)\RivaTuner Statistics Server")
        }

        fn processes() -> Vec<String> {
            let output = std::process::Command::new("tasklist").args(["/FO", "CSV", "/NH"]).creation_flags(NO_WINDOW).output();
            let Ok(output) = output else { return Vec::new() };
            String::from_utf8_lossy(&output.stdout)
                .lines()
                .filter_map(|line| line.strip_prefix('"')?.split("\",\"").next().map(str::to_lowercase))
                .collect()
        }

        fn open() -> Result<Self, String> {
            let folder = Self::folder();
            let profiles = folder.join("Profiles");
            if !profiles.is_dir() {
                return Err(format!("RivaTuner Statistics Server was not found at {}", folder.display()));
            }
            let running = Self::processes();
            if !running.iter().any(|name| name == "rtss.exe") {
                return Err("RivaTuner is not running".into());
            }
            let library = unsafe { libloading::Library::new(folder.join("RTSSHooks64.dll")) }.map_err(|error| format!("RTSSHooks64.dll: {error}"))?;
            Ok(Self { library, profiles, originals: HashMap::new(), use_api: true, running: (Instant::now(), running) })
        }

        fn path(&self, profile: &str) -> PathBuf {
            if profile.is_empty() { self.profiles.join("Global") } else { self.profiles.join(format!("{profile}.cfg")) }
        }

        /// Global, plus the profile of any running program that has one.
        fn targets(&mut self) -> Vec<String> {
            if self.running.0.elapsed() > Duration::from_secs(20) {
                self.running = (Instant::now(), Self::processes());
            }
            let mut found = vec![String::new()];
            if let Ok(listing) = std::fs::read_dir(&self.profiles) {
                for entry in listing.flatten() {
                    let name = entry.file_name().to_string_lossy().into_owned();
                    let Some(profile) = name.strip_suffix(".cfg").or_else(|| name.strip_suffix(".CFG")) else { continue };
                    if self.running.1.iter().any(|running| *running == profile.to_lowercase()) {
                        found.push(profile.to_string());
                    }
                }
            }
            found
        }

        fn read(&self, profile: &str) -> (u32, u32) {
            let file = wide(&self.path(profile));
            let section = wide_str("Framerate");
            unsafe {
                WritePrivateProfileStringW(std::ptr::null(), std::ptr::null(), std::ptr::null(), file.as_ptr());
                let limit = GetPrivateProfileIntW(section.as_ptr(), wide_str("Limit").as_ptr(), 0, file.as_ptr());
                let denominator = GetPrivateProfileIntW(section.as_ptr(), wide_str("LimitDenominator").as_ptr(), 1, file.as_ptr());
                (limit, denominator.max(1))
            }
        }

        fn write_value(&self, profile: &str, key: &str, value: u32) -> bool {
            let file = wide(&self.path(profile));
            let ok = unsafe {
                WritePrivateProfileStringW(wide_str("Framerate").as_ptr(), wide_str(key).as_ptr(), wide_str(&value.to_string()).as_ptr(), file.as_ptr())
            } != 0;
            unsafe { WritePrivateProfileStringW(std::ptr::null(), std::ptr::null(), std::ptr::null(), file.as_ptr()) };
            ok
        }

        fn apply(&mut self, profile: &str, limit: u32, denominator: u32) -> Result<(), String> {
            if self.use_api {
                let name = CString::new(profile).map_err(|_| "bad profile name".to_string())?;
                self.write_value(profile, "LimitDenominator", denominator);
                unsafe {
                    let load = self.library.get::<ProfileFn>(b"LoadProfile\0").map_err(|e| e.to_string())?;
                    let set = self.library.get::<SetFn>(b"SetProfileProperty\0").map_err(|e| e.to_string())?;
                    let save = self.library.get::<ProfileFn>(b"SaveProfile\0").map_err(|e| e.to_string())?;
                    load(name.as_ptr());
                    set(c"FramerateLimit".as_ptr(), (&raw const limit).cast(), 4);
                    save(name.as_ptr());
                }
                if self.read(profile) == (limit, denominator) {
                    return Ok(());
                }
                self.use_api = false;
            }
            if !self.write_value(profile, "LimitDenominator", denominator) || !self.write_value(profile, "Limit", limit) {
                return Err(format!("could not write {} (administrator rights are needed)", self.path(profile).display()));
            }
            if self.read(profile) != (limit, denominator) {
                return Err(format!("RivaTuner profile {} did not accept the new limit", if profile.is_empty() { "Global" } else { profile }));
            }
            Ok(())
        }

        fn update(&self) -> Result<(), String> {
            unsafe {
                let update = self.library.get::<UpdateFn>(b"UpdateProfiles\0").map_err(|e| e.to_string())?;
                update();
            }
            Ok(())
        }

        fn originals_file() -> PathBuf {
            crate::config::cache_dir().join("frame-clock-original.txt")
        }

        fn set(&mut self, fps: f64) -> Result<(), String> {
            let limit = (fps * f64::from(DENOMINATOR)).round() as u32;
            for profile in self.targets() {
                if !self.originals.contains_key(&profile) {
                    let original = self.read(&profile);
                    self.originals.insert(profile.clone(), original);
                    let text: String = self.originals.iter().map(|(name, (limit, denominator))| format!("{name}\t{limit}\t{denominator}\n")).collect();
                    let _ = std::fs::write(Self::originals_file(), text);
                }
                self.apply(&profile, limit, DENOMINATOR)?;
            }
            self.update()
        }

        /// Puts back the limits that were in place before this session (or before a session that was cut short).
        fn restore(&mut self) {
            if let Ok(text) = std::fs::read_to_string(Self::originals_file()) {
                for line in text.lines() {
                    let mut parts = line.split('\t');
                    if let (Some(name), Some(Ok(limit)), Some(Ok(denominator))) = (parts.next(), parts.next().map(str::parse), parts.next().map(str::parse)) {
                        self.originals.entry(name.to_string()).or_insert((limit, denominator));
                    }
                }
            }
            let originals: Vec<_> = self.originals.drain().collect();
            for (profile, (limit, denominator)) in originals {
                let _ = self.apply(&profile, limit, denominator);
            }
            let _ = self.update();
            let _ = std::fs::remove_file(Self::originals_file());
        }
    }

    struct Session {
        rtss: Rtss,
        placer: Placer,
        window: Vec<f64>,
        first: Option<[u64; 3]>,
        log_first: Option<[u64; 3]>,
        decide_at: Instant,
        last_log: Instant,
        note: String,
    }

    fn cap_file() -> PathBuf {
        crate::config::cache_dir().join("frame-clock-cap.txt")
    }

    fn seconds(start: Instant) -> f64 {
        start.elapsed().as_secs_f64()
    }

    pub fn run() -> i32 {
        let mut log = Log::open();
        // One worker at a time: the fixed local port is the lock.
        let Ok(socket) = UdpSocket::bind(("0.0.0.0", LOCAL_PORT)) else { return 0 };
        let _ = socket.set_read_timeout(Some(Duration::from_millis(250)));
        log.say("Frame clock worker started.");
        if let Ok(mut leftover) = Rtss::open() {
            if Rtss::originals_file().exists() {
                leftover.restore();
                log.say("Put back the frame limit left over from a session that was cut short.");
            }
        }
        let start = Instant::now();
        let mut client: Option<IpAddr> = None;
        let mut checked = Instant::now() - Duration::from_secs(5);
        let mut hello = Instant::now() - Duration::from_secs(5);
        let mut last_report: Option<Instant> = None;
        let mut latest: Option<[u64; 3]> = None;
        let mut period_ns = 0.0_f64;
        let mut direct = false;
        let mut session: Option<Session> = None;
        let mut failed_until = Instant::now();
        let mut buffer = [0u8; 512];
        loop {
            if checked.elapsed() > Duration::from_secs(1) {
                checked = Instant::now();
                client = std::fs::read_to_string(client_file()).ok().and_then(|text| text.trim().parse().ok());
            }
            let reporting = last_report.is_some_and(|at| at.elapsed() < Duration::from_secs(15));
            if session.is_some() && (client.is_none() || !reporting) {
                if let Some(mut ended) = session.take() {
                    ended.rtss.restore();
                    log.say(&format!("Stream ended; frame limit put back. Session: {}.", ended.placer.summary()));
                }
                latest = None;
            }
            let Some(address) = client else {
                std::thread::sleep(Duration::from_millis(500));
                continue;
            };
            if hello.elapsed() > Duration::from_secs(1) {
                hello = Instant::now();
                let _ = socket.send_to(b"NFSUB1", (address, HEADSET_PORT));
            }
            if let Ok((length, _)) = socket.recv_from(&mut buffer) {
                let text = String::from_utf8_lossy(&buffer[..length]);
                let parts: Vec<&str> = text.split_whitespace().collect();
                if parts.first() == Some(&"NFPH1") && parts.len() >= 9 {
                    let numbers = (parts[3].parse::<f64>(), parts[4].parse::<f64>(), parts[6].parse::<u64>(), parts[7].parse::<u64>(), parts[8].parse::<u64>());
                    if let (Ok(period), Ok(position), Ok(arrivals), Ok(held), Ok(refreshes)) = numbers {
                        let counters = [arrivals, held, refreshes];
                        if latest.is_some_and(|previous| arrivals < previous[0]) {
                            if let Some(session) = &mut session {
                                session.first = None;
                                session.log_first = None;
                            }
                        }
                        latest = Some(counters);
                        period_ns = period;
                        direct = parts.get(10) == Some(&"1");
                        last_report = Some(Instant::now());
                        if let Some(session) = &mut session {
                            session.first.get_or_insert(counters);
                            session.log_first.get_or_insert(counters);
                            session.window.push(position);
                        }
                    }
                }
            }
            let fresh = last_report.is_some_and(|at| at.elapsed() < Duration::from_secs(2));
            if session.is_none() && fresh && period_ns > 1e6 && Instant::now() >= failed_until {
                let nominal = (1e9 / period_ns).round();
                let saved = std::fs::read_to_string(cap_file()).ok().and_then(|text| text.trim().parse::<f64>().ok());
                let cap = saved.filter(|cap| (cap - nominal).abs() < 0.02).unwrap_or(nominal + 0.005);
                match Rtss::open().and_then(|mut rtss| rtss.set(cap).map(|()| rtss)) {
                    Ok(rtss) => {
                        log.say(&format!("Headset {address} is reporting at {nominal:.0} Hz; frame limit set to {cap:.3} fps."));
                        session = Some(Session {
                            rtss,
                            placer: Placer::new(cap, nominal, seconds(start)),
                            window: Vec::new(),
                            first: None,
                            log_first: None,
                            decide_at: Instant::now() + Duration::from_secs(1),
                            last_log: Instant::now(),
                            note: "starting".into(),
                        });
                    }
                    Err(error) => {
                        log.say(&format!("Cannot control the frame limit: {error}. Trying again in 30 seconds."));
                        failed_until = Instant::now() + Duration::from_secs(30);
                    }
                }
            }
            let (Some(session), Some(latest)) = (&mut session, latest) else { continue };
            if !fresh {
                continue;
            }
            if Instant::now() >= session.decide_at {
                if let Some(first) = session.first {
                    let arrivals = latest[0].saturating_sub(first[0]) as f64;
                    let refreshes = latest[2].saturating_sub(first[2]) as f64;
                    let on_rate = refreshes > 30.0 && arrivals >= 0.97 * refreshes;
                    // With direct video the headset's compositor, not the app's XR poll, picks the
                    // frame, so the position reported against the XR poll is not a target yet.
                    let (new_cap, note) = if direct {
                        (None, "direct video: placement paused".to_string())
                    } else {
                        session.placer.update(seconds(start), circular_mean(&session.window), on_rate)
                    };
                    if let Some(cap) = new_cap {
                        match session.rtss.set(cap) {
                            Ok(()) => log.say(&format!("{note} -> limit {cap:.3}")),
                            Err(error) => log.say(&format!("{note}, but the limit could not be set: {error}")),
                        }
                        session.placer.changed_at = seconds(start);
                    } else if note.starts_with("placed") {
                        log.say(&note);
                        let _ = std::fs::write(cap_file(), format!("{:.3}", session.placer.cap));
                    }
                    session.note = note;
                }
                session.window.clear();
                session.first = Some(latest);
                session.decide_at = Instant::now() + Duration::from_secs(1);
            }
            if session.last_log.elapsed() > Duration::from_secs(10) {
                if let Some(first) = session.log_first {
                    let arrivals = latest[0].saturating_sub(first[0]);
                    let held = latest[1].saturating_sub(first[1]);
                    let refreshes = latest[2].saturating_sub(first[2]);
                    if refreshes > 0 {
                        log.say(&format!(
                            "LIVE stream {:6.2}  missing {:3}  held {:3.0}%  limit {:.3}  [{}]  ({})",
                            arrivals as f64 / refreshes as f64 * session.placer.nominal,
                            refreshes.saturating_sub(arrivals),
                            100.0 * held as f64 / arrivals.max(1) as f64,
                            session.placer.cap,
                            session.note,
                            session.placer.summary()
                        ));
                    }
                }
                session.log_first = Some(latest);
                session.last_log = Instant::now();
            }
        }
    }
}

#[cfg(windows)]
pub use worker::run;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn circular_mean_handles_the_wrap() {
        let mean = circular_mean(&[0.98, 0.02, 0.99, 0.01]).unwrap();
        assert!(mean < 0.02 || mean > 0.98, "{mean}");
        assert!(circular_mean(&[0.0, 0.25, 0.5, 0.75]).is_none());
    }

    #[test]
    fn placer_restarts_until_it_lands_then_holds() {
        let mut placer = Placer::new(72.005, 72.0, 0.0);
        let (cap, _) = placer.update(1.0, Some(0.1), true);
        assert!(cap.is_none(), "must wait for the limiter to settle");
        let (cap, _) = placer.update(3.0, Some(0.1), true);
        assert_eq!(cap.map(|cap| (cap * 1000.0).round() as i64), Some(72006));
        placer.changed_at = 3.0;
        let (cap, note) = placer.update(6.0, Some(0.6), true);
        assert!(cap.is_none() && note.starts_with("placed"), "{note}");
        for step in 0..30 {
            let (cap, _) = placer.update(7.0 + f64::from(step), Some(0.6), true);
            assert!(cap.is_none());
        }
        let (cap, _) = placer.update(40.0, Some(0.9), true);
        assert!(cap.is_none(), "one bad reading is not enough");
        let (cap, _) = placer.update(45.0, Some(0.9), true);
        assert!(cap.is_some(), "sustained drift restarts the limiter");
    }

    #[test]
    fn placer_ignores_menus() {
        let mut placer = Placer::new(72.005, 72.0, 0.0);
        for step in 0..20 {
            let (cap, _) = placer.update(5.0 + f64::from(step), Some(0.1), false);
            assert!(cap.is_none());
        }
        assert_eq!(placer.restarts, 0);
    }
}
